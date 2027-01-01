//! Zero-latency-aligned, zero-comb-filtering, full-band (0–24 kHz) Harmonic-Plus-Noise (HNM)
//! integer-harmonic phasor-smoothed glottal phase pitch and formant shifter with iterative 2-pass
//! true cepstral envelope preservation (Engine v3.1).

use std::f32::consts::{PI as PI_F32, TAU as TAU_F32};
use std::f64::consts::TAU as TAU_F64;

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

const HARM_HF_ROLLOFF_START_HZ: f32 = 14_000.0;
const HARM_HF_ROLLOFF_END_HZ: f32 = 22_000.0;
const HARM_SNR_LOW: f32 = 1.6;
const HARM_SNR_HIGH: f32 = 5.0;
const HARM_SIB_SUPPRESS: f32 = 0.85;
const HARM_MASK_EMA_ALPHA: f32 = 0.55;
const UNVOICED_RELEASE_FRAMES: u8 = 2;
const INPUT_EPOCH_PLL_ALPHA: f32 = 0.20;
const HARM_OFFSET_EMA_ALPHA: f32 = 0.14;
const RECOMB_SMOOTH_SEC: f64 = 0.004;

/// Offline formant-preserving mono pitch shifter (Engine v3) using a zero-phase centered
/// `2048`-point Hann STFT (`hop = 256`), iterative 2-pass true cepstral spectral envelope
/// estimation, full-band (`0–24 kHz`) harmonic-plus-aperiodic decomposition, and glottal-epoch
/// vertically coherent harmonic phase resynthesis with unshifted breath/sibilant preservation.
#[derive(Debug, Clone)]
pub struct FormantPreservingPitchShifter {
    fft: Radix2Fft,
    window: Vec<f32>,
}

impl Default for FormantPreservingPitchShifter {
    fn default() -> Self {
        Self::new()
    }
}

