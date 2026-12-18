//! Outbound driven stub implementations for mixing and denoising ports.

use crate::domain::{DenoiserPort, MixError};

/// Phase 0 stub denoiser reporting the processing engine as unavailable.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoopDenoiser;

impl DenoiserPort for NoopDenoiser {
    fn denoise(&self, _samples: &[f32], _sample_rate_hz: u32) -> Result<Vec<f32>, MixError> {
        Err(MixError::EngineUnavailable)
    }
}
