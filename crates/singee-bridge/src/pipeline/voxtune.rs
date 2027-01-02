//! Optional `pitch-voxtune` (`VoxTune v1.1 / v1.2 / v2.0`) 100 Hz feature staging and committed pitch-curve cache.

use std::path::Path;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};

use singee_core_shared::timebase::ms_to_frames;
use singee_pitch::adapter as pitch_adapter;
use singee_pitch::infra::{
    FcpeFrameAux, VOXTUNE_CONTROLS_DIM, VOXTUNE_FEATURE_DIM, VOXTUNE_OVERLAP_FRAMES,
    VOXTUNE_V2_FEATURE_DIM, VOXTUNE_V2_OVERLAP_FRAMES, VOXTUNE_V2_WINDOW_FRAMES,
    VOXTUNE_V12_FEATURE_DIM, VOXTUNE_WINDOW_FRAMES, VoxTuneStitchedCurves,
    YinViterbiPitchEstimator, extract_voxtune_feature_windows_v2,
    stitch_voxtune_windows_with_geom, voxtune_controls_from_polish,
};
use singee_project::adapter as project_adapter;
use singee_project::infra::fs::{
    BGM_INSTRUMENTAL_CACHE_FILE, FsProjectRepository, PITCH_F0_CACHE_FILE, PITCH_REF_F0_CACHE_FILE,
    VOCAL_CLEAN_CACHE_FILE,
};
use singee_project::infra::wav::WavFloatReader;

use super::f0_cache::{
    analysis_hop_for_rate, load_or_extract_reference_vocal_f0_with_aux, save_f0_cache,
    try_load_f0_cache_with_aux,
};
use super::wav_io::{file_stamp, read_wav_mono};
use crate::le_bytes::{decode_f32_vec_le, encode_f32_slice_le};
use crate::{
    BridgeError, KeySegmentInput, VocalPolishConfig, VoxTuneCurveInputBytes,
    VoxTunePreparedJobBytes, settings_from_config,
};

#[derive(Clone, PartialEq, Eq)]
struct VoxTuneBaseKey {
    bundle_path: String,
    used_clean_vocal_source: bool,
    vocal_stamp: (u64, u64, u32),
    bgm_raw_stamp: (u64, u64, u32),
    bgm_inst_stamp: (u64, u64, u32),
    f0_cache_stamp: (u64, u64, u32),
    ref_f0_cache_stamp: (u64, u64, u32),
    alignment_offset_bits: u64,
    key_manual: bool,
    key_root: Option<u8>,
    scale: u8,
    key_segments: Vec<(u64, u64, u8, u8)>,
}

#[derive(Clone, PartialEq, Eq)]
struct VoxTuneCommitKey {
    base: VoxTuneBaseKey,
    controls_bits: [u32; VOXTUNE_CONTROLS_DIM],
}

struct CachedVoxTuneFeatures {
    key: VoxTuneBaseKey,
    feature_dim: u32,
    window_frames: u32,
    overlap_frames: u32,
    window_count: u32,
    total_frames: usize,
    features_f32_le: Vec<u8>,
}

struct CommittedVoxTuneCurve {
    key: VoxTuneCommitKey,
    feature_dim: u32,
    window_frames: u32,
    overlap_frames: u32,
    stitched: VoxTuneStitchedCurves,
}

static LAST_VOXTUNE_FEATURES: Mutex<Option<CachedVoxTuneFeatures>> = Mutex::new(None);
static COMMITTED_VOXTUNE_CURVE: Mutex<Option<CommittedVoxTuneCurve>> = Mutex::new(None);
static VOXTUNE_GENERATION: AtomicU64 = AtomicU64::new(0);

pub(crate) fn voxtune_generation() -> u64 {
    VOXTUNE_GENERATION.load(Ordering::Relaxed)
}

pub(crate) fn clear_voxtune_cache() {
    {
        let mut guard = LAST_VOXTUNE_FEATURES
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *guard = None;
    }
    {
        let mut guard = COMMITTED_VOXTUNE_CURVE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *guard = None;
    }
    VOXTUNE_GENERATION.fetch_add(1, Ordering::Relaxed);
}

