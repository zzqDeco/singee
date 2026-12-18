//! FFT-accelerated YIN + Viterbi fundamental-frequency estimator.

use crate::domain::{PitchError, PitchEstimatorPort, PitchFrame, hz_to_midi, midi_to_hz};

use super::fft::Radix2Fft;

const BASE_SR: f64 = 48_000.0;
const BASE_HOP: usize = 480;
const WIN_LEN: usize = 2048;
const HALF_LEN: usize = 1024;
const BASE_TAU_MIN: usize = 46;
const BASE_TAU_MAX: usize = 738;
const FFT_LEN: usize = 4096;

const MIN_RMS_FLOOR: f64 = 1e-4;
const RMS_GATE_DB: f64 = -32.0;
const MAX_ZCR: f64 = 0.22;
const CMNDF_THRESHOLD: f64 = 0.32;
const MAX_CANDIDATES: usize = 4;

#[derive(Debug, Clone, Copy)]
struct Candidate {
    midi: f32,
    cmndf_val: f32,
    tau_ref: f64,
}

/// Reusable `f64` scratch buffers for computing the linear YIN difference function via FFT.
pub(crate) struct YinScratch {
    a_re: Vec<f64>,
    a_im: Vec<f64>,
    b_re: Vec<f64>,
    b_im: Vec<f64>,
    sq_prefix: Vec<f64>,
}

impl YinScratch {
    pub(crate) fn new(fft_len: usize, win_len: usize) -> Self {
        Self {
            a_re: vec![0.0; fft_len],
            a_im: vec![0.0; fft_len],
            b_re: vec![0.0; fft_len],
            b_im: vec![0.0; fft_len],
            sq_prefix: vec![0.0; win_len + 1],
        }
    }
}

/// Computes the exact linear YIN difference function
/// `d[tau] = sum_{j=0}^{half-1} (x[j] - x[j + tau])^2` for `tau in 0..=tau_max` using a
/// zero-padded cross-correlation FFT and an `f64` prefix sum of squares.
pub(crate) fn yin_difference_fft(
    fft: &Radix2Fft,
    x: &[f64],
    half: usize,
    tau_max: usize,
    out_d: &mut [f64],
    scratch: &mut YinScratch,
) {
    let b_len = half + tau_max;
    if fft.len() < b_len || x.len() < b_len || out_d.len() <= tau_max {
        out_d.fill(0.0);
        return;
    }

    scratch.sq_prefix[0] = 0.0;
    for i in 0..b_len {
        scratch.sq_prefix[i + 1] = scratch.sq_prefix[i] + x[i] * x[i];
    }

    scratch.a_re.fill(0.0);
    scratch.a_im.fill(0.0);
    scratch.b_re.fill(0.0);
    scratch.b_im.fill(0.0);

    scratch.a_re[..half].copy_from_slice(&x[..half]);
    scratch.b_re[..b_len].copy_from_slice(&x[..b_len]);

    fft.forward_f64(&mut scratch.a_re, &mut scratch.a_im);
    fft.forward_f64(&mut scratch.b_re, &mut scratch.b_im);

    // R = IFFT(conj(A) * B)
    for k in 0..fft.len() {
        let ar = scratch.a_re[k];
        let ai = scratch.a_im[k];
        let br = scratch.b_re[k];
        let bi = scratch.b_im[k];
        scratch.a_re[k] = ar * br + ai * bi;
        scratch.a_im[k] = ar * bi - ai * br;
    }

    fft.inverse_f64(&mut scratch.a_re, &mut scratch.a_im);

    let e0 = scratch.sq_prefix[half];
    out_d[0] = 0.0;
    for (tau, slot) in out_d.iter_mut().enumerate().take(tau_max + 1).skip(1) {
        let e_tau = scratch.sq_prefix[tau + half] - scratch.sq_prefix[tau];
        let val = e0 + e_tau - 2.0 * scratch.a_re[tau];
        *slot = if val.is_finite() { val.max(0.0) } else { 0.0 };
    }
}

