//! Pure-Rust FCPE (`CNChTu/FCPE`, MIT) 16 kHz / 100 Hz Log-Mel feature extractor and
//! `local_argmax` probability-to-F0 decoder.

use std::f64::consts::TAU;

use crate::domain::PitchFrame;

use super::fft::Radix2Fft;

/// Target sample rate expected by FCPE's Log-Mel front-end.
pub const FCPE_SAMPLE_RATE_HZ: u32 = 16_000;
/// STFT FFT size at 16 kHz.
pub const FCPE_N_FFT: usize = 1024;
/// STFT hop size at 16 kHz (`10.0 ms`, matching `hop = 480` at `48 kHz`).
pub const FCPE_HOP_SIZE: usize = 160;
/// Number of Slaney-normalized Mel filterbank channels (`0..8000 Hz`).
pub const FCPE_MEL_BINS: usize = 128;
/// Number of FCPE output pitch-probability bins.
pub const FCPE_OUT_BINS: usize = 360;
/// Fixed window length expected by exported CoreAI / ONNX FCPE graphs (`10.0 s`).
pub const FCPE_WINDOW_FRAMES: usize = 1000;
/// Overlap between adjacent FCPE inference windows (`1.0 s`).
pub const FCPE_OVERLAP_FRAMES: usize = 100;
/// Stride between adjacent FCPE inference windows (`9.0 s`).
pub const FCPE_STRIDE_FRAMES: usize = FCPE_WINDOW_FRAMES - FCPE_OVERLAP_FRAMES;
/// Minimum FCPE pitch bin frequency (Hz).
pub const FCPE_F0_MIN_HZ: f64 = 32.7;
/// Maximum FCPE pitch bin frequency (Hz).
pub const FCPE_F0_MAX_HZ: f64 = 1975.5;
/// Default FCPE voicing threshold on max bin probability.
pub const FCPE_VOICED_THRESHOLD: f32 = 0.006;
/// Soft FCPE floor preserving phrase-tail pitch contour for VoxTune v2.0.
pub const FCPE_SOFT_FLOOR: f32 = 0.0015;

/// Per-frame 360-bin FCPE posterior summary retained for VoxTune v2.0 (`64`-dim features).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FcpeFrameAux {
    /// Continuous 9-bin `local_argmax` frequency valid down to `FCPE_SOFT_FLOOR` (`0.0015`).
    pub soft_frequency_hz: f32,
    /// Uncalibrated raw FCPE peak bin probability in `[0, 1]`.
    pub raw_peak_prob: f32,
    /// Normalized 360-bin Shannon entropy `-sum(q * ln(q)) / ln(360)` in `[0, 1]`.
    pub entropy_norm: f32,
    /// Signed octave contender ratio `(p(+61) - p(-61)) / (p_main + 1e-6)` in `[-1, 1]`.
    pub octave_alt_ratio: f32,
}

impl Default for FcpeFrameAux {
    fn default() -> Self {
        Self {
            soft_frequency_hz: 0.0,
            raw_peak_prob: 0.0,
            entropy_norm: 1.0,
            octave_alt_ratio: 0.0,
        }
    }
}

const FCPE_SPEC_BINS: usize = FCPE_N_FFT / 2 + 1;
const FCPE_CLIP_VAL: f32 = 1e-5;
const FCPE_PAD_SIDE: usize = (FCPE_N_FFT - FCPE_HOP_SIZE) / 2; // 432
const DECIM_HALF_TAPS: usize = 31;
const DECIM_TAPS: usize = 2 * DECIM_HALF_TAPS + 1;
const DECIM_CUTOFF_HZ: f64 = 7_500.0;

/// Extracted overlapping FCPE Mel windows ready for external CoreAI / ONNX inference.
#[derive(Debug, Clone, PartialEq)]
pub struct FcpeMelWindows {
    /// Number of `[FCPE_WINDOW_FRAMES, FCPE_MEL_BINS]` windows.
    pub window_count: usize,
    /// Total 100 Hz frames corresponding to the input audio length.
    pub total_frames: usize,
    /// Flattened `[window_count, FCPE_WINDOW_FRAMES, FCPE_MEL_BINS]` tensor in row-major order.
    pub data: Vec<f32>,
}

