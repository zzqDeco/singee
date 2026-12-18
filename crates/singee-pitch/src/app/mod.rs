//! Use-case orchestration for pitch tracking and musical key analysis.

use crate::domain::{KeyEstimate, MusicAnalyzerPort, PitchError, PitchEstimatorPort, PitchFrame};
use singee_core_shared::errors::{ErrorCode, SafeError};

/// Estimates the F0 pitch contour for a non-empty mono buffer.
pub fn estimate_pitch(
    estimator: &dyn PitchEstimatorPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<Vec<PitchFrame>, SafeError> {
    if samples.is_empty() || sample_rate_hz == 0 {
        return Err(SafeError::new(
            ErrorCode::InvalidArgument,
            "audio samples and sample rate must be non-zero",
        ));
    }
    estimator
        .estimate_f0(samples, sample_rate_hz)
        .map_err(map_pitch_error)
}

/// Estimates the musical key for a non-empty audio buffer.
pub fn analyze_key(
    analyzer: &dyn MusicAnalyzerPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<KeyEstimate, SafeError> {
    if samples.is_empty() || sample_rate_hz == 0 {
        return Err(SafeError::new(
            ErrorCode::InvalidArgument,
            "audio samples and sample rate must be non-zero",
        ));
    }
    analyzer
        .estimate_key(samples, sample_rate_hz)
        .map_err(map_pitch_error)
}

const fn map_pitch_error(err: PitchError) -> SafeError {
    match err {
        PitchError::EmptyInput => {
            SafeError::new(ErrorCode::InvalidArgument, "audio input buffer is empty")
        }
        PitchError::EngineUnavailable => SafeError::new(
            ErrorCode::UnsupportedCapability,
            "pitch analysis engine is unavailable",
        ),
    }
}
