//! VoxGlue v4 feature-extraction staging and DiffVoxConsole rendering pipeline.

use std::path::Path;
use std::sync::Mutex;
use std::time::Instant;

use singee_core_shared::observability::{LogLevel, log_event};
use singee_core_shared::timebase::ms_to_frames;
use singee_mix::adapter as mix_adapter;
use singee_mix::infra::{
    VOXGLUE_V4_PRE_ANCHOR_TARGET_DB, VoxGlueV4ConsoleProcessor, apply_vocal_pre_anchor_48k,
};
use singee_project::adapter as project_adapter;
use singee_project::infra::fs::{
    BGM_INST_GLUED_CACHE_FILE, BGM_INSTRUMENTAL_CACHE_FILE, BGM_RAW_GLUED_CACHE_FILE,
    FsProjectRepository, VOCAL_CLEAN_CACHE_FILE, VOCAL_POLISHED_CACHE_FILE,
};

use super::polish::{
    VocalPolishStage, bump_polish_bundle_epoch, current_polish_bundle_epoch,
    prepare_vocal_polish_stage, rms_to_db, with_polish_commit_lock,
};
use super::wav_io::{
    file_stamp, load_aligned_effective_bgm_stereo, read_wav_interleaved_stereo,
    write_stereo_wav_atomic,
};
use crate::le_bytes::{decode_f32_vec_le, encode_f32_slice_le};
use crate::{
    BridgeError, KeySegmentInput, VocalPolishConfig, VocalPolishResult, VoxGlueCurveInput,
    VoxGlueCurveInputBytes, VoxGluePreparedJob, VoxGluePreparedJobBytes, settings_from_config,
    summary_from_record,
};

#[derive(Clone, PartialEq, Eq)]
struct VoxGlueStageKey {
    bundle_path: String,
    used_clean_vocal_source: bool,
    vocal_stamp: (u64, u64, u32),
    bgm_raw_stamp: (u64, u64, u32),
    bgm_inst_stamp: (u64, u64, u32),
    alignment_offset_bits: u64,
    original_vocal_mix_bits: u64,
    key_root: Option<u8>,
    key_manual: bool,
    scale: u8,
    pitch_amount_bits: u32,
    pitch_speed_bits: u32,
    high_note_support_bits: u32,
    room_clarity_bits: u32,
    note_edits: Vec<(u32, i32, u8)>,
    key_segments: Vec<(u64, u64, u8, u8)>,
    bgm_lufs_db_bits: Option<u64>,
    voxtune_gen: u64,
}

struct CachedVoxGlueStage {
    key: VoxGlueStageKey,
    stage: VocalPolishStage,
    stage_epoch: u64,
    pre_anchor_gain: f32,
    window_count: u32,
    features_f32_le: Vec<u8>,
    window_weights: Vec<f32>,
}

static LAST_VOXGLUE_STAGE: Mutex<Option<CachedVoxGlueStage>> = Mutex::new(None);

pub(crate) fn clear_stage_cache() {
    let mut guard = LAST_VOXGLUE_STAGE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    *guard = None;
}

#[cfg(test)]
pub(crate) fn is_stage_cache_empty() -> bool {
    LAST_VOXGLUE_STAGE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .is_none()
}

#[cfg(test)]
pub(crate) fn has_cached_stage_for_bundle(bundle_path: &str) -> bool {
    LAST_VOXGLUE_STAGE
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .as_ref()
        .is_some_and(|c| c.key.bundle_path == bundle_path)
}

#[allow(clippy::too_many_arguments)]
fn build_voxglue_stage_key(
    bundle_path: &str,
    record: &project_adapter::ProjectRecord,
    used_clean_vocal_source: bool,
    vocal_stamp: (u64, u64, u32),
    bgm_raw_stamp: (u64, u64, u32),
    bgm_inst_stamp: (u64, u64, u32),
    config: &VocalPolishConfig,
    key_segments: &[KeySegmentInput],
    bgm_lufs_db: Option<f64>,
) -> VoxGlueStageKey {
    VoxGlueStageKey {
        bundle_path: bundle_path.to_owned(),
        used_clean_vocal_source,
        vocal_stamp,
        bgm_raw_stamp,
        bgm_inst_stamp,
        alignment_offset_bits: record.alignment_offset_ms.to_bits(),
        original_vocal_mix_bits: record.original_vocal_mix.to_bits(),
        key_root: config.key_root,
        key_manual: config.key_manual,
        scale: config.scale as u8,
        pitch_amount_bits: config.pitch_amount.to_bits(),
        pitch_speed_bits: config.pitch_speed.to_bits(),
        high_note_support_bits: config.high_note_support.to_bits(),
        room_clarity_bits: config.room_clarity.to_bits(),
        note_edits: config
            .note_edits
            .iter()
            .map(|e| (e.note_id, e.semitone_offset, e.mode as u8))
            .collect(),
        key_segments: key_segments
            .iter()
            .map(|s| {
                (
                    s.start_ms.to_bits(),
                    s.end_ms.to_bits(),
                    s.root_pitch_class,
                    s.scale as u8,
                )
            })
            .collect(),
        bgm_lufs_db_bits: bgm_lufs_db.map(f64::to_bits),
        voxtune_gen: super::voxtune::voxtune_generation(),
    }
}

