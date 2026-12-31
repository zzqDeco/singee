//! Krumhansl-Kessler tonal profile correlation, Viterbi key-modulation decoding, and F0 key estimation.

use super::{KeyEstimate, KeySegment, ScaleKind, hz_to_midi};

const KK_MAJOR: [f64; 12] = [
    6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88,
];

const KK_MINOR: [f64; 12] = [
    6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17,
];

const F0_HISTOGRAM_SIGMA_ST: f64 = 0.25;
const NUM_KEY_STATES: usize = 24;
const KEY_MODULATION_PENALTY: f64 = 0.38;
const MIN_TOTAL_MS_FOR_FLIP_ABSORB: f64 = 12_000.0;
const STRAY_KEY_FLIP_MAX_MS: f64 = 6_000.0;

/// Computes Pearson correlations of a 12-bin chroma vector against all 24 Krumhansl-Kessler
/// key profiles (`0..12` = C..B Major, `12..24` = C..B Minor).
pub fn correlate_all_keys(chroma: &[f64; 12]) -> [f64; NUM_KEY_STATES] {
    let mut out = [0.0_f64; NUM_KEY_STATES];
    let mut x = [0.0_f64; 12];
    let mut mean_x = 0.0_f64;
    for (dst, &src) in x.iter_mut().zip(chroma.iter()) {
        let v = if src.is_finite() { src } else { 0.0 };
        *dst = v;
        mean_x += v;
    }
    mean_x /= 12.0;

    let mut dx = [0.0_f64; 12];
    let mut var_x = 0.0_f64;
    for i in 0..12 {
        let d = x[i] - mean_x;
        dx[i] = d;
        var_x += d * d;
    }

    if var_x <= 1e-18 || !var_x.is_finite() {
        return out;
    }

    for (offset, profile) in [(0_usize, &KK_MAJOR), (12_usize, &KK_MINOR)] {
        let mean_y = profile.iter().sum::<f64>() / 12.0;
        let mut dy = [0.0_f64; 12];
        let mut var_y = 0.0_f64;
        for i in 0..12 {
            let d = profile[i] - mean_y;
            dy[i] = d;
            var_y += d * d;
        }
        let denom = (var_x * var_y).sqrt();
        if denom <= 1e-18 || !denom.is_finite() {
            continue;
        }

        for root in 0..12_usize {
            let mut cov = 0.0_f64;
            for i in 0..12_usize {
                cov += dx[(root + i) % 12] * dy[i];
            }
            let r = cov / denom;
            out[offset + root] = if r.is_finite() {
                r.clamp(-1.0, 1.0)
            } else {
                0.0
            };
        }
    }

    out
}

/// Estimates the musical key by Pearson-correlating a 12-bin chroma vector against all 24
/// Krumhansl-Kessler major and minor key profiles.
pub fn correlate_krumhansl_kessler(chroma: &[f64; 12]) -> KeyEstimate {
    let mut mean_x = 0.0_f64;
    let mut x = [0.0_f64; 12];
    for (dst, &src) in x.iter_mut().zip(chroma.iter()) {
        let v = if src.is_finite() { src } else { 0.0 };
        *dst = v;
        mean_x += v;
    }
    mean_x /= 12.0;
    let var_x: f64 = x.iter().map(|&v| (v - mean_x).powi(2)).sum();
    if var_x <= 1e-18 || !var_x.is_finite() {
        return KeyEstimate {
            root_midi: 0,
            is_minor: false,
            confidence: 0.0,
        };
    }

    let scores = correlate_all_keys(chroma);
    let mut best_idx = 0_usize;
    let mut best_r = f64::NEG_INFINITY;
    for (idx, &r) in scores.iter().enumerate() {
        if r.is_finite() && r > best_r {
            best_r = r;
            best_idx = idx;
        }
    }

    let confidence = if best_r.is_finite() {
        (best_r as f32).clamp(0.0, 1.0)
    } else {
        0.0
    };

    KeyEstimate {
        root_midi: (best_idx % 12) as u8,
        is_minor: best_idx >= 12,
        confidence,
    }
}

