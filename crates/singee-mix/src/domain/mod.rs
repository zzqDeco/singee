//! Pure domain types and outbound processing ports for mixing and denoising.

use std::fmt;

const ACTIVE_RMS_BLOCK_MS: f64 = 20.0;
const ACTIVE_RMS_PERCENTILE: f64 = 0.90;
const ACTIVE_RMS_RELATIVE_GATE_DB: f64 = -24.0;
const ACTIVE_RMS_MIN_GATE: f64 = 1e-4;

const TARGET_VOCAL_DBFS: f64 = -18.0;
const TARGET_BGM_DBFS: f64 = -20.5;
const VOCAL_LEAD_POCKET_DB: f64 = TARGET_VOCAL_DBFS - TARGET_BGM_DBFS;
const AUTO_BALANCE_MIN_GAIN_DB: f64 = -15.0;
const AUTO_BALANCE_MAX_GAIN_DB: f64 = 15.0;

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

/// Built-in vocal polish chain preset identifiers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub enum VocalChainPreset {
    Natural,
    #[default]
    PopKtv,
    Studio,
    WarmFolk,
    LightElectro,
    Custom,
}

/// Normalized user-facing parameters driving the studio vocal polish chain.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VocalPolishChainParams {
    pub preset_warmth: f32,
    pub clarity: f32,
    pub reverb: f32,
    pub denoise: f32,
}

impl VocalPolishChainParams {
    /// Returns the default normalized parameters for the given [`VocalChainPreset`].
    pub const fn for_preset(preset: VocalChainPreset) -> Self {
        match preset {
            VocalChainPreset::Natural => Self {
                preset_warmth: 0.40,
                clarity: 0.50,
                reverb: 0.28,
                denoise: 0.55,
            },
            VocalChainPreset::PopKtv | VocalChainPreset::Custom => Self {
                preset_warmth: 0.45,
                clarity: 0.62,
                reverb: 0.36,
                denoise: 0.65,
            },
            VocalChainPreset::Studio => Self {
                preset_warmth: 0.50,
                clarity: 0.72,
                reverb: 0.24,
                denoise: 0.70,
            },
            VocalChainPreset::WarmFolk => Self {
                preset_warmth: 0.80,
                clarity: 0.44,
                reverb: 0.32,
                denoise: 0.55,
            },
            VocalChainPreset::LightElectro => Self {
                preset_warmth: 0.30,
                clarity: 0.80,
                reverb: 0.44,
                denoise: 0.70,
            },
        }
    }

    /// Sanitizes non-finite fields to `0.0` and clamps every field into `[0.0, 1.0]`.
    pub fn clamped(self) -> Self {
        Self {
            preset_warmth: sanitize_unit(self.preset_warmth),
            clarity: sanitize_unit(self.clarity),
            reverb: sanitize_unit(self.reverb),
            denoise: sanitize_unit(self.denoise),
        }
    }
}

impl Default for VocalPolishChainParams {
    fn default() -> Self {
        Self::for_preset(VocalChainPreset::default())
    }
}

/// Extended v2 vocal chain parameters adding high-note support, room clarity, and accompaniment glue.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VocalChainV2Params {
    pub base: VocalPolishChainParams,
    pub high_note_support: f32,
    pub room_clarity: f32,
    pub mix_glue: f32,
}

impl VocalChainV2Params {
    /// Returns the default v2 parameters for the given [`VocalChainPreset`].
    pub const fn for_preset(preset: VocalChainPreset) -> Self {
        match preset {
            VocalChainPreset::Natural => Self {
                base: VocalPolishChainParams::for_preset(VocalChainPreset::Natural),
                high_note_support: 0.35,
                room_clarity: 0.45,
                mix_glue: 0.55,
            },
            VocalChainPreset::PopKtv | VocalChainPreset::Custom => Self {
                base: VocalPolishChainParams::for_preset(VocalChainPreset::PopKtv),
                high_note_support: 0.65,
                room_clarity: 0.65,
                mix_glue: 0.65,
            },
            VocalChainPreset::Studio => Self {
                base: VocalPolishChainParams::for_preset(VocalChainPreset::Studio),
                high_note_support: 0.60,
                room_clarity: 0.80,
                mix_glue: 0.72,
            },
            VocalChainPreset::WarmFolk => Self {
                base: VocalPolishChainParams::for_preset(VocalChainPreset::WarmFolk),
                high_note_support: 0.45,
                room_clarity: 0.50,
                mix_glue: 0.68,
            },
            VocalChainPreset::LightElectro => Self {
                base: VocalPolishChainParams::for_preset(VocalChainPreset::LightElectro),
                high_note_support: 0.70,
                room_clarity: 0.70,
                mix_glue: 0.60,
            },
        }
    }

