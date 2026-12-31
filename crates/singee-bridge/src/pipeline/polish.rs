//! Vocal Engine v2 pitch-correction frontend and DSP polish rendering pipeline.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Instant;

use singee_core_shared::observability::{LogLevel, log_event};
use singee_core_shared::timebase::ms_to_frames;
use singee_mix::adapter as mix_adapter;
use singee_mix::infra::{SpectralRoomPurifier, StudioVocalChainProcessor};
use singee_pitch::adapter as pitch_adapter;
use singee_pitch::infra::{
    ChromaKeyAnalyzer, FormantPreservingPitchShifter, YinViterbiPitchEstimator,
    build_voxtune_pitch_curve_v2, compute_sibilant_mask,
};
use singee_project::adapter as project_adapter;
use singee_project::infra::fs::{
    BGM_INST_GLUED_CACHE_FILE, BGM_INSTRUMENTAL_CACHE_FILE, BGM_RAW_GLUED_CACHE_FILE,
    FsProjectRepository, PITCH_F0_CACHE_FILE, VOCAL_CLEAN_CACHE_FILE, VOCAL_POLISHED_CACHE_FILE,
};

use super::f0_cache::{
    analysis_hop_for_rate, load_or_extract_reference_vocal_f0, save_f0_cache, try_load_f0_cache,
};
use super::wav_io::{
    file_stamp, read_wav_interleaved_stereo, read_wav_mono, write_stereo_wav_atomic,
};
use crate::{
    BridgeError, DetectedVocalNote, KeySegmentInput, MusicalScale, PitchContourPoint,
    VocalPolishConfig, VocalPolishResult, settings_from_config, summary_from_record,
};

const MAX_CONTOUR_POINTS: usize = 3_000;

static POLISH_BUNDLE_EPOCHS: LazyLock<Mutex<HashMap<PathBuf, u64>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));
static POLISH_COMMIT_LOCKS: LazyLock<Mutex<HashMap<PathBuf, Arc<Mutex<()>>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

fn normalize_polish_bundle_key(bundle_path: &Path) -> PathBuf {
    std::fs::canonicalize(bundle_path).unwrap_or_else(|_| bundle_path.to_path_buf())
}

pub(crate) fn current_polish_bundle_epoch(bundle_path: &Path) -> u64 {
    let key = normalize_polish_bundle_key(bundle_path);
    let table = POLISH_BUNDLE_EPOCHS
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    table.get(&key).copied().unwrap_or(0)
}

pub(crate) fn bump_polish_bundle_epoch(bundle_path: &Path) -> u64 {
    let key = normalize_polish_bundle_key(bundle_path);
    let mut table = POLISH_BUNDLE_EPOCHS
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let entry = table.entry(key).or_insert(0);
    *entry = entry.wrapping_add(1);
    *entry
}

pub(crate) fn with_polish_commit_lock<T>(
    bundle_path: &Path,
    f: impl FnOnce() -> Result<T, BridgeError>,
) -> Result<T, BridgeError> {
    let key = normalize_polish_bundle_key(bundle_path);
    let bundle_lock = {
        let mut table = POLISH_COMMIT_LOCKS
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        Arc::clone(
            table
                .entry(key)
                .or_insert_with(|| Arc::new(Mutex::new(()))),
        )
    };
    let _guard = bundle_lock
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    f()
}

#[derive(Clone)]
pub(crate) struct VocalPolishStage {
    pub(crate) record: project_adapter::ProjectRecord,
    pub(crate) vocal_mono: Vec<f32>,
    pub(crate) tuned_mono: Vec<f32>,
    pub(crate) sample_rate_hz: u32,
    pub(crate) hop: usize,
    pub(crate) frame_f0_hz: Vec<f32>,
    pub(crate) frame_conf: Vec<f32>,
    pub(crate) sibilant_prob: Vec<f32>,
    pub(crate) offset_ms: f64,
    pub(crate) detected_root: u8,
    pub(crate) detected_scale: MusicalScale,
    pub(crate) detected_confidence: f32,
    pub(crate) median_abs_cents_before: f32,
    pub(crate) median_abs_cents_after: f32,
    pub(crate) bgm_rms_db: Option<f64>,
    pub(crate) cached_bgm_mono: Option<(Vec<f32>, u32)>,
    pub(crate) used_f0_cache: bool,
    pub(crate) used_clean_vocal_source: bool,
    pub(crate) notes: Vec<DetectedVocalNote>,
    pub(crate) contour: Vec<PitchContourPoint>,
}

