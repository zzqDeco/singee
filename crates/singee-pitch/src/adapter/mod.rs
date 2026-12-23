//! Inbound driving boundary for pitch, musical analysis, and tuning-curve requests.

use crate::app;
pub use crate::domain::{
    ChordFrame, DetectedNote, HOP_MS, KeyEstimate, KeySegment, MusicAnalyzerPort, NoteOverride,
    NoteTuneMode, PitchCurveResult, PitchCurveV2Params, PitchCurveV2Result, PitchError,
    PitchEstimatorPort, PitchFrame, PitchTuneParams, ReferenceMelodyConfig, ScaleKind,
    active_key_at, compute_pitch_curve_v2, compute_pitch_ratio_curve, correlate_all_keys,
    correlate_krumhansl_kessler, decode_key_segments_viterbi, estimate_key_from_f0, hz_to_midi,
    midi_to_hz, segment_notes, segment_notes_guided,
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

/// Decodes windowed chroma vectors into a Viterbi-smoothed key-modulation timeline.
pub fn decode_key_timeline_viterbi(window_chromas: &[(f64, f64, [f64; 12])]) -> Vec<KeySegment> {
    app::decode_key_timeline_viterbi(window_chromas)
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

/// Segments tracked pitch frames into discrete notes with local chord and reference-melody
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
    app::segment_detected_notes_guided(
        frames,
        key_segments,
        chords,
        ref_guide,
        overrides,
        hop_ms,
        chromatic_guard,
    )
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

/// Computes the Engine v2 pitch-ratio and formant-ratio curves from tracked frames and notes.
pub fn build_pitch_curve_v2(
    frames: &[PitchFrame],
    notes: &[DetectedNote],
    params: &PitchCurveV2Params<'_>,
    hop_ms: f64,
) -> PitchCurveV2Result {
    app::build_pitch_curve_v2(frames, notes, params, hop_ms)
}
