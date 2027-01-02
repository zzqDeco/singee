//! Pure-Rust `VoxTune v1.1` (`pitch-voxtune`) 100 Hz 36-dim feature extractor, overlapping
//! `[W, 1000]` Hann overlap-add decoder, and manual note-edit curve fusion.

use std::f64::consts::TAU;

use crate::domain::{
    DetectedNote, KeySegment, NoteTuneMode, PitchCurveResult, PitchCurveV2Result, PitchFrame,
    ScaleKind, active_key_at, hz_to_midi,
};

use super::fcpe::FcpeFrameAux;
use super::fft::Radix2Fft;

/// Nominal VoxTune analysis sample rate (`48 kHz`).
pub const VOXTUNE_SAMPLE_RATE_HZ: u32 = 48_000;
/// Nominal VoxTune analysis hop at `48 kHz` (`10.0 ms` -> `100 Hz`).
pub const VOXTUNE_HOP_SIZE: usize = 480;
/// Fixed static window length expected by exported CoreAI / ONNX VoxTune v1.x graphs (`10.0 s`).
pub const VOXTUNE_WINDOW_FRAMES: usize = 1000;
/// Overlap between adjacent VoxTune v1.x inference windows (`2.0 s`).
pub const VOXTUNE_OVERLAP_FRAMES: usize = 200;
/// Stride between adjacent VoxTune v1.x inference windows (`8.0 s`).
pub const VOXTUNE_STRIDE_FRAMES: usize = VOXTUNE_WINDOW_FRAMES - VOXTUNE_OVERLAP_FRAMES;
/// Canonical 100 Hz per-frame feature dimension for VoxTune v1.0 / v1.1 (`36`).
pub const VOXTUNE_FEATURE_DIM: usize = 36;
/// Canonical 100 Hz per-frame feature dimension for VoxTune v1.2 gate-free reference fusion (`40`).
pub const VOXTUNE_V12_FEATURE_DIM: usize = 40;
/// Canonical 100 Hz per-frame feature dimension for VoxTune v2.0 multi-scale causal contract (`64`).
pub const VOXTUNE_V2_FEATURE_DIM: usize = 64;
/// Default static window length expected by VoxTune v2.0 graphs (`40.0 s`).
pub const VOXTUNE_V2_WINDOW_FRAMES: usize = 4000;
/// Default overlap between adjacent VoxTune v2.0 inference windows (`8.0 s`).
pub const VOXTUNE_V2_OVERLAP_FRAMES: usize = 800;
/// Soft confidence floor for VoxTune v2.0 continuous pitch contour (`0.08`).
pub const VOXTUNE_V2_SOFT_CONF_FLOOR: f32 = 0.08;
/// Canonical 4-knob expressive control vector dimension (`4`).
pub const VOXTUNE_CONTROLS_DIM: usize = 4;
/// Voicing confidence threshold matching `voxtune/features.py` (`0.35`).
pub const VOXTUNE_VOICING_CONF_THRESHOLD: f32 = 0.35;
/// Reference-melody confidence threshold matching `voxtune/features.py` (`0.50`).
pub const VOXTUNE_REF_CONF_THRESHOLD: f32 = 0.50;

const SIBILANT_N_FFT: usize = 1024;
const SIBILANT_LOW_HZ: f64 = 3_800.0;
const SIBILANT_HIGH_HZ: f64 = 16_000.0;
const VOICE_LOW_HZ: f64 = 110.0;
const VOICE_HIGH_HZ: f64 = 3_200.0;
const WARMTH_SPLIT_HZ: f64 = 900.0;
const PRESENCE_HIGH_HZ: f64 = 3_800.0;

const CHROMA_N_FFT: usize = 4096;
const CHROMA_F_MIN_HZ: f64 = 65.406_391_325_149_66; // C2
const CHROMA_F_MAX_HZ: f64 = 4_186.009_044_809_578; // C8
const CHROMA_SIGMA_ST: f64 = 0.35;
const BASS_F_MIN_HZ: f64 = 32.703_195_662_574_83; // C1
const BASS_F_MAX_HZ: f64 = 130.812_782_650_299_3; // C3
const BASS_SIGMA_ST: f64 = 0.40;
const HARM_F_MIN_HZ: f64 = 130.812_782_650_299_3; // C3
const HARM_F_MAX_HZ: f64 = 1_046.502_261_202_394_5; // C6
const HARM_SIGMA_ST: f64 = 0.35;
const HARMONICITY_F_MIN_HZ: f64 = 80.0;
const HARMONICITY_F_MAX_HZ: f64 = 2_000.0;
const DECIM_4X_HANN_TAPS: [f64; 7] = [
    0.036_611_65,
    0.125,
    0.213_388_35,
    0.25,
    0.213_388_35,
    0.125,
    0.036_611_65,
];

const VEL_CLAMP_ST: f32 = 2.0;
const ACC_CLAMP_ST: f32 = 2.0;
const REF_DELTA_SCALE_ST: f32 = 3.0;
const MAX_DELTA_CENTS: f32 = 300.0;
const FORMANT_MIN_RATIO: f32 = 0.935;
const FORMANT_SMOOTH_HALF_WINDOW: usize = 2;

const CHROMA_OFFSETS: [i32; 12] = [-5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6];
const MAJOR_KEY_PCS: [usize; 7] = [0, 2, 4, 5, 7, 9, 11];
const MINOR_KEY_PCS: [usize; 7] = [0, 2, 3, 5, 7, 8, 10];

/// Extracted overlapping `[W, 1000, D]` (`D = 36` for v1.1, `D = 40` for v1.2) feature windows
/// ready for CoreAI / ONNX inference.
#[derive(Debug, Clone, PartialEq)]
pub struct VoxTuneFeatureWindows {
    /// Number of `[VOXTUNE_WINDOW_FRAMES, feature_dim]` windows.
    pub window_count: usize,
    /// Total 100 Hz frames in the song timeline.
    pub total_frames: usize,
    /// Per-frame feature dimension (`36` or `40`).
    pub feature_dim: usize,
    /// Frame start indices for each inference window.
    pub starts: Vec<usize>,
    /// Flattened `[window_count, 1000, feature_dim]` row-major tensor.
    pub data: Vec<f32>,
}

/// Hann-stitched per-frame predictions returned from `stitch_voxtune_windows`.
#[derive(Debug, Clone, PartialEq)]
pub struct VoxTuneStitchedCurves {
    pub delta_cents: Vec<f32>,
    pub note_boundary_probs: Vec<f32>,
    pub note_center_delta_cents: Vec<f32>,
}

