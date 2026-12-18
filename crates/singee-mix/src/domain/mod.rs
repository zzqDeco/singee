//! Pure domain types and outbound processing ports for mixing and denoising.

use std::fmt;

/// Non-destructive track gain settings in decibels.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct GainSettings {
    pub vocal_gain_db: f32,
    pub bgm_gain_db: f32,
}

/// Domain error returned by mixing or denoising operations.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MixError {
    InvalidSampleRate,
    EngineUnavailable,
}

impl fmt::Display for MixError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidSampleRate => f.write_str("sample rate must be non-zero"),
            Self::EngineUnavailable => f.write_str("mix processing engine is unavailable"),
        }
    }
}

impl std::error::Error for MixError {}

/// Outbound port for offline vocal denoising.
pub trait DenoiserPort {
    fn denoise(&self, samples: &[f32], sample_rate_hz: u32) -> Result<Vec<f32>, MixError>;
}