pub(crate) fn prepare_voxglue_job_bytes_impl(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
) -> Result<VoxGluePreparedJobBytes, BridgeError> {
    let base_settings = settings_from_config(&config);
    project_adapter::validate_polish_settings(&base_settings)?;

    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, &bundle_path)?;
    if !record.has_bgm || record.sample_rate_hz != mix_adapter::VOXGLUE_V4_SAMPLE_RATE_HZ {
        return Err(BridgeError::InvalidState);
    }

    let bundle_dir = Path::new(&bundle_path);
    let used_clean = use_clean_vocal && record.has_clean_vocal;
    let vocal_path = if used_clean {
        bundle_dir.join(VOCAL_CLEAN_CACHE_FILE)
    } else {
        bundle_dir.join("vocal_raw.wav")
    };
    let stage_key = build_voxglue_stage_key(
        &bundle_path,
        &record,
        used_clean,
        file_stamp(&vocal_path),
        file_stamp(&bundle_dir.join("bgm_raw.wav")),
        file_stamp(&bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE)),
        &config,
        &key_segments,
        bgm_lufs_db,
    );

    let stage_epoch = bump_polish_bundle_epoch(bundle_dir);

    {
        let mut guard = LAST_VOXGLUE_STAGE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(cached) = guard.as_mut()
            && cached.key == stage_key
        {
            cached.stage_epoch = stage_epoch;
            return Ok(VoxGluePreparedJobBytes {
                window_count: cached.window_count,
                window_frames: mix_adapter::VOXGLUE_V4_WINDOW_FRAMES as u32,
                feature_dim: mix_adapter::VOXGLUE_V4_FEATURE_DIM as u32,
                features_f32_le: cached.features_f32_le.clone(),
                window_weights: cached.window_weights.clone(),
                used_clean_vocal_source: cached.stage.used_clean_vocal_source,
            });
        }
    }

    let stage = prepare_vocal_polish_stage(
        &bundle_path,
        &config,
        &key_segments,
        bgm_lufs_db,
        use_clean_vocal,
    )?;
    if current_polish_bundle_epoch(bundle_dir) != stage_epoch {
        return Err(BridgeError::InvalidState);
    }
    if stage.sample_rate_hz != mix_adapter::VOXGLUE_V4_SAMPLE_RATE_HZ {
        return Err(BridgeError::InvalidArgument);
    }
    let offset_frames = ms_to_frames(stage.offset_ms, stage.sample_rate_hz);
    let aligned_bgm_stereo = load_aligned_effective_bgm_stereo(
        bundle_dir,
        &stage.record,
        stage.tuned_mono.len(),
        stage.sample_rate_hz,
        offset_frames,
    )?;

    let (anchored_vocal, pre_anchor_gain) = apply_vocal_pre_anchor_48k(
        &stage.tuned_mono,
        &aligned_bgm_stereo,
        stage.sample_rate_hz,
        VOXGLUE_V4_PRE_ANCHOR_TARGET_DB,
    );

    let batch = mix_adapter::extract_voxglue_v4_windows(
        &VoxGlueV4ConsoleProcessor,
        &anchored_vocal,
        &aligned_bgm_stereo,
        stage.sample_rate_hz,
    )?;
    drop(anchored_vocal);
    drop(aligned_bgm_stereo);

    let features_f32_le = encode_f32_slice_le(&batch.features_flat);
    drop(batch.features_flat);

    let job = VoxGluePreparedJobBytes {
        window_count: batch.window_count as u32,
        window_frames: batch.window_frames as u32,
        feature_dim: batch.feature_dim as u32,
        features_f32_le: features_f32_le.clone(),
        window_weights: batch.window_weights.clone(),
        used_clean_vocal_source: stage.used_clean_vocal_source,
    };

    if current_polish_bundle_epoch(bundle_dir) != stage_epoch {
        return Err(BridgeError::InvalidState);
    }

    {
        let mut guard = LAST_VOXGLUE_STAGE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *guard = Some(CachedVoxGlueStage {
            key: stage_key,
            stage,
            stage_epoch,
            pre_anchor_gain,
            window_count: batch.window_count as u32,
            features_f32_le,
            window_weights: batch.window_weights,
        });
    }

    Ok(job)
}

