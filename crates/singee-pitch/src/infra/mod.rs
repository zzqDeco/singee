//! Outbound driven implementations for pitch estimation, key analysis, FFT, and pitch shifting.

mod chroma;
mod fft;
mod shifter;
pub(crate) mod yin;

use crate::domain::{KeyEstimate, MusicAnalyzerPort, PitchError, PitchEstimatorPort, PitchFrame};

pub use chroma::ChromaKeyAnalyzer;
pub use fft::Radix2Fft;
pub use shifter::FormantPreservingPitchShifter;
pub use yin::{YinViterbiPitchEstimator, compute_sibilant_mask};

/// Phase 0 stub pitch estimator reporting the engine as unavailable.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoopPitchEstimator;

impl PitchEstimatorPort for NoopPitchEstimator {
    fn estimate_f0(
        &self,
        _samples: &[f32],
        _sample_rate_hz: u32,
    ) -> Result<Vec<PitchFrame>, PitchError> {
        Err(PitchError::EngineUnavailable)
    }
}

/// Phase 0 stub music analyzer reporting the engine as unavailable.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoopMusicAnalyzer;

impl MusicAnalyzerPort for NoopMusicAnalyzer {
    fn estimate_key(
        &self,
        _samples: &[f32],
        _sample_rate_hz: u32,
    ) -> Result<KeyEstimate, PitchError> {
        Err(PitchError::EngineUnavailable)
    }
}