/// Pure-Rust FFT-YIN + Viterbi pitch estimator implementing [`PitchEstimatorPort`].
#[derive(Debug, Clone)]
pub struct YinViterbiPitchEstimator {
    fft: Radix2Fft,
}

impl Default for YinViterbiPitchEstimator {
    fn default() -> Self {
        Self::new()
    }
}

impl YinViterbiPitchEstimator {
    /// Constructs a new estimator with a precomputed `4096`-point radix-2 FFT.
    pub fn new() -> Self {
        Self {
            fft: Radix2Fft::new(FFT_LEN),
        }
    }
}

impl PitchEstimatorPort for YinViterbiPitchEstimator {
    fn estimate_f0(
        &self,
        samples: &[f32],
        sample_rate_hz: u32,
    ) -> Result<Vec<PitchFrame>, PitchError> {
        if samples.is_empty() {
            return Err(PitchError::EmptyInput);
        }
        if sample_rate_hz == 0 {
            return Err(PitchError::EngineUnavailable);
        }

        let sr = f64::from(sample_rate_hz);
        let (hop, tau_min, tau_max) = if sample_rate_hz == 48_000 {
            (BASE_HOP, BASE_TAU_MIN, BASE_TAU_MAX)
        } else {
            let scale = sr / BASE_SR;
            let hop = (BASE_HOP as f64 * scale).round().max(1.0) as usize;
            let tau_max =
                ((BASE_TAU_MAX as f64 * scale).round() as usize).clamp(2, WIN_LEN - HALF_LEN);
            let tau_min = ((BASE_TAU_MIN as f64 * scale).round() as usize)
                .clamp(1, tau_max.saturating_sub(1).max(1));
            (hop, tau_min, tau_max)
        };

        let n = samples.len();
        let num_frames = n.div_ceil(hop);
        let hop_ms = hop as f64 * 1000.0 / sr;

        let mut frames: Vec<PitchFrame> = (0..num_frames)
            .map(|k| PitchFrame {
                time_ms: k as f64 * hop_ms,
                frequency_hz: 0.0,
                confidence: 0.0,
            })
            .collect();

        // Sanitize non-finite samples and compute cumulative energy for fast frame RMS.
        let mut clean = Vec::with_capacity(n);
        let mut sq_prefix = Vec::with_capacity(n + 1);
        sq_prefix.push(0.0_f64);
        let mut acc = 0.0_f64;
        for &s in samples {
            let v = if s.is_finite() { s } else { 0.0 };
            clean.push(v);
            let vf = f64::from(v);
            acc += vf * vf;
            sq_prefix.push(acc);
        }

        let mut frame_rms = Vec::with_capacity(num_frames);
        let mut active_rms = Vec::new();
        for k in 0..num_frames {
            let center = k * hop;
            let lo = center.saturating_sub(HALF_LEN);
            let hi = (center + HALF_LEN).min(n);
            let energy = (sq_prefix[hi] - sq_prefix[lo]).max(0.0);
            let rms = (energy / WIN_LEN as f64).sqrt();
            let rms = if rms.is_finite() { rms } else { 0.0 };
            frame_rms.push(rms);
            if rms > MIN_RMS_FLOOR {
                active_rms.push(rms);
            }
        }

        if active_rms.is_empty() || tau_max <= tau_min {
            return Ok(frames);
        }

        active_rms.sort_by(f64::total_cmp);
        let p85 = percentile_sorted(&active_rms, 0.85);
        let rms_gate = (p85 * 10.0_f64.powf(RMS_GATE_DB / 20.0)).max(MIN_RMS_FLOOR);

        let mut window_buf = vec![0.0_f64; WIN_LEN];
        let mut diff_buf = vec![0.0_f64; tau_max + 1];
        let mut cmndf = vec![1.0_f64; tau_max + 1];
        let mut scratch = YinScratch::new(FFT_LEN, WIN_LEN);
        let mut all_candidates: Vec<Vec<Candidate>> = vec![Vec::new(); num_frames];

        for (k, &rms) in frame_rms.iter().enumerate() {
            if rms < rms_gate {
                continue;
            }

            let center = k * hop;
            fill_centered_window(&clean, center, &mut window_buf);

            if zero_crossing_rate(&window_buf) > MAX_ZCR {
                continue;
            }

            yin_difference_fft(
                &self.fft,
                &window_buf,
                HALF_LEN,
                tau_max,
                &mut diff_buf,
                &mut scratch,
            );

            cmndf[0] = 1.0;
            let mut running_sum = 0.0_f64;
            for tau in 1..=tau_max {
                running_sum += diff_buf[tau];
                cmndf[tau] = if running_sum > 1e-18 {
                    let c = diff_buf[tau] * (tau as f64) / running_sum;
                    if c.is_finite() { c.max(0.0) } else { 1.0 }
                } else {
                    1.0
                };
            }

            all_candidates[k] = extract_candidates(&cmndf, tau_min, tau_max, sr);
        }

        // Run Viterbi DP across each contiguous run of frames having >= 1 candidate.
        let mut k = 0;
        while k < num_frames {
            if all_candidates[k].is_empty() {
                k += 1;
                continue;
            }
            let run_start = k;
            while k < num_frames && !all_candidates[k].is_empty() {
                k += 1;
            }
            decode_viterbi_run(
                &all_candidates[run_start..k],
                tau_max as f64,
                &mut frames[run_start..k],
            );
        }

        Ok(frames)
    }
}

