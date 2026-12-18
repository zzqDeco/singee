//! Use-case orchestration for mixing and denoising operations.

use crate::domain::{DenoiserPort, MixError};
use singee_core_shared::errors::{ErrorCode, SafeError};

/// Runs denoising over `samples` using the supplied denoiser port.
pub fn denoise_buffer(
    denoiser: &dyn DenoiserPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<Vec<f32>, SafeError> {
    if sample_rate_hz == 0 {
        return Err(SafeError::new(
            ErrorCode::InvalidArgument,
            "sample rate must be non-zero",
        ));
    }
    denoiser
        .denoise(samples, sample_rate_hz)
        .map_err(map_mix_error)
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
