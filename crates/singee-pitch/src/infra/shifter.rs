//! Zero-latency-aligned, zero-comb-filtering, sibilant-bypassed, true-cepstral
//! formant-preserving phase-vocoder pitch shifter.

use std::f32::consts::{PI as PI_F32, TAU as TAU_F32};
use std::f64::consts::{PI as PI_F64, TAU as TAU_F64};

use super::fft::Radix2Fft;

const FFT_SIZE: usize = 2048;
const HALF_FFT: usize = FFT_SIZE / 2;
const HOP_SIZE: usize = 256;
const BINS: usize = FFT_SIZE / 2 + 1;

const UNITY_FAST_BYPASS_EPS: f32 = 1e-5;
const UNITY_REANCHOR_EPS: f32 = 1e-4;
const SILENCE_REANCHOR_RMS: f32 = 1e-5;
const DEFAULT_F0_HZ: f32 = 200.0;
const LOG_MAG_FLOOR: f32 = 1e-7;
const MIN_RATIO: f32 = 0.5;
const MAX_RATIO: f32 = 2.0;

const CROSSOVER_HALF_TAPS: usize = 32;
const CROSSOVER_TAPS: usize = 2 * CROSSOVER_HALF_TAPS + 1;
const CROSSOVER_MAX_FC_HZ: f64 = 5_000.0;
const CROSSOVER_MAX_NYQ_FRAC: f64 = 0.38;

const LOW_BAND_SIB_THRESH: f32 = 0.60;
const HIGH_BAND_SIB_THRESH: f32 = 0.45;
const HIGH_BAND_VOICED_WET_MAX: f32 = 0.35;
const RECOMB_SMOOTH_SEC: f64 = 0.004;