fn fill_centered_window(samples: &[f32], center: usize, out: &mut [f64]) {
    let n = samples.len();
    let half = out.len() / 2;
    let start_isize = center as isize - half as isize;
    for (i, slot) in out.iter_mut().enumerate() {
        let idx = start_isize + i as isize;
        *slot = if idx >= 0 && (idx as usize) < n {
            f64::from(samples[idx as usize])
        } else {
            0.0
        };
    }
}

fn zero_crossing_rate(x: &[f64]) -> f64 {
    if x.len() < 2 {
        return 0.0;
    }
    let mut crossings = 0_usize;
    let mut prev_pos = x[0] >= 0.0;
    for &sample in &x[1..] {
        let pos = sample >= 0.0;
        if pos != prev_pos {
            crossings += 1;
            prev_pos = pos;
        }
    }
    crossings as f64 / (x.len() - 1) as f64
}

fn percentile_sorted(sorted: &[f64], q: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    if sorted.len() == 1 {
        return sorted[0];
    }
    let pos = q.clamp(0.0, 1.0) * (sorted.len() - 1) as f64;
    let lo = pos.floor() as usize;
    let hi = pos.ceil().min((sorted.len() - 1) as f64) as usize;
    let frac = pos - lo as f64;
    sorted[lo] + frac * (sorted[hi] - sorted[lo])
}

fn extract_candidates(cmndf: &[f64], tau_min: usize, tau_max: usize, sr: f64) -> Vec<Candidate> {
    let mut raw: Vec<Candidate> = Vec::new();
    let upper = tau_max.min(cmndf.len().saturating_sub(2));
    let lower = tau_min.max(1);

    for tau in lower..=upper {
        let y1 = cmndf[tau];
        if y1 >= CMNDF_THRESHOLD {
            continue;
        }
        let y0 = cmndf[tau - 1];
        let y2 = cmndf[tau + 1];
        if y1 <= y0 && y1 < y2 {
            let denom = y0 - 2.0 * y1 + y2;
            let delta = if denom.abs() > 1e-12 {
                (0.5 * (y0 - y2) / denom).clamp(-0.5, 0.5)
            } else {
                0.0
            };
            let tau_ref = tau as f64 + delta;
            if tau_ref < tau_min as f64 || tau_ref > tau_max as f64 || !tau_ref.is_finite() {
                continue;
            }
            let val_ref =
                (y1 + 0.5 * (y2 - y0) * delta + 0.5 * denom * delta * delta).clamp(0.0, 1.0);
            let hz = (sr / tau_ref) as f32;
            let midi = hz_to_midi(hz);
            if midi.is_finite() && hz > 0.0 {
                raw.push(Candidate {
                    midi,
                    cmndf_val: val_ref as f32,
                    tau_ref,
                });
            }
        }
    }

    if raw.len() <= MAX_CANDIDATES {
        return raw;
    }

    // Preserve the earliest strong YIN minimum (true fundamental before integer-multiple lags),
    // then fill remaining slots by lowest CMNDF value.
    let earliest_strong = raw
        .iter()
        .position(|c| f64::from(c.cmndf_val) < 0.15)
        .unwrap_or(0);
    let primary = raw.remove(earliest_strong);

    raw.sort_by(|a, b| a.cmndf_val.total_cmp(&b.cmndf_val));
    raw.truncate(MAX_CANDIDATES - 1);
    raw.insert(0, primary);
    raw
}

