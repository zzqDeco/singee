//! Zero-latency STFT frontend room purification combining Bark-band short-lag
//! late-reverb suppression with dynamic spectral resonance attenuation.

use std::f64::consts::{PI, TAU};

use crate::domain::{MixError, RoomPurifierPort};

const FFT_SIZE: usize = 1_024;
const HALF_FFT: usize = FFT_SIZE / 2;
const BINS: usize = HALF_FFT + 1;
const HOP: usize = 256;
const MIN_PROCESS_LEN: usize = 512;

// Stage A: Bark-band short-lag late-reverb suppression.
const NUM_BANDS: usize = 20;
const BAND_MIN_HZ: f64 = 120.0;
const BAND_MAX_HZ: f64 = 12_000.0;
const REVERB_LAG_SECS: f64 = 0.032;
const REVERB_DECAY_TAU_SECS: f64 = 0.14;
const REVERB_MIN_PEAK_POWER: f64 = 1e-18;
const REVERB_PRIOR_PEAK_GATE: f64 = 0.02;
const REVERB_TAIL_MIN_PEAK_RATIO: f64 = 0.005;
const REVERB_TAIL_MAX_LAG_RATIO: f64 = 0.65;
const REVERB_SMOOTH_STEP_FLOOR: f64 = 0.25;
const REVERB_DRY_DEADZONE: f64 = 0.015;
const REVERB_ALPHA_SCALE: f64 = 1.6;
const REVERB_MAX_ALPHA: f64 = 0.60;
const REVERB_WIENER_BETA: f64 = 0.85;
const REVERB_GAIN_FLOOR_SCALE: f64 = 0.68;
const REVERB_ATTACK_SECS: f64 = 0.008;
const REVERB_ONSET_RELEASE_SECS: f64 = 0.005;
const REVERB_TAIL_RELEASE_SECS: f64 = 0.028;

// Stage B: Broadband cross-harmonic dynamic room resonance suppressor.
const LOG_MAG_FLOOR: f64 = 1e-7;
const LN_TO_DB: f64 = 8.685_889_638_065_037;
const WIDE_OCTAVE_RATIO: f64 = 2.0;
const NARROW_OCTAVE_RATIO: f64 = 1.18;
const MIN_NARROW_HALF_BINS: usize = 1;
const RESONANCE_BASE_THRESH_DB: f64 = 5.2;
const RESONANCE_RC_THRESH_SLOPE_DB: f64 = 1.4;
const RESONANCE_SLOPE: f64 = 0.78;
const RESONANCE_MAX_CUT_DB: f64 = 6.2;
const RESONANCE_ATTACK_SECS: f64 = 0.020;
const RESONANCE_RELEASE_SECS: f64 = 0.075;

/// Offline zero-latency STFT room purifier reducing late room/desk reflections and
/// boxy/nasal spectral resonances before pitch tracking and vocal polish.
#[derive(Debug, Default, Clone, Copy)]
pub struct SpectralRoomPurifier;

