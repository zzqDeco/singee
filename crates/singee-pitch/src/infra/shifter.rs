//! Zero-latency-aligned formant-preserving phase-vocoder pitch shifter.

use std::f32::consts::TAU as TAU_F32;
use std::f64::consts::TAU as TAU_F64;

use super::fft::Radix2Fft;

const FFT_SIZE: usize = 2048;
const HALF_FFT: usize = FFT_SIZE / 2;
const HOP_SIZE: usize = 256;
const BINS: usize = FFT_SIZE / 2 + 1;

const FAST_SKIP_EPS: f32 = 1e-4;
const FAST_SKIP_NEIGHBORS: usize = 2;
const BYPASS_LOW_DEV: f32 = 0.00116;
const BYPASS_HIGH_DEV: f32 = 0.0020;
const BYPASS_SMOOTH_SEC: f64 = 0.012;
const DEFAULT_F0_HZ: f32 = 200.0;
const LOG_MAG_FLOOR: f32 = 1e-7;
const MIN_RATIO: f32 = 0.5;
const MAX_RATIO: f32 = 2.0;

/// Offline formant-preserving mono pitch shifter using centered `2048`-point Hann STFT
/// (`hop = 256`), dual-pass log-spectral envelope preservation, Laroche-Dolson peak-picked
/// Voronoi identity phase locking, and smooth dry/wet bypass.
#[derive(Debug, Clone)]
pub struct FormantPreservingPitchShifter {
    fft: Radix2Fft,
    window: Vec<f32>,
    omega: Vec<f32>,
}

impl Default for FormantPreservingPitchShifter {
    fn default() -> Self {
        Self::new()
    }
}

impl FormantPreservingPitchShifter {
    /// Creates a new shifter with periodic Hann `2048` window, `hop = 256`, and precomputed FFT.
    pub fn new() -> Self {
        let window = (0..FFT_SIZE)
            .map(|n| (0.5 * (1.0 - (TAU_F64 * n as f64 / FFT_SIZE as f64).cos())) as f32)
            .collect();
        let omega = (0..BINS)
            .map(|k| (TAU_F64 * k as f64 / FFT_SIZE as f64) as f32)
            .collect();
        Self {
            fft: Radix2Fft::new(FFT_SIZE),
            window,
            omega,
        }
    }