/// Offline formant-preserving mono pitch shifter using a zero-phase 65-tap Hann-windowed sinc
/// crossover, continuous phase-locked `2048`-point Hann STFT (`hop = 256`), true cepstral
/// liftering spectral envelope estimation, independent cubic-Hermite formant/pitch warping,
/// and sibilant-clean high-band recombination.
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
        self.shift_mono_v2(
            input,
            sample_rate_hz,
            frame_f0_hz,
            frame_ratios,
            None,
            None,
            analysis_hop_samples,
        )
    }

    /// Engine v2 mono pitch and formant shifter with zero dry/wet comb filtering, true cepstral
    /// liftering formant preservation, independent formant scaling, and sibilant-bypassed
    /// high-band recombination.
    #[allow(clippy::too_many_arguments)]
    pub fn shift_mono_v2(
        &self,
        input: &[f32],
        sample_rate_hz: u32,
        frame_f0_hz: &[f32],
        frame_ratios: &[f32],
        frame_formant_ratios: Option<&[f32]>,
        frame_sibilant_prob: Option<&[f32]>,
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

        // Fast unity bypass when every pitch ratio and formant ratio is unity within 1e-5.
        let all_ratios_unity = frame_ratios
            .iter()
            .all(|&r| (sanitize_ratio(r) - 1.0).abs() <= UNITY_FAST_BYPASS_EPS);
        let all_formants_unity = frame_formant_ratios.is_none_or(|fr| {
            fr.iter()
                .all(|&r| (sanitize_ratio(r) - 1.0).abs() <= UNITY_FAST_BYPASS_EPS)
        });
        if all_ratios_unity && all_formants_unity {
            return dry;
        }

        let num_frames = (n + HALF_FFT).div_ceil(HOP_SIZE);
        let synth_ratios: Vec<f32> = (0..num_frames)
            .map(|f| sample_ratio_at(f * HOP_SIZE, frame_ratios, analysis_hop_samples))
            .collect();
        let synth_formants: Vec<f32> = match frame_formant_ratios {
            Some(fr) if !fr.is_empty() => (0..num_frames)
                .map(|f| sample_ratio_at(f * HOP_SIZE, fr, analysis_hop_samples))
                .collect(),
            _ => vec![1.0_f32; num_frames],
        };
        let synth_f0: Vec<f32> = (0..num_frames)
            .map(|f| sample_f0_at(f * HOP_SIZE, frame_f0_hz, analysis_hop_samples))
            .collect();

        let has_f0_track = !frame_f0_hz.is_empty();
        let mut wet = vec![0.0_f32; n];
        let mut win_sq_sum = vec![0.0_f32; n];

        let mut re = vec![0.0_f32; FFT_SIZE];
        let mut im = vec![0.0_f32; FFT_SIZE];
        let mut cep_re = vec![0.0_f32; FFT_SIZE];
        let mut cep_im = vec![0.0_f32; FFT_SIZE];
        let mut mag = vec![0.0_f32; BINS];
        let mut phase = vec![0.0_f32; BINS];
        let mut prev_phase = vec![0.0_f32; BINS];
        let mut prev_synth_phase = vec![0.0_f32; BINS];
        let mut inst_freq = vec![0.0_f32; BINS];
        let mut log_mag = vec![0.0_f32; BINS];
        let mut pre_log_mag = vec![0.0_f32; BINS];
        let mut env = vec![0.0_f32; BINS];
        let mut fine = vec![0.0_f32; BINS];
        let mut out_mag = vec![0.0_f32; BINS];
        let mut out_phase = vec![0.0_f32; BINS];
        let mut peaks: Vec<usize> = Vec::with_capacity(BINS / 4);

        let mut has_prev_analysis = false;
        let mut prev_synth_valid = false;
        let mut prev_frame_was_unity = true;
        let mut last_valid_f0 = DEFAULT_F0_HZ;
        let hop_f32 = HOP_SIZE as f32;
        let sr_f32 = sample_rate_hz as f32;

        for f in 0..num_frames {
            let center = f * HOP_SIZE;
            let ratio = synth_ratios[f];
            let formant_ratio = synth_formants[f];
            let f0 = synth_f0[f];
            let f0_eff = if f0 > 0.0 {
                last_valid_f0 = f0;
                f0
            } else {
                last_valid_f0
            };

            let start_isize = center as isize - HALF_FFT as isize;
            let mut frame_energy = 0.0_f32;
            for m in 0..FFT_SIZE {
                let idx = start_isize + m as isize;
                let s = if idx >= 0 && (idx as usize) < n {
                    dry[idx as usize]
                } else {
                    0.0
                };
                frame_energy += s * s;
                re[m] = s * self.window[m];
                im[m] = 0.0;
            }
            let frame_rms = (frame_energy / FFT_SIZE as f32).sqrt();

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
                if has_prev_analysis {
                    let delta = principal_arg(phase[k] - prev_phase[k] - self.omega[k] * hop_f32);
                    inst_freq[k] = self.omega[k] + delta / hop_f32;
                } else {
                    inst_freq[k] = self.omega[k];
                }
                log_mag[k] = (mag[k] + LOG_MAG_FLOOR).ln();
            }

            // True cepstral liftering spectral envelope with peak-preserving pre-smoothing.
            let r_pre = (0.42 * f0_eff * FFT_SIZE as f32 / sr_f32)
                .round()
                .clamp(1.0, 14.0) as usize;
            for k in 0..BINS {
                let lo = k.saturating_sub(r_pre);
                let hi = (k + r_pre).min(BINS - 1);
                let mut local_max = log_mag[lo];
                for &v in &log_mag[(lo + 1)..=hi] {
                    if v > local_max {
                        local_max = v;
                    }
                }
                pre_log_mag[k] = 0.65 * local_max + 0.35 * log_mag[k];
            }

            cep_re[0] = pre_log_mag[0];
            cep_im[0] = 0.0;
            for k in 1..(BINS - 1) {
                let val = pre_log_mag[k];
                cep_re[k] = val;
                cep_re[FFT_SIZE - k] = val;
                cep_im[k] = 0.0;
                cep_im[FFT_SIZE - k] = 0.0;
            }
            cep_re[BINS - 1] = pre_log_mag[BINS - 1];
            cep_im[BINS - 1] = 0.0;

            self.fft.inverse_f32(&mut cep_re, &mut cep_im);

            let q_cut = (sr_f32 / (1.30 * f0_eff)).round().clamp(18.0, 180.0) as usize;
            cep_im.fill(0.0);
            for q in 1..q_cut {
                let w = 0.5 * (1.0 + (PI_F32 * q as f32 / q_cut as f32).cos());
                cep_re[q] *= w;
                cep_re[FFT_SIZE - q] *= w;
            }
            for q in q_cut..=HALF_FFT {
                cep_re[q] = 0.0;
                cep_re[FFT_SIZE - q] = 0.0;
            }

            self.fft.forward_f32(&mut cep_re, &mut cep_im);

            for k in 0..BINS {
                let e = cep_re[k].exp().max(LOG_MAG_FLOOR);
                env[k] = if e.is_finite() { e } else { LOG_MAG_FLOOR };
                fine[k] = mag[k] / env[k];
            }

            // Independent formant and pitch warping with cubic Hermite interpolation.
            let inv_ratio = 1.0 / ratio;
            let inv_formant = 1.0 / formant_ratio;
            for (k, slot) in out_mag.iter_mut().enumerate() {
                let kf = k as f32;
                let env_w = interp_cubic(&env, kf * inv_formant, false).max(0.0);
                let fine_w = interp_cubic(&fine, kf * inv_ratio, true).max(0.0);
                let val = env_w * fine_w;
                *slot = if val.is_finite() { val } else { 0.0 };
            }

            let is_unity_frame = (ratio - 1.0).abs() < UNITY_REANCHOR_EPS
                && (formant_ratio - 1.0).abs() < UNITY_REANCHOR_EPS;
            let is_unvoiced_unity =
                has_f0_track && f0 == 0.0 && is_unity_frame && prev_frame_was_unity;
            let should_reanchor =
                !prev_synth_valid || frame_rms < SILENCE_REANCHOR_RMS || is_unvoiced_unity;

            // Continuous phase-locked Voronoi phase update.
            out_phase[0] = 0.0;
            out_phase[BINS - 1] = 0.0;

            if should_reanchor && is_unity_frame {
                out_phase.copy_from_slice(&phase);
            } else {
                peaks.clear();
                for k in 1..(BINS - 1) {
                    if out_mag[k] > 0.0
                        && out_mag[k] >= out_mag[k - 1]
                        && out_mag[k] > out_mag[k + 1]
                    {
                        peaks.push(k);
                    }
                }

                if peaks.is_empty() {
                    for k in 1..(BINS - 1) {
                        let src_k_f = (k as f32 * inv_ratio).clamp(0.0, (BINS - 1) as f32);
                        let src_k_int = (src_k_f.round() as usize).min(BINS - 1);
                        let src_if = interp_linear(&inst_freq, src_k_f);
                        out_phase[k] = if !should_reanchor {
                            principal_arg(prev_synth_phase[k] + hop_f32 * src_if * ratio)
                        } else {
                            phase[src_k_int]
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

                        let src_p_f = (p as f32 * inv_ratio).clamp(0.0, (BINS - 1) as f32);
                        let src_p_int = (src_p_f.round() as usize).min(BINS - 1);
                        let src_if = interp_linear(&inst_freq, src_p_f);
                        let synth_p = if !should_reanchor {
                            principal_arg(prev_synth_phase[p] + hop_f32 * src_if * ratio)
                        } else {
                            phase[src_p_int]
                        };

                        let p_phase = phase[src_p_int];
                        for (k, slot) in out_phase.iter_mut().enumerate().take(hi).skip(lo) {
                            let src_k = (src_p_int as isize + (k as isize - p as isize))
                                .clamp(0, (BINS - 1) as isize)
                                as usize;
                            *slot = principal_arg(synth_p + principal_arg(phase[src_k] - p_phase));
                        }
                    }
                }
            }

            prev_phase.copy_from_slice(&phase);
            prev_synth_phase.copy_from_slice(&out_phase);
            has_prev_analysis = true;
            prev_synth_valid = true;
            prev_frame_was_unity = is_unity_frame;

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
        drop(win_sq_sum);

        // Zero-phase 65-tap Hann-windowed sinc crossover at min(5000 Hz, 0.38 * sr).
        let kernel = build_crossover_kernel(sample_rate_hz);
        let dry_low = lowpass_zero_phase(&dry, &kernel);
        let wet_low = lowpass_zero_phase(&wet, &kernel);

        let alpha = (1.0 - (-1.0 / (RECOMB_SMOOTH_SEC * f64::from(sample_rate_hz))).exp()) as f32;
        let sib_slice = frame_sibilant_prob.unwrap_or(&[]);

        let init_f0 = sample_f0_at(0, frame_f0_hz, analysis_hop_samples);
        let init_voiced = !has_f0_track || init_f0 > 0.0;
        let init_sib = sample_unit_at(0, sib_slice, analysis_hop_samples);
        let mut low_dry_mix = low_band_dry_target(init_voiced, init_sib);
        let mut high_wet_mix = high_band_wet_target(init_voiced, init_sib);

        let mut out = vec![0.0_f32; n];
        for i in 0..n {
            let f0 = sample_f0_at(i, frame_f0_hz, analysis_hop_samples);
            let voiced = !has_f0_track || f0 > 0.0;
            let sib = sample_unit_at(i, sib_slice, analysis_hop_samples);

            let low_target = low_band_dry_target(voiced, sib);
            let high_target = high_band_wet_target(voiced, sib);
            low_dry_mix += alpha * (low_target - low_dry_mix);
            high_wet_mix += alpha * (high_target - high_wet_mix);

            let dry_lo = dry_low[i];
            let wet_lo = wet_low[i];
            let dry_hi = dry[i] - dry_lo;
            let wet_hi = wet[i] - wet_lo;
            let out_low = wet_lo * (1.0 - low_dry_mix) + dry_lo * low_dry_mix;
            let out_high = dry_hi * (1.0 - high_wet_mix) + wet_hi * high_wet_mix;
            let mixed = out_low + out_high;
            out[i] = if mixed.is_finite() { mixed } else { dry[i] };
        }

        out
    }
}

