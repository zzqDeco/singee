//! Use-case orchestration for mixing, vocal polish, auto-balance, and denoising operations.

use crate::domain::{
    AutoBalanceRecommendation, DenoiserPort, MixError, VocalPolishChainParams, VocalPolishPort,
    compute_active_rms, compute_auto_balance,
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
