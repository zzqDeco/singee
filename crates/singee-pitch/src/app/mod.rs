//! Use-case orchestration for pitch tracking, musical key analysis, and tuning curves.

use crate::domain::{
    self, DetectedNote, KeyEstimate, KeySegment, MusicAnalyzerPort, NoteOverride, PitchCurveResult,
    PitchError, PitchEstimatorPort, PitchFrame, PitchTuneParams,
};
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

/// Estimates the F0 pitch contour for a non-empty mono buffer.
pub fn estimate_f0(
    estimator: &dyn PitchEstimatorPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<Vec<PitchFrame>, SafeError> {
    estimate_pitch(estimator, samples, sample_rate_hz)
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

/// Estimates the musical key for a non-empty audio buffer.
pub fn estimate_key_from_audio(
    analyzer: &dyn MusicAnalyzerPort,
    samples: &[f32],
    sample_rate_hz: u32,
) -> Result<KeyEstimate, SafeError> {
    analyze_key(analyzer, samples, sample_rate_hz)
}

/// Estimates the musical key from an already-tracked F0 frame contour.
pub fn estimate_key_from_frames(frames: &[PitchFrame]) -> KeyEstimate {
    let mut f0_hz = Vec::with_capacity(frames.len());
    let mut confidence = Vec::with_capacity(frames.len());
    for frame in frames {
        f0_hz.push(frame.frequency_hz);
        confidence.push(frame.confidence);
    }
    domain::estimate_key_from_f0(&f0_hz, &confidence)
}

/// Segments tracked F0 frames into discrete notes with optional chromatic/blue-note protection.
pub fn segment_detected_notes(
    frames: &[PitchFrame],
    key_segments: &[KeySegment],
    overrides: &[NoteOverride],
    hop_ms: f64,
    chromatic_guard: bool,
) -> Vec<DetectedNote> {
    domain::segment_notes(frames, key_segments, overrides, hop_ms, chromatic_guard)
}

/// Builds the per-frame pitch-ratio curve from tracked frames, segmented notes, and tuning params.
pub fn build_pitch_curve(
    frames: &[PitchFrame],
    notes: &[DetectedNote],
    params: &PitchTuneParams,
    hop_ms: f64,
) -> PitchCurveResult {
    domain::compute_pitch_ratio_curve(frames, notes, params, hop_ms)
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