fn emission_cost(cands: &[Candidate], idx: usize, tau_max: f64) -> f64 {
    let c = cands[idx];
    let mut cost = f64::from(c.cmndf_val) * 2.5;
    if !(40.0..=84.0).contains(&c.midi) {
        cost += 0.15;
    }
    // Slight preference for the true fundamental over equal-quality integer-multiple lags
    // (subharmonics) while leaving genuinely stronger lower fundamentals unaffected.
    for other in cands {
        if other.tau_ref < c.tau_ref
            && other.cmndf_val < 0.12
            && other.cmndf_val <= c.cmndf_val + 0.02
        {
            let ratio = c.tau_ref / other.tau_ref;
            let mult = ratio.round();
            if mult >= 2.0 && (c.tau_ref / (other.tau_ref * mult) - 1.0).abs() < 0.05 {
                cost += 0.15;
                break;
            }
        }
    }
    cost + 1e-4 * (c.tau_ref / tau_max.max(1.0))
}

#[inline]
fn transition_cost(prev_midi: f32, cur_midi: f32) -> f64 {
    let diff = f64::from((cur_midi - prev_midi).abs());
    let mut cost = 0.12 * diff;
    if diff > 2.2 {
        cost += 0.65 * (diff - 2.2);
    }
    if (diff - 12.0).abs() < 1.5 {
        cost += 2.5;
    }
    cost
}

fn decode_viterbi_run(run: &[Vec<Candidate>], tau_max: f64, out_frames: &mut [PitchFrame]) {
    let len = run.len();
    if len == 0 {
        return;
    }

    let mut back: Vec<[u8; MAX_CANDIDATES]> = vec![[0; MAX_CANDIDATES]; len];
    let mut prev_cost = [f64::INFINITY; MAX_CANDIDATES];
    let mut cur_cost = [f64::INFINITY; MAX_CANDIDATES];

    for (j, slot) in prev_cost.iter_mut().enumerate().take(run[0].len()) {
        *slot = emission_cost(&run[0], j, tau_max);
    }

    for t in 1..len {
        let prev_cands = &run[t - 1];
        let cur_cands = &run[t];
        cur_cost.fill(f64::INFINITY);

        for (j, cur_c) in cur_cands.iter().enumerate() {
            let emit = emission_cost(cur_cands, j, tau_max);
            let mut best_val = f64::INFINITY;
            let mut best_prev = 0_usize;
            for (i, prev_c) in prev_cands.iter().enumerate() {
                let total = prev_cost[i] + transition_cost(prev_c.midi, cur_c.midi) + emit;
                if total < best_val {
                    best_val = total;
                    best_prev = i;
                }
            }
            cur_cost[j] = best_val;
            back[t][j] = best_prev as u8;
        }

        prev_cost = cur_cost;
    }

    let last_cands = &run[len - 1];
    let mut best_idx = 0_usize;
    let mut best_val = f64::INFINITY;
    for (j, &cost) in prev_cost.iter().enumerate().take(last_cands.len()) {
        if cost < best_val {
            best_val = cost;
            best_idx = j;
        }
    }

    for t in (0..len).rev() {
        let chosen = run[t][best_idx];
        out_frames[t].frequency_hz = midi_to_hz(chosen.midi);
        out_frames[t].confidence = (1.0 - chosen.cmndf_val).clamp(0.0, 1.0);
        if t > 0 {
            best_idx = back[t][best_idx] as usize;
        }
    }
}