pub(crate) fn prepare_voxglue_job_impl(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
) -> Result<VoxGluePreparedJob, BridgeError> {
    let bytes_job = prepare_voxglue_job_bytes_impl(
        bundle_path,
        config,
        key_segments,
        bgm_lufs_db,
        use_clean_vocal,
    )?;
    let features_flat = decode_f32_vec_le(&bytes_job.features_f32_le)?;
    Ok(VoxGluePreparedJob {
        window_count: bytes_job.window_count,
        window_frames: bytes_job.window_frames,
        feature_dim: bytes_job.feature_dim,
        features_flat,
        window_weights: bytes_job.window_weights,
        used_clean_vocal_source: bytes_job.used_clean_vocal_source,
    })
}

pub(crate) fn render_voxglue_polish_bytes_impl(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
    curves: VoxGlueCurveInputBytes,
) -> Result<VocalPolishResult, BridgeError> {
    let predictions = mix_adapter::VoxGlueCurvePredictions {
        window_count: curves.window_count as usize,
        rider_db_flat: decode_f32_vec_le(&curves.rider_db_f32_le)?,
        vocal_eq_db_flat: decode_f32_vec_le(&curves.vocal_eq_db_f32_le)?,
        bgm_mid_cut_db_flat: decode_f32_vec_le(&curves.bgm_mid_cut_db_f32_le)?,
        global_params_flat: decode_f32_vec_le(&curves.global_params_f32_le)?,
    };
    render_voxglue_polish_core(
        bundle_path,
        config,
        key_segments,
        bgm_lufs_db,
        use_clean_vocal,
        predictions,
    )
}

pub(crate) fn render_voxglue_polish_impl(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
    curves: VoxGlueCurveInput,
) -> Result<VocalPolishResult, BridgeError> {
    let predictions = mix_adapter::VoxGlueCurvePredictions {
        window_count: curves.window_count as usize,
        rider_db_flat: curves.rider_db_flat,
        vocal_eq_db_flat: curves.vocal_eq_db_flat,
        bgm_mid_cut_db_flat: curves.bgm_mid_cut_db_flat,
        global_params_flat: curves.global_params_flat,
    };
    render_voxglue_polish_core(
        bundle_path,
        config,
        key_segments,
        bgm_lufs_db,
        use_clean_vocal,
        predictions,
    )
}