#[cfg(test)]
pub(crate) fn has_committed_voxtune_curve() -> bool {
    COMMITTED_VOXTUNE_CURVE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .is_some()
}

fn sanitize_key_segments(key_segments: &[KeySegmentInput]) -> Vec<pitch_adapter::KeySegment> {
    key_segments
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
        .collect()
}

fn build_base_key(
    bundle_path: &str,
    record: &project_adapter::ProjectRecord,
    used_clean_vocal_source: bool,
    config: &VocalPolishConfig,
    key_segments: &[KeySegmentInput],
) -> VoxTuneBaseKey {
    let bundle_dir = Path::new(bundle_path);
    let vocal_path = if used_clean_vocal_source {
        bundle_dir.join(VOCAL_CLEAN_CACHE_FILE)
    } else {
        bundle_dir.join("vocal_raw.wav")
    };
    let offset_ms = if record.alignment_offset_ms.is_finite() {
        record.alignment_offset_ms
    } else {
        0.0
    };
    VoxTuneBaseKey {
        bundle_path: bundle_path.to_owned(),
        used_clean_vocal_source,
        vocal_stamp: file_stamp(&vocal_path),
        bgm_raw_stamp: file_stamp(&bundle_dir.join("bgm_raw.wav")),
        bgm_inst_stamp: file_stamp(&bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE)),
        f0_cache_stamp: file_stamp(&bundle_dir.join(PITCH_F0_CACHE_FILE)),
        ref_f0_cache_stamp: file_stamp(&bundle_dir.join(PITCH_REF_F0_CACHE_FILE)),
        alignment_offset_bits: offset_ms.to_bits(),
        key_manual: config.key_manual,
        key_root: if config.key_manual {
            Some(config.key_root.unwrap_or(0) % 12)
        } else {
            None
        },
        scale: if config.key_manual {
            config.scale as u8
        } else {
            0
        },
        key_segments: key_segments
            .iter()
            .filter(|s| {
                s.start_ms.is_finite()
                    && s.end_ms.is_finite()
                    && s.end_ms > s.start_ms
                    && s.root_pitch_class < 12
            })
            .map(|s| {
                (
                    s.start_ms.max(0.0).to_bits(),
                    s.end_ms.to_bits(),
                    s.root_pitch_class,
                    s.scale as u8,
                )
            })
            .collect(),
    }
}

fn build_commit_key(
    bundle_path: &str,
    record: &project_adapter::ProjectRecord,
    used_clean_vocal_source: bool,
    config: &VocalPolishConfig,
    key_segments: &[KeySegmentInput],
) -> (VoxTuneCommitKey, [f32; VOXTUNE_CONTROLS_DIM]) {
    let controls = voxtune_controls_from_polish(
        config.pitch_amount,
        config.pitch_speed,
        config.high_note_support,
    );
    let key = VoxTuneCommitKey {
        base: build_base_key(
            bundle_path,
            record,
            used_clean_vocal_source,
            config,
            key_segments,
        ),
        controls_bits: controls.map(f32::to_bits),
    };
    (key, controls)
}

pub(crate) fn try_get_committed_voxtune_curve(
    bundle_path: &str,
    record: &project_adapter::ProjectRecord,
    used_clean_vocal_source: bool,
    config: &VocalPolishConfig,
    key_segments: &[KeySegmentInput],
    expected_frames: usize,
) -> Option<VoxTuneStitchedCurves> {
    if !config.enabled || expected_frames == 0 {
        return None;
    }
    let (commit_key, _) = build_commit_key(
        bundle_path,
        record,
        used_clean_vocal_source,
        config,
        key_segments,
    );
    let guard = COMMITTED_VOXTUNE_CURVE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    guard
        .as_ref()
        .filter(|c| c.key == commit_key && c.stitched.delta_cents.len() == expected_frames)
        .map(|c| c.stitched.clone())
}

