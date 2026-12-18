//! Inbound driving boundary for pitch, musical analysis, and tuning-curve requests.

use crate::app;
pub use crate::domain::{
    DetectedNote, HOP_MS, KeyEstimate, KeySegment, MusicAnalyzerPort, NoteOverride, NoteTuneMode,
    PitchCurveResult, PitchError, PitchEstimatorPort, PitchFrame, PitchTuneParams, ScaleKind,
    active_key_at, compute_pitch_ratio_curve, correlate_krumhansl_kessler, estimate_key_from_f0,
    hz_to_midi, midi_to_hz, segment_notes,
};
use singee_core_shared::errors::SafeError;

/// Runs F0 estimation through the supplied estimator port.
pub fn estimate_pitch(
    estimator: &dyn PitchEstimatorPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<Vec<PitchFrame>, SafeError> {
    app::estimate_pitch(estimator, samples, sample_rate_hz)
}

/// Runs F0 estimation through the supplied estimator port.
pub fn estimate_f0(
    estimator: &dyn PitchEstimatorPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<Vec<PitchFrame>, SafeError> {
    app::estimate_f0(estimator, samples, sample_rate_hz)
}

/// Runs musical key analysis through the supplied analyzer port.
pub fn analyze_key(
    analyzer: &dyn MusicAnalyzerPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<KeyEstimate, SafeError> {
    app::analyze_key(analyzer, samples, sample_rate_hz)
}

/// Runs musical key analysis through the supplied analyzer port.
pub fn estimate_key_from_audio(
    analyzer: &dyn MusicAnalyzerPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<KeyEstimate, SafeError> {
    app::estimate_key_from_audio(analyzer, samples, sample_rate_hz)
}

/// Estimates the musical key directly from tracked pitch frames.
pub fn estimate_key_from_frames(frames: &[PitchFrame]) -> KeyEstimate {
    app::estimate_key_from_frames(frames)
}

/// Segments tracked pitch frames into discrete notes.
pub fn segment_detected_notes(
    frames: &[PitchFrame],
    key_segments: &[KeySegment],
    overrides: &[NoteOverride],
    hop_ms: f64,
    chromatic_guard: bool,
) -> Vec<DetectedNote> {
    app::segment_detected_notes(frames, key_segments, overrides, hop_ms, chromatic_guard)
}

/// Computes the per-frame pitch-ratio curve from tracked frames and detected notes.
pub fn build_pitch_curve(
    frames: &[PitchFrame],
    notes: &[DetectedNote],
    params: &PitchTuneParams,
    hop_ms: f64,
) -> PitchCurveResult {
    app::build_pitch_curve(frames, notes, params, hop_ms)
}
