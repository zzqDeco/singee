//! Pure domain types, musical helpers, and outbound analysis ports for pitch and tuning.

mod curve;
mod key;
mod notes;

use std::fmt;

pub use curve::{compute_pitch_curve_v2, compute_pitch_ratio_curve};
pub use key::{
    correlate_all_keys, correlate_krumhansl_kessler, decode_key_segments_viterbi,
    decode_key_segments_viterbi as decode_key_timeline_viterbi, estimate_key_from_f0,
};
pub use notes::{segment_notes, segment_notes_guided};

/// Nominal pitch-analysis hop interval in milliseconds (480 samples at 48 kHz).
pub const HOP_MS: f64 = 10.0;

/// Minimum confidence required to treat a frame with positive F0 as voiced.
pub(crate) const VOICED_CONFIDENCE_THRESHOLD: f32 = 0.45;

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

impl KeyEstimate {
    /// Returns the pitch class (`0..=11`, where `0` is C) of the estimated root.
    pub const fn root_pc(self) -> u8 {
        self.root_midi % 12
    }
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
    fn estimate_key(&self, samples: &[f32], sample_rate_hz: u32)
    -> Result<KeyEstimate, PitchError>;
}

/// Musical scale family used when snapping detected notes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ScaleKind {
    #[default]
    Major,
    Minor,
    Chromatic,
}

impl ScaleKind {
    /// Returns `true` when `semitone_from_root` (mod 12) belongs to this scale.
    pub const fn contains_offset(self, semitone_from_root: u8) -> bool {
        let off = semitone_from_root % 12;
        match self {
            Self::Major => matches!(off, 0 | 2 | 4 | 5 | 7 | 9 | 11),
            Self::Minor => matches!(off, 0 | 2 | 3 | 5 | 7 | 8 | 10),
            Self::Chromatic => true,
        }
    }

    /// Returns `true` when integer MIDI note `midi` belongs to this scale rooted at `root_pc`.
    pub const fn contains_midi(self, midi: i32, root_pc: u8) -> bool {
        let offset = (midi - (root_pc % 12) as i32).rem_euclid(12) as u8;
        self.contains_offset(offset)
    }

    /// Snaps a continuous MIDI note to the nearest in-scale integer MIDI value, applying
    /// `0.14` semitone sticky hysteresis toward `prev_target` when it lies in the scale.
    pub fn snap_midi(self, midi: f32, root_pc: u8, prev_target: Option<i32>) -> i32 {
        const HYSTERESIS_ST: f32 = 0.14;

        let root = root_pc % 12;
        let valid_prev = prev_target.filter(|&p| self.contains_midi(p, root));

        if !midi.is_finite() {
            return valid_prev.unwrap_or(60 + i32::from(root));
        }

        let clamped = midi.clamp(-1_000_000.0, 1_000_000.0);
        let center = clamped.round() as i32;

        let mut best_cand = center;
        let mut best_dist = f32::INFINITY;
        for offset in -12..=12 {
            let cand = center + offset;
            if !self.contains_midi(cand, root) {
                continue;
            }
            let dist = (cand as f32 - clamped).abs();
            if dist < best_dist {
                best_dist = dist;
                best_cand = cand;
            }
        }

        if let Some(prev) = valid_prev {
            let prev_dist = (prev as f32 - clamped).abs();
            if prev_dist <= best_dist + HYSTERESIS_ST {
                return prev;
            }
        }

        best_cand
    }
}

/// Time-bounded tonal key assignment (`[start_ms, end_ms)`).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct KeySegment {
    pub start_ms: f64,
    pub end_ms: f64,
    pub root_pc: u8,
    pub scale: ScaleKind,
}

/// Resolves the active `(root_pc, scale)` at `time_ms`, returning the fallback when no
/// segment covers `time_ms`.
pub fn active_key_at(
    segments: &[KeySegment],
    time_ms: f64,
    fallback_root: u8,
    fallback_scale: ScaleKind,
) -> (u8, ScaleKind) {
    if time_ms.is_finite() {
        for seg in segments {
            if !seg.start_ms.is_nan()
                && !seg.end_ms.is_nan()
                && time_ms >= seg.start_ms
                && time_ms < seg.end_ms
            {
                return (seg.root_pc % 12, seg.scale);
            }
        }
    }
    (fallback_root % 12, fallback_scale)
}

/// Per-note tuning behavior override.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum NoteTuneMode {
    #[default]
    Auto,
    Flatten,
    Bypass,
}

/// User override applied to a detected note by `note_id`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NoteOverride {
    pub note_id: u32,
    pub semitone_offset: i32,
    pub mode: NoteTuneMode,
}