pub(crate) fn prepare_project_voxtune_job_bytes_impl(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    use_clean_vocal: bool,
    requested_feature_dim: u32,
) -> Result<VoxTunePreparedJobBytes, BridgeError> {
    let (default_win, default_overlap) = if requested_feature_dim == VOXTUNE_V2_FEATURE_DIM as u32 {
        (
            VOXTUNE_V2_WINDOW_FRAMES as u32,
            VOXTUNE_V2_OVERLAP_FRAMES as u32,
        )
    } else if requested_feature_dim == VOXTUNE_FEATURE_DIM as u32
        || requested_feature_dim == VOXTUNE_V12_FEATURE_DIM as u32
    {
        (VOXTUNE_WINDOW_FRAMES as u32, VOXTUNE_OVERLAP_FRAMES as u32)
    } else {
        return Err(BridgeError::InvalidArgument);
    };
    prepare_project_voxtune_job_bytes_v2_impl(
        bundle_path,
        config,
        key_segments,
        use_clean_vocal,
        requested_feature_dim,
        default_win,
        default_overlap,
    )
}

pub(crate) fn prepare_project_voxtune_job_bytes_v2_impl(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    use_clean_vocal: bool,
    requested_feature_dim: u32,
    requested_window_frames: u32,
    requested_overlap_frames: u32,
) -> Result<VoxTunePreparedJobBytes, BridgeError> {
    if requested_feature_dim != VOXTUNE_FEATURE_DIM as u32
        && requested_feature_dim != VOXTUNE_V12_FEATURE_DIM as u32
        && requested_feature_dim != VOXTUNE_V2_FEATURE_DIM as u32
    {
        return Err(BridgeError::InvalidArgument);
    }
    if requested_window_frames < 64 || requested_overlap_frames >= requested_window_frames {
        return Err(BridgeError::InvalidArgument);
    }
    let eff_dim = requested_feature_dim;
    let eff_win = requested_window_frames;
    let eff_overlap = requested_overlap_frames;

    let base_settings = settings_from_config(&config);
    project_adapter::validate_polish_settings(&base_settings)?;

    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, &bundle_path)?;
    let used_clean = use_clean_vocal && record.has_clean_vocal;
    let controls = voxtune_controls_from_polish(
        config.pitch_amount,
        config.pitch_speed,
        config.high_note_support,
    );
    let controls_f32_le = encode_f32_slice_le(&controls);

    if !config.enabled {
        return Ok(VoxTunePreparedJobBytes {
            window_count: 0,
            total_frames: 0,
            window_frames: eff_win,
            feature_dim: eff_dim,
            controls_dim: VOXTUNE_CONTROLS_DIM as u32,
            features_f32_le: Vec::new(),
            controls_f32_le,
            used_clean_vocal_source: used_clean,
        });
    }

    // Fast path 1: an identical VoxTune curve (with matching feature_dim and window geometry) is
    // already committed in memory (e.g. user adjusted reverb/clarity/mix_glue or manual notes).
    {
        let (commit_key, _) =
            build_commit_key(&bundle_path, &record, used_clean, &config, &key_segments);
        let guard = COMMITTED_VOXTUNE_CURVE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(committed) = guard.as_ref()
            && committed.key == commit_key
            && committed.feature_dim == eff_dim
            && committed.window_frames == eff_win
            && committed.overlap_frames == eff_overlap
        {
            return Ok(VoxTunePreparedJobBytes {
                window_count: 0,
                total_frames: committed.stitched.delta_cents.len() as u32,
                window_frames: eff_win,
                feature_dim: eff_dim,
                controls_dim: VOXTUNE_CONTROLS_DIM as u32,
                features_f32_le: Vec::new(),
                controls_f32_le,
                used_clean_vocal_source: used_clean,
            });
        }
    }

    // Fast path 2: audio, F0 caches, alignment, key inputs, feature_dim, and window geometry are
    // unchanged; reuse cached `[W, T_win, D]` feature bytes and refresh only `controls_f32_le`.
    {
        let base_key = build_base_key(&bundle_path, &record, used_clean, &config, &key_segments);
        let guard = LAST_VOXTUNE_FEATURES
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(cached) = guard.as_ref()
            && cached.key == base_key
            && cached.feature_dim == eff_dim
            && cached.window_frames == eff_win
            && cached.overlap_frames == eff_overlap
        {
            return Ok(VoxTunePreparedJobBytes {
                window_count: cached.window_count,
                total_frames: cached.total_frames as u32,
                window_frames: eff_win,
                feature_dim: eff_dim,
                controls_dim: VOXTUNE_CONTROLS_DIM as u32,
                features_f32_le: cached.features_f32_le.clone(),
                controls_f32_le,
                used_clean_vocal_source: used_clean,
            });
        }
    }

    let bundle_dir = Path::new(&bundle_path);
    let (vocal_path, source_kind) = if used_clean {
        (bundle_dir.join(VOCAL_CLEAN_CACHE_FILE), "clean")
    } else {
        (bundle_dir.join("vocal_raw.wav"), "raw")
    };

    let (vocal_mono, sample_rate_hz, total_samples) = read_wav_mono(&vocal_path)?;
    let hop = analysis_hop_for_rate(sample_rate_hz);
    let hop_ms = hop as f64 * 1000.0 / f64::from(sample_rate_hz);
    let duration_ms = total_samples as f64 * 1000.0 / f64::from(sample_rate_hz);
    let vocal_stamp = file_stamp(&vocal_path);
    let f0_cache_path = bundle_dir.join(PITCH_F0_CACHE_FILE);

    let (frames, vocal_aux) = if let Some((cached, cached_aux)) = try_load_f0_cache_with_aux(
        &f0_cache_path,
        source_kind,
        sample_rate_hz,
        total_samples,
        vocal_stamp,
        hop_ms,
    ) {
        (cached, cached_aux)
    } else {
        let estimator = YinViterbiPitchEstimator::new();
        let estimated = pitch_adapter::estimate_f0(&estimator, &vocal_mono, sample_rate_hz)?;
        save_f0_cache(
            &f0_cache_path,
            source_kind,
            sample_rate_hz,
            total_samples,
            vocal_stamp,
            &estimated,
        );
        (estimated, None)
    };

    let offset_ms = if record.alignment_offset_ms.is_finite() {
        record.alignment_offset_ms
    } else {
        0.0
    };
    let offset_frames = ms_to_frames(offset_ms, sample_rate_hz);

    type AlignedRefFrames = Vec<Option<(f32, f32)>>;
    type AlignedRefAux = Option<Vec<Option<FcpeFrameAux>>>;
    let (aligned_ref_frames, aligned_ref_aux): (AlignedRefFrames, AlignedRefAux) =
        if record.has_bgm && record.has_bgm_instrumental {
        if let Some((ref_frames, ref_hop_ms, ref_aux_opt)) =
            load_or_extract_reference_vocal_f0_with_aux(
                bundle_dir,
                &bundle_dir.join("bgm_raw.wav"),
                &bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE),
            )
            && ref_hop_ms.is_finite()
            && ref_hop_ms > 0.0
        {
            let aligned_f = frames
                .iter()
                .map(|frame| {
                    let idx_f = ((frame.time_ms + offset_ms) / ref_hop_ms).round();
                    if idx_f < 0.0 || idx_f >= ref_frames.len() as f64 {
                        return None;
                    }
                    let rf = ref_frames[idx_f as usize];
                    if rf.frequency_hz.is_finite()
                        && rf.frequency_hz > 0.0
                        && rf.confidence.is_finite()
                    {
                        Some((rf.frequency_hz, rf.confidence))
                    } else {
                        None
                    }
                })
                .collect();
            let aligned_a = ref_aux_opt.map(|ref_aux| {
                frames
                    .iter()
                    .map(|frame| {
                        let idx_f = ((frame.time_ms + offset_ms) / ref_hop_ms).round();
                        if idx_f < 0.0 || idx_f >= ref_aux.len() as f64 {
                            return None;
                        }
                        Some(ref_aux[idx_f as usize])
                    })
                    .collect()
            });
            (aligned_f, aligned_a)
        } else {
            (vec![None; frames.len()], None)
        }
    } else {
        (vec![None; frames.len()], None)
    };

    let aligned_bgm_mono: Option<Vec<f32>> = if record.has_bgm && !config.key_manual {
        let bgm_path = if record.has_bgm_instrumental {
            bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE)
        } else {
            bundle_dir.join("bgm_raw.wav")
        };
        read_wav_mono(&bgm_path)
            .ok()
            .filter(|(_, bgm_sr, _)| *bgm_sr == sample_rate_hz)
            .map(|(bgm, _, _)| {
                let mut aligned = vec![0.0_f32; vocal_mono.len()];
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

    let fallback_key_segments: Vec<pitch_adapter::KeySegment> = if config.key_manual {
        vec![pitch_adapter::KeySegment {
            start_ms: 0.0,
            end_ms: duration_ms.max(1.0),
            root_pc: config.key_root.unwrap_or(0) % 12,
            scale: config.scale.into(),
        }]
    } else if aligned_bgm_mono.is_some() {
        Vec::new()
    } else {
        let hints = sanitize_key_segments(&key_segments);
        if !hints.is_empty() {
            hints
        } else {
            let est = pitch_adapter::estimate_key_from_frames(&frames);
            vec![pitch_adapter::KeySegment {
                start_ms: 0.0,
                end_ms: duration_ms.max(1.0),
                root_pc: est.root_pc(),
                scale: if est.is_minor {
                    pitch_adapter::ScaleKind::Minor
                } else {
                    pitch_adapter::ScaleKind::Major
                },
            }]
        }
    };

    let aligned_ref_audio_mono: Option<Vec<f32>> = if (eff_dim == VOXTUNE_V12_FEATURE_DIM as u32
        || eff_dim == VOXTUNE_V2_FEATURE_DIM as u32)
        && record.has_bgm
        && record.has_bgm_instrumental
    {
        let bgm_raw_path = bundle_dir.join("bgm_raw.wav");
        let bgm_inst_path = bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE);
        if let (Ok((bgm_raw, raw_sr, _)), Ok((bgm_inst, inst_sr, _))) =
            (read_wav_mono(&bgm_raw_path), read_wav_mono(&bgm_inst_path))
            && raw_sr == sample_rate_hz
            && inst_sr == sample_rate_hz
        {
            let min_len = bgm_raw.len().min(bgm_inst.len()) as i64;
            let mut aligned = vec![0.0_f32; vocal_mono.len()];
            for (v_idx, slot) in aligned.iter_mut().enumerate() {
                let b_idx = v_idx as i64 + offset_frames;
                if b_idx >= 0 && b_idx < min_len {
                    let diff = bgm_raw[b_idx as usize] - bgm_inst[b_idx as usize];
                    *slot = if diff.is_finite() { diff } else { 0.0 };
                }
            }
            Some(aligned)
        } else {
            None
        }
    } else {
        None
    };

    let wins = extract_voxtune_feature_windows_v2(
        &frames,
        vocal_aux.as_deref(),
        &vocal_mono,
        sample_rate_hz,
        hop,
        aligned_bgm_mono.as_deref(),
        &fallback_key_segments,
        config.key_manual,
        &aligned_ref_frames,
        aligned_ref_aux.as_deref(),
        aligned_ref_audio_mono.as_deref(),
        eff_dim as usize,
        eff_win as usize,
        eff_overlap as usize,
    );
    let features_f32_le = encode_f32_slice_le(&wins.data);
    let window_count = wins.window_count as u32;
    let total_frames = wins.total_frames;

    // Build cache key AFTER F0/ref-F0 caches may have been freshly saved to disk so
    // `commit_project_voxtune_curve_bytes` and `prepare_vocal_polish_stage` see exact stamps.
    let base_key = build_base_key(&bundle_path, &record, used_clean, &config, &key_segments);
    {
        let mut guard = LAST_VOXTUNE_FEATURES
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *guard = Some(CachedVoxTuneFeatures {
            key: base_key,
            feature_dim: eff_dim,
            window_frames: eff_win,
            overlap_frames: eff_overlap,
            window_count,
            total_frames,
            features_f32_le: features_f32_le.clone(),
        });
    }

    Ok(VoxTunePreparedJobBytes {
        window_count,
        total_frames: total_frames as u32,
        window_frames: eff_win,
        feature_dim: eff_dim,
        controls_dim: VOXTUNE_CONTROLS_DIM as u32,
        features_f32_le,
        controls_f32_le,
        used_clean_vocal_source: used_clean,
    })
}