#[inline]
fn low_band_dry_target(voiced: bool, sib: f32) -> f32 {
    if voiced || sib <= LOW_BAND_SIB_THRESH {
        0.0
    } else {
        ((sib - LOW_BAND_SIB_THRESH) / (1.0 - LOW_BAND_SIB_THRESH)).clamp(0.0, 1.0)
    }
}

#[inline]
fn high_band_wet_target(voiced: bool, sib: f32) -> f32 {
    if !voiced || sib >= HIGH_BAND_SIB_THRESH {
        0.0
    } else {
        (HIGH_BAND_VOICED_WET_MAX * (1.0 - sib / HIGH_BAND_SIB_THRESH)).clamp(0.0, 1.0)
    }
}

fn build_crossover_kernel(sample_rate_hz: u32) -> [f32; CROSSOVER_TAPS] {
    let sr = f64::from(sample_rate_hz).max(1.0);
    let fc = CROSSOVER_MAX_FC_HZ.min(CROSSOVER_MAX_NYQ_FRAC * sr);
    let wc = (2.0 * fc / sr).clamp(0.001, 0.95);
    let mut h_f64 = [0.0_f64; CROSSOVER_TAPS];
    let mut sum = 0.0_f64;
    for (m, slot) in h_f64.iter_mut().enumerate() {
        let k = m as isize - CROSSOVER_HALF_TAPS as isize;
        let sinc = if k == 0 {
            wc
        } else {
            let kf = k as f64;
            (PI_F64 * wc * kf).sin() / (PI_F64 * kf)
        };
        let win = 0.5 * (1.0 - (TAU_F64 * m as f64 / (CROSSOVER_TAPS - 1) as f64).cos());
        let val = sinc * win;
        *slot = val;
        sum += val;
    }

    let inv_sum = if sum.abs() > 1e-12 { 1.0 / sum } else { 1.0 };
    let mut kernel = [0.0_f32; CROSSOVER_TAPS];
    for (dst, &src) in kernel.iter_mut().zip(h_f64.iter()) {
        *dst = (src * inv_sum) as f32;
    }
    kernel
}

