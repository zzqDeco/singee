//! Inbound driving boundary for pitch and musical analysis requests.

use crate::app;
pub use crate::domain::{KeyEstimate, MusicAnalyzerPort, PitchEstimatorPort, PitchFrame};
use singee_core_shared::errors::SafeError;

/// Runs F0 estimation through the supplied estimator port.
pub fn estimate_pitch(
    estimator: &dyn PitchEstimatorPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<Vec<PitchFrame>, SafeError> {
    app::estimate_pitch(estimator, samples, sample_rate_hz)
}

/// Runs musical key analysis through the supplied analyzer port.
pub fn analyze_key(
    analyzer: &dyn MusicAnalyzerPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<KeyEstimate, SafeError> {
    app::analyze_key(analyzer, samples, sample_rate_hz)
}