pub(crate) fn commit_project_voxtune_curve_bytes_impl(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    use_clean_vocal: bool,
    curves: VoxTuneCurveInputBytes,
) -> Result<(), BridgeError> {
    let base_settings = settings_from_config(&config);
    project_adapter::validate_polish_settings(&base_settings)?;

    if curves.window_count == 0 {
        return Ok(());
    }

    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, &bundle_path)?;
    let used_clean = use_clean_vocal && record.has_clean_vocal;
    let (commit_key, _) =
        build_commit_key(&bundle_path, &record, used_clean, &config, &key_segments);

    let delta_flat = decode_f32_vec_le(&curves.delta_cents_f32_le)?;
    let boundary_flat = decode_f32_vec_le(&curves.note_boundary_probs_f32_le)?;
    let center_flat = decode_f32_vec_le(&curves.note_center_delta_cents_f32_le)?;

    let window_count = curves.window_count as usize;
    let (total_frames, committed_feature_dim, win_frames, overlap_frames) = {
        let cached = LAST_VOXTUNE_FEATURES
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
            .filter(|c| c.key == commit_key.base)
            .map(|c| {
                (
                    c.total_frames,
                    c.feature_dim,
                    c.window_frames as usize,
                    c.overlap_frames as usize,
                )
            });
        if let Some((frames, fdim, wf, of)) = cached {
            (frames, fdim, wf, of)
        } else {
            let bundle_dir = Path::new(&bundle_path);
            let vocal_path = if used_clean {
                bundle_dir.join(VOCAL_CLEAN_CACHE_FILE)
            } else {
                bundle_dir.join("vocal_raw.wav")
            };
            let reader = WavFloatReader::open(&vocal_path).map_err(|_| BridgeError::IoFailure)?;
            let meta = reader.metadata();
            if meta.total_frames == 0 || meta.sample_rate_hz == 0 {
                return Err(BridgeError::InvalidArgument);
            }
            if delta_flat.is_empty() || delta_flat.len() % window_count != 0 {
                return Err(BridgeError::InvalidArgument);
            }
            let inferred_win = delta_flat.len() / window_count;
            if inferred_win < 64 {
                return Err(BridgeError::InvalidArgument);
            }
            let inferred_overlap = (inferred_win / 5).min(inferred_win.saturating_sub(1));
            let inferred_dim = if inferred_win == VOXTUNE_V2_WINDOW_FRAMES {
                VOXTUNE_V2_FEATURE_DIM as u32
            } else {
                VOXTUNE_FEATURE_DIM as u32
            };
            (
                (meta.total_frames as usize).div_ceil(analysis_hop_for_rate(meta.sample_rate_hz)),
                inferred_dim,
                inferred_win,
                inferred_overlap,
            )
        }
    };

    let stitched = stitch_voxtune_windows_with_geom(
        window_count,
        win_frames,
        overlap_frames,
        total_frames,
        &delta_flat,
        &boundary_flat,
        &center_flat,
    )
    .ok_or(BridgeError::InvalidArgument)?;

    {
        let mut guard = COMMITTED_VOXTUNE_CURVE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *guard = Some(CommittedVoxTuneCurve {
            key: commit_key,
            feature_dim: committed_feature_dim,
            window_frames: win_frames as u32,
            overlap_frames: overlap_frames as u32,
            stitched,
        });
    }
    VOXTUNE_GENERATION.fetch_add(1, Ordering::Relaxed);
    super::voxglue::clear_stage_cache();
    Ok(())
}