fn dominant_key_from_segments(segments: &[pitch_adapter::KeySegment]) -> (u8, MusicalScale) {
    let mut totals = [(0.0_f64, 0_u8, MusicalScale::Major); 36];
    for (idx, slot) in totals.iter_mut().enumerate() {
        slot.1 = (idx % 12) as u8;
        slot.2 = match idx / 12 {
            0 => MusicalScale::Major,
            1 => MusicalScale::Minor,
            _ => MusicalScale::Chromatic,
        };
    }
    for seg in segments {
        let scale_idx = match seg.scale {
            pitch_adapter::ScaleKind::Major => 0,
            pitch_adapter::ScaleKind::Minor => 1,
            pitch_adapter::ScaleKind::Chromatic => 2,
        };
        let key_idx = scale_idx * 12 + usize::from(seg.root_pc % 12);
        let span = (seg.end_ms - seg.start_ms).max(0.0);
        if span.is_finite() {
            totals[key_idx].0 += span;
        }
    }
    let dominant = totals
        .iter()
        .max_by(|a, b| a.0.total_cmp(&b.0))
        .copied()
        .unwrap_or((0.0, 0, MusicalScale::Major));
    (dominant.1, dominant.2)
}

fn lookup_projected_reference_midi(
    ref_frames: &[pitch_adapter::PitchFrame],
    ref_hop_ms: f64,
    bgm_time_ms: f64,
    singer_midi: Option<f32>,
) -> Option<f32> {
    if ref_frames.is_empty()
        || !ref_hop_ms.is_finite()
        || ref_hop_ms <= 0.0
        || !bgm_time_ms.is_finite()
    {
        return None;
    }
    let idx_f = (bgm_time_ms / ref_hop_ms).round();
    if idx_f < 0.0 || idx_f >= ref_frames.len() as f64 {
        return None;
    }
    let idx = idx_f as usize;
    let rf = ref_frames[idx];
    if !rf.frequency_hz.is_finite() || rf.frequency_hz <= 0.0 || rf.confidence < 0.50 {
        return None;
    }
    let raw_ref = pitch_adapter::hz_to_midi(rf.frequency_hz);
    if !raw_ref.is_finite() || raw_ref <= 0.0 {
        return None;
    }
    if let Some(anchor) = singer_midi {
        let octave_shift = 12.0 * ((anchor - raw_ref) / 12.0).round();
        let projected = raw_ref + octave_shift;
        if projected.is_finite() {
            Some(projected)
        } else {
            Some(raw_ref)
        }
    } else {
        Some(raw_ref)
    }
}

pub(crate) fn rms_to_db(rms: f64) -> f64 {
    if rms.is_finite() && rms > 1e-6 {
        20.0 * rms.log10()
    } else {
        -120.0
    }
}

fn downsample_contour(
    frames: &[pitch_adapter::PitchFrame],
    target_midi: &[f32],
    ref_frames: &[pitch_adapter::PitchFrame],
    ref_hop_ms: f64,
    alignment_offset_ms: f64,
    singer_median_midi: Option<f32>,
) -> Vec<PitchContourPoint> {
    if frames.is_empty() {
        return Vec::new();
    }
    let step = frames.len().div_ceil(MAX_CONTOUR_POINTS).max(1);
    let mut out = Vec::with_capacity(frames.len().div_ceil(step));
    for i in (0..frames.len()).step_by(step) {
        let frame = frames[i];
        let voiced =
            frame.frequency_hz.is_finite() && frame.frequency_hz > 0.0 && frame.confidence >= 0.45;
        let raw_midi = if voiced {
            pitch_adapter::hz_to_midi(frame.frequency_hz)
        } else {
            0.0
        };
        let tgt = target_midi.get(i).copied().unwrap_or(raw_midi);
        let anchor = if voiced && raw_midi > 0.0 {
            Some(raw_midi)
        } else {
            singer_median_midi
        };
        let reference_midi = lookup_projected_reference_midi(
            ref_frames,
            ref_hop_ms,
            frame.time_ms + alignment_offset_ms,
            anchor,
        );
        out.push(PitchContourPoint {
            time_ms: frame.time_ms,
            raw_midi,
            target_midi: if voiced && tgt.is_finite() && tgt > 0.0 {
                tgt
            } else {
                raw_midi
            },
            voiced,
            reference_midi,
        });
    }
    out
}

