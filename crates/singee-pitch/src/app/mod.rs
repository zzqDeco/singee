//! Use-case orchestration for pitch tracking, musical key analysis, and tuning curves.

pub use crate::domain::{
    compute_pitch_curve_v2, decode_key_segments_viterbi, segment_notes_guided,
};
use crate::domain::{
    self, ChordFrame, DetectedNote, KeyEstimate, KeySegment, MusicAnalyzerPort, NoteOverride,
    PitchCurveResult, PitchCurveV2Params, PitchCurveV2Result, PitchError, PitchEstimatorPort,
    PitchFrame, PitchTuneParams, ReferenceMelodyConfig,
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

/// Decodes windowed chroma vectors into a Viterbi-smoothed key-modulation timeline.
pub fn decode_key_timeline_viterbi(window_chromas: &[(f64, f64, [f64; 12])]) -> Vec<KeySegment> {
    domain::decode_key_segments_viterbi(window_chromas)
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

/// Segments tracked F0 frames into discrete notes with optional local chord and reference-melody
/// guidance, high-note upward lift, and improvisation escape.
pub fn segment_detected_notes_guided(
    frames: &[PitchFrame],
    key_segments: &[KeySegment],
    chords: &[ChordFrame],
    ref_guide: Option<ReferenceMelodyConfig<'_>>,
    overrides: &[NoteOverride],
    hop_ms: f64,
    chromatic_guard: bool,
) -> Vec<DetectedNote> {
    domain::segment_notes_guided(
        frames,
        key_segments,
        chords,
        ref_guide,
        overrides,
        hop_ms,
        chromatic_guard,
    )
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

/// Builds the Engine v2 pitch-ratio and formant-ratio curves from tracked frames, segmented notes,
/// and v2 tuning parameters.
pub fn build_pitch_curve_v2(
    frames: &[PitchFrame],
    notes: &[DetectedNote],
    params: &PitchCurveV2Params<'_>,
    hop_ms: f64,
) -> PitchCurveV2Result {
    domain::compute_pitch_curve_v2(frames, notes, params, hop_ms)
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