/// Converts mono PCM at `sample_rate_hz` into overlapping `[W, 1000, 128]` Log-Mel windows
/// matching `torchfcpe`'s `Wav2MelModule` (`sr=16000, n_fft=1024, hop=160, n_mels=128, norm='slaney'`).
pub fn extract_fcpe_mel_windows(
    mono: &[f32],
    sample_rate_hz: u32,
    target_frames: usize,
) -> FcpeMelWindows {
    if mono.is_empty() || sample_rate_hz == 0 || target_frames == 0 {
        return FcpeMelWindows {
            window_count: 0,
            total_frames: 0,
            data: Vec::new(),
        };
    }

    let y_16k = resample_to_16k(mono, sample_rate_hz);
    if y_16k.is_empty() {
        return FcpeMelWindows {
            window_count: 0,
            total_frames: 0,
            data: Vec::new(),
        };
    }

    // Match torchfcpe MelModule reflect padding (center = false).
    let pad_left = FCPE_PAD_SIDE;
    let pad_right = FCPE_PAD_SIDE.max(FCPE_N_FFT.saturating_sub(y_16k.len() + pad_left));
    let use_reflect = y_16k.len() > 1 && pad_right < y_16k.len() && pad_left < y_16k.len();
    let padded_len = pad_left + y_16k.len() + pad_right;
    let mut padded = vec![0.0_f32; padded_len];
    if use_reflect {
        for i in 0..pad_left {
            padded[i] = y_16k[pad_left - i];
        }
        padded[pad_left..(pad_left + y_16k.len())].copy_from_slice(&y_16k);
        for i in 0..pad_right {
            padded[pad_left + y_16k.len() + i] = y_16k[y_16k.len() - 2 - i];
        }
    } else {
        padded[pad_left..(pad_left + y_16k.len())].copy_from_slice(&y_16k);
    }

    let raw_frames = if padded_len >= FCPE_N_FFT {
        (padded_len - FCPE_N_FFT) / FCPE_HOP_SIZE + 1
    } else {
        1
    };

    // Periodic Hann window matching `torch.hann_window(1024)`.
    let window: Vec<f32> = (0..FCPE_N_FFT)
        .map(|n| (0.5 * (1.0 - (TAU * n as f64 / FCPE_N_FFT as f64).cos())) as f32)
        .collect();
    let mel_basis = build_slaney_mel_basis(
        FCPE_SAMPLE_RATE_HZ as f64,
        FCPE_N_FFT,
        FCPE_MEL_BINS,
        0.0,
        8_000.0,
    );
    let fft = Radix2Fft::new(FCPE_N_FFT);
    let mut re = vec![0.0_f32; FCPE_N_FFT];
    let mut im = vec![0.0_f32; FCPE_N_FFT];
    let mut mag = vec![0.0_f32; FCPE_SPEC_BINS];

    let mut mel_frames = vec![0.0_f32; raw_frames * FCPE_MEL_BINS];
    for t in 0..raw_frames {
        let start = t * FCPE_HOP_SIZE;
        for i in 0..FCPE_N_FFT {
            let s = padded.get(start + i).copied().unwrap_or(0.0);
            re[i] = s * window[i];
            im[i] = 0.0;
        }
        fft.forward_f32(&mut re, &mut im);
        for k in 0..FCPE_SPEC_BINS {
            let p = re[k] * re[k] + im[k] * im[k] + 1e-9;
            mag[k] = if p.is_finite() { p.sqrt() } else { 0.0 };
        }
        let dst = &mut mel_frames[t * FCPE_MEL_BINS..(t + 1) * FCPE_MEL_BINS];
        for (m, filter) in mel_basis.iter().enumerate() {
            let mut acc = 0.0_f32;
            for &(bin, w) in filter {
                acc += mag[bin] * w;
            }
            dst[m] = acc.max(FCPE_CLIP_VAL).ln();
        }
    }

    // Align frame count to `target_frames` (repeat last frame if short, truncate if long).
    let mut aligned = vec![0.0_f32; target_frames * FCPE_MEL_BINS];
    let copy_frames = raw_frames.min(target_frames);
    aligned[..(copy_frames * FCPE_MEL_BINS)]
        .copy_from_slice(&mel_frames[..(copy_frames * FCPE_MEL_BINS)]);
    if target_frames > raw_frames {
        let last_src = &mel_frames[(raw_frames - 1) * FCPE_MEL_BINS..raw_frames * FCPE_MEL_BINS];
        for t in raw_frames..target_frames {
            aligned[t * FCPE_MEL_BINS..(t + 1) * FCPE_MEL_BINS].copy_from_slice(last_src);
        }
    }

    let window_count = if target_frames <= FCPE_WINDOW_FRAMES {
        1
    } else {
        (target_frames - FCPE_OVERLAP_FRAMES).div_ceil(FCPE_STRIDE_FRAMES)
    };
    let mut data = vec![0.0_f32; window_count * FCPE_WINDOW_FRAMES * FCPE_MEL_BINS];
    let log_floor = FCPE_CLIP_VAL.ln();
    data.fill(log_floor);
    for w in 0..window_count {
        let src_start = w * FCPE_STRIDE_FRAMES;
        let valid = target_frames
            .saturating_sub(src_start)
            .min(FCPE_WINDOW_FRAMES);
        let src_off = src_start * FCPE_MEL_BINS;
        let dst_off = w * FCPE_WINDOW_FRAMES * FCPE_MEL_BINS;
        data[dst_off..dst_off + valid * FCPE_MEL_BINS]
            .copy_from_slice(&aligned[src_off..src_off + valid * FCPE_MEL_BINS]);
    }

    FcpeMelWindows {
        window_count,
        total_frames: target_frames,
        data,
    }
}

