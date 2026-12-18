//! Pure domain types and outbound analysis ports for pitch and musical structure.

use std::fmt;

/// Single tracked fundamental-frequency frame.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PitchFrame {
    pub time_ms: f64,
    pub frequency_hz: f32,
    pub confidence: f32,
}

/// Estimated tonal center for an accompaniment or vocal passage.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct KeyEstimate {
    pub root_midi: u8,
    pub is_minor: bool,
    pub confidence: f32,
}

/// Domain error returned by pitch or musical analysis ports.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PitchError {
    EmptyInput,
    EngineUnavailable,
}

impl fmt::Display for PitchError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::EmptyInput => f.write_str("audio input buffer is empty"),
            Self::EngineUnavailable => f.write_str("pitch analysis engine is unavailable"),
        }
    }
}

impl std::error::Error for PitchError {}

/// Outbound port for fundamental-frequency (F0) contour estimation.
pub trait PitchEstimatorPort {
    fn estimate_f0(
        &self,
        samples: &[f32],
        sample_rate_hz: u32,
    ) -> Result<Vec<PitchFrame>, PitchError>;
}

/// Outbound port for musical key and accompaniment analysis.
pub trait MusicAnalyzerPort {
    fn estimate_key(&self, samples: &[f32], sample_rate_hz: u32) -> Result<KeyEstimate, PitchError>;
}