/// Maps Singee's normalized `[0, 1]` vocal polish controls to VoxTune's 4-knob vector
/// `[pitch_amount, pitch_speed, high_note_support, vibrato_preserve]`.
pub fn voxtune_controls_from_polish(
    pitch_amount: f32,
    pitch_speed: f32,
    high_note_support: f32,
) -> [f32; VOXTUNE_CONTROLS_DIM] {
    let amount = if pitch_amount.is_finite() {
        pitch_amount.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let speed = if pitch_speed.is_finite() {
        pitch_speed.clamp(0.0, 1.0)
    } else {
        0.35
    };
    let high_support = if high_note_support.is_finite() {
        high_note_support.clamp(0.0, 1.0)
    } else {
        0.5
    };
    let vib_preserve = if speed <= 0.40 {
        1.0
    } else if speed < 0.60 {
        (1.0 - 0.16 * speed * speed).clamp(0.92, 1.0)
    } else {
        let t = ((speed - 0.55) / 0.45).clamp(0.0, 1.0);
        (0.94 - 0.94 * t * t).clamp(0.0, 0.94)
    };
    [amount, speed, high_support, vib_preserve]
}

/// Computes deterministic window start offsets for `total_frames` 100 Hz frames using
/// configurable `(window_frames, overlap_frames)`.
pub fn compute_voxtune_window_starts_with_geom(
    total_frames: usize,
    window_frames: usize,
    overlap_frames: usize,
) -> Vec<usize> {
    if total_frames == 0 || window_frames == 0 {
        return Vec::new();
    }
    if total_frames <= window_frames {
        return vec![0];
    }
    let eff_overlap = overlap_frames.min(window_frames.saturating_sub(1));
    let stride = (window_frames - eff_overlap).max(1);
    let last_valid = total_frames - window_frames;
    let mut starts: Vec<usize> = (0..=last_valid).step_by(stride).collect();
    if starts.last().copied() != Some(last_valid) {
        starts.push(last_valid);
    }
    starts
}

/// Computes deterministic window start offsets for `total_frames` 100 Hz frames (v1.x `1000/200`).
pub fn compute_voxtune_window_starts(total_frames: usize) -> Vec<usize> {
    compute_voxtune_window_starts_with_geom(
        total_frames,
        VOXTUNE_WINDOW_FRAMES,
        VOXTUNE_OVERLAP_FRAMES,
    )
}

/// Extracts overlapping `[W, 1000, 36]` VoxTune v1.1 feature windows matching `voxtune/features.py`
/// and `voxtune/chroma.py`.
#[allow(clippy::too_many_arguments)]
pub fn extract_voxtune_feature_windows(
    vocal_frames: &[PitchFrame],
    vocal_mono: &[f32],
    sample_rate_hz: u32,
    hop_samples: usize,
    aligned_bgm_mono: Option<&[f32]>,
    fallback_key_segments: &[KeySegment],
    force_manual_key_chroma: bool,
    aligned_ref_frames: &[Option<(f32, f32)>],
) -> VoxTuneFeatureWindows {
    extract_voxtune_feature_windows_with_dim(
        vocal_frames,
        vocal_mono,
        sample_rate_hz,
        hop_samples,
        aligned_bgm_mono,
        fallback_key_segments,
        force_manual_key_chroma,
        aligned_ref_frames,
        None,
        VOXTUNE_FEATURE_DIM,
    )
}

/// Extracts overlapping `[W, 1000, D]` VoxTune feature windows (`D = 36` for v1.1 or `D = 40` for
/// v1.2 continuous gate-free reference observables).
///
/// When `feature_dim == 40`, channels `[34..40]` carry un-thresholded reference observables:
/// `[ref_delta_norm, ref_fcpe_conf, ref_log_rms_norm, ref_sib_prob, ref_vel_st, ref_chroma_affinity]`.
#[allow(clippy::too_many_arguments)]
pub fn extract_voxtune_feature_windows_with_dim(
    vocal_frames: &[PitchFrame],
    vocal_mono: &[f32],
    sample_rate_hz: u32,
    hop_samples: usize,
    aligned_bgm_mono: Option<&[f32]>,
    fallback_key_segments: &[KeySegment],
    force_manual_key_chroma: bool,
    aligned_ref_frames: &[Option<(f32, f32)>],
    aligned_ref_audio_mono: Option<&[f32]>,
    feature_dim: usize,
) -> VoxTuneFeatureWindows {
    let eff_dim = if feature_dim == VOXTUNE_V12_FEATURE_DIM {
        VOXTUNE_V12_FEATURE_DIM
    } else {
        VOXTUNE_FEATURE_DIM
    };
    let total_frames = vocal_frames.len();
    if total_frames == 0 || sample_rate_hz == 0 || hop_samples == 0 {
        return VoxTuneFeatureWindows {
            window_count: 0,
            total_frames: 0,
            feature_dim: eff_dim,
            starts: Vec::new(),
            data: Vec::new(),
        };
    }

    let mut raw_midi = vec![0.0_f32; total_frames];
    let mut conf = vec![0.0_f32; total_frames];
    let mut voiced = vec![false; total_frames];
    let mut voiced_midis: Vec<f32> = Vec::with_capacity(total_frames);

    for (i, frame) in vocal_frames.iter().enumerate() {
        let f0 = if frame.frequency_hz.is_finite() && frame.frequency_hz > 0.0 {
            frame.frequency_hz
        } else {
            0.0
        };
        let c = if frame.confidence.is_finite() {
            frame.confidence.clamp(0.0, 1.0)
        } else {
            0.0
        };
        conf[i] = c;
        if f0 > 0.0 {
            let m = hz_to_midi(f0);
            if m.is_finite() && m > 0.0 {
                raw_midi[i] = m;
                if c >= VOXTUNE_VOICING_CONF_THRESHOLD {
                    voiced[i] = true;
                    voiced_midis.push(m);
                }
            }
        }
    }

    let singer_p75_midi = if voiced_midis.is_empty() {
        60.0
    } else {
        percentile_f32(&mut voiced_midis, 0.75)
    };

    let (log_rms_norm, sibilant_prob) =
        compute_rms_and_sibilance(vocal_mono, sample_rate_hz, hop_samples, total_frames);

    let bgm_chroma = if !force_manual_key_chroma
        && let Some(bgm) = aligned_bgm_mono
        && !bgm.is_empty()
    {
        extract_chroma_12d(bgm, sample_rate_hz, hop_samples, total_frames)
    } else {
        synthesize_key_melody_chroma_12d(&raw_midi, &voiced, vocal_frames, fallback_key_segments)
    };

    let mut vel = vec![0.0_f32; total_frames];
    let mut acc = vec![0.0_f32; total_frames];
    for t in 1..total_frames {
        if voiced[t] && voiced[t - 1] {
            vel[t] = (raw_midi[t] - raw_midi[t - 1]).clamp(-VEL_CLAMP_ST, VEL_CLAMP_ST);
        }
    }
    for t in 2..total_frames {
        if voiced[t] && voiced[t - 1] && voiced[t - 2] {
            acc[t] = (vel[t] - vel[t - 1]).clamp(-ACC_CLAMP_ST, ACC_CLAMP_ST);
        }
    }

    let (ref_log_rms_norm, ref_sib_prob) = if eff_dim == VOXTUNE_V12_FEATURE_DIM {
        if let Some(ref_wav) = aligned_ref_audio_mono
            && !ref_wav.is_empty()
        {
            compute_rms_and_sibilance(ref_wav, sample_rate_hz, hop_samples, total_frames)
        } else {
            (vec![0.0_f32; total_frames], vec![0.0_f32; total_frames])
        }
    } else {
        (Vec::new(), Vec::new())
    };

    let mut ref_midi_vec = vec![0.0_f32; total_frames];
    let mut ref_conf_vec = vec![0.0_f32; total_frames];
    let mut ref_has = vec![false; total_frames];
    let mut ref_vel = vec![0.0_f32; total_frames];
    if eff_dim == VOXTUNE_V12_FEATURE_DIM {
        for t in 0..total_frames {
            if let Some(Some((rf0, rconf))) = aligned_ref_frames.get(t)
                && rf0.is_finite()
                && *rf0 > 0.0
            {
                let rm = hz_to_midi(*rf0);
                if rm.is_finite() && rm > 0.0 {
                    ref_midi_vec[t] = rm;
                    ref_has[t] = true;
                    ref_conf_vec[t] = if rconf.is_finite() {
                        rconf.clamp(0.0, 1.0)
                    } else {
                        0.0
                    };
                }
            }
        }
        for t in 1..total_frames {
            if ref_has[t] && ref_has[t - 1] {
                ref_vel[t] = (ref_midi_vec[t] - ref_midi_vec[t - 1])
                    .clamp(-VEL_CLAMP_ST, VEL_CLAMP_ST);
            }
        }
    }

    let mut flat_feats = vec![0.0_f32; total_frames * eff_dim];
    for t in 0..total_frames {
        let base = t * eff_dim;
        let row = &mut flat_feats[base..base + eff_dim];
        let v = voiced[t];
        let m = raw_midi[t];
        if v {
            row[0] = (m - 60.0) / 12.0;
            row[1] = (m - singer_p75_midi) / 12.0;
            row[2] = 1.0;
            let angle = TAU * f64::from(m);
            row[6] = angle.sin() as f32;
            row[7] = angle.cos() as f32;
        }
        row[3] = conf[t];
        row[4] = vel[t];
        row[5] = acc[t];
        row[8] = log_rms_norm[t];
        row[9] = sibilant_prob[t];

        let c_base = t * 12;
        row[10..22].copy_from_slice(&bgm_chroma[c_base..c_base + 12]);

        if v {
            let m64 = f64::from(m);
            for (k, &offset) in CHROMA_OFFSETS.iter().enumerate() {
                let query = (m64 + f64::from(offset)).rem_euclid(12.0);
                let floor_q = query.floor();
                let i0 = (floor_q as usize) % 12;
                let i1 = (i0 + 1) % 12;
                let frac = query - floor_q;
                let c0 = f64::from(bgm_chroma[c_base + i0]);
                let c1 = f64::from(bgm_chroma[c_base + i1]);
                let rel = ((1.0 - frac) * c0 + frac * c1) as f32;
                row[22 + k] = if rel.is_finite() { rel } else { 0.0 };
            }
        }

        if eff_dim == VOXTUNE_V12_FEATURE_DIM {
            if ref_has[t] {
                let ref_midi = ref_midi_vec[t];
                if v {
                    let folded = ref_midi - 12.0 * ((ref_midi - m) / 12.0).round();
                    let ref_delta = ((folded - m) / REF_DELTA_SCALE_ST).clamp(-1.0, 1.0);
                    row[34] = if ref_delta.is_finite() {
                        ref_delta
                    } else {
                        0.0
                    };
                }
                row[35] = ref_conf_vec[t];
                row[36] = ref_log_rms_norm[t];
                row[37] = ref_sib_prob[t];
                row[38] = ref_vel[t];

                let chroma_slice = &bgm_chroma[c_base..c_base + 12];
                let c_sum: f64 = chroma_slice
                    .iter()
                    .map(|&c| f64::from(c.max(0.0)))
                    .sum();
                if c_sum > 1e-6 {
                    let q = f64::from(ref_midi).rem_euclid(12.0);
                    let floor_q = q.floor();
                    let i0 = (floor_q as usize) % 12;
                    let i1 = (i0 + 1) % 12;
                    let frac = q - floor_q;
                    let c0 = f64::from(chroma_slice[i0].max(0.0)) / c_sum;
                    let c1 = f64::from(chroma_slice[i1].max(0.0)) / c_sum;
                    let aff = ((1.0 - frac) * c0 + frac * c1).clamp(0.0, 1.0) as f32;
                    row[39] = if aff.is_finite() { aff } else { 0.0 };
                }
            }
        } else if let Some(Some((rf0, rconf))) = aligned_ref_frames.get(t)
            && rf0.is_finite()
            && *rf0 > 0.0
            && rconf.is_finite()
        {
            let rc = rconf.clamp(0.0, 1.0);
            if rc >= VOXTUNE_REF_CONF_THRESHOLD {
                row[35] = rc;
                if v {
                    let ref_midi = hz_to_midi(*rf0);
                    if ref_midi.is_finite() && ref_midi > 0.0 {
                        let folded = ref_midi - 12.0 * ((ref_midi - m) / 12.0).round();
                        let ref_delta = ((folded - m) / REF_DELTA_SCALE_ST).clamp(-1.0, 1.0);
                        row[34] = if ref_delta.is_finite() {
                            ref_delta
                        } else {
                            0.0
                        };
                    }
                }
            }
        }

        for slot in row.iter_mut() {
            if !slot.is_finite() {
                *slot = 0.0;
            }
        }
    }

    let starts = compute_voxtune_window_starts(total_frames);
    let window_count = starts.len();
    let per_win = VOXTUNE_WINDOW_FRAMES * eff_dim;
    let mut data = vec![0.0_f32; window_count * per_win];
    for (w, &start) in starts.iter().enumerate() {
        let valid = total_frames
            .saturating_sub(start)
            .min(VOXTUNE_WINDOW_FRAMES);
        let src_start = start * eff_dim;
        let dst_start = w * per_win;
        data[dst_start..dst_start + valid * eff_dim]
            .copy_from_slice(&flat_feats[src_start..src_start + valid * eff_dim]);
    }

    VoxTuneFeatureWindows {
        window_count,
        total_frames,
        feature_dim: eff_dim,
        starts,
        data,
    }
}

fn sample_chroma_at_offset_f64(chroma_row: &[f32], midi: f64, offset_st: f64) -> f32 {
    let q = (midi + offset_st).rem_euclid(12.0);
    let floor_q = q.floor();
    let i0 = (floor_q as usize) % 12;
    let i1 = (i0 + 1) % 12;
    let frac = q - floor_q;
    let c0 = f64::from(chroma_row[i0]);
    let c1 = f64::from(chroma_row[i1]);
    let v = ((1.0 - frac) * c0 + frac * c1) as f32;
    if v.is_finite() { v } else { 0.0 }
}

fn sigmoid_f32(x: f32) -> f32 {
    if x >= 0.0 {
        1.0 / (1.0 + (-x).exp())
    } else {
        let e = x.exp();
        e / (1.0 + e)
    }
}

/// Extracts overlapping `[W, window_frames, D]` VoxTune feature windows for `D ∈ {36, 40, 64}`
/// and configurable `(window_frames, overlap_frames)`.
///
/// For `D == 64` (`VoxTune v2.0`), emits the exact 64-dim multi-scale causally isolated contract
/// matching `voxtune/features.py:extract_features_v2_100hz` (FCPE posterior uncertainty +
/// 4x-decimated dual-band `C1..C3` / percussion-suppressed `C3..C6` chroma + concert tuning +
/// 10-dim un-subtracted reference stream).
#[allow(clippy::too_many_arguments)]
pub fn extract_voxtune_feature_windows_v2(
    vocal_frames: &[PitchFrame],
    vocal_aux: Option<&[FcpeFrameAux]>,
    vocal_mono: &[f32],
    sample_rate_hz: u32,
    hop_samples: usize,
    aligned_bgm_mono: Option<&[f32]>,
    fallback_key_segments: &[KeySegment],
    force_manual_key_chroma: bool,
    aligned_ref_frames: &[Option<(f32, f32)>],
    aligned_ref_aux: Option<&[Option<FcpeFrameAux>]>,
    aligned_ref_audio_mono: Option<&[f32]>,
    feature_dim: usize,
    window_frames: usize,
    overlap_frames: usize,
) -> VoxTuneFeatureWindows {
    let eff_win = window_frames.max(64);
    let eff_overlap = overlap_frames.min(eff_win.saturating_sub(1));

    if feature_dim != VOXTUNE_V2_FEATURE_DIM {
        let base = extract_voxtune_feature_windows_with_dim(
            vocal_frames,
            vocal_mono,
            sample_rate_hz,
            hop_samples,
            aligned_bgm_mono,
            fallback_key_segments,
            force_manual_key_chroma,
            aligned_ref_frames,
            aligned_ref_audio_mono,
            feature_dim,
        );
        if eff_win == VOXTUNE_WINDOW_FRAMES && eff_overlap == VOXTUNE_OVERLAP_FRAMES {
            return base;
        }
        // Re-window legacy 36/40-dim flat features with custom geometry when requested
        let total_frames = base.total_frames;
        let eff_dim = base.feature_dim;
        if total_frames == 0 {
            return base;
        }
        let mut flat = vec![0.0_f32; total_frames * eff_dim];
        for (w, &s) in base.starts.iter().enumerate() {
            let valid = total_frames.saturating_sub(s).min(VOXTUNE_WINDOW_FRAMES);
            let src = w * VOXTUNE_WINDOW_FRAMES * eff_dim;
            let dst = s * eff_dim;
            flat[dst..dst + valid * eff_dim].copy_from_slice(&base.data[src..src + valid * eff_dim]);
        }
        let starts = compute_voxtune_window_starts_with_geom(total_frames, eff_win, eff_overlap);
        let window_count = starts.len();
        let per_win = eff_win * eff_dim;
        let mut data = vec![0.0_f32; window_count * per_win];
        for (w, &s) in starts.iter().enumerate() {
            let valid = total_frames.saturating_sub(s).min(eff_win);
            data[w * per_win..w * per_win + valid * eff_dim]
                .copy_from_slice(&flat[s * eff_dim..s * eff_dim + valid * eff_dim]);
        }
        return VoxTuneFeatureWindows {
            window_count,
            total_frames,
            feature_dim: eff_dim,
            starts,
            data,
        };
    }

    let total_frames = vocal_frames.len();
    if total_frames == 0 || sample_rate_hz == 0 || hop_samples == 0 {
        return VoxTuneFeatureWindows {
            window_count: 0,
            total_frames: 0,
            feature_dim: VOXTUNE_V2_FEATURE_DIM,
            starts: Vec::new(),
            data: Vec::new(),
        };
    }

    let (log_rms_norm, sibilant_prob, warmth_ratio) =
        compute_rms_sibilance_and_warmth(vocal_mono, sample_rate_hz, hop_samples, total_frames);

    let mut raw_midi = vec![0.0_f32; total_frames];
    let mut conf = vec![0.0_f32; total_frames];
    let mut ent = vec![1.0_f32; total_frames];
    let mut oct_alt = vec![0.0_f32; total_frames];
    let mut soft_active = vec![false; total_frames];
    let mut core_voiced_midis: Vec<f32> = Vec::with_capacity(total_frames);
    let mut soft_voiced_midis: Vec<f32> = Vec::with_capacity(total_frames);

    for (t, frame) in vocal_frames.iter().enumerate() {
        let mut f0 = if frame.frequency_hz.is_finite() && frame.frequency_hz > 0.0 {
            frame.frequency_hz
        } else {
            0.0
        };
        let mut c = if frame.confidence.is_finite() {
            frame.confidence.clamp(0.0, 1.0)
        } else {
            0.0
        };
        let sib_t = sibilant_prob[t];

        if let Some(aux_slice) = vocal_aux
            && let Some(aux) = aux_slice.get(t)
        {
            ent[t] = if aux.entropy_norm.is_finite() {
                aux.entropy_norm.clamp(0.0, 1.0)
            } else {
                (1.0 - c * (1.0 - 0.5 * sib_t)).clamp(0.0, 1.0)
            };
            oct_alt[t] = if aux.octave_alt_ratio.is_finite() {
                aux.octave_alt_ratio.clamp(-1.0, 1.0)
            } else {
                0.0
            };
            // Preserve soft phrase-tail contour when raw FCPE peak sits in (0.0015..=0.006]
            if f0 <= 0.0 && aux.soft_frequency_hz.is_finite() && aux.soft_frequency_hz > 0.0 {
                f0 = aux.soft_frequency_hz;
                let tail_norm = (aux.raw_peak_prob / 0.006).clamp(0.0, 1.0);
                c = (VOXTUNE_V2_SOFT_CONF_FLOOR + 0.44 * tail_norm).clamp(0.0, 0.52);
            }
        } else {
            ent[t] = (1.0 - c * (1.0 - 0.5 * sib_t)).clamp(0.0, 1.0);
        }

        conf[t] = c;
        if f0 > 0.0 {
            let m = hz_to_midi(f0);
            if m.is_finite() && m > 0.0 {
                raw_midi[t] = m;
                if c >= VOXTUNE_V2_SOFT_CONF_FLOOR {
                    soft_active[t] = true;
                    soft_voiced_midis.push(m);
                    if c >= VOXTUNE_VOICING_CONF_THRESHOLD {
                        core_voiced_midis.push(m);
                    }
                }
            }
        }
    }

    let singer_p75_midi = if !core_voiced_midis.is_empty() {
        percentile_f32(&mut core_voiced_midis, 0.75)
    } else if !soft_voiced_midis.is_empty() {
        percentile_f32(&mut soft_voiced_midis, 0.75)
    } else {
        60.0
    };

    let (bass_chroma, harm_chroma, bgm_harmonicity, bgm_tuning) = if !force_manual_key_chroma
        && let Some(bgm) = aligned_bgm_mono
        && !bgm.is_empty()
    {
        extract_dual_chroma_harmonicity_and_tuning(bgm, sample_rate_hz, hop_samples, total_frames)
    } else {
        let syn = synthesize_key_melody_chroma_12d(
            &raw_midi,
            &soft_active,
            vocal_frames,
            fallback_key_segments,
        );
        let mut harmy = vec![0.0_f32; total_frames];
        for (t, slot) in harmy.iter_mut().enumerate() {
            let sum: f32 = syn[t * 12..(t + 1) * 12].iter().sum();
            *slot = if sum > 1e-6 { 0.75 } else { 0.0 };
        }
        (syn.clone(), syn, harmy, vec![0.0_f32; total_frames])
    };

    let mut vel = vec![0.0_f32; total_frames];
    let mut acc = vec![0.0_f32; total_frames];
    for t in 1..total_frames {
        if soft_active[t] && soft_active[t - 1] {
            vel[t] = (raw_midi[t] - raw_midi[t - 1]).clamp(-VEL_CLAMP_ST, VEL_CLAMP_ST);
        }
    }
    for t in 2..total_frames {
        if soft_active[t] && soft_active[t - 1] && soft_active[t - 2] {
            acc[t] = (vel[t] - vel[t - 1]).clamp(-ACC_CLAMP_ST, ACC_CLAMP_ST);
        }
    }

    let (ref_log_rms_norm, ref_sib_prob) = if let Some(ref_wav) = aligned_ref_audio_mono
        && !ref_wav.is_empty()
    {
        compute_rms_and_sibilance(ref_wav, sample_rate_hz, hop_samples, total_frames)
    } else {
        (vec![0.0_f32; total_frames], vec![0.0_f32; total_frames])
    };

    let mut ref_folded = vec![0.0_f32; total_frames];
    let mut ref_conf_vec = vec![0.0_f32; total_frames];
    let mut ref_ent_vec = vec![0.0_f32; total_frames];
    let mut ref_has = vec![false; total_frames];
    let mut ref_vel = vec![0.0_f32; total_frames];

    for t in 0..total_frames {
        let mut rf0 = 0.0_f32;
        let mut rc = 0.0_f32;
        if let Some(Some((f, c))) = aligned_ref_frames.get(t)
            && f.is_finite()
            && *f > 0.0
        {
            rf0 = *f;
            rc = if c.is_finite() {
                c.clamp(0.0, 1.0)
            } else {
                0.0
            };
        }
        let mut r_ent = (1.0 - rc * (1.0 - 0.5 * ref_sib_prob[t])).clamp(0.0, 1.0);
        if let Some(aux_slice) = aligned_ref_aux
            && let Some(Some(aux)) = aux_slice.get(t)
        {
            if aux.entropy_norm.is_finite() {
                r_ent = aux.entropy_norm.clamp(0.0, 1.0);
            }
            if rf0 <= 0.0 && aux.soft_frequency_hz.is_finite() && aux.soft_frequency_hz > 0.0 {
                rf0 = aux.soft_frequency_hz;
                let tail_norm = (aux.raw_peak_prob / 0.006).clamp(0.0, 1.0);
                rc = (VOXTUNE_V2_SOFT_CONF_FLOOR + 0.44 * tail_norm).clamp(0.0, 0.52);
            }
        }
        if rf0 > 0.0 {
            let rm = hz_to_midi(rf0);
            if rm.is_finite() && rm > 0.0 {
                let anchor = if soft_active[t] {
                    raw_midi[t]
                } else {
                    singer_p75_midi
                };
                let folded = rm - 12.0 * ((rm - anchor) / 12.0).round();
                ref_folded[t] = folded;
                ref_conf_vec[t] = rc;
                ref_ent_vec[t] = r_ent;
                ref_has[t] = true;
            }
        }
    }
    for t in 1..total_frames {
        if ref_has[t] && ref_has[t - 1] {
            ref_vel[t] = (ref_folded[t] - ref_folded[t - 1]).clamp(-VEL_CLAMP_ST, VEL_CLAMP_ST);
        }
    }

    let mut flat_feats = vec![0.0_f32; total_frames * VOXTUNE_V2_FEATURE_DIM];
    for t in 0..total_frames {
        let base = t * VOXTUNE_V2_FEATURE_DIM;
        let row = &mut flat_feats[base..base + VOXTUNE_V2_FEATURE_DIM];
        let act = soft_active[t];
        let m = raw_midi[t];
        let voiced_soft = if m > 0.0 {
            (sigmoid_f32((conf[t] - 0.22) / 0.06) * (1.0 - 0.65 * ent[t])).clamp(0.0, 1.0)
        } else {
            0.0
        };

        if act {
            row[0] = (m - 60.0) / 12.0;
            row[1] = (m - singer_p75_midi) / 12.0;
            let angle = TAU * f64::from(m);
            row[8] = angle.sin() as f32;
            row[9] = angle.cos() as f32;
        }
        row[2] = voiced_soft;
        row[3] = conf[t];
        row[4] = ent[t];
        row[5] = oct_alt[t];
        row[6] = vel[t];
        row[7] = acc[t];
        row[10] = log_rms_norm[t];
        if t > 0 {
            row[11] = ((log_rms_norm[t] - log_rms_norm[t - 1]) * 4.0).clamp(-1.0, 1.0);
        }
        row[12] = sibilant_prob[t];
        row[13] = warmth_ratio[t];

        let c_base = t * 12;
        let b_slice = &bass_chroma[c_base..c_base + 12];
        let h_slice = &harm_chroma[c_base..c_base + 12];
        row[14..26].copy_from_slice(b_slice);
        row[26..38].copy_from_slice(h_slice);

        if act {
            let m64 = f64::from(m);
            for (k, &offset) in CHROMA_OFFSETS.iter().enumerate() {
                row[38 + k] = sample_chroma_at_offset_f64(h_slice, m64, f64::from(offset));
            }
            let b_u = sample_chroma_at_offset_f64(b_slice, m64, 0.0);
            let b_5 = sample_chroma_at_offset_f64(b_slice, m64, -7.0);
            let b_maj3 = sample_chroma_at_offset_f64(b_slice, m64, -4.0);
            let b_min3 = sample_chroma_at_offset_f64(b_slice, m64, -3.0);
            let b_min7 = sample_chroma_at_offset_f64(b_slice, m64, -10.0);
            row[50] = b_u.max(0.85 * b_5);
            row[51] = b_maj3.max(b_min3).max(0.80 * b_min7);
        }
        row[52] = bgm_harmonicity[t];
        row[53] = bgm_tuning[t];

        if ref_has[t] {
            let folded = ref_folded[t];
            row[54] = (folded - 60.0) / 12.0;
            if act {
                row[55] = ((folded - m) / REF_DELTA_SCALE_ST).clamp(-1.0, 1.0);
            }
            let r_ang = TAU * f64::from(folded);
            row[56] = r_ang.sin() as f32;
            row[57] = r_ang.cos() as f32;
            row[58] = ref_conf_vec[t];
            row[59] = ref_ent_vec[t];
            row[60] = ref_log_rms_norm[t];
            row[61] = ref_sib_prob[t];
            row[62] = ref_vel[t];

            let h_sum: f64 = h_slice.iter().map(|&v| f64::from(v.max(0.0))).sum();
            if h_sum > 1e-6 {
                let mut h_l1 = [0.0_f32; 12];
                for (dst, &src) in h_l1.iter_mut().zip(h_slice.iter()) {
                    *dst = (f64::from(src.max(0.0)) / h_sum) as f32;
                }
                row[63] = sample_chroma_at_offset_f64(&h_l1, f64::from(folded), 0.0).clamp(0.0, 1.0);
            }
        }

        for slot in row.iter_mut() {
            if !slot.is_finite() {
                *slot = 0.0;
            }
        }
    }

    let starts = compute_voxtune_window_starts_with_geom(total_frames, eff_win, eff_overlap);
    let window_count = starts.len();
    let per_win = eff_win * VOXTUNE_V2_FEATURE_DIM;
    let mut data = vec![0.0_f32; window_count * per_win];
    for (w, &start) in starts.iter().enumerate() {
        let valid = total_frames.saturating_sub(start).min(eff_win);
        let src_start = start * VOXTUNE_V2_FEATURE_DIM;
        let dst_start = w * per_win;
        data[dst_start..dst_start + valid * VOXTUNE_V2_FEATURE_DIM]
            .copy_from_slice(&flat_feats[src_start..src_start + valid * VOXTUNE_V2_FEATURE_DIM]);
    }

    VoxTuneFeatureWindows {
        window_count,
        total_frames,
        feature_dim: VOXTUNE_V2_FEATURE_DIM,
        starts,
        data,
    }
}

/// Blends overlapping `[W, window_frames]` VoxTune output tensors into song-length `total_frames`
/// curves using symmetric Hann overlap-add with configurable `(window_frames, overlap_frames)`.
pub fn stitch_voxtune_windows_with_geom(
    window_count: usize,
    window_frames: usize,
    overlap_frames: usize,
    total_frames: usize,
    delta_flat: &[f32],
    boundary_flat: &[f32],
    center_delta_flat: &[f32],
) -> Option<VoxTuneStitchedCurves> {
    if total_frames == 0 || window_count == 0 || window_frames == 0 {
        return None;
    }
    let starts = compute_voxtune_window_starts_with_geom(total_frames, window_frames, overlap_frames);
    if starts.len() != window_count {
        return None;
    }
    let expected = window_count.checked_mul(window_frames)?;
    if delta_flat.len() != expected
        || boundary_flat.len() != expected
        || center_delta_flat.len() != expected
    {
        return None;
    }

    if total_frames <= window_frames {
        let mut delta_cents = Vec::with_capacity(total_frames);
        let mut note_boundary_probs = Vec::with_capacity(total_frames);
        let mut note_center_delta_cents = Vec::with_capacity(total_frames);
        for i in 0..total_frames {
            delta_cents.push(sanitize_cents(delta_flat[i]));
            note_boundary_probs.push(sanitize_prob(boundary_flat[i]));
            note_center_delta_cents.push(sanitize_cents(center_delta_flat[i]));
        }
        return Some(VoxTuneStitchedCurves {
            delta_cents,
            note_boundary_probs,
            note_center_delta_cents,
        });
    }

    let mut win_weights = vec![0.0_f32; window_frames];
    let denom = (window_frames - 1).max(1) as f64;
    for (k, slot) in win_weights.iter_mut().enumerate() {
        let h = 0.5 * (1.0 - (TAU * k as f64 / denom).cos());
        *slot = (h as f32).max(1e-3);
    }

    let mut delta_acc = vec![0.0_f64; total_frames];
    let mut bnd_acc = vec![0.0_f64; total_frames];
    let mut center_acc = vec![0.0_f64; total_frames];
    let mut w_acc = vec![0.0_f64; total_frames];

    for (w, &start) in starts.iter().enumerate() {
        let base = w * window_frames;
        for k in 0..window_frames {
            let idx = start + k;
            if idx >= total_frames {
                break;
            }
            let wt = f64::from(win_weights[k]);
            delta_acc[idx] += f64::from(sanitize_cents(delta_flat[base + k])) * wt;
            bnd_acc[idx] += f64::from(sanitize_prob(boundary_flat[base + k])) * wt;
            center_acc[idx] += f64::from(sanitize_cents(center_delta_flat[base + k])) * wt;
            w_acc[idx] += wt;
        }
    }

    let mut delta_cents = Vec::with_capacity(total_frames);
    let mut note_boundary_probs = Vec::with_capacity(total_frames);
    let mut note_center_delta_cents = Vec::with_capacity(total_frames);
    for i in 0..total_frames {
        let norm = w_acc[i].max(1e-6);
        delta_cents.push(sanitize_cents((delta_acc[i] / norm) as f32));
        note_boundary_probs.push(sanitize_prob((bnd_acc[i] / norm) as f32));
        note_center_delta_cents.push(sanitize_cents((center_acc[i] / norm) as f32));
    }

    Some(VoxTuneStitchedCurves {
        delta_cents,
        note_boundary_probs,
        note_center_delta_cents,
    })
}

/// Blends overlapping `[W, 1000]` VoxTune output tensors into song-length `total_frames` curves
/// using symmetric Hann overlap-add matching `ZeroSimEvaluator._infer_track`.
pub fn stitch_voxtune_windows(
    window_count: usize,
    total_frames: usize,
    delta_flat: &[f32],
    boundary_flat: &[f32],
    center_delta_flat: &[f32],
) -> Option<VoxTuneStitchedCurves> {
    stitch_voxtune_windows_with_geom(
        window_count,
        VOXTUNE_WINDOW_FRAMES,
        VOXTUNE_OVERLAP_FRAMES,
        total_frames,
        delta_flat,
        boundary_flat,
        center_delta_flat,
    )
}

/// Fuses stitched `VoxTune v1.1` neural delta-cents predictions with Singee's per-note manual
/// overrides (`Bypass`, `Flatten`, `semitone_offset`), sibilant safety, `[0.25, 0.5, 0.25]`
/// log-ratio smoothing, and high-note formant compensation for HNM-PS v3 resynthesis.
#[allow(clippy::too_many_arguments)]
pub fn build_voxtune_pitch_curve_v2(
    frames: &[PitchFrame],
    notes: &[DetectedNote],
    stitched_delta_cents: &[f32],
    stitched_center_delta_cents: &[f32],
    pitch_amount: f32,
    high_note_support: f32,
    sibilant_prob: &[f32],
) -> PitchCurveV2Result {
    let n = frames.len();
    if n == 0 {
        return PitchCurveV2Result::default();
    }

    let amount = if pitch_amount.is_finite() {
        pitch_amount.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let high_support = if high_note_support.is_finite() {
        high_note_support.clamp(0.0, 1.0)
    } else {
        0.0
    };

    let mut voiced = vec![false; n];
    let mut raw_midi = vec![0.0_f32; n];
    let mut target_midi = vec![0.0_f32; n];
    let mut all_voiced_midi: Vec<f32> = Vec::with_capacity(n);

    for (i, frame) in frames.iter().enumerate() {
        if frame.frequency_hz.is_finite()
            && frame.frequency_hz > 0.0
            && frame.confidence.is_finite()
            && frame.confidence >= VOXTUNE_VOICING_CONF_THRESHOLD
        {
            let m = hz_to_midi(frame.frequency_hz);
            if m.is_finite() && m > 0.0 {
                voiced[i] = true;
                raw_midi[i] = m;
                target_midi[i] = m;
                all_voiced_midi.push(m);
            }
        }
    }

    let singer_p75_midi = if all_voiced_midi.is_empty() {
        60.0
    } else {
        percentile_f32(&mut all_voiced_midi, 0.75)
    };

    let mut eff_delta_cents = vec![0.0_f32; n];
    let mut bypass_mask = vec![false; n];
    let mut manual_active = vec![false; n];
    let mut note_tag = vec![-1_i32; n];

    if amount > 1e-4 {
        for i in 0..n {
            if voiced[i] {
                let d = stitched_delta_cents
                    .get(i)
                    .copied()
                    .map_or(0.0, sanitize_cents);
                let conf_ramp =
                    ((frames[i].confidence - VOXTUNE_VOICING_CONF_THRESHOLD) / 0.15)
                        .clamp(0.35, 1.0);
                // VoxTune neural graphs already apply `(1.0 - sibilant_attenuation * sibilant_prob)`
                // inside the model; avoid double-attenuating bright high-formant vowels here.
                eff_delta_cents[i] = d * conf_ramp;
            }
        }
    }

    for (note_idx, note) in notes.iter().enumerate() {
        let start = note.start_frame.min(n);
        let end = note.end_frame.min(n);
        if start >= end {
            continue;
        }
        let manual_semi_offset = note.effective_target_midi - note.auto_target_midi;
        for i in start..end {
            note_tag[i] = note_idx as i32;
            match note.mode {
                NoteTuneMode::Bypass => {
                    bypass_mask[i] = true;
                    eff_delta_cents[i] = 0.0;
                }
                NoteTuneMode::Flatten => {
                    if voiced[i] {
                        let sib = sibilant_prob.get(i).copied().map_or(0.0, sanitize_prob);
                        let flat_c = ((note.effective_target_midi as f32 - raw_midi[i]) * 100.0)
                            .clamp(-2400.0, 2400.0)
                            * (1.0 - 0.85 * sib);
                        eff_delta_cents[i] = flat_c;
                        manual_active[i] = true;
                    }
                }
                NoteTuneMode::Auto => {
                    if voiced[i] && manual_semi_offset != 0 {
                        let sib = sibilant_prob.get(i).copied().map_or(0.0, sanitize_prob);
                        eff_delta_cents[i] = (eff_delta_cents[i]
                            + manual_semi_offset as f32 * 100.0 * (1.0 - 0.85 * sib))
                            .clamp(-2400.0, 2400.0);
                        manual_active[i] = true;
                    }
                }
            }
        }
    }

    let mut log2_ratio = vec![0.0_f32; n];
    for i in 0..n {
        if voiced[i] && !bypass_mask[i] {
            let lr = eff_delta_cents[i] / 1200.0;
            log2_ratio[i] = if lr.is_finite() { lr } else { 0.0 };
            target_midi[i] = raw_midi[i] + eff_delta_cents[i] / 100.0;
        }
    }

    // Note- and voicing-bounded 5-tap [0.10, 0.20, 0.40, 0.20, 0.10] zero-phase log-ratio
    // smoothing attenuates 20–40 Hz neural frame jitter while preserving vibrato and note edges.
    let mut ratios = vec![1.0_f32; n];
    for i in 0..n {
        if !voiced[i] || bypass_mask[i] {
            ratios[i] = 1.0;
            target_midi[i] = raw_midi[i];
            continue;
        }
        let curr = log2_ratio[i];
        let tag_i = note_tag[i];
        let sample_bounded = |offset: isize| -> f32 {
            let j_isize = i as isize + offset;
            if j_isize < 0 || (j_isize as usize) >= n {
                return curr;
            }
            let j = j_isize as usize;
            if voiced[j] && !bypass_mask[j] && note_tag[j] == tag_i {
                log2_ratio[j]
            } else {
                curr
            }
        };
        let smoothed = 0.10 * sample_bounded(-2)
            + 0.20 * sample_bounded(-1)
            + 0.40 * curr
            + 0.20 * sample_bounded(1)
            + 0.10 * sample_bounded(2);
        let ratio = 2.0_f32.powf(smoothed);
        let (lo_r, hi_r) = if manual_active[i] {
            (0.25_f32, 4.0_f32)
        } else {
            (0.5_f32, 2.0_f32)
        };
        ratios[i] = if ratio.is_finite() {
            ratio.clamp(lo_r, hi_r)
        } else {
            1.0
        };
        target_midi[i] = raw_midi[i] + 12.0 * ratios[i].log2();
    }

    let mut raw_formant = vec![1.0_f32; n];
    for i in 0..n {
        if !voiced[i] || bypass_mask[i] {
            raw_formant[i] = 1.0;
            continue;
        }
        let reg = ((target_midi[i] - singer_p75_midi) / 6.0).clamp(0.0, 1.0);
        let lift = ((ratios[i] - 1.0) / 0.10).clamp(0.0, 1.0);
        raw_formant[i] =
            (1.0 - high_support * (0.032 * reg + 0.024 * lift)).clamp(FORMANT_MIN_RATIO, 1.0);
    }

    let mut formant_ratios = vec![1.0_f32; n];
    for i in 0..n {
        if !voiced[i] || bypass_mask[i] {
            formant_ratios[i] = 1.0;
            continue;
        }
        let lo = i.saturating_sub(FORMANT_SMOOTH_HALF_WINDOW);
        let hi = (i + FORMANT_SMOOTH_HALF_WINDOW).min(n - 1);
        let sum: f32 = raw_formant[lo..=hi].iter().sum();
        let avg = sum / (hi - lo + 1) as f32;
        formant_ratios[i] = if avg.is_finite() {
            avg.clamp(FORMANT_MIN_RATIO, 1.0)
        } else {
            1.0
        };
    }

    let mut before_cents: Vec<f32> = Vec::new();
    let mut after_cents: Vec<f32> = Vec::new();
    for note in notes {
        if note.mode == NoteTuneMode::Bypass {
            continue;
        }
        let start = note.start_frame.min(n);
        let end = note.end_frame.min(n);
        let tgt = note.effective_target_midi as f32;
        for i in start..end {
            if voiced[i] {
                before_cents.push((raw_midi[i] - tgt).abs() * 100.0);
                after_cents.push((target_midi[i] - tgt).abs() * 100.0);
            }
        }
    }
    if before_cents.is_empty() {
        for i in 0..n {
            if voiced[i] && !bypass_mask[i] {
                let c_delta = stitched_center_delta_cents
                    .get(i)
                    .copied()
                    .map_or(0.0, sanitize_cents);
                let pred_target = raw_midi[i] + c_delta / 100.0;
                before_cents.push(c_delta.abs());
                after_cents.push((target_midi[i] - pred_target).abs() * 100.0);
            }
        }
    }

    PitchCurveV2Result {
        base: PitchCurveResult {
            ratios,
            target_midi,
            median_abs_cents_before: median_f32(&mut before_cents),
            median_abs_cents_after: median_f32(&mut after_cents),
        },
        formant_ratios,
    }
}

fn sanitize_cents(v: f32) -> f32 {
    if v.is_finite() {
        v.clamp(-MAX_DELTA_CENTS, MAX_DELTA_CENTS)
    } else {
        0.0
    }
}

fn sanitize_prob(v: f32) -> f32 {
    if v.is_finite() {
        v.clamp(0.0, 1.0)
    } else {
        0.0
    }
}

fn percentile_f32(values: &mut [f32], q: f32) -> f32 {
    if values.is_empty() {
        return 0.0;
    }
    values.sort_by(f32::total_cmp);
    let max_idx = values.len().saturating_sub(1);
    let pos = q.clamp(0.0, 1.0) * max_idx as f32;
    let i0 = (pos.floor() as usize).min(max_idx);
    let i1 = (i0 + 1).min(max_idx);
    let frac = pos - i0 as f32;
    values[i0] + frac * (values[i1] - values[i0])
}

fn median_f32(values: &mut [f32]) -> f32 {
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

fn reflect_index(idx: isize, len: usize) -> usize {
    if len <= 1 {
        return 0;
    }
    let period = (len - 1) as isize;
    let mut r = idx;
    while r < 0 || r >= len as isize {
        if r < 0 {
            r = -r;
        }
        if r >= len as isize {
            r = 2 * period - r;
        }
    }
    r as usize
}

/// Computes `log_rms_norm` (`[-1, 1]`), `sibilant_prob` (`[0, 1]`), and `low_mid_warmth_ratio`
/// (`[-1, 1]`) at `hop_samples` matching `voxtune/features.py:compute_rms_sibilance_and_warmth`.
fn compute_rms_sibilance_and_warmth(
    mono: &[f32],
    sample_rate_hz: u32,
    hop_samples: usize,
    n_frames: usize,
) -> (Vec<f32>, Vec<f32>, Vec<f32>) {
    if n_frames == 0 {
        return (Vec::new(), Vec::new(), Vec::new());
    }
    if mono.is_empty() || sample_rate_hz == 0 || hop_samples == 0 {
        return (
            vec![0.0; n_frames],
            vec![0.0; n_frames],
            vec![0.0; n_frames],
        );
    }

    let padded_buf: Vec<f32>;
    let sig: &[f32] = if mono.len() < SIBILANT_N_FFT {
        let mut tmp = vec![0.0_f32; SIBILANT_N_FFT];
        tmp[..mono.len()].copy_from_slice(mono);
        padded_buf = tmp;
        &padded_buf
    } else {
        mono
    };

    let win_len = hop_samples.max(1);
    let mut hann_rms = vec![0.0_f32; win_len];
    let mut hann_sum = 0.0_f64;
    for (n, slot) in hann_rms.iter_mut().enumerate() {
        let w = 0.5 * (1.0 - (TAU * n as f64 / win_len as f64).cos());
        *slot = w as f32;
        hann_sum += w;
    }
    let inv_sum = (1.0 / hann_sum.max(1e-8)) as f32;
    for w in &mut hann_rms {
        *w *= inv_sum;
    }

    let pad_rms = win_len / 2;
    let conv_frames = (sig.len() + 2 * pad_rms).saturating_sub(win_len) / hop_samples + 1;
    let mut rms_db = vec![-120.0_f32; conv_frames];
    let mut active_db: Vec<f32> = Vec::with_capacity(conv_frames);
    for (t, rms_slot) in rms_db.iter_mut().enumerate().take(conv_frames) {
        let start = (t * hop_samples) as isize - pad_rms as isize;
        let mut energy = 0.0_f32;
        for (i, &w) in hann_rms.iter().enumerate() {
            let idx = start + i as isize;
            if idx >= 0 && (idx as usize) < sig.len() {
                let s = sig[idx as usize];
                if s.is_finite() {
                    energy += s * s * w;
                }
            }
        }
        let rms = energy.max(1e-8).sqrt();
        let db = 20.0 * rms.max(1e-6).log10();
        *rms_slot = db;
        if db > -60.0 && db.is_finite() {
            active_db.push(db);
        }
    }
    let p90 = if active_db.is_empty() {
        -20.0
    } else {
        percentile_f32(&mut active_db, 0.90)
    };
    let mut log_rms_norm = vec![0.0_f32; n_frames];
    for t in 0..n_frames.min(conv_frames) {
        let v = ((rms_db[t] - p90) / 20.0 + 0.5).clamp(-1.0, 1.0);
        log_rms_norm[t] = if v.is_finite() { v } else { 0.0 };
    }

    // Sibilance and low-mid warmth ratios via centered 1024-pt periodic Hann STFT.
    let fft = Radix2Fft::new(SIBILANT_N_FFT);
    let half_fft = SIBILANT_N_FFT / 2;
    let bins = half_fft + 1;
    let window: Vec<f32> = (0..SIBILANT_N_FFT)
        .map(|n| (0.5 * (1.0 - (TAU * n as f64 / SIBILANT_N_FFT as f64).cos())) as f32)
        .collect();
    let sr = f64::from(sample_rate_hz);
    let mut sib_bins: Vec<usize> = Vec::new();
    let mut vox_bins: Vec<usize> = Vec::new();
    let mut warm_bins: Vec<usize> = Vec::new();
    let mut pres_bins: Vec<usize> = Vec::new();
    for k in 0..bins {
        let hz = k as f64 * sr / SIBILANT_N_FFT as f64;
        if (SIBILANT_LOW_HZ..=SIBILANT_HIGH_HZ).contains(&hz) {
            sib_bins.push(k);
        }
        if (VOICE_LOW_HZ..=VOICE_HIGH_HZ).contains(&hz) {
            vox_bins.push(k);
        }
        if (VOICE_LOW_HZ..WARMTH_SPLIT_HZ).contains(&hz) {
            warm_bins.push(k);
        }
        if (WARMTH_SPLIT_HZ..=PRESENCE_HIGH_HZ).contains(&hz) {
            pres_bins.push(k);
        }
    }

    let mut re = vec![0.0_f32; SIBILANT_N_FFT];
    let mut im = vec![0.0_f32; SIBILANT_N_FFT];
    let mut sibilant_prob = vec![0.0_f32; n_frames];
    let mut warmth_ratio = vec![0.0_f32; n_frames];
    for t in 0..n_frames {
        let center = (t * hop_samples) as isize;
        let start = center - half_fft as isize;
        for i in 0..SIBILANT_N_FFT {
            let idx = reflect_index(start + i as isize, sig.len());
            let s = sig[idx];
            re[i] = if s.is_finite() { s * window[i] } else { 0.0 };
            im[i] = 0.0;
        }
        fft.forward_f32(&mut re, &mut im);
        let mut e_sib = 0.0_f64;
        for &k in &sib_bins {
            let rk = f64::from(re[k]);
            let ik = f64::from(im[k]);
            e_sib += rk * rk + ik * ik;
        }
        let mut e_vox = 0.0_f64;
        for &k in &vox_bins {
            let rk = f64::from(re[k]);
            let ik = f64::from(im[k]);
            e_vox += rk * rk + ik * ik;
        }
        let mut e_warm = 0.0_f64;
        for &k in &warm_bins {
            let rk = f64::from(re[k]);
            let ik = f64::from(im[k]);
            e_warm += rk * rk + ik * ik;
        }
        let mut e_pres = 0.0_f64;
        for &k in &pres_bins {
            let rk = f64::from(re[k]);
            let ik = f64::from(im[k]);
            e_pres += rk * rk + ik * ik;
        }
        let ratio = (e_sib / (e_sib + e_vox + 1e-8)).clamp(0.0, 1.0) as f32;
        sibilant_prob[t] = if ratio.is_finite() { ratio } else { 0.0 };
        let w_rat = ((e_warm - e_pres) / (e_warm + e_pres + 1e-8)).clamp(-1.0, 1.0) as f32;
        warmth_ratio[t] = if w_rat.is_finite() { w_rat } else { 0.0 };
    }

    (log_rms_norm, sibilant_prob, warmth_ratio)
}

/// Computes `log_rms_norm` (`[-1, 1]`) and `sibilant_prob` (`[0, 1]`) at `hop_samples` matching
/// `voxtune/features.py:compute_rms_and_sibilance`.
fn compute_rms_and_sibilance(
    mono: &[f32],
    sample_rate_hz: u32,
    hop_samples: usize,
    n_frames: usize,
) -> (Vec<f32>, Vec<f32>) {
    let (rms, sib, _) = compute_rms_sibilance_and_warmth(mono, sample_rate_hz, hop_samples, n_frames);
    (rms, sib)
}

/// Deterministic 7-tap Hann anti-aliased 4x decimation (`48 kHz -> 12 kHz`) matching
/// `voxtune/chroma.py:_decimate_4x_hann`.
fn decimate_4x_hann(mono: &[f32]) -> Vec<f32> {
    if mono.is_empty() {
        return Vec::new();
    }
    let n = mono.len();
    let out_len = n.div_ceil(4);
    let mut out = Vec::with_capacity(out_len);
    for k in 0..out_len {
        let base = (k * 4) as isize - 3;
        let mut acc = 0.0_f64;
        for (ti, &w) in DECIM_4X_HANN_TAPS.iter().enumerate() {
            let idx = if n >= 4 {
                reflect_index(base + ti as isize, n)
            } else {
                (base + ti as isize).clamp(0, (n - 1) as isize) as usize
            };
            let s = mono[idx];
            if s.is_finite() {
                acc += f64::from(s) * w;
            }
        }
        out.push(acc as f32);
    }
    out
}

/// Computes VoxTune v2.0 4x-decimated dual-band `C1..C3` bass chroma, percussion-suppressed
/// `C3..C6` harmony chroma, `80..2000 Hz` tonal harmonicity, and global concert-pitch tuning
/// offset (`[-0.5, +0.5]` = `+/-25c` around `A4 = 440 Hz`), matching
/// `voxtune/chroma.py:extract_dual_chroma_and_harmonicity`.
pub fn extract_dual_chroma_harmonicity_and_tuning(
    bgm_mono: &[f32],
    sample_rate_hz: u32,
    hop_samples: usize,
    n_frames: usize,
) -> (Vec<f32>, Vec<f32>, Vec<f32>, Vec<f32>) {
    let mut bass_out = vec![0.0_f32; n_frames * 12];
    let mut harm_out = vec![0.0_f32; n_frames * 12];
    let mut harmy_out = vec![0.0_f32; n_frames];
    let mut tuning_out = vec![0.0_f32; n_frames];
    if bgm_mono.is_empty() || sample_rate_hz == 0 || hop_samples == 0 || n_frames == 0 {
        return (bass_out, harm_out, harmy_out, tuning_out);
    }

    let (mut sig, eff_sr, eff_hop) = if sample_rate_hz >= 24_000 && hop_samples.is_multiple_of(4) {
        (
            decimate_4x_hann(bgm_mono),
            f64::from(sample_rate_hz) / 4.0,
            hop_samples / 4,
        )
    } else {
        (bgm_mono.to_vec(), f64::from(sample_rate_hz), hop_samples)
    };
    let half_fft = CHROMA_N_FFT / 2;
    if sig.len() < half_fft + 1 {
        sig.resize(half_fft + 1, 0.0);
    }

    let fft = Radix2Fft::new(CHROMA_N_FFT);
    let bins = half_fft + 1;
    let window: Vec<f32> = (0..CHROMA_N_FFT)
        .map(|n| (0.5 * (1.0 - (TAU * n as f64 / CHROMA_N_FFT as f64).cos())) as f32)
        .collect();

    let build_fb = |f_min: f64, f_max: f64, sigma: f64| -> Vec<(usize, [f32; 12])> {
        let mut entries = Vec::new();
        for k in 1..bins {
            let hz = k as f64 * eff_sr / CHROMA_N_FFT as f64;
            if !(f_min..=f_max).contains(&hz) {
                continue;
            }
            let midi_bin = 69.0 + 12.0 * (hz / 440.0).log2();
            let pc_float = midi_bin.rem_euclid(12.0);
            let mut weights = [0.0_f32; 12];
            for (pc, slot) in weights.iter_mut().enumerate() {
                let dist = (pc_float - pc as f64 + 6.0).rem_euclid(12.0) - 6.0;
                *slot = (-0.5 * (dist / sigma).powi(2)).exp() as f32;
            }
            entries.push((k, weights));
        }
        entries
    };
    let fb_bass = build_fb(BASS_F_MIN_HZ, BASS_F_MAX_HZ, BASS_SIGMA_ST);
    let fb_harm = build_fb(HARM_F_MIN_HZ, HARM_F_MAX_HZ, HARM_SIGMA_ST);

    let mut harmy_bins: Vec<usize> = Vec::new();
    let mut tune_bins: Vec<(usize, f64, f64)> = Vec::new();
    for k in 1..bins {
        let hz = k as f64 * eff_sr / CHROMA_N_FFT as f64;
        if (HARMONICITY_F_MIN_HZ..=HARMONICITY_F_MAX_HZ).contains(&hz) {
            harmy_bins.push(k);
        }
        if (HARM_F_MIN_HZ..=HARM_F_MAX_HZ).contains(&hz) {
            let midi_b = 69.0 + 12.0 * (hz / 440.0).log2();
            let ang = TAU * midi_b;
            tune_bins.push((k, ang.sin(), ang.cos()));
        }
    }

    let mut re = vec![0.0_f32; CHROMA_N_FFT];
    let mut im = vec![0.0_f32; CHROMA_N_FFT];
    let mut mag = vec![0.0_f64; bins];
    let mut ps = vec![0.0_f64; bins + 1];
    let mut mag_harm = vec![0.0_f64; bins];
    let mut tune_weights = vec![0.0_f64; tune_bins.len()];

    // Match torch.stft(..., center=True) frame count so tuning sum aligns identically
    let stft_frames = sig.len() / eff_hop + 1;
    let total_run = n_frames.max(stft_frames);
    let harmy_count = harmy_bins.len().max(1) as f64;
    let rms_scale = CHROMA_N_FFT as f64 * 0.25;

    for t in 0..total_run {
        let center = (t * eff_hop) as isize;
        let start = center - half_fft as isize;
        for i in 0..CHROMA_N_FFT {
            let idx = reflect_index(start + i as isize, sig.len());
            let s = sig[idx];
            re[i] = if s.is_finite() { s * window[i] } else { 0.0 };
            im[i] = 0.0;
        }
        fft.forward_f32(&mut re, &mut im);

        ps[0] = 0.0;
        for k in 0..bins {
            let rk = f64::from(re[k]);
            let ik = f64::from(im[k]);
            let m = (rk * rk + ik * ik).sqrt();
            let mc = if m.is_finite() { m } else { 0.0 };
            mag[k] = mc;
            ps[k + 1] = ps[k] + mc;
        }

        // Exact 17-bin (+/-8) moving average baseline (count_include_pad = false)
        for k in 0..bins {
            let lo = k.saturating_sub(8);
            let hi = (k + 8).min(bins - 1);
            let base = (ps[hi + 1] - ps[lo]) / (hi - lo + 1) as f64;
            mag_harm[k] = (mag[k] - 0.80 * base).max(0.0);
        }

        if t < stft_frames {
            for (ti, &(k, _, _)) in tune_bins.iter().enumerate() {
                tune_weights[ti] += mag_harm[k] * mag_harm[k];
            }
        }

        if t < n_frames {
            let mut b_acc = [0.0_f64; 12];
            for &(k, ref weights) in &fb_bass {
                let m = mag[k];
                if m > 0.0 {
                    for pc in 0..12 {
                        b_acc[pc] += f64::from(weights[pc]) * m;
                    }
                }
            }
            let b_norm = b_acc.iter().map(|v| v * v).sum::<f64>().sqrt();
            if b_norm > 1e-8 && b_norm.is_finite() {
                let dst = &mut bass_out[t * 12..(t + 1) * 12];
                for pc in 0..12 {
                    dst[pc] = (b_acc[pc] / b_norm) as f32;
                }
            }

            let mut h_acc = [0.0_f64; 12];
            for &(k, ref weights) in &fb_harm {
                let m = mag_harm[k];
                if m > 0.0 {
                    for pc in 0..12 {
                        h_acc[pc] += f64::from(weights[pc]) * m;
                    }
                }
            }
            let h_norm = h_acc.iter().map(|v| v * v).sum::<f64>().sqrt();
            if h_norm > 1e-8 && h_norm.is_finite() {
                let dst = &mut harm_out[t * 12..(t + 1) * 12];
                for pc in 0..12 {
                    dst[pc] = (h_acc[pc] / h_norm) as f32;
                }
            }

            if !harmy_bins.is_empty() {
                let mut sum_m = 0.0_f64;
                let mut sum_ln = 0.0_f64;
                let mut sum_sq = 0.0_f64;
                for &k in &harmy_bins {
                    let m = mag[k];
                    sum_m += m;
                    sum_ln += m.max(1e-8).ln();
                    sum_sq += m * m;
                }
                let arith = sum_m / harmy_count;
                let geom = (sum_ln / harmy_count).exp();
                let flatness = (geom / arith.max(1e-8)).clamp(0.0, 1.0);
                let frame_rms = (sum_sq / harmy_count).max(1e-12).sqrt() / rms_scale;
                let frame_db = 20.0 * frame_rms.max(1e-6).log10();
                let energy_gate = ((frame_db + 55.0) / 20.0).clamp(0.0, 1.0);
                harmy_out[t] = ((1.0 - flatness) * energy_gate).clamp(0.0, 1.0) as f32;
            }
        }
    }

    let w_sum: f64 = tune_weights.iter().sum();
    if w_sum > 1e-6 {
        let mut sin_sum = 0.0_f64;
        let mut cos_sum = 0.0_f64;
        for (ti, &(_, s_val, c_val)) in tune_bins.iter().enumerate() {
            sin_sum += tune_weights[ti] * s_val;
            cos_sum += tune_weights[ti] * c_val;
        }
        let delta_st = sin_sum.atan2(cos_sum) / TAU;
        let t_off = (delta_st * 2.0).clamp(-0.5, 0.5) as f32;
        if t_off.is_finite() {
            tuning_out.fill(t_off);
        }
    }

    (bass_out, harm_out, harmy_out, tuning_out)
}

/// Computes L2-normalized 12-D log-frequency chroma (`[n_frames, 12]`) matching
/// `voxtune/chroma.py:extract_chroma_12d`.
fn extract_chroma_12d(
    bgm_mono: &[f32],
    sample_rate_hz: u32,
    hop_samples: usize,
    n_frames: usize,
) -> Vec<f32> {
    let mut out = vec![0.0_f32; n_frames * 12];
    if bgm_mono.is_empty() || sample_rate_hz == 0 || hop_samples == 0 || n_frames == 0 {
        return out;
    }

    let fft = Radix2Fft::new(CHROMA_N_FFT);
    let half_fft = CHROMA_N_FFT / 2;
    let bins = half_fft + 1;
    let window: Vec<f32> = (0..CHROMA_N_FFT)
        .map(|n| (0.5 * (1.0 - (TAU * n as f64 / CHROMA_N_FFT as f64).cos())) as f32)
        .collect();
    let sr = f64::from(sample_rate_hz);

    // Precompute sparse Gaussian filterbank entries `(fft_bin, [f32; 12])` for C2..C8.
    let mut fb_entries: Vec<(usize, [f32; 12])> = Vec::new();
    for k in 1..bins {
        let hz = k as f64 * sr / CHROMA_N_FFT as f64;
        if !(CHROMA_F_MIN_HZ..=CHROMA_F_MAX_HZ).contains(&hz) {
            continue;
        }
        let midi_bin = 69.0 + 12.0 * (hz / 440.0).log2();
        let pc_float = midi_bin.rem_euclid(12.0);
        let mut weights = [0.0_f32; 12];
        for (pc, slot) in weights.iter_mut().enumerate() {
            let dist = (pc_float - pc as f64 + 6.0).rem_euclid(12.0) - 6.0;
            let w = (-0.5 * (dist / CHROMA_SIGMA_ST).powi(2)).exp();
            *slot = w as f32;
        }
        fb_entries.push((k, weights));
    }

    let mut re = vec![0.0_f32; CHROMA_N_FFT];
    let mut im = vec![0.0_f32; CHROMA_N_FFT];
    for t in 0..n_frames {
        let center = (t * hop_samples) as isize;
        let start = center - half_fft as isize;
        for i in 0..CHROMA_N_FFT {
            let idx = reflect_index(start + i as isize, bgm_mono.len());
            let s = bgm_mono[idx];
            re[i] = if s.is_finite() { s * window[i] } else { 0.0 };
            im[i] = 0.0;
        }
        fft.forward_f32(&mut re, &mut im);

        let mut chroma = [0.0_f64; 12];
        for &(k, ref weights) in &fb_entries {
            let rk = f64::from(re[k]);
            let ik = f64::from(im[k]);
            let mag = (rk * rk + ik * ik).sqrt();
            if mag.is_finite() && mag > 0.0 {
                for pc in 0..12 {
                    chroma[pc] += f64::from(weights[pc]) * mag;
                }
            }
        }

        let norm = chroma.iter().map(|v| v * v).sum::<f64>().sqrt();
        if norm > 1e-8 && norm.is_finite() {
            let dst = &mut out[t * 12..(t + 1) * 12];
            for pc in 0..12 {
                let val = (chroma[pc] / norm) as f32;
                dst[pc] = if val.is_finite() { val } else { 0.0 };
            }
        }
    }

    out
}

/// Synthesizes key-consistent L2-normalized 12-D chord chroma matching
/// `voxtune/chroma.py:synthesize_chord_chroma_from_midi` for vocal-only or manual-key renders.
fn synthesize_key_melody_chroma_12d(
    raw_midi: &[f32],
    voiced: &[bool],
    vocal_frames: &[PitchFrame],
    key_segments: &[KeySegment],
) -> Vec<f32> {
    let t_len = raw_midi.len();
    let mut chroma = vec![0.0_f32; t_len * 12];
    if t_len == 0 {
        return chroma;
    }

    // Per-frame soft pitch-class melody affinity.
    let mut mel_pc = vec![0.0_f32; t_len * 12];
    for t in 0..t_len {
        if !voiced[t] || raw_midi[t] <= 0.0 {
            continue;
        }
        let pc_f = f64::from(raw_midi[t]).rem_euclid(12.0);
        let row = &mut mel_pc[t * 12..(t + 1) * 12];
        for (b, slot) in row.iter_mut().enumerate() {
            let d = (pc_f - b as f64 + 6.0).rem_euclid(12.0) - 6.0;
            *slot = (-0.5 * (d / 0.4).powi(2)).exp() as f32;
        }
    }

    let step = 100_usize;
    let mut start = 0_usize;
    while start < t_len {
        let end = (start + step).min(t_len);
        let mid_ms = vocal_frames
            .get((start + end) / 2)
            .map_or(0.0, |f| f.time_ms);
        let (root_pc, scale) = active_key_at(key_segments, mid_ms, 0, ScaleKind::Major);

        if scale == ScaleKind::Chromatic {
            for t in start..end {
                for b in 0..12 {
                    chroma[t * 12 + b] = 0.25 + 0.75 * mel_pc[t * 12 + b];
                }
            }
        } else {
            let key_pcs = if scale == ScaleKind::Minor {
                &MINOR_KEY_PCS
            } else {
                &MAJOR_KEY_PCS
            };
            let mut scale_vec = [0.0_f32; 12];
            for &interval in key_pcs {
                scale_vec[(usize::from(root_pc) + interval) % 12] = 1.0;
            }
            let mut triads = [[0.0_f32; 12]; 7];
            for idx in 0..7 {
                let r = (usize::from(root_pc) + key_pcs[idx]) % 12;
                let th = (usize::from(root_pc) + key_pcs[(idx + 2) % 7]) % 12;
                let fi = (usize::from(root_pc) + key_pcs[(idx + 4) % 7]) % 12;
                triads[idx][r] = 1.0;
                triads[idx][th] = 0.85;
                triads[idx][fi] = 0.90;
            }

            let mut win_sum = [0.0_f32; 12];
            let mut total_mel = 0.0_f32;
            for t in start..end {
                for b in 0..12 {
                    let v = mel_pc[t * 12 + b];
                    win_sum[b] += v;
                    total_mel += v;
                }
            }
            let best_triad = if total_mel > 1e-6 {
                let mut best_idx = 0_usize;
                let mut best_score = -1.0_f32;
                for (idx, triad) in triads.iter().enumerate() {
                    let score: f32 = (0..12).map(|b| triad[b] * win_sum[b]).sum();
                    if score > best_score {
                        best_score = score;
                        best_idx = idx;
                    }
                }
                triads[best_idx]
            } else {
                triads[0]
            };

            for t in start..end {
                for b in 0..12 {
                    chroma[t * 12 + b] =
                        0.70 * best_triad[b] + 0.25 * scale_vec[b] + 0.35 * mel_pc[t * 12 + b];
                }
            }
        }
        start = end;
    }

    // Smooth temporally with a 25-frame Gaussian kernel (sigma across [-2, 2]).
    if t_len >= 3 {
        let mut k = 25_usize.min(t_len);
        if k.is_multiple_of(2) {
            k -= 1;
        }
        if k >= 3 {
            let half = k / 2;
            let mut kernel = vec![0.0_f32; k];
            let mut k_sum = 0.0_f64;
            for (i, slot) in kernel.iter_mut().enumerate() {
                let x = -2.0 + 4.0 * (i as f64 / (k - 1) as f64);
                let g = (-0.5 * x * x).exp();
                *slot = g as f32;
                k_sum += g;
            }
            for g in &mut kernel {
                *g /= k_sum as f32;
            }
            let orig = chroma.clone();
            for t in 0..t_len {
                for b in 0..12 {
                    let mut acc = 0.0_f32;
                    for (ki, &w) in kernel.iter().enumerate() {
                        let src_t = (t as isize + ki as isize - half as isize)
                            .clamp(0, (t_len - 1) as isize)
                            as usize;
                        acc += orig[src_t * 12 + b] * w;
                    }
                    chroma[t * 12 + b] = acc;
                }
            }
        }
    }

    for t in 0..t_len {
        let row = &mut chroma[t * 12..(t + 1) * 12];
        let norm = row
            .iter()
            .map(|v| f64::from(*v) * f64::from(*v))
            .sum::<f64>()
            .sqrt();
        if norm > 1e-8 && norm.is_finite() {
            for v in row.iter_mut() {
                *v = (f64::from(*v) / norm) as f32;
            }
        } else {
            row.fill(0.0);
        }
    }

    chroma
}

#[cfg(test)]
mod tests {
    use super::*;

    fn midi_to_hz(midi: f32) -> f32 {
        440.0 * 2.0_f32.powf((midi - 69.0) / 12.0)
    }

    #[test]
    fn voxtune_relative_chroma_is_transposition_equivariant() {
        let sr = 48_000_u32;
        let hop = 480_usize;
        let n_frames = 120_usize;
        let n_samples = n_frames * hop;

        let make_sine = |hz: f64| -> Vec<f32> {
            (0..n_samples)
                .map(|i| 0.35 * (TAU * hz * i as f64 / f64::from(sr)).sin() as f32)
                .collect()
        };

        let base_midi = 60.25_f32;
        let shift_st = 4_i32;
        let f0_base = midi_to_hz(base_midi);
        let f0_shift = midi_to_hz(base_midi + shift_st as f32);

        let frames_base: Vec<PitchFrame> = (0..n_frames)
            .map(|t| PitchFrame {
                time_ms: t as f64 * 10.0,
                frequency_hz: f0_base,
                confidence: 0.92,
            })
            .collect();
        let frames_shift: Vec<PitchFrame> = (0..n_frames)
            .map(|t| PitchFrame {
                time_ms: t as f64 * 10.0,
                frequency_hz: f0_shift,
                confidence: 0.92,
            })
            .collect();

        let vocal = make_sine(f64::from(f0_base));
        let bgm_base = make_sine(f64::from(midi_to_hz(60.0)));
        let bgm_shift = make_sine(f64::from(midi_to_hz(60.0 + shift_st as f32)));
        let no_ref = vec![None; n_frames];

        let w_base = extract_voxtune_feature_windows(
            &frames_base,
            &vocal,
            sr,
            hop,
            Some(&bgm_base),
            &[],
            false,
            &no_ref,
        );
        let w_shift = extract_voxtune_feature_windows(
            &frames_shift,
            &vocal,
            sr,
            hop,
            Some(&bgm_shift),
            &[],
            false,
            &no_ref,
        );

        assert_eq!(w_base.window_count, 1);
        assert_eq!(
            w_base.data.len(),
            VOXTUNE_WINDOW_FRAMES * VOXTUNE_FEATURE_DIM
        );

        // Steady interior frame: relative chroma [22..34] peaks at the same relative bin (k=5,
        // offset 0) and maintains high cosine similarity across a +4 semitone transposition despite
        // linear FFT bin quantization (11.72 Hz/bin at 261 Hz vs 330 Hz).
        let t = 60_usize;
        let b0 = t * VOXTUNE_FEATURE_DIM;
        let peak_base = (0..12)
            .max_by(|&a, &b| w_base.data[b0 + 22 + a].total_cmp(&w_base.data[b0 + 22 + b]))
            .unwrap();
        let peak_shift = (0..12)
            .max_by(|&a, &b| w_shift.data[b0 + 22 + a].total_cmp(&w_shift.data[b0 + 22 + b]))
            .unwrap();
        assert_eq!(peak_base, 5);
        assert_eq!(peak_shift, 5);
        let mut dot = 0.0_f64;
        let mut na = 0.0_f64;
        let mut nb = 0.0_f64;
        for k in 0..12 {
            let a = f64::from(w_base.data[b0 + 22 + k]);
            let b = f64::from(w_shift.data[b0 + 22 + k]);
            dot += a * b;
            na += a * a;
            nb += b * b;
        }
        let cos_sim = dot / (na.sqrt() * nb.sqrt()).max(1e-12);
        assert!(
            cos_sim > 0.985,
            "STFT rel_chroma cosine similarity too low under transposition: {cos_sim}"
        );

        // Exact algebraic equivariance under key-synthesized chroma (`force_manual_key_chroma=true`).
        let seg_base = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 2_000.0,
            root_pc: 0,
            scale: ScaleKind::Major,
        }];
        let seg_shift = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 2_000.0,
            root_pc: shift_st as u8,
            scale: ScaleKind::Major,
        }];
        let syn_base = extract_voxtune_feature_windows(
            &frames_base,
            &vocal,
            sr,
            hop,
            None,
            &seg_base,
            true,
            &no_ref,
        );
        let syn_shift = extract_voxtune_feature_windows(
            &frames_shift,
            &vocal,
            sr,
            hop,
            None,
            &seg_shift,
            true,
            &no_ref,
        );
        for k in 0..12 {
            let diff = (syn_base.data[b0 + 22 + k] - syn_shift.data[b0 + 22 + k]).abs();
            assert!(
                diff < 1e-5,
                "key-synthesized rel_chroma bin {k} diverged under transposition: {diff}"
            );
        }
    }

    #[test]
    fn voxtune_multi_window_hann_stitch_and_note_overrides() {
        let total = 2_150_usize;
        let starts = compute_voxtune_window_starts(total);
        assert_eq!(starts, vec![0, 800, 1_150]);

        let mut d_flat = vec![0.0_f32; starts.len() * VOXTUNE_WINDOW_FRAMES];
        let mut b_flat = vec![0.0_f32; starts.len() * VOXTUNE_WINDOW_FRAMES];
        let mut c_flat = vec![0.0_f32; starts.len() * VOXTUNE_WINDOW_FRAMES];
        for (w, &s) in starts.iter().enumerate() {
            for k in 0..VOXTUNE_WINDOW_FRAMES {
                let g = s + k;
                d_flat[w * VOXTUNE_WINDOW_FRAMES + k] = 25.0 + 0.01 * g as f32;
                b_flat[w * VOXTUNE_WINDOW_FRAMES + k] = if g == 100 { 0.9 } else { 0.05 };
                c_flat[w * VOXTUNE_WINDOW_FRAMES + k] = 30.0;
            }
        }
        let stitched = stitch_voxtune_windows(starts.len(), total, &d_flat, &b_flat, &c_flat)
            .expect("stitch succeeds");
        assert_eq!(stitched.delta_cents.len(), total);
        for (g, &actual) in stitched.delta_cents.iter().enumerate().take(total) {
            let expected = 25.0 + 0.01 * g as f32;
            assert!(
                (actual - expected).abs() < 1e-3,
                "stitch mismatch at {g}: {actual} vs {expected}"
            );
        }

        // Verify Bypass, Flatten, and manual semitone_offset on build_voxtune_pitch_curve_v2.
        let n = 150_usize;
        let frames: Vec<PitchFrame> = (0..n)
            .map(|i| PitchFrame {
                time_ms: i as f64 * 10.0,
                frequency_hz: midi_to_hz(60.30),
                confidence: 0.95,
            })
            .collect();
        let notes = vec![
            DetectedNote {
                note_id: 0,
                start_ms: 0.0,
                end_ms: 500.0,
                start_frame: 0,
                end_frame: 50,
                median_midi: 60.30,
                auto_target_midi: 60,
                effective_target_midi: 60,
                mode: NoteTuneMode::Bypass,
                chromatic_preserved: false,
                reference_midi: None,
            },
            DetectedNote {
                note_id: 1,
                start_ms: 500.0,
                end_ms: 1000.0,
                start_frame: 50,
                end_frame: 100,
                median_midi: 60.30,
                auto_target_midi: 60,
                effective_target_midi: 62,
                mode: NoteTuneMode::Auto,
                chromatic_preserved: false,
                reference_midi: None,
            },
            DetectedNote {
                note_id: 2,
                start_ms: 1000.0,
                end_ms: 1500.0,
                start_frame: 100,
                end_frame: 150,
                median_midi: 60.30,
                auto_target_midi: 60,
                effective_target_midi: 60,
                mode: NoteTuneMode::Flatten,
                chromatic_preserved: false,
                reference_midi: None,
            },
        ];
        let delta = vec![-28.0_f32; n];
        let center = vec![-30.0_f32; n];
        let sib = vec![0.0_f32; n];

        let res = build_voxtune_pitch_curve_v2(&frames, &notes, &delta, &center, 1.0, 0.5, &sib);
        assert!(
            (res.base.ratios[25] - 1.0).abs() < 1e-6,
            "Bypass must stay 1.0"
        );
        // Note 1 has -28c VoxTune + 200c manual semitone offset = +172c (~62.02 MIDI)
        assert!(
            (res.base.target_midi[75] - 62.02).abs() < 0.05,
            "Auto + manual offset failed: {}",
            res.base.target_midi[75]
        );
        // Note 2 is Flatten -> exact 60.00 MIDI
        assert!(
            (res.base.target_midi[125] - 60.0).abs() < 0.02,
            "Flatten failed: {}",
            res.base.target_midi[125]
        );
    }

    #[test]
    fn voxtune_v12_40dim_continuous_ref_features_have_no_hard_threshold() {
        let sr = 48_000_u32;
        let hop = 480_usize;
        let n_frames = 60_usize;
        let n_samples = n_frames * hop;

        let vocal: Vec<f32> = (0..n_samples)
            .map(|i| 0.30 * (TAU * f64::from(midi_to_hz(60.0)) * i as f64 / f64::from(sr)).sin() as f32)
            .collect();
        let ref_audio: Vec<f32> = (0..n_samples)
            .map(|i| 0.15 * (TAU * f64::from(midi_to_hz(60.5)) * i as f64 / f64::from(sr)).sin() as f32)
            .collect();
        let frames: Vec<PitchFrame> = (0..n_frames)
            .map(|t| PitchFrame {
                time_ms: t as f64 * 10.0,
                frequency_hz: midi_to_hz(60.0),
                confidence: 0.90,
            })
            .collect();
        // Low-confidence ref (0.28 < legacy 0.50 cutoff) with a descending sigh on frame 20..25.
        let mut ref_frames: Vec<Option<(f32, f32)>> = vec![Some((midi_to_hz(60.5), 0.28)); n_frames];
        ref_frames[20] = Some((midi_to_hz(59.8), 0.22));
        ref_frames[21] = Some((midi_to_hz(59.0), 0.18));
        ref_frames[30] = None;

        let segs = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 1_000.0,
            root_pc: 0,
            scale: ScaleKind::Major,
        }];
        let w36 = extract_voxtune_feature_windows(
            &frames,
            &vocal,
            sr,
            hop,
            None,
            &segs,
            true,
            &ref_frames,
        );
        let w40 = extract_voxtune_feature_windows_with_dim(
            &frames,
            &vocal,
            sr,
            hop,
            None,
            &segs,
            true,
            &ref_frames,
            Some(&ref_audio),
            VOXTUNE_V12_FEATURE_DIM,
        );

        assert_eq!(w36.feature_dim, 36);
        assert_eq!(w40.feature_dim, 40);
        assert_eq!(w40.data.len(), VOXTUNE_WINDOW_FRAMES * 40);

        // Legacy 36-dim gates out rc=0.28 (< 0.50); 40-dim preserves continuous observables!
        let r36_10 = &w36.data[10 * 36..(10 + 1) * 36];
        let r40_10 = &w40.data[10 * 40..(10 + 1) * 40];
        assert_eq!(r36_10[34], 0.0);
        assert_eq!(r36_10[35], 0.0);
        for k in 0..34 {
            assert!((r36_10[k] - r40_10[k]).abs() < 1e-6, "base channel {k} mismatch");
        }
        assert!((r40_10[34] - (0.5 / 3.0)).abs() < 1e-3);
        assert!((r40_10[35] - 0.28).abs() < 1e-6);
        assert!(r40_10[36].is_finite() && r40_10[36] > 0.0);
        assert!(r40_10[37] >= 0.0 && r40_10[37] <= 0.2);
        assert!(r40_10[38].abs() < 1e-5);
        assert!(r40_10[39] > 0.0 && r40_10[39] <= 1.0);

        // Downward pitch sigh velocity captured continuously at frame 21.
        let r40_21 = &w40.data[21 * 40..(21 + 1) * 40];
        assert!((r40_21[38] - (-0.8)).abs() < 0.05, "ref_vel_st={}", r40_21[38]);

        // Unvoiced ref frame 30 has exact zeros in [34..40].
        let r40_30 = &w40.data[30 * 40..(30 + 1) * 40];
        assert!(r40_30[34..40].iter().all(|&v| v == 0.0));
    }

    #[test]
    fn voxtune_v2_64dim_features_dual_chroma_and_no_double_sibilant() {
        let sr = 48_000_u32;
        let hop = 480_usize;
        let n_frames = 120_usize;
        let n_samples = n_frames * hop;

        let sharp_fac = 2.0_f64.powf(15.0 / 1200.0);
        let bgm: Vec<f32> = (0..n_samples)
            .map(|i| {
                let t = i as f64 / f64::from(sr);
                (0.5 * (TAU * 65.4064 * sharp_fac * t).sin()
                    + 0.4 * (TAU * 329.6276 * sharp_fac * t).sin()
                    + 0.4 * (TAU * 391.9954 * sharp_fac * t).sin()) as f32
            })
            .collect();
        let vocal: Vec<f32> = (0..n_samples)
            .map(|i| {
                let t = i as f64 / f64::from(sr);
                (0.30 * (TAU * f64::from(midi_to_hz(60.25)) * t).sin()) as f32
            })
            .collect();

        let frames: Vec<PitchFrame> = (0..n_frames)
            .map(|t| PitchFrame {
                time_ms: t as f64 * 10.0,
                frequency_hz: midi_to_hz(60.25),
                confidence: 0.92,
            })
            .collect();
        let aux: Vec<FcpeFrameAux> = vec![
            FcpeFrameAux {
                soft_frequency_hz: midi_to_hz(60.25),
                raw_peak_prob: 0.85,
                entropy_norm: 0.14,
                octave_alt_ratio: 0.05,
            };
            n_frames
        ];
        let ref_frames: Vec<Option<(f32, f32)>> = vec![Some((midi_to_hz(60.0), 0.88)); n_frames];
        let ref_aux: Vec<Option<FcpeFrameAux>> = vec![
            Some(FcpeFrameAux {
                soft_frequency_hz: midi_to_hz(60.0),
                raw_peak_prob: 0.88,
                entropy_norm: 0.12,
                octave_alt_ratio: 0.0,
            });
            n_frames
        ];

        let w64 = extract_voxtune_feature_windows_v2(
            &frames,
            Some(&aux),
            &vocal,
            sr,
            hop,
            Some(&bgm),
            &[],
            false,
            &ref_frames,
            Some(&ref_aux),
            Some(&vocal),
            VOXTUNE_V2_FEATURE_DIM,
            VOXTUNE_V2_WINDOW_FRAMES,
            VOXTUNE_V2_OVERLAP_FRAMES,
        );
        assert_eq!(w64.feature_dim, 64);
        assert_eq!(w64.window_count, 1);
        assert_eq!(w64.data.len(), VOXTUNE_V2_WINDOW_FRAMES * 64);

        let r = &w64.data[60 * 64..61 * 64];
        assert!(r[2] > 0.80, "voiced_soft={}", r[2]);
        assert!((r[4] - 0.14).abs() < 1e-5);
        assert!((r[5] - 0.05).abs() < 1e-5);
        // Bass chroma [14..26] peaks at C (pc=0); harmonicity > 0.55; tuning offset ~ +0.30 (+15c)
        let bass_pk = (0..12)
            .max_by(|&a, &b| r[14 + a].total_cmp(&r[14 + b]))
            .unwrap();
        assert_eq!(bass_pk, 0);
        assert!(r[52] > 0.55, "harmonicity={}", r[52]);
        assert!((0.15..=0.45).contains(&r[53]), "tuning={}", r[53]);
        assert!(r[58] > 0.80 && (r[59] - 0.12).abs() < 1e-5);

        // Verify double sibilant attenuation fix: bright vowel (sib=0.35) is NOT attenuated again!
        let sib_bright = vec![0.35_f32; n_frames];
        let delta = vec![-25.0_f32; n_frames];
        let center = vec![-25.0_f32; n_frames];
        let curve = build_voxtune_pitch_curve_v2(&frames, &[], &delta, &center, 1.0, 0.5, &sib_bright);
        let applied_cents = 1200.0 * curve.base.ratios[60].log2();
        assert!(
            (applied_cents - (-25.0)).abs() < 0.5,
            "Neural delta should not be double-attenuated on bright vowels: got {applied_cents}c"
        );

        // Verify 4000/800 multi-window Hann stitching
        let total_long = 7_500_usize;
        let starts = compute_voxtune_window_starts_with_geom(
            total_long,
            VOXTUNE_V2_WINDOW_FRAMES,
            VOXTUNE_V2_OVERLAP_FRAMES,
        );
        assert_eq!(starts, vec![0, 3_200, 3_500]);
        let d_flat = vec![18.0_f32; starts.len() * VOXTUNE_V2_WINDOW_FRAMES];
        let b_flat = vec![0.1_f32; starts.len() * VOXTUNE_V2_WINDOW_FRAMES];
        let c_flat = vec![18.0_f32; starts.len() * VOXTUNE_V2_WINDOW_FRAMES];
        let stitched = stitch_voxtune_windows_with_geom(
            starts.len(),
            VOXTUNE_V2_WINDOW_FRAMES,
            VOXTUNE_V2_OVERLAP_FRAMES,
            total_long,
            &d_flat,
            &b_flat,
            &c_flat,
        )
        .expect("v2 stitch succeeds");
        assert_eq!(stitched.delta_cents.len(), total_long);
        assert!((stitched.delta_cents[3_400] - 18.0).abs() < 1e-3);
    }
}