/// Decodes overlapping `[window_count, FCPE_WINDOW_FRAMES, FCPE_OUT_BINS]` FCPE probabilities
/// into `total_frames` [`PitchFrame`] entries using raised-cosine overlap stitching and
/// `torchfcpe`'s 9-bin `local_argmax` cent decoder.
pub fn decode_fcpe_windows(
    probs_flat: &[f32],
    window_count: usize,
    total_frames: usize,
    hop_ms: f64,
    threshold: f32,
) -> Option<Vec<PitchFrame>> {
    decode_fcpe_windows_with_aux(probs_flat, window_count, total_frames, hop_ms, threshold)
        .map(|(frames, _)| frames)
}

/// Decodes overlapping `[window_count, FCPE_WINDOW_FRAMES, FCPE_OUT_BINS]` FCPE probabilities
/// into `(Vec<PitchFrame>, Vec<FcpeFrameAux>)`, preserving calibrated legacy `PitchFrame` outputs
/// alongside VoxTune v2.0 360-bin posterior uncertainty (`entropy_norm`, `octave_alt_ratio`, and
/// soft phrase-tail pitch down to `FCPE_SOFT_FLOOR = 0.0015`).
pub fn decode_fcpe_windows_with_aux(
    probs_flat: &[f32],
    window_count: usize,
    total_frames: usize,
    hop_ms: f64,
    threshold: f32,
) -> Option<(Vec<PitchFrame>, Vec<FcpeFrameAux>)> {
    let expected = window_count
        .checked_mul(FCPE_WINDOW_FRAMES)?
        .checked_mul(FCPE_OUT_BINS)?;
    if window_count == 0 || total_frames == 0 || probs_flat.len() != expected {
        return None;
    }
    let eff_hop_ms = if hop_ms.is_finite() && hop_ms > 0.0 {
        hop_ms
    } else {
        10.0
    };
    let eff_thresh = if threshold.is_finite() {
        threshold.clamp(1e-4, 0.99)
    } else {
        FCPE_VOICED_THRESHOLD
    };
    let eff_soft_floor = FCPE_SOFT_FLOOR.min(eff_thresh);

    // Stitch overlapping probability frames with raised-cosine crossfade ramps.
    let mut stitched = vec![0.0_f32; total_frames * FCPE_OUT_BINS];
    let mut weight_sum = vec![0.0_f32; total_frames];
    let ramp: Vec<f32> = (0..FCPE_OVERLAP_FRAMES)
        .map(|i| {
            let phase = (i as f64 + 0.5) / FCPE_OVERLAP_FRAMES as f64;
            (0.5 * (1.0 - (std::f64::consts::PI * phase).cos())) as f32
        })
        .collect();

    for w in 0..window_count {
        let base_t = w * FCPE_STRIDE_FRAMES;
        let valid = total_frames.saturating_sub(base_t).min(FCPE_WINDOW_FRAMES);
        let has_prev = w > 0;
        let has_next = w + 1 < window_count;
        let w_off = w * FCPE_WINDOW_FRAMES * FCPE_OUT_BINS;

        for lt in 0..valid {
            let gt = base_t + lt;
            let mut weight = 1.0_f32;
            if has_prev && lt < FCPE_OVERLAP_FRAMES {
                weight = weight.min(ramp[lt]);
            }
            if has_next && lt >= FCPE_STRIDE_FRAMES {
                let tail = FCPE_WINDOW_FRAMES - 1 - lt;
                if tail < FCPE_OVERLAP_FRAMES {
                    weight = weight.min(ramp[tail]);
                }
            }
            weight_sum[gt] += weight;
            let src = &probs_flat[w_off + lt * FCPE_OUT_BINS..w_off + (lt + 1) * FCPE_OUT_BINS];
            let dst = &mut stitched[gt * FCPE_OUT_BINS..(gt + 1) * FCPE_OUT_BINS];
            for (d, &s) in dst.iter_mut().zip(src.iter()) {
                let clean = if s.is_finite() {
                    s.clamp(0.0, 1.0)
                } else {
                    0.0
                };
                *d += clean * weight;
            }
        }
    }

    let cent_min = 1200.0 * (FCPE_F0_MIN_HZ / 10.0).log2();
    let cent_max = 1200.0 * (FCPE_F0_MAX_HZ / 10.0).log2();
    let cent_step = (cent_max - cent_min) / (FCPE_OUT_BINS - 1) as f64;
    let mut cent_table = [0.0_f64; FCPE_OUT_BINS];
    for (i, slot) in cent_table.iter_mut().enumerate() {
        *slot = cent_min + cent_step * i as f64;
    }
    let ln_bins = (FCPE_OUT_BINS as f64).ln();

    let mut frames = Vec::with_capacity(total_frames);
    let mut aux_vec = Vec::with_capacity(total_frames);
    for t in 0..total_frames {
        let inv_w = if weight_sum[t] > 1e-6 {
            1.0 / weight_sum[t]
        } else {
            0.0
        };
        let row = &stitched[t * FCPE_OUT_BINS..(t + 1) * FCPE_OUT_BINS];
        let mut max_idx = 0_usize;
        let mut max_prob = 0.0_f32;
        let mut prob_sum = 0.0_f64;
        for (i, &v) in row.iter().enumerate() {
            let p = (v * inv_w).clamp(0.0, 1.0);
            prob_sum += f64::from(p);
            if p > max_prob {
                max_prob = p;
                max_idx = i;
            }
        }

        // Normalized Shannon entropy over 360 pitch bins matching `decode_fcpe_probs_v2`
        let entropy_norm = if prob_sum > 1e-4 {
            let mut h = 0.0_f64;
            for &v in row {
                let p = f64::from((v * inv_w).clamp(0.0, 1.0));
                let q = p / prob_sum;
                h -= q * q.max(1e-12).ln();
            }
            (h / ln_bins).clamp(0.0, 1.0) as f32
        } else {
            1.0
        };

        // Octave contender ratio (+/-61 bins ~= +/-1200 cents in 360-bin FCPE grid)
        let sample_max_window = |center: isize, half_w: isize| -> f32 {
            let mut best = 0.0_f32;
            for delta in -half_w..=half_w {
                let idx = center + delta;
                if idx >= 0 && (idx as usize) < FCPE_OUT_BINS {
                    let p = (row[idx as usize] * inv_w).clamp(0.0, 1.0);
                    if p > best {
                        best = p;
                    }
                }
            }
            best
        };
        let p_main = sample_max_window(max_idx as isize, 2);
        let p_up = sample_max_window(max_idx as isize + 61, 3);
        let p_dn = sample_max_window(max_idx as isize - 61, 3);
        let octave_alt_ratio = if p_main > 1e-4 {
            ((p_up - p_dn) / (p_main + 1e-6)).clamp(-1.0, 1.0)
        } else {
            0.0
        };

        let decoded_hz = if max_prob > eff_soft_floor {
            let mut num = 0.0_f64;
            let mut den = 0.0_f64;
            for delta in -4_isize..=4_isize {
                let idx =
                    (max_idx as isize + delta).clamp(0, (FCPE_OUT_BINS - 1) as isize) as usize;
                let p = f64::from((row[idx] * inv_w).clamp(0.0, 1.0));
                num += cent_table[idx] * p;
                den += p;
            }
            if den > 1e-12 {
                let cents = num / den;
                let hz = (10.0 * 2.0_f64.powf(cents / 1200.0)) as f32;
                if hz.is_finite() && hz > 0.0 { hz } else { 0.0 }
            } else {
                0.0
            }
        } else {
            0.0
        };

        aux_vec.push(FcpeFrameAux {
            soft_frequency_hz: if (55.0..=1760.0).contains(&decoded_hz) {
                decoded_hz
            } else {
                0.0
            },
            raw_peak_prob: max_prob.clamp(0.0, 1.0),
            entropy_norm,
            octave_alt_ratio,
        });

        if max_prob > eff_thresh && decoded_hz > 0.0 {
            // Map FCPE's calibrated threshold (0.006..1.0) into singee-pitch's voiced
            // confidence scale ([0.52, 1.0], above `is_voiced` >= 0.45 and ref >= 0.50).
            let norm = ((max_prob - eff_thresh) / (1.0 - eff_thresh)).clamp(0.0, 1.0);
            let conf = (0.52 + 0.48 * norm.sqrt()).clamp(0.52, 1.0);
            frames.push(PitchFrame {
                time_ms: t as f64 * eff_hop_ms,
                frequency_hz: decoded_hz,
                confidence: conf,
            });
        } else {
            frames.push(PitchFrame {
                time_ms: t as f64 * eff_hop_ms,
                frequency_hz: 0.0,
                confidence: 0.0,
            });
        }
    }

    Some((frames, aux_vec))
}