pub(crate) fn prepare_vocal_polish_stage(
    bundle_path: &str,
    config: &VocalPolishConfig,
    key_segments: &[KeySegmentInput],
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
) -> Result<VocalPolishStage, BridgeError> {
    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, bundle_path)?;
    let bundle_dir = Path::new(bundle_path);
    let used_clean_vocal_source = use_clean_vocal && record.has_clean_vocal;
    let (source_path, source_kind) = if used_clean_vocal_source {
        (bundle_dir.join(VOCAL_CLEAN_CACHE_FILE), "clean")
    } else {
        (bundle_dir.join("vocal_raw.wav"), "raw")
    };

    let (vocal_mono, sample_rate_hz, total_frames) = read_wav_mono(&source_path)?;
    let hop = analysis_hop_for_rate(sample_rate_hz);
    let hop_ms = hop as f64 * 1000.0 / f64::from(sample_rate_hz);
    let duration_ms = total_frames as f64 * 1000.0 / f64::from(sample_rate_hz);
    let stamp = file_stamp(&source_path);
    let cache_path = bundle_dir.join(PITCH_F0_CACHE_FILE);

    let (frames, used_f0_cache) = if let Some(cached) = try_load_f0_cache(
        &cache_path,
        source_kind,
        sample_rate_hz,
        total_frames,
        stamp,
        hop_ms,
    ) {
        (cached, true)
    } else {
        let estimator = YinViterbiPitchEstimator::new();
        let estimated = pitch_adapter::estimate_f0(&estimator, &vocal_mono, sample_rate_hz)?;
        save_f0_cache(
            &cache_path,
            source_kind,
            sample_rate_hz,
            total_frames,
            stamp,
            &estimated,
        );
        (estimated, false)
    };

    let sibilant_prob = compute_sibilant_mask(&vocal_mono, sample_rate_hz, hop, &frames);

    let (ref_frames, ref_hop_ms) = if record.has_bgm && record.has_bgm_instrumental {
        load_or_extract_reference_vocal_f0(
            bundle_dir,
            &bundle_dir.join("bgm_raw.wav"),
            &bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE),
        )
        .unwrap_or_else(|| (Vec::new(), hop_ms))
    } else {
        (Vec::new(), hop_ms)
    };

    let sanitized_hints: Vec<pitch_adapter::KeySegment> = key_segments
        .iter()
        .filter(|seg| {
            seg.start_ms.is_finite()
                && seg.end_ms.is_finite()
                && seg.end_ms > seg.start_ms
                && seg.root_pitch_class < 12
        })
        .map(|seg| pitch_adapter::KeySegment {
            start_ms: seg.start_ms.max(0.0),
            end_ms: seg.end_ms,
            root_pc: seg.root_pitch_class,
            scale: seg.scale.into(),
        })
        .collect();

    let mut cached_bgm_mono: Option<(Vec<f32>, u32)> = None;
    let load_bgm_if_needed = |slot: &mut Option<(Vec<f32>, u32)>| {
        if slot.is_none() && record.has_bgm {
            let bgm_path = if record.has_bgm_instrumental {
                bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE)
            } else {
                bundle_dir.join("bgm_raw.wav")
            };
            if let Ok((samples, sr, _)) = read_wav_mono(&bgm_path) {
                *slot = Some((samples, sr));
            }
        }
    };

    let mut bgm_timeline_keys: Vec<pitch_adapter::KeySegment> = Vec::new();
    let mut bgm_chords: Vec<pitch_adapter::ChordFrame> = Vec::new();
    if record.has_bgm {
        load_bgm_if_needed(&mut cached_bgm_mono);
        if let Some((bgm, bgm_sr)) = cached_bgm_mono.as_ref() {
            let analyzer = ChromaKeyAnalyzer::new();
            if let Ok((segs, chords)) = analyzer.analyze_timeline(bgm, *bgm_sr) {
                bgm_timeline_keys = segs;
                bgm_chords = chords;
            }
        }
    }

    let offset_ms = if record.alignment_offset_ms.is_finite() {
        record.alignment_offset_ms
    } else {
        0.0
    };

    let (active_segments, detected_root, detected_scale, detected_confidence) = if config.key_manual
    {
        let root = config.key_root.unwrap_or(0) % 12;
        let seg = pitch_adapter::KeySegment {
            start_ms: 0.0,
            end_ms: duration_ms.max(1.0),
            root_pc: root,
            scale: config.scale.into(),
        };
        (vec![seg], root, config.scale, 1.0_f32)
    } else if !sanitized_hints.is_empty() {
        let (dom_root, dom_scale) = dominant_key_from_segments(&sanitized_hints);
        (sanitized_hints, dom_root, dom_scale, 0.90_f32)
    } else if !bgm_timeline_keys.is_empty() {
        let mut shifted: Vec<pitch_adapter::KeySegment> = bgm_timeline_keys
            .iter()
            .filter_map(|seg| {
                let s = (seg.start_ms - offset_ms).max(0.0);
                let e = (seg.end_ms - offset_ms).min(duration_ms.max(1.0));
                (e > s).then_some(pitch_adapter::KeySegment {
                    start_ms: s,
                    end_ms: e,
                    root_pc: seg.root_pc,
                    scale: seg.scale,
                })
            })
            .collect();
        if let Some(first) = shifted.first_mut() {
            first.start_ms = 0.0;
        }
        if let Some(last) = shifted.last_mut() {
            last.end_ms = duration_ms.max(1.0);
        }
        if shifted.is_empty() {
            let est = cached_bgm_mono
                .as_ref()
                .and_then(|(bgm, bgm_sr)| {
                    let analyzer = ChromaKeyAnalyzer::new();
                    pitch_adapter::estimate_key_from_audio(&analyzer, bgm, *bgm_sr).ok()
                })
                .filter(|key| key.confidence > 0.05)
                .unwrap_or_else(|| pitch_adapter::estimate_key_from_frames(&frames));
            let scale = if est.is_minor {
                MusicalScale::Minor
            } else {
                MusicalScale::Major
            };
            let root = est.root_pc();
            let seg = pitch_adapter::KeySegment {
                start_ms: 0.0,
                end_ms: duration_ms.max(1.0),
                root_pc: root,
                scale: scale.into(),
            };
            (vec![seg], root, scale, est.confidence.clamp(0.0, 1.0))
        } else {
            let (dom_root, dom_scale) = dominant_key_from_segments(&shifted);
            let conf = cached_bgm_mono
                .as_ref()
                .and_then(|(bgm, bgm_sr)| {
                    let analyzer = ChromaKeyAnalyzer::new();
                    pitch_adapter::estimate_key_from_audio(&analyzer, bgm, *bgm_sr).ok()
                })
                .map_or(0.80_f32, |k| k.confidence.clamp(0.25, 1.0));
            (shifted, dom_root, dom_scale, conf)
        }
    } else {
        let est = pitch_adapter::estimate_key_from_frames(&frames);
        let scale = if est.is_minor {
            MusicalScale::Minor
        } else {
            MusicalScale::Major
        };
        let root = est.root_pc();
        let seg = pitch_adapter::KeySegment {
            start_ms: 0.0,
            end_ms: duration_ms.max(1.0),
            root_pc: root,
            scale: scale.into(),
        };
        (vec![seg], root, scale, est.confidence.clamp(0.0, 1.0))
    };

    let bgm_rms_db = match bgm_lufs_db {
        Some(db) if db.is_finite() && db > -90.0 && db < 12.0 => Some(db),
        _ => {
            load_bgm_if_needed(&mut cached_bgm_mono);
            cached_bgm_mono.as_ref().and_then(|(bgm, bgm_sr)| {
                mix_adapter::measure_active_rms(bgm, *bgm_sr)
                    .ok()
                    .filter(|&r| r.is_finite() && r > 1e-6)
                    .map(rms_to_db)
            })
        }
    };

    let overrides: Vec<pitch_adapter::NoteOverride> = config
        .note_edits
        .iter()
        .map(|e| pitch_adapter::NoteOverride {
            note_id: e.note_id,
            semitone_offset: e.semitone_offset,
            mode: e.mode.into(),
        })
        .collect();
    let chromatic_guard = config.pitch_speed < 0.85;
    let ref_guide = pitch_adapter::ReferenceMelodyConfig {
        ref_frames: &ref_frames,
        ref_hop_ms,
        alignment_offset_ms: offset_ms,
        high_note_support: config.high_note_support,
    };
    let notes = pitch_adapter::segment_detected_notes_guided(
        &frames,
        &active_segments,
        &bgm_chords,
        Some(ref_guide),
        &overrides,
        hop_ms,
        chromatic_guard,
    );
    let curve_v2 = if let Some(vt) = super::voxtune::try_get_committed_voxtune_curve(
        bundle_path,
        &record,
        used_clean_vocal_source,
        config,
        key_segments,
        frames.len(),
    ) {
        build_voxtune_pitch_curve_v2(
            &frames,
            &notes,
            &vt.delta_cents,
            &vt.note_center_delta_cents,
            config.pitch_amount,
            config.high_note_support,
            &sibilant_prob,
        )
    } else {
        let tune_params = pitch_adapter::PitchTuneParams {
            amount: config.pitch_amount,
            speed: config.pitch_speed,
            key_segments: active_segments,
            overrides,
        };
        let curve_v2_params = pitch_adapter::PitchCurveV2Params {
            base: &tune_params,
            high_note_support: config.high_note_support,
            sibilant_prob: &sibilant_prob,
        };
        pitch_adapter::build_pitch_curve_v2(&frames, &notes, &curve_v2_params, hop_ms)
    };
    let curve = curve_v2.base;
    let formant_ratios = curve_v2.formant_ratios;

    let purified_vocal = if config.room_clarity > 1e-4 {
        mix_adapter::purify_vocal_room(
            &SpectralRoomPurifier,
            &vocal_mono,
            sample_rate_hz,
            config.room_clarity,
        )?
    } else {
        vocal_mono.clone()
    };

    let frame_f0_hz: Vec<f32> = frames.iter().map(|f| f.frequency_hz).collect();
    let frame_conf: Vec<f32> = frames.iter().map(|f| f.confidence).collect();

    let needs_pitch_shift =
        config.pitch_amount > 1e-4 && curve.ratios.iter().any(|&r| (r - 1.0).abs() > 1e-4);
    let needs_formant_shift =
        config.high_note_support > 1e-4 && formant_ratios.iter().any(|&g| (g - 1.0).abs() > 1e-4);
    let tuned_mono = if needs_pitch_shift || needs_formant_shift {
        let shifter = FormantPreservingPitchShifter::new();
        shifter.shift_mono_v2(
            &purified_vocal,
            sample_rate_hz,
            &frame_f0_hz,
            &curve.ratios,
            Some(&formant_ratios),
            Some(&sibilant_prob),
            hop,
        )
    } else {
        purified_vocal
    };

    let mut voiced_midis_for_anchor: Vec<f32> = frames
        .iter()
        .filter(|f| f.frequency_hz.is_finite() && f.frequency_hz > 0.0 && f.confidence >= 0.45)
        .map(|f| pitch_adapter::hz_to_midi(f.frequency_hz))
        .filter(|m| m.is_finite() && *m > 0.0)
        .collect();
    let singer_median_midi = if voiced_midis_for_anchor.is_empty() {
        None
    } else {
        voiced_midis_for_anchor.sort_by(f32::total_cmp);
        Some(voiced_midis_for_anchor[voiced_midis_for_anchor.len() / 2])
    };

    let out_notes = notes
        .into_iter()
        .map(|n| DetectedVocalNote {
            note_id: n.note_id,
            start_ms: n.start_ms,
            end_ms: n.end_ms,
            median_midi: n.median_midi,
            auto_target_midi: n.auto_target_midi,
            effective_target_midi: n.effective_target_midi,
            mode: n.mode.into(),
            chromatic_preserved: n.chromatic_preserved,
            reference_midi: n.reference_midi,
        })
        .collect();
    let contour = downsample_contour(
        &frames,
        &curve.target_midi,
        &ref_frames,
        ref_hop_ms,
        offset_ms,
        singer_median_midi,
    );

    Ok(VocalPolishStage {
        record,
        vocal_mono,
        tuned_mono,
        sample_rate_hz,
        hop,
        frame_f0_hz,
        frame_conf,
        sibilant_prob,
        offset_ms,
        detected_root,
        detected_scale,
        detected_confidence,
        median_abs_cents_before: curve.median_abs_cents_before,
        median_abs_cents_after: curve.median_abs_cents_after,
        bgm_rms_db,
        cached_bgm_mono,
        used_f0_cache,
        used_clean_vocal_source,
        notes: out_notes,
        contour,
    })
}