fn lowpass_zero_phase(x: &[f32], kernel: &[f32; CROSSOVER_TAPS]) -> Vec<f32> {
    let n = x.len();
    let mut low = vec![0.0_f32; n];
    if n == 0 {
        return low;
    }

    let last = (n - 1) as isize;
    let interior_start = CROSSOVER_HALF_TAPS.min(n);
    let interior_end = n.saturating_sub(CROSSOVER_HALF_TAPS).max(interior_start);

    for (i, slot) in low.iter_mut().enumerate().take(interior_start) {
        let mut acc = 0.0_f32;
        for (m, &h) in kernel.iter().enumerate() {
            let idx = (i as isize + m as isize - CROSSOVER_HALF_TAPS as isize).clamp(0, last)
                as usize;
            acc += h * x[idx];
        }
        *slot = acc;
    }

    let center_h = kernel[CROSSOVER_HALF_TAPS];
    for i in interior_start..interior_end {
        let mut acc = center_h * x[i];
        for k in 1..=CROSSOVER_HALF_TAPS {
            acc += kernel[CROSSOVER_HALF_TAPS - k] * (x[i - k] + x[i + k]);
        }
        low[i] = acc;
    }

    for (i, slot) in low.iter_mut().enumerate().skip(interior_end) {
        let mut acc = 0.0_f32;
        for (m, &h) in kernel.iter().enumerate() {
            let idx = (i as isize + m as isize - CROSSOVER_HALF_TAPS as isize).clamp(0, last)
                as usize;
            acc += h * x[idx];
        }
        *slot = acc;
    }

    low
}

