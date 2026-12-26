//! Use-case orchestration for mixing, vocal polish, auto-balance, and denoising operations.

use crate::domain::{
    AccompanimentGlueContext, AccompanimentPocketCarverPort, AutoBalanceRecommendation,
    DenoiserPort, MixError, RoomPurifierPort, VOXGLUE_V4_BGM_CUT_BANDS, VocalChainV2Params,
    VocalPitchTelemetry, VocalPolishChainParams, VocalPolishPort, VocalPolishV2Port,
    VoxGlueConsoleOutput, VoxGlueConsolePort, VoxGlueCurvePredictions, VoxGlueRenderControls,
    VoxGlueWindowBatch, compute_active_rms, compute_auto_balance, compute_glued_auto_balance,
};
use singee_core_shared::errors::{ErrorCode, SafeError};

/// Runs denoising over `samples` using the supplied denoiser port.
pub fn denoise_buffer(
    denoiser: &dyn DenoiserPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<Vec<f32>, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    denoiser
        .denoise(samples, sample_rate_hz)
        .map_err(map_mix_error)
}

/// Runs mono frontend room purification over `samples` using the supplied purifier port.
pub fn purify_vocal_room(
    purifier: &dyn RoomPurifierPort,
    samples: &[f32],
    sample_rate_hz: u32,
    room_clarity: f32,
) -> Result<Vec<f32>, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    let clamped = if room_clarity.is_finite() {
        room_clarity.clamp(0.0, 1.0)
    } else {
        0.0
    };
    purifier
        .purify_room(samples, sample_rate_hz, clamped)
        .map_err(map_mix_error)
}

/// Runs mono-to-stereo vocal polish processing using the supplied port with clamped parameters.
pub fn polish_vocal(
    processor: &dyn VocalPolishPort,
    input: &[f32],
    sample_rate_hz: u32,
    params: &VocalPolishChainParams,
) -> Result<Vec<f32>, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    let clamped = params.clamped();
    processor
        .process_mono_to_stereo(input, sample_rate_hz, &clamped)
        .map_err(map_mix_error)
}

/// Runs v2 mono-to-stereo vocal polish processing with optional pitch/voicing telemetry.
pub fn polish_vocal_v2(
    processor: &dyn VocalPolishV2Port,
    input: &[f32],
    sample_rate_hz: u32,
    params: &VocalChainV2Params,
    telemetry: Option<&VocalPitchTelemetry<'_>>,
) -> Result<Vec<f32>, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    let clamped = params.clamped();
    processor
        .process_mono_to_stereo_v2(input, sample_rate_hz, &clamped, telemetry)
        .map_err(map_mix_error)
}

/// Runs accompaniment-aware glued v2 mono-to-stereo vocal polish processing.
pub fn polish_vocal_glued(
    processor: &dyn VocalPolishV2Port,
    input: &[f32],
    sample_rate_hz: u32,
    params: &VocalChainV2Params,
    telemetry: Option<&VocalPitchTelemetry<'_>>,
    bgm_context: Option<&AccompanimentGlueContext<'_>>,
) -> Result<Vec<f32>, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    let clamped = params.clamped();
    processor
        .process_mono_to_stereo_glued(input, sample_rate_hz, &clamped, telemetry, bgm_context)
        .map_err(map_mix_error)
}

/// Dynamically carves a transparent Mid-channel vocal pocket on stereo accompaniment PCM.
pub fn carve_accompaniment_pocket(
    carver: &dyn AccompanimentPocketCarverPort,
    bgm_interleaved_stereo: &[f32],
    vocal_mid: &[f32],
    sample_rate_hz: u32,
    alignment_offset_frames: i64,
    mix_glue: f32,
) -> Result<Vec<f32>, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    if !bgm_interleaved_stereo.len().is_multiple_of(2) {
        return Err(SafeError::new(
            ErrorCode::InvalidArgument,
            "stereo accompaniment buffer must have an even sample count",
        ));
    }
    let clamped_glue = if mix_glue.is_finite() {
        mix_glue.clamp(0.0, 1.0)
    } else {
        0.0
    };
    carver
        .carve_mid_pocket_stereo(
            bgm_interleaved_stereo,
            vocal_mid,
            sample_rate_hz,
            alignment_offset_frames,
            clamped_glue,
        )
        .map_err(map_mix_error)
}