#[derive(Debug, Clone, Copy)]
struct KeyRun {
    start_ms: f64,
    end_ms: f64,
    state: usize,
}

/// Decodes a sequence of `(start_ms, end_ms, chroma_12)` windows into contiguous key segments
/// using a 24-state Viterbi decoder with modulation penalty `0.38`, merging identical adjacent
/// segments and absorbing `< 6000 ms` stray flips when total duration is `>= 12_000 ms`.
pub fn decode_key_segments_viterbi(window_chromas: &[(f64, f64, [f64; 12])]) -> Vec<KeySegment> {
    let valid: Vec<(f64, f64, [f64; 12])> = window_chromas
        .iter()
        .copied()
        .filter(|&(start_ms, end_ms, _)| {
            start_ms.is_finite() && end_ms.is_finite() && end_ms > start_ms
        })
        .collect();

    if valid.is_empty() {
        return Vec::new();
    }

    let t_len = valid.len();
    let mut back: Vec<[u8; NUM_KEY_STATES]> = vec![[0; NUM_KEY_STATES]; t_len];
    let mut prev_score = correlate_all_keys(&valid[0].2);
    let mut cur_score = [0.0_f64; NUM_KEY_STATES];

    for t in 1..t_len {
        let emission = correlate_all_keys(&valid[t].2);
        for s in 0..NUM_KEY_STATES {
            let mut best_val = f64::NEG_INFINITY;
            let mut best_prev = 0_usize;
            for (p, &p_score) in prev_score.iter().enumerate() {
                let penalty = if p == s { 0.0 } else { KEY_MODULATION_PENALTY };
                let cand = p_score - penalty;
                if cand > best_val {
                    best_val = cand;
                    best_prev = p;
                }
            }
            cur_score[s] = best_val + emission[s];
            back[t][s] = best_prev as u8;
        }
        prev_score = cur_score;
    }

    let mut best_state = 0_usize;
    let mut best_final = f64::NEG_INFINITY;
    for (s, &score) in prev_score.iter().enumerate() {
        if score > best_final {
            best_final = score;
            best_state = s;
        }
    }

    let mut states = vec![0_usize; t_len];
    for t in (0..t_len).rev() {
        states[t] = best_state;
        if t > 0 {
            best_state = back[t][best_state] as usize;
        }
    }

    // Group consecutive windows sharing the same decoded key state.
    let mut runs: Vec<KeyRun> = Vec::new();
    for (idx, &(start_ms, end_ms, _)) in valid.iter().enumerate() {
        let state = states[idx];
        if let Some(last) = runs.last_mut()
            && last.state == state
        {
            if end_ms > last.end_ms {
                last.end_ms = end_ms;
            }
        } else {
            runs.push(KeyRun {
                start_ms,
                end_ms,
                state,
            });
        }
    }

    // Resolve overlapping sliding-window boundaries cleanly at the midpoint so segments are
    // contiguous without overlap while leaving non-overlapping boundaries intact.
    for idx in 0..runs.len().saturating_sub(1) {
        if runs[idx].end_ms > runs[idx + 1].start_ms {
            let lo = runs[idx].start_ms;
            let hi = runs[idx + 1].end_ms;
            let mid = (0.5 * (runs[idx].end_ms + runs[idx + 1].start_ms)).clamp(lo, hi);
            runs[idx].end_ms = mid;
            runs[idx + 1].start_ms = mid;
        }
    }
    runs.retain(|r| r.end_ms > r.start_ms);
    merge_adjacent_key_runs(&mut runs);

    let total_duration_ms = match (runs.first(), runs.last()) {
        (Some(first), Some(last)) => (last.end_ms - first.start_ms).max(0.0),
        _ => 0.0,
    };

    // Absorb tiny (< 6000 ms) stray key flips into neighbors when total duration >= 12_000 ms.
    if total_duration_ms >= MIN_TOTAL_MS_FOR_FLIP_ABSORB {
        while runs.len() > 1 {
            let shortest = runs
                .iter()
                .enumerate()
                .filter(|(_, r)| (r.end_ms - r.start_ms) < STRAY_KEY_FLIP_MAX_MS)
                .min_by(|(_, a), (_, b)| {
                    (a.end_ms - a.start_ms).total_cmp(&(b.end_ms - b.start_ms))
                })
                .map(|(i, _)| i);

            let Some(idx) = shortest else {
                break;
            };

            let run = runs[idx];
            if idx == 0 {
                runs[1].start_ms = run.start_ms;
                runs.remove(0);
            } else if idx + 1 == runs.len() {
                runs[idx - 1].end_ms = run.end_ms;
                runs.remove(idx);
            } else {
                let left = runs[idx - 1];
                let right = runs[idx + 1];
                if left.state == right.state {
                    runs[idx - 1].end_ms = right.end_ms;
                    runs.remove(idx + 1);
                    runs.remove(idx);
                } else if (left.end_ms - left.start_ms) >= (right.end_ms - right.start_ms) {
                    runs[idx - 1].end_ms = run.end_ms;
                    runs.remove(idx);
                } else {
                    runs[idx + 1].start_ms = run.start_ms;
                    runs.remove(idx);
                }
            }
            merge_adjacent_key_runs(&mut runs);
        }
    }

    runs.into_iter()
        .map(|run| KeySegment {
            start_ms: run.start_ms,
            end_ms: run.end_ms,
            root_pc: (run.state % 12) as u8,
            scale: if run.state < 12 {
                ScaleKind::Major
            } else {
                ScaleKind::Minor
            },
        })
        .collect()
}