impl FormantPreservingPitchShifter {
    /// Creates a new Engine v3 shifter with periodic Hann `2048` window, `hop = 256`, and
    /// precomputed FFT.
    pub fn new() -> Self {
        let window = (0..FFT_SIZE)
            .map(|n| (0.5 * (1.0 - (TAU_F64 * n as f64 / FFT_SIZE as f64).cos())) as f32)
            .collect();
        Self {
            fft: Radix2Fft::new(FFT_SIZE),
            window,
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

    /// Engine v3 mono pitch and formant shifter with full-band (`0–24 kHz`) power-complementary
    /// harmonic-plus-noise decomposition, iterative 2-pass true cepstral envelope formant
    /// preservation, independent formant scaling, and glottal-epoch vertically locked harmonic
    /// synthesis (zero 5 kHz dual-pitch beating and zero dry/wet comb filtering).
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
        let sib_slice = frame_sibilant_prob.unwrap_or(&[]);
        let synth_sib: Vec<f32> = (0..num_frames)
            .map(|f| sample_unit_at(f * HOP_SIZE, sib_slice, analysis_hop_samples))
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
        let mut log_mag = vec![0.0_f32; BINS];
        let mut env_pass1 = vec![0.0_f32; BINS];
        let mut cep_in = vec![0.0_f32; BINS];
        let mut env = vec![0.0_f32; BINS];
        let mut fine = vec![0.0_f32; BINS];
        let mut harm_mask = vec![0.0_f32; BINS];
        let mut smooth_harm_h = vec![0.0_f32; BINS];
        let mut aper_mag = vec![0.0_f32; BINS];
        let mut harm_off_cos = vec![1.0_f32; BINS];
        let mut harm_off_sin = vec![0.0_f32; BINS];
        let mut harm_off_valid = vec![false; BINS];
        let mut out_harm_mag = vec![0.0_f32; BINS];
        let mut out_harm_phase = vec![0.0_f32; BINS];
        let mut peaks: Vec<usize> = Vec::with_capacity(BINS / 4);

        let mut prev_voiced_active = false;
        let mut prev_synth_valid = false;
        let mut unvoiced_hangover = 0_u8;
        let mut tracked_psi0_in = 0.0_f32;
        let mut master_epoch_phase = 0.0_f32;
        let mut last_valid_f0 = DEFAULT_F0_HZ;
        let hop_f32 = HOP_SIZE as f32;
        let sr_f32 = sample_rate_hz as f32;
        let bin_hz = sr_f32 / FFT_SIZE as f32;

        for f in 0..num_frames {
            let center = f * HOP_SIZE;
            let ratio = synth_ratios[f];
            let formant_ratio = synth_formants[f];
            let raw_f0 = synth_f0[f];
            let sib = synth_sib[f];
            let is_voiced = if has_f0_track { raw_f0 > 0.0 } else { true };
            let f0_eff = if raw_f0 > 0.0 {
                last_valid_f0 = raw_f0;
                raw_f0
            } else {
                last_valid_f0
            };

            let start_isize = center as isize - HALF_FFT as isize;
            let mut frame_energy = 0.0_f32;
            // Zero-phase centered window (`fftshift` into FFT buffer) so every harmonic main lobe
            // has flat constant phase across its bins with zero bin-index pi alternation.
            for (m, &w) in self.window.iter().enumerate() {
                let idx = start_isize + m as isize;
                let s = if idx >= 0 && (idx as usize) < n {
                    dry[idx as usize]
                } else {
                    0.0
                };
                frame_energy += s * s;
                let shifted_idx = (m + HALF_FFT) & (FFT_SIZE - 1);
                re[shifted_idx] = s * w;
                im[shifted_idx] = 0.0;
            }
            let frame_rms = (frame_energy / FFT_SIZE as f32).sqrt();

            let is_unity_frame = (ratio - 1.0).abs() < UNITY_REANCHOR_EPS
                && (formant_ratio - 1.0).abs() < UNITY_REANCHOR_EPS;
            let is_silent = frame_rms < SILENCE_REANCHOR_RMS;

            let (active_voiced, release_fade) = if is_voiced {
                unvoiced_hangover = UNVOICED_RELEASE_FRAMES;
                (true, 1.0_f32)
            } else if !is_silent && prev_voiced_active && unvoiced_hangover > 0 {
                let fade = if unvoiced_hangover == 2 {
                    0.45_f32
                } else {
                    0.15_f32
                };
                unvoiced_hangover -= 1;
                (true, fade)
            } else {
                unvoiced_hangover = 0;
                (false, 0.0_f32)
            };

            // Fast exact passthrough for silent or unvoiced-unity frames without phase jumps.
            if is_silent
                || (is_unity_frame && !active_voiced)
                || (is_unity_frame && !prev_voiced_active)
            {
                if !is_silent && is_voiced {
                    self.fft.forward_f32(&mut re, &mut im);
                    let f0_inst = refine_f0_subbin(&re, &im, f0_eff, sr_f32);
                    let bin_f0 = (f0_inst / bin_hz).max(1.0);
                    let psi0 = sample_epoch_phase_reim(&re, &im, bin_f0);
                    tracked_psi0_in = psi0;
                    master_epoch_phase = psi0;
                    harm_off_valid.fill(false);
                    for h in 1..BINS {
                        let src_bin_f = h as f32 * bin_f0;
                        if src_bin_f > (BINS - 2) as f32 {
                            break;
                        }
                        let phi_h = sample_epoch_phase_reim(&re, &im, src_bin_f);
                        let dh = principal_arg(phi_h - h as f32 * psi0);
                        let (sh, ch) = dh.sin_cos();
                        harm_off_cos[h] = ch;
                        harm_off_sin[h] = sh;
                        harm_off_valid[h] = true;
                    }
                    prev_voiced_active = true;
                    prev_synth_valid = true;
                    unvoiced_hangover = UNVOICED_RELEASE_FRAMES;
                    smooth_harm_h.fill(1.0);
                } else {
                    prev_voiced_active = false;
                    unvoiced_hangover = 0;
                    smooth_harm_h.fill(0.0);
                    harm_off_valid.fill(false);
                    if is_silent {
                        prev_synth_valid = false;
                    }
                }
                for (m, &w) in self.window.iter().enumerate() {
                    let idx = start_isize + m as isize;
                    if idx >= 0 && (idx as usize) < n {
                        let i = idx as usize;
                        wet[i] += dry[i] * w * w;
                        win_sq_sum[i] += w * w;
                    }
                }
                continue;
            }

            // Non-unity unvoiced frames: keep aperiodic breath/consonants completely unshifted.
            if !active_voiced {
                prev_voiced_active = false;
                smooth_harm_h.fill(0.0);
                harm_off_valid.fill(false);
                for (m, &w) in self.window.iter().enumerate() {
                    let idx = start_isize + m as isize;
                    if idx >= 0 && (idx as usize) < n {
                        let i = idx as usize;
                        wet[i] += dry[i] * w * w;
                        win_sq_sum[i] += w * w;
                    }
                }
                continue;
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
                log_mag[k] = (mag[k] + LOG_MAG_FLOOR).ln();
            }

            // Sub-bin refined instantaneous F0 from harmonics 1..3 with gentle frame-to-frame slew smoothing.
            let raw_f0_inst = if is_voiced {
                refine_f0_subbin(&re, &im, f0_eff, sr_f32)
            } else {
                last_valid_f0
            };
            let f0_inst = if prev_voiced_active && (raw_f0_inst / last_valid_f0 - 1.0).abs() < 0.12
            {
                0.65 * raw_f0_inst + 0.35 * last_valid_f0
            } else {
                raw_f0_inst
            };
            let bin_f0 = (f0_inst / bin_hz).max(1.0);
            last_valid_f0 = f0_inst;

            // Iterative 2-pass cepstral True Spectral Envelope across full 0–24 kHz band.
            let q_cut = (sr_f32 / (1.20 * f0_inst)).round().clamp(18.0, 180.0) as usize;
            cepstral_lifter(
                &self.fft,
                &log_mag,
                q_cut,
                &mut cep_re,
                &mut cep_im,
                &mut env_pass1,
            );
            for k in 0..BINS {
                cep_in[k] = log_mag[k].max(env_pass1[k]);
            }
            cepstral_lifter(
                &self.fft,
                &cep_in,
                q_cut,
                &mut cep_re,
                &mut cep_im,
                &mut env_pass1,
            );
            for k in 0..BINS {
                let e = env_pass1[k].exp().max(LOG_MAG_FLOOR);
                env[k] = if e.is_finite() { e } else { LOG_MAG_FLOOR };
                fine[k] = mag[k] / env[k];
            }

            // Full-band (0–24 kHz) power-complementary harmonicity mask H[k] smoothed in
            // harmonic-order space (so vibrato never leaves stale FFT-bin trails) with
            // unconditional harmonic-lobe de-ghosting across all shifted ratios.
            let sib_factor = (1.0 - HARM_SIB_SUPPRESS * sib).clamp(0.0, 1.0);
            let lobe_pass = (1.35 / bin_f0.max(2.5)).clamp(0.14, 0.36);
            let lobe_stop = (2.15 / bin_f0.max(2.5)).clamp(0.38, 0.495);
            let low_f0_scale = (bin_f0 / 8.0).clamp(0.55, 1.0);
            let snr_lo = HARM_SNR_LOW * low_f0_scale;
            let snr_hi = HARM_SNR_HIGH * low_f0_scale;

            let sample_valley_min = |center_bin_f: f32| -> f32 {
                let c = center_bin_f.clamp(1.0, (BINS - 1) as f32);
                let b0 = (c.floor() as usize).clamp(1, BINS - 1);
                let b1 = (c.ceil() as usize).clamp(1, BINS - 1);
                mag[b0].min(mag[b1])
            };

            let max_h = (((BINS - 1) as f32 / bin_f0).round() as usize + 1).min(BINS - 1);
            for (h, slot) in smooth_harm_h.iter_mut().enumerate().take(max_h + 1).skip(1) {
                let h_f = h as f32;
                let freq_hz = h_f * f0_inst;
                let pk_bin = (h_f * bin_f0).round().clamp(1.0, (BINS - 1) as f32) as usize;
                let pk_lo = pk_bin.saturating_sub(1).max(1);
                let pk_hi = (pk_bin + 1).min(BINS - 1);
                let mut peak_mag = mag[pk_lo];
                for &mv in &mag[(pk_lo + 1)..=pk_hi] {
                    if mv > peak_mag {
                        peak_mag = mv;
                    }
                }
                let valley_mag = 0.5
                    * (sample_valley_min((h_f - 0.5) * bin_f0)
                        + sample_valley_min((h_f + 0.5) * bin_f0))
                    + LOG_MAG_FLOOR;
                let snr = peak_mag / valley_mag;
                let snr_w = ((snr - snr_lo) / (snr_hi - snr_lo).max(1e-3)).clamp(0.0, 1.0);

                // Gentle high-frequency breath roll-off strictly above 14 kHz.
                let hf_w = if freq_hz <= HARM_HF_ROLLOFF_START_HZ {
                    1.0
                } else if freq_hz >= HARM_HF_ROLLOFF_END_HZ {
                    0.0
                } else {
                    let t = (freq_hz - HARM_HF_ROLLOFF_START_HZ)
                        / (HARM_HF_ROLLOFF_END_HZ - HARM_HF_ROLLOFF_START_HZ);
                    let c = (0.5 * PI_F32 * t).cos();
                    c * c
                };

                let raw_h_peak = (snr_w * sib_factor * hf_w * release_fade).clamp(0.0, 1.0);
                *slot = if prev_voiced_active && release_fade >= 0.99 {
                    HARM_MASK_EMA_ALPHA * raw_h_peak + (1.0 - HARM_MASK_EMA_ALPHA) * *slot
                } else {
                    raw_h_peak
                };
            }

            harm_mask[0] = release_fade;
            smooth_harm_h[0] = release_fade;
            aper_mag[0] = (1.0 - release_fade) * mag[0];

            for k in 1..BINS {
                let freq_hz = k as f32 * bin_hz;
                let u = k as f32 / bin_f0;
                let h_int = u.round().max(1.0);
                let h_idx = (h_int as usize).min(BINS - 1);
                let d = (u - h_int).abs();

                let lobe = if d <= lobe_pass {
                    1.0
                } else if d >= lobe_stop {
                    0.0
                } else {
                    let t = (d - lobe_pass) / (lobe_stop - lobe_pass).max(1e-4);
                    let c = (0.5 * PI_F32 * t).cos();
                    c * c
                };

                let h_val = (lobe * smooth_harm_h[h_idx]).clamp(0.0, 1.0);
                harm_mask[k] = h_val;

                let valley_mag = 0.5
                    * (sample_valley_min((h_int - 0.5) * bin_f0)
                        + sample_valley_min((h_int + 0.5) * bin_f0))
                    + LOG_MAG_FLOOR;
                let c_pow = (1.0 - h_val * h_val).max(0.0).sqrt();
                let raw_aper = c_pow * mag[k];
                let deghost_floor = valley_mag * 1.12 + (1.0 - lobe) * mag[k];
                let deghost_aper = raw_aper.min(deghost_floor);
                let sib_escape = if freq_hz > 3_800.0 {
                    (sib * 1.25 * release_fade).clamp(0.0, 1.0)
                } else {
                    0.0
                };
                aper_mag[k] = deghost_aper + sib_escape * (raw_aper - deghost_aper);
            }

            // Independent formant and pitch warping of the harmonic component across full 0–24 kHz.
            let inv_ratio = 1.0 / ratio;
            let inv_formant = 1.0 / formant_ratio;
            let mut in_harm_energy = 0.0_f32;
            let mut out_harm_energy = 0.0_f32;
            for (k, slot) in out_harm_mag.iter_mut().enumerate() {
                let ih = mag[k] * harm_mask[k];
                in_harm_energy += ih * ih;
                let kf = k as f32;
                let env_w = interp_cubic(&env, kf * inv_formant, false).max(0.0);
                let fine_w = interp_cubic(&fine, kf * inv_ratio, true).max(0.0);
                let mask_w = interp_linear(&harm_mask, kf * inv_ratio).clamp(0.0, 1.0);
                let val = env_w * fine_w * mask_w;
                let safe = if val.is_finite() { val } else { 0.0 };
                *slot = safe;
                out_harm_energy += safe * safe;
            }
            // Keep Nyquist real-safe.
            out_harm_mag[BINS - 1] = 0.0;
            // Compensate narrowband cubic-interpolation scalloping on sharp harmonic lobes so
            // slow vibrato/tuning crossings through unity exhibit zero amplitude ripple.
            if in_harm_energy > 1e-10 && out_harm_energy > 1e-10 {
                let norm_gain = (in_harm_energy / out_harm_energy).sqrt().clamp(0.75, 1.35);
                for slot in out_harm_mag.iter_mut().take(BINS - 1) {
                    *slot *= norm_gain;
                }
            }

            // Track input glottal epoch phase via a smooth PLL and update exact integer-harmonic
            // unit-phasor glottal offsets (zero H1*h jitter blowup, zero ±pi fractional wrap jumps,
            // zero unity-crossing phase yanking).
            let psi0_raw = sample_epoch_phase_reim(&re, &im, bin_f0);
            if !prev_synth_valid || !prev_voiced_active {
                tracked_psi0_in = psi0_raw;
                master_epoch_phase = psi0_raw;
                harm_off_valid.fill(false);
            } else {
                let pred_psi0_in =
                    principal_arg(tracked_psi0_in + TAU_F32 * f0_inst * hop_f32 / sr_f32);
                tracked_psi0_in = principal_arg(
                    pred_psi0_in
                        + INPUT_EPOCH_PLL_ALPHA * principal_arg(psi0_raw - pred_psi0_in),
                );
                master_epoch_phase = principal_arg(
                    master_epoch_phase + TAU_F32 * f0_inst * ratio * hop_f32 / sr_f32,
                );
            }

            for h in 1..BINS {
                let src_bin_f = h as f32 * bin_f0;
                if src_bin_f > (BINS - 2) as f32 {
                    break;
                }
                let phi_h = sample_epoch_phase_reim(&re, &im, src_bin_f);
                let dh = principal_arg(phi_h - h as f32 * tracked_psi0_in);
                let (sh, ch) = dh.sin_cos();
                if harm_off_valid[h] {
                    let c = (1.0 - HARM_OFFSET_EMA_ALPHA) * harm_off_cos[h]
                        + HARM_OFFSET_EMA_ALPHA * ch;
                    let s = (1.0 - HARM_OFFSET_EMA_ALPHA) * harm_off_sin[h]
                        + HARM_OFFSET_EMA_ALPHA * sh;
                    let norm = c.hypot(s);
                    if norm > 1e-6 {
                        harm_off_cos[h] = c / norm;
                        harm_off_sin[h] = s / norm;
                    }
                } else {
                    harm_off_cos[h] = ch;
                    harm_off_sin[h] = sh;
                    harm_off_valid[h] = true;
                }
            }

            // Integer-harmonic vertically coherent peak phase synthesis with rigid zero-phase
            // Voronoi lobe locking (no noisy sidelobe pi-flip copying).
            out_harm_phase[0] = 0.0;
            out_harm_phase[BINS - 1] = 0.0;

            peaks.clear();
            for k in 1..(BINS - 1) {
                if out_harm_mag[k] > 0.0
                    && out_harm_mag[k] >= out_harm_mag[k - 1]
                    && out_harm_mag[k] > out_harm_mag[k + 1]
                {
                    peaks.push(k);
                }
            }

            let out_bin_f0 = (bin_f0 * ratio).max(1.0);
            if peaks.is_empty() {
                for (k, slot) in out_harm_phase.iter_mut().enumerate().take(BINS - 1).skip(1) {
                    let h_ord = ((k as f32) / out_bin_f0)
                        .round()
                        .clamp(1.0, (BINS - 1) as f32) as usize;
                    let off_angle = if harm_off_valid[h_ord] {
                        harm_off_sin[h_ord].atan2(harm_off_cos[h_ord])
                    } else {
                        0.0
                    };
                    *slot = principal_arg(h_ord as f32 * master_epoch_phase + off_angle);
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

                    let h_ord = ((p as f32) / out_bin_f0)
                        .round()
                        .clamp(1.0, (BINS - 1) as f32) as usize;
                    let off_angle = if harm_off_valid[h_ord] {
                        harm_off_sin[h_ord].atan2(harm_off_cos[h_ord])
                    } else {
                        0.0
                    };
                    let synth_p = principal_arg(h_ord as f32 * master_epoch_phase + off_angle);
                    for slot in out_harm_phase.iter_mut().take(hi).skip(lo) {
                        *slot = synth_p;
                    }
                }
            }

            // Recombine full-band shifted harmonic + unshifted aperiodic residual directly in complex domain.
            re[0] = out_harm_mag[0];
            im[0] = 0.0;
            for k in 1..(BINS - 1) {
                let (sh, ch) = out_harm_phase[k].sin_cos();
                let (sa, ca) = phase[k].sin_cos();
                let rk = out_harm_mag[k] * ch + aper_mag[k] * ca;
                let ik = out_harm_mag[k] * sh + aper_mag[k] * sa;
                re[k] = rk;
                im[k] = ik;
                re[FFT_SIZE - k] = rk;
                im[FFT_SIZE - k] = -ik;
            }
            re[BINS - 1] = aper_mag[BINS - 1] * phase[BINS - 1].cos();
            im[BINS - 1] = 0.0;

            self.fft.inverse_f32(&mut re, &mut im);

            // Undo centered window `fftshift` during Hann overlap-add.
            for (m, &w) in self.window.iter().enumerate() {
                let idx = start_isize + m as isize;
                if idx >= 0 && (idx as usize) < n {
                    let i = idx as usize;
                    let shifted_idx = (m + HALF_FFT) & (FFT_SIZE - 1);
                    wet[i] += re[shifted_idx] * w;
                    win_sq_sum[i] += w * w;
                }
            }

            prev_voiced_active = is_voiced || unvoiced_hangover > 0;
            prev_synth_valid = true;
        }

        for i in 0..n {
            wet[i] = if win_sq_sum[i] > 1e-12 && wet[i].is_finite() {
                wet[i] / win_sq_sum[i]
            } else {
                dry[i]
            };
        }

        // Smooth 4 ms crossfade to bit-exact dry on pure unvoiced unity spans.
        let alpha = (1.0 - (-1.0 / (RECOMB_SMOOTH_SEC * f64::from(sample_rate_hz))).exp()) as f32;
        let is_dry_target = |idx: usize| -> f32 {
            let f0 = sample_f0_at(idx, frame_f0_hz, analysis_hop_samples);
            let r = sample_ratio_at(idx, frame_ratios, analysis_hop_samples);
            let fr = match frame_formant_ratios {
                Some(s) if !s.is_empty() => sample_ratio_at(idx, s, analysis_hop_samples),
                _ => 1.0,
            };
            let unvoiced = has_f0_track && f0 == 0.0;
            let unity =
                (r - 1.0).abs() < UNITY_REANCHOR_EPS && (fr - 1.0).abs() < UNITY_REANCHOR_EPS;
            if unvoiced && unity { 1.0 } else { 0.0 }
        };

        let mut dry_mix = is_dry_target(0);
        let mut out = vec![0.0_f32; n];
        for (i, slot) in out.iter_mut().enumerate() {
            let target = is_dry_target(i);
            dry_mix += alpha * (target - dry_mix);
            let mixed = wet[i] * (1.0 - dry_mix) + dry[i] * dry_mix;
            *slot = if mixed.is_finite() { mixed } else { dry[i] };
        }

        out
    }
}

/// Computes a single cepstrally liftered log-magnitude spectral envelope pass.
fn cepstral_lifter(
    fft: &Radix2Fft,
    log_mag: &[f32],
    q_cut: usize,
    cep_re: &mut [f32],
    cep_im: &mut [f32],
    out_log_env: &mut [f32],
) {
    cep_re[0] = log_mag[0];
    cep_im[0] = 0.0;
    for k in 1..(BINS - 1) {
        let val = log_mag[k];
        cep_re[k] = val;
        cep_re[FFT_SIZE - k] = val;
        cep_im[k] = 0.0;
        cep_im[FFT_SIZE - k] = 0.0;
    }
    cep_re[BINS - 1] = log_mag[BINS - 1];
    cep_im[BINS - 1] = 0.0;

    fft.inverse_f32(cep_re, cep_im);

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

    fft.forward_f32(cep_re, cep_im);

    for (dst, &src) in out_log_env.iter_mut().zip(cep_re.iter()) {
        *dst = if src.is_finite() { src } else { -16.0 };
    }
}

/// Refines `f0_hint` using quadratic log-magnitude peak interpolation around harmonics 1..3.
fn refine_f0_subbin(re: &[f32], im: &[f32], f0_hint: f32, sr_hz: f32) -> f32 {
    let bin_hz = sr_hz / FFT_SIZE as f32;
    let hint = if f0_hint.is_finite() && f0_hint > 40.0 {
        f0_hint
    } else {
        DEFAULT_F0_HZ
    };
    let mut weighted_sum = 0.0_f32;
    let mut weight_total = 0.0_f32;

    for h in 1..=3_u32 {
        let target_bin = (h as f32 * hint) / bin_hz;
        if target_bin < 2.0 || target_bin > (BINS - 3) as f32 {
            continue;
        }
        let half_band = (target_bin * 0.05).max(2.0).ceil() as usize;
        let center = target_bin.round() as usize;
        let lo = center.saturating_sub(half_band).max(1);
        let hi = (center + half_band).min(BINS - 2);
        let mut best_k = center.clamp(lo, hi);
        let mut best_m = 0.0_f32;
        for k in lo..=hi {
            let m = re[k].hypot(im[k]);
            if m > best_m {
                best_m = m;
                best_k = k;
            }
        }
        if best_m < 1e-6 || best_k == 0 || best_k >= BINS - 1 {
            continue;
        }
        let y0 = (re[best_k - 1].hypot(im[best_k - 1]) + LOG_MAG_FLOOR).ln();
        let y1 = (best_m + LOG_MAG_FLOOR).ln();
        let y2 = (re[best_k + 1].hypot(im[best_k + 1]) + LOG_MAG_FLOOR).ln();
        let denom = y0 - 2.0 * y1 + y2;
        let offset = if denom.abs() > 1e-6 {
            (0.5 * (y0 - y2) / denom).clamp(-0.5, 0.5)
        } else {
            0.0
        };
        let f_est = ((best_k as f32 + offset) * bin_hz) / h as f32;
        if (f_est / hint - 1.0).abs() <= 0.05 {
            let w = best_m;
            weighted_sum += w * f_est;
            weight_total += w;
        }
    }

    if weight_total > 0.0 {
        weighted_sum / weight_total
    } else {
        hint
    }
}

/// Samples the glottal-epoch phase at fractional bin `bin_f0` via complex linear interpolation.
#[inline]
fn sample_epoch_phase_reim(re: &[f32], im: &[f32], bin_f0: f32) -> f32 {
    let x = bin_f0.clamp(1.0, (BINS - 2) as f32);
    let i0 = x.floor() as usize;
    let i1 = (i0 + 1).min(BINS - 1);
    let frac = x - i0 as f32;
    let r = re[i0] + frac * (re[i1] - re[i0]);
    let i = im[i0] + frac * (im[i1] - im[i0]);
    if r.is_finite() && i.is_finite() && (r != 0.0 || i != 0.0) {
        i.atan2(r)
    } else {
        0.0
    }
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
    let pos = sample_idx as f64 / analysis_hop as f64;
    let i0 = (pos.floor() as usize).min(f0_hz.len() - 1);
    let i1 = (i0 + 1).min(f0_hz.len() - 1);
    let frac = (pos - i0 as f64).clamp(0.0, 1.0) as f32;
    let v0 = if f0_hz[i0].is_finite() && f0_hz[i0] > 0.0 {
        f0_hz[i0]
    } else {
        0.0
    };
    let v1 = if f0_hz[i1].is_finite() && f0_hz[i1] > 0.0 {
        f0_hz[i1]
    } else {
        0.0
    };
    if v0 > 0.0 && v1 > 0.0 {
        v0 + frac * (v1 - v0)
    } else if frac < 0.5 {
        v0
    } else {
        v1
    }
}

#[inline]
fn principal_arg(phase: f32) -> f32 {
    if !phase.is_finite() {
        return 0.0;
    }
    phase - TAU_F32 * (phase / TAU_F32).round()
}