impl SpectralRoomPurifier {
    /// Purifies a mono vocal recording using centered 1024-point Hann STFT (`hop = 256`).
    ///
    /// Returns an empty vector for empty input. When `sample_rate_hz == 0`,
    /// `room_clarity <= 1e-4`, or `input.len() < 512`, returns a sanitized finite copy of `input`.
    pub fn purify_mono(input: &[f32], sample_rate_hz: u32, room_clarity: f32) -> Vec<f32> {
        if input.is_empty() {
            return Vec::new();
        }
        let rc = if room_clarity.is_finite() {
            f64::from(room_clarity.clamp(0.0, 1.0))
        } else {
            0.0
        };
        if sample_rate_hz == 0 || rc <= 1e-4 || input.len() < MIN_PROCESS_LEN {
            return input
                .iter()
                .map(|&s| if s.is_finite() { s } else { 0.0 })
                .collect();
        }

        let n = input.len();
        let sr = f64::from(sample_rate_hz);
        let bin_hz = sr / FFT_SIZE as f64;
        let hop_secs = HOP as f64 / sr;

        // Centered STFT padding: frame `f` is centered at sample `f * HOP` (zero latency).
        let num_frames = n.div_ceil(HOP) + 1;
        let padded_len = (num_frames - 1) * HOP + FFT_SIZE;
        let mut padded = vec![0.0_f64; padded_len];
        for (dst, &src) in padded[HALF_FFT..HALF_FFT + n].iter_mut().zip(input) {
            *dst = if src.is_finite() { f64::from(src) } else { 0.0 };
        }

        let window = build_hann_window();
        let fft = Radix2Fft::new();
        let bands = build_log_bands(sr, bin_hz);

        // Pass 1: collect 20-band STFT power envelopes for self-calibrating reverb coupling.
        let mut band_power = vec![[0.0_f64; NUM_BANDS]; num_frames];
        let mut re = [0.0_f64; FFT_SIZE];
        let mut im = [0.0_f64; FFT_SIZE];

        for (f, frame_bands) in band_power.iter_mut().enumerate() {
            let start = f * HOP;
            for m in 0..FFT_SIZE {
                re[m] = padded[start + m] * window[m];
                im[m] = 0.0;
            }
            fft.transform(&mut re, &mut im, false);
            for (b, &(lo_bin, hi_bin)) in bands.ranges.iter().enumerate() {
                let sum_p: f64 = re[lo_bin..=hi_bin]
                    .iter()
                    .zip(&im[lo_bin..=hi_bin])
                    .map(|(&r, &x)| r * r + x * x)
                    .sum();
                frame_bands[b] = sum_p;
            }
        }

        let lag_frames = ((REVERB_LAG_SECS * sr) / HOP as f64)
            .round()
            .clamp(3.0, 12.0) as usize;
        let decay = (-(HOP as f64) / (REVERB_DECAY_TAU_SECS * sr)).exp();
        let coupling = estimate_band_reverb_coupling(&band_power, lag_frames, decay);

        // Precompute Stage B zone sensitivity and index ranges per bin.
        let mut zone_weight = [0.0_f64; BINS];
        let mut wide_bounds = [(1usize, 1usize); BINS];
        let mut narrow_bounds = [(1usize, 1usize); BINS];
        for k in 1..BINS - 1 {
            let hz = k as f64 * bin_hz;
            zone_weight[k] = resonance_zone_weight(hz);
            let w_lo = ((k as f64 / WIDE_OCTAVE_RATIO).round() as usize).clamp(1, BINS - 2);
            let w_hi = ((k as f64 * WIDE_OCTAVE_RATIO).round() as usize).clamp(w_lo, BINS - 2);
            wide_bounds[k] = (w_lo, w_hi);
            let n_lo = ((k as f64 / NARROW_OCTAVE_RATIO).round() as usize)
                .min(k.saturating_sub(MIN_NARROW_HALF_BINS))
                .clamp(1, BINS - 2);
            let n_hi = ((k as f64 * NARROW_OCTAVE_RATIO).round() as usize)
                .max(k + MIN_NARROW_HALF_BINS)
                .clamp(n_lo, BINS - 2);
            narrow_bounds[k] = (n_lo, n_hi);
        }

        let g_rev_floor = (1.0 - REVERB_GAIN_FLOOR_SCALE * rc).clamp(0.0, 1.0);
        let rev_att = (-hop_secs / REVERB_ATTACK_SECS).exp();
        let rev_onset_rel = (-hop_secs / REVERB_ONSET_RELEASE_SECS).exp();
        let rev_tail_rel = (-hop_secs / REVERB_TAIL_RELEASE_SECS).exp();
        let res_thresh_db = RESONANCE_BASE_THRESH_DB - RESONANCE_RC_THRESH_SLOPE_DB * rc;
        let max_cut_db = RESONANCE_MAX_CUT_DB * rc;
        let res_att = (-hop_secs / RESONANCE_ATTACK_SECS).exp();
        let res_rel = (-hop_secs / RESONANCE_RELEASE_SECS).exp();

        let mut late_env = [0.0_f64; NUM_BANDS];
        let mut band_gain = [1.0_f64; NUM_BANDS];
        let mut raw_target_cut_db = [0.0_f64; BINS];
        let mut smooth_cut_db = [0.0_f64; BINS];
        let mut prefix_log = [0.0_f64; BINS + 1];

        let mut ola = vec![0.0_f32; padded_len];
        let mut win_sq_sum = vec![0.0_f32; padded_len];

        // Pass 2: apply Stage A late-reverb suppression + Stage B dynamic resonance cut + OLA.
        for f in 0..num_frames {
            let start = f * HOP;
            for m in 0..FFT_SIZE {
                re[m] = padded[start + m] * window[m];
                im[m] = 0.0;
            }
            fft.transform(&mut re, &mut im, false);

            for b in 0..NUM_BANDS {
                let p_lag = if f >= lag_frames {
                    band_power[f - lag_frames][b]
                } else {
                    0.0
                };
                late_env[b] = decay * late_env[b] + coupling[b] * p_lag;
                let p_now = band_power[f][b];
                let num = (p_now - REVERB_WIENER_BETA * rc * late_env[b]).max(0.0);
                let target_bg = (num / p_now.max(REVERB_MIN_PEAK_POWER))
                    .sqrt()
                    .clamp(g_rev_floor, 1.0);
                let bg_coeff = if target_bg < band_gain[b] {
                    rev_att
                } else if p_now > 2.0 * late_env[b] {
                    rev_onset_rel
                } else {
                    rev_tail_rel
                };
                band_gain[b] = bg_coeff * band_gain[b] + (1.0 - bg_coeff) * target_bg;
            }

            prefix_log[0] = 0.0;
            for k in 0..BINS {
                let mag = (re[k] * re[k] + im[k] * im[k]).sqrt();
                prefix_log[k + 1] = prefix_log[k] + (mag + LOG_MAG_FLOOR).ln();
            }

            raw_target_cut_db[0] = 0.0;
            raw_target_cut_db[BINS - 1] = 0.0;
            for k in 1..BINS - 1 {
                let w_zone = zone_weight[k];
                raw_target_cut_db[k] = if w_zone > 0.0 {
                    let (w_lo, w_hi) = wide_bounds[k];
                    let (n_lo, n_hi) = narrow_bounds[k];
                    let wide_avg =
                        (prefix_log[w_hi + 1] - prefix_log[w_lo]) / (w_hi - w_lo + 1) as f64;
                    let narrow_avg =
                        (prefix_log[n_hi + 1] - prefix_log[n_lo]) / (n_hi - n_lo + 1) as f64;
                    let excess_db = (narrow_avg - wide_avg) * LN_TO_DB - res_thresh_db;
                    (excess_db * RESONANCE_SLOPE * w_zone).clamp(0.0, max_cut_db)
                } else {
                    0.0
                };
            }

            for k in 1..BINS - 1 {
                let lut = &bands.bin_interp[k];
                let g_rev_bin =
                    lut.unity_weight + lut.w0 * band_gain[lut.b0] + lut.w1 * band_gain[lut.b1];
                let target_cut_db = 0.15 * raw_target_cut_db[k - 1]
                    + 0.70 * raw_target_cut_db[k]
                    + 0.15 * raw_target_cut_db[k + 1];

                let coeff = if target_cut_db > smooth_cut_db[k] {
                    res_att
                } else {
                    res_rel
                };
                smooth_cut_db[k] = coeff * smooth_cut_db[k] + (1.0 - coeff) * target_cut_db;

                let res_gain = if smooth_cut_db[k] > 1e-6 {
                    10.0_f64.powf(-smooth_cut_db[k] / 20.0)
                } else {
                    1.0
                };
                let total_gain = g_rev_bin * res_gain;

                re[k] *= total_gain;
                im[k] *= total_gain;
                let mirror = FFT_SIZE - k;
                re[mirror] *= total_gain;
                im[mirror] *= total_gain;
            }

            fft.transform(&mut re, &mut im, true);
            for m in 0..FFT_SIZE {
                let w = window[m];
                let idx = start + m;
                ola[idx] += (re[m] * w) as f32;
                win_sq_sum[idx] += (w * w) as f32;
            }
        }

        let mut out = Vec::with_capacity(n);
        for (&acc, &denom) in ola[HALF_FFT..HALF_FFT + n]
            .iter()
            .zip(&win_sq_sum[HALF_FFT..HALF_FFT + n])
        {
            let sample = if denom > 1e-12 { acc / denom } else { 0.0 };
            out.push(if sample.is_finite() { sample } else { 0.0 });
        }
        out
    }
}