    /// Sanitizes non-finite fields to `0.0` and clamps every field into `[0.0, 1.0]`.
    pub fn clamped(self) -> Self {
        Self {
            base: self.base.clamped(),
            high_note_support: sanitize_unit(self.high_note_support),
            room_clarity: sanitize_unit(self.room_clarity),
            mix_glue: sanitize_unit(self.mix_glue),
        }
    }
}

/// Optional accompaniment reference aligned to vocal sample coordinates (`vocal[n]` aligns with
/// `aligned_bgm_mono[n]`) used for spectral tilt matching, macro vocal riding, and room matching.
#[derive(Debug, Clone, Copy)]
pub struct AccompanimentGlueContext<'a> {
    pub aligned_bgm_mono: &'a [f32],
    pub bgm_sample_rate_hz: u32,
}

impl Default for VocalChainV2Params {
    fn default() -> Self {
        Self::for_preset(VocalChainPreset::default())
    }
}

/// Optional per-frame pitch, voicing, and sibilance telemetry supplied to the v2 vocal chain.
#[derive(Debug, Clone, Copy)]
pub struct VocalPitchTelemetry<'a> {
    pub hop_samples: usize,
    pub frame_f0_hz: &'a [f32],
    pub frame_voiced_conf: &'a [f32],
    pub frame_sibilant_prob: &'a [f32],
}

/// Recommended non-destructive vocal and accompaniment gain adjustments in decibels.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct AutoBalanceRecommendation {
    pub vocal_gain_db: f64,
    pub bgm_gain_db: f64,
}

/// Computes active-voiced linear RMS across `20 ms` blocks using a gated 90th-percentile floor.
///
/// Non-finite samples are treated as `0.0`. Blocks whose RMS is at least
/// `(p90 * 10^(-24/20)).max(1e-4)` are combined via root-mean-square. Returns `0.0` for empty,
/// zero-sample-rate, or silent buffers.
pub fn compute_active_rms(samples: &[f32], sample_rate_hz: u32) -> f64 {
    if samples.is_empty() || sample_rate_hz == 0 {
        return 0.0;
    }
    let block_len = ((f64::from(sample_rate_hz) * ACTIVE_RMS_BLOCK_MS) / 1_000.0)
        .round()
        .max(1.0) as usize;
    let mut block_rms = Vec::with_capacity(samples.len().div_ceil(block_len));
    for chunk in samples.chunks(block_len) {
        let mut sum_sq = 0.0_f64;
        for &sample in chunk {
            if sample.is_finite() {
                let s = f64::from(sample);
                sum_sq += s * s;
            }
        }
        block_rms.push((sum_sq / chunk.len() as f64).sqrt());
    }
    if block_rms.is_empty() {
        return 0.0;
    }

    block_rms.sort_by(f64::total_cmp);
    let p90 = percentile_sorted(&block_rms, ACTIVE_RMS_PERCENTILE);
    let gate = (p90 * 10.0_f64.powf(ACTIVE_RMS_RELATIVE_GATE_DB / 20.0)).max(ACTIVE_RMS_MIN_GATE);

    let mut active_sum_sq = 0.0_f64;
    let mut active_count = 0usize;
    for rms in block_rms {
        if rms >= gate {
            active_sum_sq += rms * rms;
            active_count += 1;
        }
    }
    if active_count == 0 {
        return 0.0;
    }
    (active_sum_sq / active_count as f64).sqrt()
}