fn merge_adjacent_key_runs(runs: &mut Vec<KeyRun>) {
    let mut write = 0_usize;
    for read in 0..runs.len() {
        let cur = runs[read];
        if write > 0 && runs[write - 1].state == cur.state {
            if cur.end_ms > runs[write - 1].end_ms {
                runs[write - 1].end_ms = cur.end_ms;
            }
        } else {
            runs[write] = cur;
            write += 1;
        }
    }
    runs.truncate(write);
}

/// Estimates the musical key from an F0 contour and per-frame confidence weights using a
/// Gaussian-smoothed (`sigma = 0.25` st) pitch-class histogram.
pub fn estimate_key_from_f0(f0_hz: &[f32], confidence: &[f32]) -> KeyEstimate {
    let n = f0_hz.len().min(confidence.len());
    let mut chroma = [0.0_f64; 12];
    let inv_two_sigma_sq = 0.5 / (F0_HISTOGRAM_SIGMA_ST * F0_HISTOGRAM_SIGMA_ST);
    let mut total_weight = 0.0_f64;

    for i in 0..n {
        let hz = f0_hz[i];
        let conf = confidence[i];
        if !hz.is_finite() || hz <= 0.0 || !conf.is_finite() || conf <= 0.0 {
            continue;
        }
        let w = f64::from(conf.clamp(0.0, 1.0));
        let midi = f64::from(hz_to_midi(hz));
        if !midi.is_finite() {
            continue;
        }
        let pc = midi.rem_euclid(12.0);
        let mut kernel = [0.0_f64; 12];
        let mut k_sum = 0.0_f64;
        for (bin, slot) in kernel.iter_mut().enumerate() {
            let mut dist = (pc - bin as f64).rem_euclid(12.0);
            if dist > 6.0 {
                dist = 12.0 - dist;
            }
            let g = (-dist * dist * inv_two_sigma_sq).exp();
            *slot = g;
            k_sum += g;
        }
        if k_sum > 0.0 {
            let scale = w / k_sum;
            for bin in 0..12 {
                chroma[bin] += kernel[bin] * scale;
            }
            total_weight += w;
        }
    }

    if total_weight <= 0.0 {
        return KeyEstimate {
            root_midi: 0,
            is_minor: false,
            confidence: 0.0,
        };
    }

    correlate_krumhansl_kessler(&chroma)
}
