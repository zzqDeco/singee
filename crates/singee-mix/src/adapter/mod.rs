//! Inbound driving boundary for mixing and denoising operations.

use crate::app;
pub use crate::domain::{DenoiserPort, GainSettings};
use singee_core_shared::errors::SafeError;

/// Runs denoising through the supplied denoiser port.
pub fn denoise_buffer(
    denoiser: &dyn DenoiserPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<Vec<f32>, SafeError> {
    app::denoise_buffer(denoiser, samples, sample_rate_hz)
}