fn render_voxglue_polish_core(
    bundle_path: String,
    config: VocalPolishConfig,
    key_segments: Vec<KeySegmentInput>,
    bgm_lufs_db: Option<f64>,
    use_clean_vocal: bool,
    predictions: mix_adapter::VoxGlueCurvePredictions,
) -> Result<VocalPolishResult, BridgeError> {
    let started = Instant::now();
    let base_settings = settings_from_config(&config);
    project_adapter::validate_polish_settings(&base_settings)?;

    let (_, record) = project_adapter::load_manifest(&FsProjectRepository, &bundle_path)?;
    if !record.has_bgm || record.sample_rate_hz != mix_adapter::VOXGLUE_V4_SAMPLE_RATE_HZ {
        return Err(BridgeError::InvalidState);
    }

    let bundle_dir = Path::new(&bundle_path);
    let used_clean = use_clean_vocal && record.has_clean_vocal;
    let vocal_path = if used_clean {
        bundle_dir.join(VOCAL_CLEAN_CACHE_FILE)
    } else {
        bundle_dir.join("vocal_raw.wav")
    };
    let stage_key = build_voxglue_stage_key(
        &bundle_path,
        &record,
        used_clean,
        file_stamp(&vocal_path),
        file_stamp(&bundle_dir.join("bgm_raw.wav")),
        file_stamp(&bundle_dir.join(BGM_INSTRUMENTAL_CACHE_FILE)),
        &config,
        &key_segments,
        bgm_lufs_db,
    );

    let (stage, start_epoch, pre_anchor_gain, window_weights) = {
        let cached = {
            let mut guard = LAST_VOXGLUE_STAGE
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if guard.as_ref().is_some_and(|c| c.key == stage_key) {
                guard
                    .take()
                    .map(|c| (c.stage, c.stage_epoch, c.pre_anchor_gain, c.window_weights))
            } else {
                None
            }
        };
        if let Some(hit) = cached {
            if current_polish_bundle_epoch(bundle_dir) != hit.1 {
                return Err(BridgeError::InvalidState);
            }
            hit
        } else {
            let fresh_epoch = bump_polish_bundle_epoch(bundle_dir);
            let fresh = prepare_vocal_polish_stage(
                &bundle_path,
                &config,
                &key_segments,
                bgm_lufs_db,
                use_clean_vocal,
            )?;
            if current_polish_bundle_epoch(bundle_dir) != fresh_epoch {
                return Err(BridgeError::InvalidState);
            }
            let offset_f = ms_to_frames(fresh.offset_ms, fresh.sample_rate_hz);
            let gain = load_aligned_effective_bgm_stereo(
                bundle_dir,
                &record,
                fresh.tuned_mono.len(),
                fresh.sample_rate_hz,
                offset_f,
            )
            .map(|bgm| {
                singee_mix::infra::compute_vocal_pre_anchor_gain_48k(
                    &fresh.tuned_mono,
                    &bgm,
                    fresh.sample_rate_hz,
                    VOXGLUE_V4_PRE_ANCHOR_TARGET_DB,
                )
            })
            .unwrap_or(1.0);
            let weights = vec![1.0_f32; predictions.window_count];
            (fresh, fresh_epoch, gain, weights)
        }
    };

    let sample_rate_hz = stage.sample_rate_hz;
    if sample_rate_hz != mix_adapter::VOXGLUE_V4_SAMPLE_RATE_HZ {
        return Err(BridgeError::InvalidArgument);
    }
    let offset_frames = ms_to_frames(stage.offset_ms, sample_rate_hz);

    let controls = mix_adapter::VoxGlueRenderControls {
        mix_glue: config.mix_glue,
        clarity: config.clarity,
        reverb: config.reverb,
    };

    let anchored_vocal: Vec<f32> = stage
        .tuned_mono
        .iter()
        .map(|&s| s * pre_anchor_gain)
        .collect();
    let console_out = mix_adapter::render_voxglue_v4_vocal_and_curves(
        &VoxGlueV4ConsoleProcessor,
        &anchored_vocal,
        &window_weights,
        &predictions,
        &controls,
        sample_rate_hz,
    )?;
    drop(anchored_vocal);

    if current_polish_bundle_epoch(bundle_dir) != start_epoch {
        return Err(BridgeError::InvalidState);
    }

    let active_vocal_rms = mix_adapter::measure_active_rms(&stage.vocal_mono, sample_rate_hz)?;
    let polished_mid: Vec<f32> = console_out
        .vocal_wet_stereo
        .as_chunks::<2>()
        .0
        .iter()
        .map(|lr| 0.5 * (lr[0] + lr[1]))
        .collect();
    let continuous_bgm_mid_cut_db = console_out.continuous_bgm_mid_cut_db;
    let locked_vocal_gain_db = console_out.locked_vocal_gain_db;
    let locked_bgm_gain_db = console_out.locked_bgm_gain_db;
    let vocal_wet_stereo = console_out.vocal_wet_stereo;

    let measured_post_rms = mix_adapter::measure_active_rms(&polished_mid, sample_rate_hz)
        .ok()
        .filter(|&r| r.is_finite() && r > 1e-6)
        .unwrap_or_else(|| active_vocal_rms * 10_f64.powf(1.2 / 20.0));
    let mut balance = mix_adapter::recommend_glued_auto_balance(
        measured_post_rms,
        stage.bgm_rms_db,
        config.mix_glue,
    );
    // Gently fold VoxGlue's learned vocal-to-BGM pocket bias into auto-balance recommendation.
    let voxglue_pocket_bias =
        f64::from((locked_vocal_gain_db - locked_bgm_gain_db).clamp(-6.0, 6.0));
    let blend_w = f64::from(config.mix_glue.clamp(0.0, 1.0)) * 0.25;
    balance.vocal_gain_db =
        (balance.vocal_gain_db + blend_w * voxglue_pocket_bias).clamp(-15.0, 15.0);

    let want_bgm_carve = config.enabled && config.mix_glue > 1e-4;
    let carved_raw = if want_bgm_carve {
        read_wav_interleaved_stereo(&bundle_dir.join("bgm_raw.wav"))
            .ok()
            .filter(|(_, bgm_sr, _)| *bgm_sr == sample_rate_hz)
            .and_then(|(bgm_raw_stereo, _, _)| {
                mix_adapter::carve_voxglue_v4_bgm_pocket(
                    &VoxGlueV4ConsoleProcessor,
                    &bgm_raw_stereo,
                    &continuous_bgm_mid_cut_db,
                    stage.tuned_mono.len(),
                    offset_frames,
                    sample_rate_hz,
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
                mix_adapter::carve_voxglue_v4_bgm_pocket(
                    &VoxGlueV4ConsoleProcessor,
                    &bgm_inst_stereo,
                    &continuous_bgm_mid_cut_db,
                    stage.tuned_mono.len(),
                    offset_frames,
                    sample_rate_hz,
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
        write_stereo_wav_atomic(&polished_path, sample_rate_hz, &vocal_wet_stereo)?;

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
    drop(vocal_wet_stereo);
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