/// Measures active-voiced RMS across `20 ms` gated blocks.
pub fn measure_active_rms(samples: &[f32], sample_rate_hz: u32) -> Result<f64, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    Ok(compute_active_rms(samples, sample_rate_hz))
}

/// Computes an auto-balance gain recommendation for the given active vocal RMS and optional BGM level.
pub fn recommend_auto_balance(
    active_vocal_rms: f64,
    bgm_lufs_or_rms_db: Option<f64>,
) -> AutoBalanceRecommendation {
    compute_auto_balance(active_vocal_rms, bgm_lufs_or_rms_db)
}

/// Computes a glue-aware auto-balance gain recommendation interpolating vocal lead pocket with `mix_glue`.
pub fn recommend_glued_auto_balance(
    active_vocal_rms: f64,
    bgm_lufs_or_rms_db: Option<f64>,
    mix_glue: f32,
) -> AutoBalanceRecommendation {
    compute_glued_auto_balance(active_vocal_rms, bgm_lufs_or_rms_db, mix_glue)
}

/// Extracts VoxGlue v4 171-dim 50 Hz sliding-window features from aligned 48 kHz vocal and BGM.
pub fn extract_voxglue_v4_windows(
    console: &dyn VoxGlueConsolePort,
    vocal_mono: &[f32],
    aligned_bgm_stereo: &[f32],
    sample_rate_hz: u32,
) -> Result<VoxGlueWindowBatch, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    if aligned_bgm_stereo.len() != vocal_mono.len() * 2 {
        return Err(SafeError::new(
            ErrorCode::InvalidArgument,
            "aligned stereo BGM buffer must have 2x vocal sample count",
        ));
    }
    console
        .extract_v4_windows(vocal_mono, aligned_bgm_stereo, sample_rate_hz)
        .map_err(map_mix_error)
}

/// Renders VoxGlue v4 DiffVoxConsole vocal stem and continuous 50 Hz BGM Mid-cut curve.
pub fn render_voxglue_v4_vocal_and_curves(
    console: &dyn VoxGlueConsolePort,
    vocal_mono: &[f32],
    window_weights: &[f32],
    predictions: &VoxGlueCurvePredictions,
    controls: &VoxGlueRenderControls,
    sample_rate_hz: u32,
) -> Result<VoxGlueConsoleOutput, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    let clamped = controls.clamped();
    console
        .render_v4_vocal_and_curves(
            vocal_mono,
            window_weights,
            predictions,
            &clamped,
            sample_rate_hz,
        )
        .map_err(map_mix_error)
}

/// Carves VoxGlue v4 8-band Mid-channel vocal pocket onto full-length stereo accompaniment PCM.
pub fn carve_voxglue_v4_bgm_pocket(
    console: &dyn VoxGlueConsolePort,
    bgm_interleaved_stereo: &[f32],
    continuous_bgm_mid_cut_db: &[[f32; VOXGLUE_V4_BGM_CUT_BANDS]],
    vocal_sample_count: usize,
    alignment_offset_frames: i64,
    sample_rate_hz: u32,
) -> Result<Vec<f32>, SafeError> {
    validate_sample_rate(sample_rate_hz)?;
    if !bgm_interleaved_stereo.len().is_multiple_of(2) {
        return Err(SafeError::new(
            ErrorCode::InvalidArgument,
            "stereo accompaniment buffer must have an even sample count",
        ));
    }
    console
        .carve_v4_bgm_pocket_stereo(
            bgm_interleaved_stereo,
            continuous_bgm_mid_cut_db,
            vocal_sample_count,
            alignment_offset_frames,
            sample_rate_hz,
        )
        .map_err(map_mix_error)
}

const fn validate_sample_rate(sample_rate_hz: u32) -> Result<(), SafeError> {
    if sample_rate_hz == 0 {
        return Err(SafeError::new(
            ErrorCode::InvalidArgument,
            "sample rate must be non-zero",
        ));
    }
    Ok(())
}

const fn map_mix_error(err: MixError) -> SafeError {
    match err {
        MixError::InvalidSampleRate => {
            SafeError::new(ErrorCode::InvalidArgument, "sample rate must be non-zero")
        }
        MixError::EngineUnavailable => SafeError::new(
            ErrorCode::UnsupportedCapability,
            "mix processing engine is unavailable",
        ),
    }
}