    /// Shifts a mono audio buffer according to per-analysis-frame pitch ratios and F0 estimates,
    /// returning a buffer of exact length `input.len()` with zero latency relative to `input`.
    pub fn shift_mono(
        &self,
        input: &[f32],
        sample_rate_hz: u32,
        frame_f0_hz: &[f32],
        frame_ratios: &[f32],
        analysis_hop_samples: usize,
    ) -> Vec<f32> {
        let n = input.len();
        if n == 0 {
            return Vec::new();
        }

        let dry: Vec<f32> = input
            .iter()
            .map(|&s| if s.is_finite() { s } else { 0.0 })
            .collect();

        if sample_rate_hz == 0 || frame_ratios.is_empty() || analysis_hop_samples == 0 {
            return dry;
        }

        let num_frames = (n + HALF_FFT).div_ceil(HOP_SIZE);
        let synth_ratios: Vec<f32> = (0..num_frames)
            .map(|f| sample_ratio_at(f * HOP_SIZE, frame_ratios, analysis_hop_samples))
            .collect();
        let synth_f0: Vec<f32> = (0..num_frames)
            .map(|f| sample_f0_at(f * HOP_SIZE, frame_f0_hz, analysis_hop_samples))
            .collect();

        let mut wet = vec![0.0_f32; n];
        let mut win_sq_sum = vec![0.0_f32; n];

        let mut re = vec![0.0_f32; FFT_SIZE];
        let mut im = vec![0.0_f32; FFT_SIZE];
        let mut mag = vec![0.0_f32; BINS];
        let mut phase = vec![0.0_f32; BINS];
        let mut prev_phase = vec![0.0_f32; BINS];
        let mut prev_synth_phase = vec![0.0_f32; BINS];
        let mut inst_freq = vec![0.0_f32; BINS];
        let mut log_mag = vec![0.0_f32; BINS];
        let mut env_tmp = vec![0.0_f32; BINS];
        let mut log_env = vec![0.0_f32; BINS];
        let mut env = vec![0.0_f32; BINS];
        let mut fine = vec![0.0_f32; BINS];
        let mut out_mag = vec![0.0_f32; BINS];
        let mut out_phase = vec![0.0_f32; BINS];
        let mut prefix = vec![0.0_f64; BINS + 1];
        let mut peaks: Vec<usize> = Vec::with_capacity(BINS / 4);

        let mut prev_valid = false;
        let mut last_valid_f0 = DEFAULT_F0_HZ;
        let hop_f32 = HOP_SIZE as f32;
        let sr_f32 = sample_rate_hz as f32;

        for f in 0..num_frames {
            let center = f * HOP_SIZE;
            let lo_f = f.saturating_sub(FAST_SKIP_NEIGHBORS);
            let hi_f = (f + FAST_SKIP_NEIGHBORS).min(num_frames - 1);
            let can_skip = (lo_f..=hi_f).all(|idx| (synth_ratios[idx] - 1.0).abs() < FAST_SKIP_EPS);

            if can_skip {
                for (m, &w) in self.window.iter().enumerate() {
                    let idx = center as isize - HALF_FFT as isize + m as isize;
                    if idx >= 0 && (idx as usize) < n {
                        let i = idx as usize;
                        let w2 = w * w;
                        wet[i] += dry[i] * w2;
                        win_sq_sum[i] += w2;
                    }
                }
                prev_valid = false;
                continue;
            }

            let ratio = synth_ratios[f];
            let f0 = synth_f0[f];
            let f0_eff = if f0 > 0.0 {
                last_valid_f0 = f0;
                f0
            } else {
                last_valid_f0
            };

            let start_isize = center as isize - HALF_FFT as isize;
            for m in 0..FFT_SIZE {
                let idx = start_isize + m as isize;
                let s = if idx >= 0 && (idx as usize) < n {
                    dry[idx as usize]
                } else {
                    0.0
                };
                re[m] = s * self.window[m];
                im[m] = 0.0;
            }

            self.fft.forward_f32(&mut re, &mut im);

            for k in 0..BINS {
                let rk = re[k];
                let ik = im[k];
                let mk = rk.hypot(ik);
                mag[k] = if mk.is_finite() { mk } else { 0.0 };
                phase[k] = if rk.is_finite() && ik.is_finite() {
                    ik.atan2(rk)
                } else {
                    0.0
                };
                if prev_valid {
                    let delta = principal_arg(phase[k] - prev_phase[k] - self.omega[k] * hop_f32);
                    inst_freq[k] = self.omega[k] + delta / hop_f32;
                } else {
                    inst_freq[k] = self.omega[k];
                }
                log_mag[k] = (mag[k] + LOG_MAG_FLOOR).ln();
            }

            // Dual-pass symmetric prefix-sum moving average for formant envelope.
            let win_bins = (1.25 * f0_eff * FFT_SIZE as f32 / sr_f32)
                .round()
                .clamp(14.0, 64.0) as usize;
            let radius = (win_bins / 2).max(1);
            box_smooth_symmetric(&log_mag, radius, &mut prefix, &mut env_tmp);
            box_smooth_symmetric(&env_tmp, radius, &mut prefix, &mut log_env);

            for k in 0..BINS {
                let e = log_env[k].exp().max(LOG_MAG_FLOOR);
                env[k] = if e.is_finite() { e } else { LOG_MAG_FLOOR };
                fine[k] = mag[k] / env[k];
            }

            // Warp spectral fine structure onto the unshifted formant envelope.
            let inv_ratio = 1.0 / ratio;
            for (k, slot) in out_mag.iter_mut().enumerate() {
                let src_k = k as f32 * inv_ratio;
                let fine_w = if src_k <= 0.0 {
                    fine[0]
                } else if src_k >= (BINS - 1) as f32 {
                    0.0
                } else {
                    let i0 = src_k as usize;
                    let frac = src_k - i0 as f32;
                    fine[i0] + frac * (fine[i0 + 1] - fine[i0])
                };
                let val = env[k] * fine_w;
                *slot = if val.is_finite() { val } else { 0.0 };
            }

            // Laroche-Dolson peak-picked Voronoi identity phase locking.
            peaks.clear();
            for k in 1..(BINS - 1) {
                if out_mag[k] > 0.0 && out_mag[k] >= out_mag[k - 1] && out_mag[k] > out_mag[k + 1] {
                    peaks.push(k);
                }
            }

            out_phase[0] = 0.0;
            out_phase[BINS - 1] = 0.0;

            if peaks.is_empty() {
                for k in 1..(BINS - 1) {
                    let src_k = ((k as f32 * inv_ratio).round() as usize).min(BINS - 1);
                    out_phase[k] = if prev_valid {
                        principal_arg(prev_synth_phase[k] + hop_f32 * inst_freq[src_k] * ratio)
                    } else {
                        phase[src_k]
                    };
                }
            } else {
                let num_peaks = peaks.len();
                for pi in 0..num_peaks {
                    let p = peaks[pi];
                    let lo = if pi == 0 {
                        1
                    } else {
                        (peaks[pi - 1] + p).div_ceil(2)
                    };
                    let hi = if pi + 1 == num_peaks {
                        BINS - 1
                    } else {
                        (p + peaks[pi + 1]).div_ceil(2)
                    };

                    let src_p = ((p as f32 * inv_ratio).round() as usize).min(BINS - 1);
                    let synth_p = if prev_valid {
                        principal_arg(prev_synth_phase[p] + hop_f32 * inst_freq[src_p] * ratio)
                    } else {
                        phase[src_p]
                    };

                    let p_phase = phase[src_p];
                    for (k, slot) in out_phase.iter_mut().enumerate().take(hi).skip(lo) {
                        let src_k = (src_p as isize + (k as isize - p as isize))
                            .clamp(0, (BINS - 1) as isize)
                            as usize;
                        *slot = principal_arg(synth_p + principal_arg(phase[src_k] - p_phase));
                    }
                }
            }

            prev_phase.copy_from_slice(&phase);
            prev_synth_phase.copy_from_slice(&out_phase);
            prev_valid = true;

            // Reconstruct Hermitian-symmetric spectrum and inverse-FFT.
            re[0] = out_mag[0];
            im[0] = 0.0;
            for k in 1..(BINS - 1) {
                let (s, c) = out_phase[k].sin_cos();
                let rk = out_mag[k] * c;
                let ik = out_mag[k] * s;
                re[k] = rk;
                im[k] = ik;
                re[FFT_SIZE - k] = rk;
                im[FFT_SIZE - k] = -ik;
            }
            re[BINS - 1] = out_mag[BINS - 1];
            im[BINS - 1] = 0.0;

            self.fft.inverse_f32(&mut re, &mut im);

            for m in 0..FFT_SIZE {
                let idx = start_isize + m as isize;
                if idx >= 0 && (idx as usize) < n {
                    let i = idx as usize;
                    let w = self.window[m];
                    wet[i] += re[m] * w;
                    win_sq_sum[i] += w * w;
                }
            }
        }

        for i in 0..n {
            wet[i] = if win_sq_sum[i] > 1e-12 && wet[i].is_finite() {
                wet[i] / win_sq_sum[i]
            } else {
                dry[i]
            };
        }

        // Smooth per-sample dry/wet bypass (12 ms one-pole filter).
        let alpha = (1.0 - (-1.0 / (BYPASS_SMOOTH_SEC * f64::from(sample_rate_hz))).exp()) as f32;
        let has_f0_track = !frame_f0_hz.is_empty();
        let mut wet_mix = 0.0_f32;
        let mut out = vec![0.0_f32; n];

        for i in 0..n {
            let ratio = sample_ratio_at(i, frame_ratios, analysis_hop_samples);
            let f0 = sample_f0_at(i, frame_f0_hz, analysis_hop_samples);
            let voiced = !has_f0_track || f0 > 0.0;
            let dev = (ratio - 1.0).abs();

            let wet_target = if !voiced || dev < BYPASS_LOW_DEV {
                0.0
            } else if dev >= BYPASS_HIGH_DEV {
                1.0
            } else {
                (dev - BYPASS_LOW_DEV) / (BYPASS_HIGH_DEV - BYPASS_LOW_DEV)
            };

            wet_mix += alpha * (wet_target - wet_mix);
            let mixed = dry[i] * (1.0 - wet_mix) + wet[i] * wet_mix;
            out[i] = if mixed.is_finite() { mixed } else { dry[i] };
        }

        out
    }
}

