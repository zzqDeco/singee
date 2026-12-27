//! Outbound driven implementations for mixing, vocal polish DSP, and denoising ports.

pub mod biquad;
pub mod room_purify;
pub mod vocal_chain;
pub mod voxglue;

pub use biquad::Biquad;
pub use room_purify::SpectralRoomPurifier;
pub use vocal_chain::StudioVocalChainProcessor;
pub use voxglue::{
    VOXGLUE_V4_PRE_ANCHOR_TARGET_DB, VoxGlueV4ConsoleProcessor, apply_vocal_pre_anchor_48k,
    compute_vocal_pre_anchor_gain_48k,
};

use crate::domain::{DenoiserPort, MixError};

/// Phase 0 stub denoiser reporting the processing engine as unavailable.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoopDenoiser;

impl DenoiserPort for NoopDenoiser {
    fn denoise(&self, _samples: &[f32], _sample_rate_hz: u32) -> Result<Vec<f32>, MixError> {
        Err(MixError::EngineUnavailable)
    }
}