/// Recommends vocal and accompaniment gains targeting `-18.0 dBFS` vocal and `-20.5 dBFS` BGM.
///
/// Both gains are clamped to `[-15.0, +15.0] dB`. When either track saturates its gain clamp in a
/// direction that would collapse or exaggerate the `+2.5 dB` vocal lead pocket (quiet BGM hitting
/// `+15.0 dB` below `-20.5 dBFS`, or loud vocal hitting `-15.0 dB` above `-18.0 dBFS`), the
/// companion track is shifted within its clamp to preserve the `+2.5 dB` separation.
pub fn compute_auto_balance(
    active_vocal_rms: f64,
    bgm_lufs_or_rms_db: Option<f64>,
) -> AutoBalanceRecommendation {
    compute_glued_auto_balance(active_vocal_rms, bgm_lufs_or_rms_db, 0.0)
}

/// Recommends vocal and accompaniment gains with a glue-aware vocal lead pocket interpolating
/// smoothly from `+2.5 dB` (`mix_glue = 0.0`) to `+1.5 dB` (`mix_glue = 1.0`) while keeping
/// BGM target anchored at `-20.5 dBFS`.
pub fn compute_glued_auto_balance(
    active_vocal_rms: f64,
    bgm_lufs_or_rms_db: Option<f64>,
    mix_glue: f32,
) -> AutoBalanceRecommendation {
    let g = f64::from(sanitize_unit(mix_glue));
    let lead_pocket_db = VOCAL_LEAD_POCKET_DB - 1.0 * g;
    let target_vocal_dbfs = TARGET_BGM_DBFS + lead_pocket_db;

    let vocal_db = if active_vocal_rms.is_finite() && active_vocal_rms > 0.0 {
        Some(20.0 * active_vocal_rms.log10())
    } else {
        None
    };
    let bgm_db = bgm_lufs_or_rms_db.filter(|value| value.is_finite());

    let mut vocal_gain_db = vocal_db
        .map(|db| clamp_gain_db(target_vocal_dbfs - db))
        .unwrap_or(0.0);
    let mut bgm_gain_db = bgm_db
        .map(|db| clamp_gain_db(TARGET_BGM_DBFS - db))
        .unwrap_or(0.0);

    if let (Some(v_db), Some(b_db)) = (vocal_db, bgm_db) {
        let effective_bgm_db = b_db + bgm_gain_db;
        if effective_bgm_db < TARGET_BGM_DBFS {
            vocal_gain_db = clamp_gain_db(effective_bgm_db + lead_pocket_db - v_db);
        }
        let effective_vocal_db = v_db + vocal_gain_db;
        if effective_vocal_db > target_vocal_dbfs {
            bgm_gain_db = clamp_gain_db(effective_vocal_db - lead_pocket_db - b_db);
        }
    }

    AutoBalanceRecommendation {
        vocal_gain_db,
        bgm_gain_db,
    }
}

/// Outbound port for offline vocal denoising.
pub trait DenoiserPort {
    fn denoise(&self, samples: &[f32], sample_rate_hz: u32) -> Result<Vec<f32>, MixError>;
}

/// Outbound port for mono-to-stereo vocal polish processing.
pub trait VocalPolishPort {
    fn process_mono_to_stereo(
        &self,
        input: &[f32],
        sample_rate_hz: u32,
        params: &VocalPolishChainParams,
    ) -> Result<Vec<f32>, MixError>;
}

/// Outbound port for offline mono frontend room purification.
pub trait RoomPurifierPort {
    fn purify_room(
        &self,
        samples: &[f32],
        sample_rate_hz: u32,
        room_clarity: f32,
    ) -> Result<Vec<f32>, MixError>;
}

/// Outbound port for v2 mono-to-stereo vocal polish processing with optional pitch telemetry
/// and accompaniment glue context.
pub trait VocalPolishV2Port {
    fn process_mono_to_stereo_v2(
        &self,
        input: &[f32],
        sample_rate_hz: u32,
        params: &VocalChainV2Params,
        telemetry: Option<&VocalPitchTelemetry<'_>>,
    ) -> Result<Vec<f32>, MixError>;