impl RoomPurifierPort for SpectralRoomPurifier {
    fn purify_room(
        &self,
        samples: &[f32],
        sample_rate_hz: u32,
        room_clarity: f32,
    ) -> Result<Vec<f32>, MixError> {
        if sample_rate_hz == 0 {
            return Err(MixError::InvalidSampleRate);
        }
        Ok(Self::purify_mono(samples, sample_rate_hz, room_clarity))
    }
}

#[derive(Clone, Copy)]
struct BinBandInterp {
    b0: usize,
    b1: usize,
    w0: f64,
    w1: f64,
    unity_weight: f64,
}

impl BinBandInterp {
    const UNITY: Self = Self {
        b0: 0,
        b1: 0,
        w0: 0.0,
        w1: 0.0,
        unity_weight: 1.0,
    };
}

struct LogBandLayout {
    ranges: [(usize, usize); NUM_BANDS],
    bin_interp: [BinBandInterp; BINS],
}

fn build_log_bands(sr: f64, bin_hz: f64) -> LogBandLayout {
    let f_lo = BAND_MIN_HZ.min(0.20 * sr).max(1.0);
    let f_hi = BAND_MAX_HZ.min(0.45 * sr).max(f_lo * 1.1);
    let log_ratio = (f_hi / f_lo).ln().max(1e-9);
    let inv_log_span = 1.0 / log_ratio;
    let mut ranges = [(1usize, 1usize); NUM_BANDS];
    for (b, slot) in ranges.iter_mut().enumerate() {
        let b_lo_hz = f_lo * (log_ratio * b as f64 / NUM_BANDS as f64).exp();
        let b_hi_hz = f_lo * (log_ratio * (b + 1) as f64 / NUM_BANDS as f64).exp();
        let lo_bin = ((b_lo_hz / bin_hz).floor() as usize).clamp(1, BINS - 2);
        let hi_bin = ((b_hi_hz / bin_hz).ceil() as usize).clamp(lo_bin, BINS - 2);
        *slot = (lo_bin, hi_bin);
    }

    let low_taper = f_lo * 0.7;
    let high_taper = f_hi * 1.25;
    let mut bin_interp = [BinBandInterp::UNITY; BINS];
    for (k, slot) in bin_interp.iter_mut().enumerate().take(BINS - 1).skip(1) {
        let hz = k as f64 * bin_hz;
        if hz <= low_taper || hz >= high_taper {
            *slot = BinBandInterp::UNITY;
        } else if hz < f_lo {
            let t = ((hz - low_taper) / (f_lo - low_taper)).clamp(0.0, 1.0);
            let w = 0.5 * (1.0 - (PI * t).cos());
            *slot = BinBandInterp {
                b0: 0,
                b1: 0,
                w0: w,
                w1: 0.0,
                unity_weight: 1.0 - w,
            };
        } else if hz > f_hi {
            let t = ((hz - f_hi) / (high_taper - f_hi)).clamp(0.0, 1.0);
            let w = 0.5 * (1.0 + (PI * t).cos());
            *slot = BinBandInterp {
                b0: NUM_BANDS - 1,
                b1: 0,
                w0: w,
                w1: 0.0,
                unity_weight: 1.0 - w,
            };
        } else {
            let pos = (hz / f_lo).ln() * inv_log_span * NUM_BANDS as f64 - 0.5;
            if pos <= 0.0 {
                *slot = BinBandInterp {
                    b0: 0,
                    b1: 0,
                    w0: 1.0,
                    w1: 0.0,
                    unity_weight: 0.0,
                };
            } else if pos >= (NUM_BANDS - 1) as f64 {
                *slot = BinBandInterp {
                    b0: NUM_BANDS - 1,
                    b1: 0,
                    w0: 1.0,
                    w1: 0.0,
                    unity_weight: 0.0,
                };
            } else {
                let b0 = pos.floor() as usize;
                let frac = pos - b0 as f64;
                *slot = BinBandInterp {
                    b0,
                    b1: b0 + 1,
                    w0: 1.0 - frac,
                    w1: frac,
                    unity_weight: 0.0,
                };
            }
        }
    }

    LogBandLayout { ranges, bin_interp }
}