#[inline]
fn sample_ratio_at(sample_idx: usize, ratios: &[f32], analysis_hop: usize) -> f32 {
    if ratios.is_empty() {
        return 1.0;
    }
    let pos = sample_idx as f64 / analysis_hop as f64;
    let i0 = (pos.floor() as usize).min(ratios.len() - 1);
    let i1 = (i0 + 1).min(ratios.len() - 1);
    let frac = (pos - i0 as f64).clamp(0.0, 1.0) as f32;
    let r0 = sanitize_ratio(ratios[i0]);
    let r1 = sanitize_ratio(ratios[i1]);
    r0 + frac * (r1 - r0)
}

#[inline]
fn sanitize_ratio(r: f32) -> f32 {
    if r.is_finite() {
        r.clamp(MIN_RATIO, MAX_RATIO)
    } else {
        1.0
    }
}

#[inline]
fn sample_f0_at(sample_idx: usize, f0_hz: &[f32], analysis_hop: usize) -> f32 {
    if f0_hz.is_empty() {
        return 0.0;
    }
    let idx = ((sample_idx as f64 / analysis_hop as f64).round() as usize).min(f0_hz.len() - 1);
    let f0 = f0_hz[idx];
    if f0.is_finite() && f0 > 0.0 { f0 } else { 0.0 }
}

#[inline]
fn principal_arg(phase: f32) -> f32 {
    if !phase.is_finite() {
        return 0.0;
    }
    phase - TAU_F32 * (phase / TAU_F32).round()
}

fn box_smooth_symmetric(input: &[f32], radius: usize, prefix: &mut [f64], output: &mut [f32]) {
    let n = input.len();
    prefix[0] = 0.0;
    let mut acc = 0.0_f64;
    for (i, &v) in input.iter().enumerate() {
        acc += if v.is_finite() { f64::from(v) } else { 0.0 };
        prefix[i + 1] = acc;
    }
    for (k, slot) in output.iter_mut().enumerate().take(n) {
        let lo = k.saturating_sub(radius);
        let hi = (k + radius).min(n - 1);
        *slot = ((prefix[hi + 1] - prefix[lo]) / (hi - lo + 1) as f64) as f32;
    }
}
