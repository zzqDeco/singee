//! Inbound driving boundary for mixing, vocal polish, auto-balance, and denoising operations.

use crate::app;
pub use crate::domain::{
    AccompanimentGlueContext, AccompanimentPocketCarverPort, AutoBalanceRecommendation,
    DenoiserPort, GainSettings, MixError, RoomPurifierPort, VocalChainPreset, VocalChainV2Params,
    VocalPitchTelemetry, VocalPolishChainParams, VocalPolishPort, VocalPolishV2Port,
    compute_active_rms, compute_auto_balance, compute_glued_auto_balance,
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
    app::polish_vocal_glued(processor, input, sample_rate_hz, params, telemetry, bgm_context)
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