fn estimate_band_reverb_coupling(
    band_power: &[[f64; NUM_BANDS]],
    lag_frames: usize,
    decay: f64,
) -> [f64; NUM_BANDS] {
    let mut coupling = [0.0_f64; NUM_BANDS];
    let num_frames = band_power.len();
    if num_frames <= lag_frames {
        return coupling;
    }

    let min_sustain_frames = (lag_frames as f64 * 1.5).max(3.0);
    for (b, coupling_slot) in coupling.iter_mut().enumerate() {
        let peak = band_power
            .iter()
            .map(|frame| frame[b])
            .fold(0.0_f64, f64::max);
        if peak <= REVERB_MIN_PEAK_POWER {
            continue;
        }
        let prior_gate = REVERB_PRIOR_PEAK_GATE * peak;
        let tail_min = REVERB_TAIL_MIN_PEAK_RATIO * peak;

        let mut ratio_sum = 0.0_f64;
        let mut denom = 0.0_f64;
        let mut smooth_tail_frames = 0usize;

        for f in lag_frames..num_frames {
            let p_prev = band_power[f - lag_frames][b];
            let p_now = band_power[f][b];
            if p_prev > prior_gate && p_now < REVERB_TAIL_MAX_LAG_RATIO * p_prev {
                denom += 1.0;
                if p_now > tail_min && p_now >= REVERB_SMOOTH_STEP_FLOOR * band_power[f - 1][b] {
                    ratio_sum += p_now / p_prev;
                    smooth_tail_frames += 1;
                }
            }
        }

        if denom > 0.0 && smooth_tail_frames > 0 {
            let avg_ratio = ratio_sum / denom;
            let sustain_weight = (smooth_tail_frames as f64 / min_sustain_frames).min(1.0);
            let effective_ratio = avg_ratio * sustain_weight;
            let alpha = ((effective_ratio - REVERB_DRY_DEADZONE).max(0.0) * REVERB_ALPHA_SCALE)
                .clamp(0.0, REVERB_MAX_ALPHA);
            *coupling_slot = (1.0 - decay) * alpha;
        }
    }
    coupling
}

