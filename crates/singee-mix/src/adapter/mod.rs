//! Inbound driving boundary for mixing, vocal polish, auto-balance, and denoising operations.

use crate::app;
pub use crate::domain::{
    AccompanimentGlueContext, AccompanimentPocketCarverPort, AutoBalanceRecommendation,
    DenoiserPort, GainSettings, MixError, RoomPurifierPort, VOXGLUE_V4_BGM_CUT_BANDS,
    VOXGLUE_V4_FEATURE_DIM, VOXGLUE_V4_GLOBAL_PARAMS, VOXGLUE_V4_HOP_LENGTH,
    VOXGLUE_V4_OVERLAP_FRAMES, VOXGLUE_V4_SAMPLE_RATE_HZ, VOXGLUE_V4_VOCAL_EQ_BANDS,
    VOXGLUE_V4_VOCAL_EQ_FRAMES, VOXGLUE_V4_WINDOW_FRAMES, VOXGLUE_V5_GLOBAL_PARAMS,
    VocalChainPreset, VocalChainV2Params, VocalPitchTelemetry, VocalPolishChainParams,
    VocalPolishPort, VocalPolishV2Port, VoxGlueConsoleOutput, VoxGlueConsolePort,
    VoxGlueCurvePredictions, VoxGlueRenderControls, VoxGlueWindowBatch, compute_active_rms,
    compute_auto_balance, compute_glued_auto_balance,
};
use singee_core_shared::errors::SafeError;

/// Runs denoising through the supplied denoiser port.
pub fn denoise_buffer(
    denoiser: &dyn DenoiserPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<Vec<f32>, SafeError> {
    app::denoise_buffer(denoiser, samples, sample_rate_hz)
}

/// Runs mono frontend room purification through the supplied purifier port.
pub fn purify_vocal_room(
    purifier: &dyn RoomPurifierPort,
    samples: &[f32],
    sample_rate_hz: u32,
    room_clarity: f32,
) -> Result<Vec<f32>, SafeError> {
    app::purify_vocal_room(purifier, samples, sample_rate_hz, room_clarity)
}

/// Runs mono-to-stereo vocal polish processing through the supplied port.
pub fn polish_vocal(
    processor: &dyn VocalPolishPort,
    input: &[f32],
    sample_rate_hz: u32,
    params: &VocalPolishChainParams,
) -> Result<Vec<f32>, SafeError> {
    app::polish_vocal(processor, input, sample_rate_hz, params)
}

/// Runs v2 mono-to-stereo vocal polish processing through the supplied port.
pub fn polish_vocal_v2(
    processor: &dyn VocalPolishV2Port,
    input: &[f32],
    sample_rate_hz: u32,
    params: &VocalChainV2Params,
    telemetry: Option<&VocalPitchTelemetry<'_>>,
) -> Result<Vec<f32>, SafeError> {
    app::polish_vocal_v2(processor, input, sample_rate_hz, params, telemetry)
}

/// Runs accompaniment-aware glued v2 mono-to-stereo vocal polish processing through the supplied port.
pub fn polish_vocal_glued(
    processor: &dyn VocalPolishV2Port,
    input: &[f32],
    sample_rate_hz: u32,
    params: &VocalChainV2Params,
    telemetry: Option<&VocalPitchTelemetry<'_>>,
    bgm_context: Option<&AccompanimentGlueContext<'_>>,
) -> Result<Vec<f32>, SafeError> {
    app::polish_vocal_glued(
        processor,
        input,
        sample_rate_hz,
        params,
        telemetry,
        bgm_context,
    )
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
    app::carve_accompaniment_pocket(
        carver,
        bgm_interleaved_stereo,
        vocal_mid,
        sample_rate_hz,
        alignment_offset_frames,
        mix_glue,
    )
}

/// Measures active-voiced RMS across `20 ms` gated blocks.
pub fn measure_active_rms(samples: &[f32], sample_rate_hz: u32) -> Result<f64, SafeError> {
    app::measure_active_rms(samples, sample_rate_hz)
}

/// Computes an auto-balance gain recommendation for the given active vocal RMS and optional BGM level.
pub fn recommend_auto_balance(
    active_vocal_rms: f64,
    bgm_lufs_or_rms_db: Option<f64>,
) -> AutoBalanceRecommendation {
    app::recommend_auto_balance(active_vocal_rms, bgm_lufs_or_rms_db)
}

/// Computes a glue-aware auto-balance gain recommendation interpolating vocal lead pocket with `mix_glue`.
pub fn recommend_glued_auto_balance(
    active_vocal_rms: f64,
    bgm_lufs_or_rms_db: Option<f64>,
    mix_glue: f32,
) -> AutoBalanceRecommendation {
    app::recommend_glued_auto_balance(active_vocal_rms, bgm_lufs_or_rms_db, mix_glue)
}

/// Extracts VoxGlue v4 171-dim 50 Hz sliding-window features from aligned 48 kHz vocal and BGM.
pub fn extract_voxglue_v4_windows(
    console: &dyn VoxGlueConsolePort,
    vocal_mono: &[f32],
    aligned_bgm_stereo: &[f32],
    sample_rate_hz: u32,
) -> Result<VoxGlueWindowBatch, SafeError> {
    app::extract_voxglue_v4_windows(console, vocal_mono, aligned_bgm_stereo, sample_rate_hz)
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
    app::render_voxglue_v4_vocal_and_curves(
        console,
        vocal_mono,
        window_weights,
        predictions,
        controls,
        sample_rate_hz,
    )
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
    app::carve_voxglue_v4_bgm_pocket(
        console,
        bgm_interleaved_stereo,
        continuous_bgm_mid_cut_db,
        vocal_sample_count,
        alignment_offset_frames,
        sample_rate_hz,
    )
}