    fn process_mono_to_stereo_glued(
        &self,
        input: &[f32],
        sample_rate_hz: u32,
        params: &VocalChainV2Params,
        telemetry: Option<&VocalPitchTelemetry<'_>>,
        _bgm_context: Option<&AccompanimentGlueContext<'_>>,
    ) -> Result<Vec<f32>, MixError> {
        self.process_mono_to_stereo_v2(input, sample_rate_hz, params, telemetry)
    }
}

/// Outbound port for TrackSpacer-style dynamic Mid-channel vocal pocket carving on stereo BGM.
pub trait AccompanimentPocketCarverPort {
    /// Dynamically carves a transparent Mid-channel vocal pocket (`900 Hz - 3.6 kHz`) in
    /// `bgm_interleaved_stereo` driven by aligned `vocal_mid` when `mix_glue > 0`, preserving
    /// the stereo Side channel intact.
    fn carve_mid_pocket_stereo(
        &self,
        bgm_interleaved_stereo: &[f32],
        vocal_mid: &[f32],
        sample_rate_hz: u32,
        alignment_offset_frames: i64,
        mix_glue: f32,
    ) -> Result<Vec<f32>, MixError>;
}

/// Constants defining the VoxGlue v4 50 Hz feature and Console v4 tensor contract.
pub const VOXGLUE_V4_SAMPLE_RATE_HZ: u32 = 48_000;
pub const VOXGLUE_V4_WINDOW_FRAMES: usize = 500;
pub const VOXGLUE_V4_OVERLAP_FRAMES: usize = 100;
pub const VOXGLUE_V4_HOP_LENGTH: usize = 960;
pub const VOXGLUE_V4_FEATURE_DIM: usize = 171;
pub const VOXGLUE_V4_VOCAL_EQ_FRAMES: usize = 25;
pub const VOXGLUE_V4_VOCAL_EQ_BANDS: usize = 12;
pub const VOXGLUE_V4_BGM_CUT_BANDS: usize = 8;
pub const VOXGLUE_V4_GLOBAL_PARAMS: usize = 10;
pub const VOXGLUE_V5_GLOBAL_PARAMS: usize = 13;

/// Sliding-window 50 Hz acoustic feature batch prepared for external VoxGlue v4 neural inference.
#[derive(Debug, Clone, PartialEq)]
pub struct VoxGlueWindowBatch {
    pub window_count: usize,
    pub window_frames: usize,
    pub feature_dim: usize,
    /// Flattened `(window_count, window_frames, feature_dim)` float32 tensor in row-major order.
    pub features_flat: Vec<f32>,
    /// Per-window RMS vocal activity weights used to lock track-wide `global_params`.
    pub window_weights: Vec<f32>,
}

/// Bounded automation curves predicted by a VoxGlue v4 neural runner (`CoreAI` / `ONNX Runtime`).
#[derive(Debug, Clone, PartialEq)]
pub struct VoxGlueCurvePredictions {
    pub window_count: usize,
    /// Flattened `(window_count, 500, 1)` vocal rider curve in dB (`[-6, +6]`).
    pub rider_db_flat: Vec<f32>,
    /// Flattened `(window_count, 25, 12)` slow 2.5 Hz vocal EQ curve in dB (`[-8, +8]`).
    pub vocal_eq_db_flat: Vec<f32>,
    /// Flattened `(window_count, 500, 8)` BGM Mid-channel pocket cut curve in dB (`[0, 4.5]`).
    pub bgm_mid_cut_db_flat: Vec<f32>,
    /// Flattened `(window_count, 10)` (Console v4/v4.3) or `(window_count, 13)` (Console v5)
    /// normalized global console parameters in `[0, 1]`.
    pub global_params_flat: Vec<f32>,
}