/// Sparse Slaney-normalized Mel filterbank matching `librosa.filters.mel(..., htk=False, norm='slaney')`.
fn build_slaney_mel_basis(
    sr: f64,
    n_fft: usize,
    n_mels: usize,
    fmin: f64,
    fmax: f64,
) -> Vec<Vec<(usize, f32)>> {
    let f_sp = 200.0 / 3.0;
    let min_log_hz = 1000.0;
    let min_log_mel = min_log_hz / f_sp;
    let logstep = (6.4_f64).ln() / 27.0;

    let hz_to_mel = |f: f64| -> f64 {
        if f >= min_log_hz {
            min_log_mel + (f / min_log_hz).ln() / logstep
        } else {
            f / f_sp
        }
    };
    let mel_to_hz = |m: f64| -> f64 {
        if m >= min_log_mel {
            min_log_hz * (logstep * (m - min_log_mel)).exp()
        } else {
            f_sp * m
        }
    };

    let mel_min = hz_to_mel(fmin);
    let mel_max = hz_to_mel(fmax);
    let mut mel_f = Vec::with_capacity(n_mels + 2);
    for i in 0..(n_mels + 2) {
        let m = mel_min + (mel_max - mel_min) * (i as f64) / ((n_mels + 1) as f64);
        mel_f.push(mel_to_hz(m));
    }

    let n_bins = n_fft / 2 + 1;
    let mut filters = Vec::with_capacity(n_mels);
    for i in 0..n_mels {
        let f_lo = mel_f[i];
        let f_mid = mel_f[i + 1];
        let f_hi = mel_f[i + 2];
        let d_lo = (f_mid - f_lo).max(1e-12);
        let d_hi = (f_hi - f_mid).max(1e-12);
        let enorm = 2.0 / (f_hi - f_lo).max(1e-12);

        let mut sparse = Vec::new();
        for k in 0..n_bins {
            let f = (k as f64) * (sr / n_fft as f64);
            let lower = (f - f_lo) / d_lo;
            let upper = (f_hi - f) / d_hi;
            let w = lower.min(upper).max(0.0) * enorm;
            if w > 0.0 {
                sparse.push((k, w as f32));
            }
        }
        filters.push(sparse);
    }
    filters
}