/// Segmented voiced note with automatic and override-adjusted pitch targets.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DetectedNote {
    pub note_id: u32,
    pub start_ms: f64,
    pub end_ms: f64,
    pub start_frame: usize,
    pub end_frame: usize,
    pub median_midi: f32,
    pub auto_target_midi: i32,
    pub effective_target_midi: i32,
    pub mode: NoteTuneMode,
    pub chromatic_preserved: bool,
    pub reference_midi: Option<f32>,
}

/// Time-stamped 12-bin harmonic chroma salience (`[0.0, 1.0]` per pitch class, `0` = C).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ChordFrame {
    pub time_ms: f64,
    pub chroma_salience: [f32; 12],
}

/// Optional reference-melody alignment and high-note support guidance for note target selection.
#[derive(Debug, Clone, Copy)]
pub struct ReferenceMelodyConfig<'a> {
    pub ref_frames: &'a [PitchFrame],
    pub ref_hop_ms: f64,
    pub alignment_offset_ms: f64,
    pub high_note_support: f32,
}

/// Control parameters for generating a per-frame pitch-correction ratio curve.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct PitchTuneParams {
    pub amount: f32,
    pub speed: f32,
    pub key_segments: Vec<KeySegment>,
    pub overrides: Vec<NoteOverride>,
}

/// Output pitch-ratio contour and summary tuning residuals in cents.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct PitchCurveResult {
    pub ratios: Vec<f32>,
    pub target_midi: Vec<f32>,
    pub median_abs_cents_before: f32,
    pub median_abs_cents_after: f32,
}

/// Engine v2 curve parameters augmenting [`PitchTuneParams`] with high-note formant support
/// and per-frame sibilant probabilities.
#[derive(Debug, Clone, Copy)]
pub struct PitchCurveV2Params<'a> {
    pub base: &'a PitchTuneParams,
    pub high_note_support: f32,
    pub sibilant_prob: &'a [f32],
}

/// Engine v2 curve output pairing [`PitchCurveResult`] with per-frame formant scaling ratios.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct PitchCurveV2Result {
    pub base: PitchCurveResult,
    pub formant_ratios: Vec<f32>,
}

/// Converts frequency in Hz to continuous MIDI note number (`0.0` for non-finite or `<= 0.0`).
pub fn hz_to_midi(hz: f32) -> f32 {
    if !hz.is_finite() || hz <= 0.0 {
        return 0.0;
    }
    let midi = 69.0 + 12.0 * (hz / 440.0).log2();
    if midi.is_finite() { midi } else { 0.0 }
}

/// Converts continuous MIDI note number to frequency in Hz (`0.0` for non-finite inputs).
pub fn midi_to_hz(midi: f32) -> f32 {
    if !midi.is_finite() {
        return 0.0;
    }
    let hz = 440.0 * 2.0_f32.powf((midi - 69.0) / 12.0);
    if hz.is_finite() { hz } else { 0.0 }
}

#[inline]
pub(crate) fn is_voiced(frame: &PitchFrame) -> bool {
    frame.frequency_hz.is_finite()
        && frame.frequency_hz > 0.0
        && frame.confidence.is_finite()
        && frame.confidence >= VOICED_CONFIDENCE_THRESHOLD
}

#[inline]
pub(crate) fn sanitize_hop_ms(hop_ms: f64) -> Option<f64> {
    if hop_ms.is_finite() && hop_ms > 0.0 {
        Some(hop_ms)
    } else {
        None
    }
}

pub(crate) fn median_f32_mut(values: &mut [f32]) -> f32 {
    if values.is_empty() {
        return 0.0;
    }
    values.sort_by(f32::total_cmp);
    let mid = values.len() / 2;
    if values.len() % 2 == 1 {
        values[mid]
    } else {
        0.5 * (values[mid - 1] + values[mid])
    }
}

pub(crate) fn median_f32(values: &[f32]) -> f32 {
    if values.is_empty() {
        return 0.0;
    }
    let mut buf = values.to_vec();
    median_f32_mut(&mut buf)
}

pub(crate) fn percentile_f32_mut(values: &mut [f32], q: f32) -> f32 {
    if values.is_empty() {
        return 0.0;
    }
    if values.len() == 1 {
        return values[0];
    }
    values.sort_by(f32::total_cmp);
    let pos = q.clamp(0.0, 1.0) * (values.len() - 1) as f32;
    let lo = pos.floor() as usize;
    let hi = (pos.ceil() as usize).min(values.len() - 1);
    let frac = pos - lo as f32;
    values[lo] + frac * (values[hi] - values[lo])
}