/// Normalized user sliders modulating DiffVoxConsole v4 output non-destructively.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VoxGlueRenderControls {
    pub mix_glue: f32,
    pub clarity: f32,
    pub reverb: f32,
}

impl VoxGlueRenderControls {
    pub fn clamped(self) -> Self {
        Self {
            mix_glue: sanitize_unit(self.mix_glue),
            clarity: sanitize_unit(self.clarity),
            reverb: sanitize_unit(self.reverb),
        }
    }
}

/// Rendered DiffVoxConsole v4 vocal stem + continuous 50 Hz BGM Mid-cut curve & locked balance hints.
#[derive(Debug, Clone, PartialEq)]
pub struct VoxGlueConsoleOutput {
    /// Interleaved stereo 48 kHz processed vocal (`2 * vocal_mono.len()` samples).
    pub vocal_wet_stereo: Vec<f32>,
    /// Track-locked neural vocal gain hint in dB (`[-6.5, +6.5]`).
    pub locked_vocal_gain_db: f32,
    /// Track-locked neural BGM gain hint in dB (`[-12, +12]`).
    pub locked_bgm_gain_db: f32,
    /// Cosine-crossfaded continuous 50 Hz BGM Mid-channel pocket cuts (`(T_v, 8)`) in vocal coords.
    pub continuous_bgm_mid_cut_db: Vec<[f32; VOXGLUE_V4_BGM_CUT_BANDS]>,
}

/// Outbound port for pure-DSP VoxGlue v4 feature extraction and DiffVoxConsole v4 rendering.
pub trait VoxGlueConsolePort {
    /// Extracts song-anchored 171-dim 50 Hz feature windows from aligned 48 kHz mono vocal
    /// and interleaved stereo accompaniment (`aligned_bgm_stereo.len() == vocal_mono.len() * 2`).
    fn extract_v4_windows(
        &self,
        vocal_mono: &[f32],
        aligned_bgm_stereo: &[f32],
        sample_rate_hz: u32,
    ) -> Result<VoxGlueWindowBatch, MixError>;

    /// Renders `vocal_wet_stereo` and continuous `bgm_mid_cut_db` via DiffVoxConsole v4.
    fn render_v4_vocal_and_curves(
        &self,
        vocal_mono: &[f32],
        window_weights: &[f32],
        predictions: &VoxGlueCurvePredictions,
        controls: &VoxGlueRenderControls,
        sample_rate_hz: u32,
    ) -> Result<VoxGlueConsoleOutput, MixError>;

    /// Applies 75%-overlap 8-band minimum-phase Mid-channel pocket carving onto full-length
    /// interleaved stereo accompaniment shifted by `alignment_offset_frames`, leaving the
    /// stereo Side channel and un-overlapped intro/outro samples intact.
    fn carve_v4_bgm_pocket_stereo(
        &self,
        bgm_interleaved_stereo: &[f32],
        continuous_bgm_mid_cut_db: &[[f32; VOXGLUE_V4_BGM_CUT_BANDS]],
        vocal_sample_count: usize,
        alignment_offset_frames: i64,
        sample_rate_hz: u32,
    ) -> Result<Vec<f32>, MixError>;
}

#[inline]
fn sanitize_unit(value: f32) -> f32 {
    if !value.is_finite() || value <= 0.0 {
        0.0
    } else if value >= 1.0 {
        1.0
    } else {
        value
    }
}

#[inline]
fn clamp_gain_db(db: f64) -> f64 {
    if !db.is_finite() {
        return 0.0;
    }
    db.clamp(AUTO_BALANCE_MIN_GAIN_DB, AUTO_BALANCE_MAX_GAIN_DB)
}

fn percentile_sorted(sorted: &[f64], fraction: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    if sorted.len() == 1 {
        return sorted[0];
    }
    let pos = ((sorted.len() - 1) as f64) * fraction.clamp(0.0, 1.0);
    let lo = pos.floor() as usize;
    let hi = (lo + 1).min(sorted.len() - 1);
    let t = pos - lo as f64;
    sorted[lo] * (1.0 - t) + sorted[hi] * t
}