#[inline]
fn resonance_zone_weight(hz: f64) -> f64 {
    if (190.0..=680.0).contains(&hz) {
        1.0
    } else if (130.0..190.0).contains(&hz) {
        let t = (hz - 130.0) / (190.0 - 130.0);
        0.5 * (1.0 - (PI * t).cos())
    } else if (680.0..950.0).contains(&hz) {
        let t = (hz - 680.0) / (950.0 - 680.0);
        0.5 * (1.0 + (PI * t).cos())
    } else if (2_400.0..=4_600.0).contains(&hz) {
        0.72
    } else if (1_800.0..2_400.0).contains(&hz) {
        let t = (hz - 1_800.0) / (2_400.0 - 1_800.0);
        0.72 * 0.5 * (1.0 - (PI * t).cos())
    } else if (4_600.0..5_800.0).contains(&hz) {
        let t = (hz - 4_600.0) / (5_800.0 - 4_600.0);
        0.72 * 0.5 * (1.0 + (PI * t).cos())
    } else {
        0.0
    }
}

fn build_hann_window() -> [f64; FFT_SIZE] {
    let mut win = [0.0_f64; FFT_SIZE];
    for (m, slot) in win.iter_mut().enumerate() {
        *slot = 0.5 * (1.0 - (TAU * m as f64 / FFT_SIZE as f64).cos());
    }
    win
}

/// Self-contained iterative radix-2 Cooley-Tukey FFT with precomputed twiddle tables.
struct Radix2Fft {
    cos_table: [f64; HALF_FFT],
    sin_table: [f64; HALF_FFT],
}

impl Radix2Fft {
    fn new() -> Self {
        let mut cos_table = [0.0_f64; HALF_FFT];
        let mut sin_table = [0.0_f64; HALF_FFT];
        for (k, (c_slot, s_slot)) in cos_table.iter_mut().zip(sin_table.iter_mut()).enumerate() {
            let angle = TAU * k as f64 / FFT_SIZE as f64;
            let (s, c) = angle.sin_cos();
            *c_slot = c;
            *s_slot = s;
        }
        Self {
            cos_table,
            sin_table,
        }
    }

    fn transform(&self, re: &mut [f64; FFT_SIZE], im: &mut [f64; FFT_SIZE], inverse: bool) {
        let mut j = 0usize;
        for i in 1..FFT_SIZE {
            let mut bit = HALF_FFT;
            while j & bit != 0 {
                j ^= bit;
                bit >>= 1;
            }
            j ^= bit;
            if i < j {
                re.swap(i, j);
                im.swap(i, j);
            }
        }

        let sign = if inverse { 1.0 } else { -1.0 };
        let mut len = 2usize;
        while len <= FFT_SIZE {
            let half = len >> 1;
            let twiddle_step = FFT_SIZE / len;
            let mut start = 0usize;
            while start < FFT_SIZE {
                for k in 0..half {
                    let tw_idx = k * twiddle_step;
                    let w_re = self.cos_table[tw_idx];
                    let w_im = sign * self.sin_table[tw_idx];
                    let u_idx = start + k;
                    let v_idx = u_idx + half;
                    let v_re = re[v_idx];
                    let v_im = im[v_idx];
                    let t_re = w_re * v_re - w_im * v_im;
                    let t_im = w_re * v_im + w_im * v_re;
                    let u_re = re[u_idx];
                    let u_im = im[u_idx];
                    re[u_idx] = u_re + t_re;
                    im[u_idx] = u_im + t_im;
                    re[v_idx] = u_re - t_re;
                    im[v_idx] = u_im - t_im;
                }
                start += len;
            }
            len <<= 1;
        }

        if inverse {
            let inv_n = 1.0 / FFT_SIZE as f64;
            for (r, x) in re.iter_mut().zip(im.iter_mut()) {
                *r *= inv_n;
                *x *= inv_n;
            }
        }
    }
}