/// Resamples mono audio from `sample_rate_hz` to `16_000 Hz`.
/// Uses a zero-phase 63-tap Blackman-sinc lowpass + `3:1` decimation for `48_000 Hz`.
fn resample_to_16k(mono: &[f32], sample_rate_hz: u32) -> Vec<f32> {
    if sample_rate_hz == FCPE_SAMPLE_RATE_HZ {
        return mono
            .iter()
            .map(|&s| {
                if s.is_finite() {
                    s.clamp(-1.0, 1.0)
                } else {
                    0.0
                }
            })
            .collect();
    }
    if sample_rate_hz == 48_000 {
        let mut kernel = [0.0_f32; DECIM_TAPS];
        let fc = 2.0 * DECIM_CUTOFF_HZ / 48_000.0;
        let mut sum = 0.0_f64;
        for (m, slot) in kernel.iter_mut().enumerate() {
            let k = m as isize - DECIM_HALF_TAPS as isize;
            let sinc = if k == 0 {
                fc
            } else {
                let kf = k as f64;
                (std::f64::consts::PI * fc * kf).sin() / (std::f64::consts::PI * kf)
            };
            let phase = TAU * m as f64 / (DECIM_TAPS - 1) as f64;
            let win = 0.42 - 0.5 * phase.cos() + 0.08 * (2.0 * phase).cos();
            let v = sinc * win;
            *slot = v as f32;
            sum += v;
        }
        let inv = if sum.abs() > 1e-12 {
            (1.0 / sum) as f32
        } else {
            1.0
        };
        for slot in &mut kernel {
            *slot *= inv;
        }

        let out_len = mono.len().div_ceil(3);
        let mut out = Vec::with_capacity(out_len);
        let last = (mono.len() - 1) as isize;
        for i in 0..out_len {
            let center = (i * 3) as isize;
            let mut acc = 0.0_f32;
            for (m, &h) in kernel.iter().enumerate() {
                let idx = (center + m as isize - DECIM_HALF_TAPS as isize).clamp(0, last) as usize;
                let s = mono[idx];
                acc += h * if s.is_finite() { s } else { 0.0 };
            }
            out.push(acc.clamp(-1.0, 1.0));
        }
        return out;
    }

    // General linear resampler fallback for non-48k/non-16k inputs.
    let ratio = f64::from(sample_rate_hz) / f64::from(FCPE_SAMPLE_RATE_HZ);
    let out_len = ((mono.len() as f64) / ratio).round().max(1.0) as usize;
    let last = mono.len() - 1;
    let mut out = Vec::with_capacity(out_len);
    for i in 0..out_len {
        let pos = (i as f64 * ratio).clamp(0.0, last as f64);
        let i0 = pos.floor() as usize;
        let i1 = (i0 + 1).min(last);
        let frac = (pos - i0 as f64) as f32;
        let s0 = if mono[i0].is_finite() { mono[i0] } else { 0.0 };
        let s1 = if mono[i1].is_finite() { mono[i1] } else { 0.0 };
        out.push((s0 + frac * (s1 - s0)).clamp(-1.0, 1.0));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fcpe_mel_windows_shape_and_slaney_invariants() {
        // 11.0 s @ 48 kHz -> 1100 frames -> 2 overlapping [1000, 128] windows.
        let sr = 48_000_u32;
        let n = (sr as usize) * 11;
        let mut mono = vec![0.0_f32; n];
        for (i, slot) in mono.iter_mut().enumerate() {
            *slot = 0.25 * (TAU * 440.0 * i as f64 / f64::from(sr)).sin() as f32;
        }
        let target_frames = n.div_ceil(480);
        let wins = extract_fcpe_mel_windows(&mono, sr, target_frames);
        assert_eq!(wins.total_frames, 1100);
        assert_eq!(wins.window_count, 2);
        assert_eq!(wins.data.len(), 2 * FCPE_WINDOW_FRAMES * FCPE_MEL_BINS);
        assert!(wins.data.iter().all(|v| v.is_finite()));
        let basis = build_slaney_mel_basis(16_000.0, 1024, 128, 0.0, 8_000.0);
        assert_eq!(basis.len(), 128);
        assert!(basis.iter().all(|row| !row.is_empty()));
    }

    #[test]
    fn fcpe_decode_local_argmax_and_overlap_stitching() {
        let target_hz = 440.0_f64;
        let target_cent = 1200.0 * (target_hz / 10.0).log2();
        let cent_min = 1200.0 * (FCPE_F0_MIN_HZ / 10.0).log2();
        let cent_max = 1200.0 * (FCPE_F0_MAX_HZ / 10.0).log2();
        let cent_step = (cent_max - cent_min) / (FCPE_OUT_BINS - 1) as f64;

        let total_frames = 1100_usize;
        let window_count = 2_usize;
        let mut probs = vec![0.0_f32; window_count * FCPE_WINDOW_FRAMES * FCPE_OUT_BINS];
        for w in 0..window_count {
            let base = w * FCPE_WINDOW_FRAMES * FCPE_OUT_BINS;
            for lt in 0..FCPE_WINDOW_FRAMES {
                let row = &mut probs[base + lt * FCPE_OUT_BINS..base + (lt + 1) * FCPE_OUT_BINS];
                for (i, slot) in row.iter_mut().enumerate() {
                    let c = cent_min + cent_step * i as f64;
                    *slot = (-((c - target_cent).powi(2)) / 1250.0).exp() as f32;
                }
            }
        }
        // Make frames 1050..1100 silent (unvoiced).
        for lt in 150..200 {
            let base = FCPE_WINDOW_FRAMES * FCPE_OUT_BINS + lt * FCPE_OUT_BINS;
            probs[base..base + FCPE_OUT_BINS].fill(0.001);
        }

        let frames = decode_fcpe_windows(
            &probs,
            window_count,
            total_frames,
            10.0,
            FCPE_VOICED_THRESHOLD,
        )
        .expect("decode succeeds");
        assert_eq!(frames.len(), total_frames);
        for &idx in &[10_usize, 500, 925, 950, 980, 1020] {
            let hz = f64::from(frames[idx].frequency_hz);
            let cents_err = (1200.0 * (hz / target_hz).log2()).abs();
            assert!(
                cents_err < 0.5,
                "frame {idx}: decoded {hz:.3} Hz (err {cents_err:.3} cents)"
            );
            assert!(frames[idx].confidence >= 0.90);
        }
        for frame in &frames[1050..1100] {
            assert_eq!(frame.frequency_hz, 0.0);
            assert_eq!(frame.confidence, 0.0);
        }
    }
}