#[inline]
fn interp_linear(arr: &[f32], x: f32) -> f32 {
    let n = arr.len();
    if n == 0 {
        return 0.0;
    }
    if x <= 0.0 {
        return arr[0];
    }
    if x >= (n - 1) as f32 {
        return arr[n - 1];
    }
    let i0 = x.floor() as usize;
    let i1 = (i0 + 1).min(n - 1);
    let frac = x - i0 as f32;
    arr[i0] + frac * (arr[i1] - arr[i0])
}

#[inline]
fn interp_cubic(arr: &[f32], x: f32, zero_past_end: bool) -> f32 {
    let n = arr.len();
    if n == 0 {
        return 0.0;
    }
    if x <= 0.0 {
        return arr[0];
    }
    if x >= (n - 1) as f32 {
        return if zero_past_end { 0.0 } else { arr[n - 1] };
    }
    let i1 = x.floor() as usize;
    let t = x - i1 as f32;
    let i0 = i1.saturating_sub(1);
    let i2 = (i1 + 1).min(n - 1);
    let i3 = (i1 + 2).min(n - 1);

    let y0 = arr[i0];
    let y1 = arr[i1];
    let y2 = arr[i2];
    let y3 = arr[i3];

    let a0 = -0.5 * y0 + 1.5 * y1 - 1.5 * y2 + 0.5 * y3;
    let a1 = y0 - 2.5 * y1 + 2.0 * y2 - 0.5 * y3;
    let a2 = -0.5 * y0 + 0.5 * y2;
    let a3 = y1;
    ((a0 * t + a1) * t + a2) * t + a3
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
fn sample_unit_at(sample_idx: usize, values: &[f32], analysis_hop: usize) -> f32 {
    if values.is_empty() {
        return 0.0;
    }
    let pos = sample_idx as f64 / analysis_hop as f64;
    let i0 = (pos.floor() as usize).min(values.len() - 1);
    let i1 = (i0 + 1).min(values.len() - 1);
    let frac = (pos - i0 as f64).clamp(0.0, 1.0) as f32;
    let v0 = if values[i0].is_finite() {
        values[i0].clamp(0.0, 1.0)
    } else {
        0.0
    };
    let v1 = if values[i1].is_finite() {
        values[i1].clamp(0.0, 1.0)
    } else {
        0.0
    };
    v0 + frac * (v1 - v0)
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