pub(crate) fn render_project_vocal_polish_impl(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
) -> Result<VocalPolishResult, BridgeError> {
    let started = Instant::now();
    let base_settings = settings_from_config(&config);
    project_adapter::validate_polish_settings(&base_settings)?;

    let bundle_dir = Path::new(&bundle_path);
    let start_epoch = bump_polish_bundle_epoch(bundle_dir);

    let stage = prepare_vocal_polish_stage(
        &bundle_path,
        &config,
        &key_segments,
        bgm_lufs_db,
        use_clean_vocal,
    )?;
    if current_polish_bundle_epoch(bundle_dir) != start_epoch {
        return Err(BridgeError::InvalidState);
    }
    let sample_rate_hz = stage.sample_rate_hz;
    let offset_frames = ms_to_frames(stage.offset_ms, sample_rate_hz);

    let preset_defaults = mix_adapter::VocalPolishChainParams::for_preset(config.preset.into());
    let chain_v2_params = mix_adapter::VocalChainV2Params {
        base: mix_adapter::VocalPolishChainParams {
            preset_warmth: preset_defaults.preset_warmth,
            clarity: config.clarity,
            reverb: config.reverb,
            denoise: preset_defaults.denoise,
        },
        high_note_support: config.high_note_support,
        room_clarity: config.room_clarity,
        mix_glue: config.mix_glue,
    };
    let telemetry = mix_adapter::VocalPitchTelemetry {
        hop_samples: stage.hop,
        frame_f0_hz: &stage.frame_f0_hz,
        frame_voiced_conf: &stage.frame_conf,
        frame_sibilant_prob: &stage.sibilant_prob,
    };

    let aligned_bgm_mono = if stage.record.has_bgm && config.mix_glue > 1e-4 {
        stage
            .cached_bgm_mono
            .as_ref()
            .filter(|(_, bgm_sr)| *bgm_sr == sample_rate_hz)
            .map(|(bgm, _)| {
                let mut aligned = vec![0.0_f32; stage.tuned_mono.len()];
                let bgm_len = bgm.len() as i64;
                for (v_idx, slot) in aligned.iter_mut().enumerate() {
                    let b_idx = v_idx as i64 + offset_frames;
                    if b_idx >= 0 && b_idx < bgm_len {
                        *slot = bgm[b_idx as usize];
                    }
                }
                aligned
            })
    } else {
        None
    };
    let bgm_glue_ctx =
        aligned_bgm_mono
            .as_deref()
            .map(|aligned| mix_adapter::AccompanimentGlueContext {
                aligned_bgm_mono: aligned,
                bgm_sample_rate_hz: sample_rate_hz,
            });

    let polished_stereo = mix_adapter::polish_vocal_glued(
        &StudioVocalChainProcessor,
        &stage.tuned_mono,
        sample_rate_hz,
        &chain_v2_params,
        Some(&telemetry),
        bgm_glue_ctx.as_ref(),
    )?;
    drop(aligned_bgm_mono);

    if current_polish_bundle_epoch(bundle_dir) != start_epoch {
        return Err(BridgeError::InvalidState);
    }

    let active_vocal_rms = mix_adapter::measure_active_rms(&stage.vocal_mono, sample_rate_hz)?;
    let polished_mid: Vec<f32> = polished_stereo
        .as_chunks::<2>()
        .0
        .iter()
        .map(|lr| 0.5 * (lr[0] + lr[1]))
        .collect();
    let measured_post_rms = mix_adapter::measure_active_rms(&polished_mid, sample_rate_hz)
        .ok()
        .filter(|&r| r.is_finite() && r > 1e-6)
        .unwrap_or_else(|| active_vocal_rms * 10_f64.powf(1.2 / 20.0));
    let balance = mix_adapter::recommend_glued_auto_balance(
        measured_post_rms,
        stage.bgm_rms_db,
        config.mix_glue,
    );

    let want_bgm_carve =
        stage.record.has_bgm && config.enabled && config.mix_glue > 1e-4 && sample_rate_hz == 48_000;
    let carved_raw = if want_bgm_carve {
        read_wav_interleaved_stereo(&bundle_dir.join("bgm_raw.wav"))
            .ok()
            .filter(|(_, bgm_sr, _)| *bgm_sr == sample_rate_hz)
            .and_then(|(bgm_raw_stereo, _, _)| {
                mix_adapter::carve_accompaniment_pocket(
                    &StudioVocalChainProcessor,
                    &bgm_raw_stereo,
                    &polished_mid,
                    sample_rate_hz,
                    offset_frames,
                    config.mix_glue,
                )
                .ok()
            })
    } else {
        None
    };
    let carved_inst = if want_bgm_carve && stage.record.has_bgm_instrumental {
        read_wav_interleaved_stereo(&bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE))
            .ok()
            .filter(|(_, inst_sr, _)| *inst_sr == sample_rate_hz)
            .and_then(|(bgm_inst_stereo, _, _)| {
                mix_adapter::carve_accompaniment_pocket(
                    &StudioVocalChainProcessor,
                    &bgm_inst_stereo,
                    &polished_mid,
                    sample_rate_hz,
                    offset_frames,
                    config.mix_glue,
                )
                .ok()
            })
    } else {
        None
    };

    let mut persisted_settings = base_settings;
    if !persisted_settings.key_manual {
        persisted_settings.key_root = Some(stage.detected_root);
        persisted_settings.scale = stage.detected_scale.into();
    }

    let updated_record = with_polish_commit_lock(bundle_dir, || {
        if current_polish_bundle_epoch(bundle_dir) != start_epoch {
            return Err(BridgeError::InvalidState);
        }

        let polished_path = bundle_dir.join(VOCAL_POLISHED_CACHE_FILE);
        write_stereo_wav_atomic(&polished_path, sample_rate_hz, &polished_stereo)?;

        let bgm_raw_glued_path = bundle_dir.join(BGM_RAW_GLUED_CACHE_FILE);
        let bgm_inst_glued_path = bundle_dir.join(BGM_INST_GLUED_CACHE_FILE);
        if want_bgm_carve {
            let raw_carved_ok = carved_raw.as_deref().is_some_and(|samples| {
                write_stereo_wav_atomic(&bgm_raw_glued_path, sample_rate_hz, samples).is_ok()
            });
            if !raw_carved_ok {
                let _ = std::fs::remove_file(&bgm_raw_glued_path);
                log_event(
                    LogLevel::Warn,
                    "singee-bridge",
                    "bgm_pocket_carve",
                    "fallback_uncarved",
                    0,
                );
            }

            if stage.record.has_bgm_instrumental {
                let inst_carved_ok = carved_inst.as_deref().is_some_and(|samples| {
                    write_stereo_wav_atomic(&bgm_inst_glued_path, sample_rate_hz, samples).is_ok()
                });
                if !inst_carved_ok {
                    let _ = std::fs::remove_file(&bgm_inst_glued_path);
                    log_event(
                        LogLevel::Warn,
                        "singee-bridge",
                        "bgm_pocket_carve",
                        "fallback_uncarved",
                        0,
                    );
                }
            } else {
                let _ = std::fs::remove_file(&bgm_inst_glued_path);
            }
        } else {
            let _ = std::fs::remove_file(&bgm_raw_glued_path);
            let _ = std::fs::remove_file(&bgm_inst_glued_path);
        }

        project_adapter::save_manifest_polish(
            &FsProjectRepository,
            &bundle_path,
            config.enabled,
            &persisted_settings,
        )
        .map_err(BridgeError::from)
    })?;
    drop(polished_stereo);
    let summary = summary_from_record(bundle_path, updated_record);

    Ok(VocalPolishResult {
        summary,
        detected_key_root_pitch_class: stage.detected_root,
        detected_scale: stage.detected_scale,
        detected_key_confidence: stage.detected_confidence,
        median_abs_cents_before: stage.median_abs_cents_before,
        median_abs_cents_after: stage.median_abs_cents_after,
        active_vocal_rms_db: rms_to_db(active_vocal_rms),
        bgm_rms_db: stage.bgm_rms_db,
        recommended_vocal_gain_db: balance.vocal_gain_db,
        recommended_bgm_gain_db: balance.bgm_gain_db,
        used_f0_cache: stage.used_f0_cache,
        used_clean_vocal_source: stage.used_clean_vocal_source,
        render_duration_ms: started.elapsed().as_millis() as u64,
        notes: stage.notes,
        contour: stage.contour,
    })
}
