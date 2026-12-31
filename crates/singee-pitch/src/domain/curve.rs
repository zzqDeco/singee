//! Per-frame pitch-ratio curve generation with Melodyne-style 3-way (center + drift + vibrato)
//! decomposition, sibilant attenuation, legato transition smoothing, glide bypass, and formant
//! compensation.

use super::{
    DetectedNote, NoteTuneMode, PitchCurveResult, PitchCurveV2Params, PitchCurveV2Result,
    PitchFrame, PitchTuneParams, hz_to_midi, is_voiced, median_f32_mut, percentile_f32_mut,
    sanitize_hop_ms,
};

const MACRO_HALF_WINDOW: usize = 10;
const GLIDE_SMOOTH_HALF_WINDOW: usize = 4;
const GLIDE_GAP_BRIDGE_MS: f64 = 30.0;
const VIBRATO_CLAMP_ST: f32 = 0.75;
const ELECTRO_SPEED_THRESHOLD: f32 = 0.85;
const SLOPE_HALF_WINDOW: usize = 3;
const SLOPE_LOW_ST_PER_SEC: f32 = 5.0;
const SLOPE_RANGE_ST_PER_SEC: f32 = 6.0;
const LEGATO_MAX_GAP_MS: f64 = 25.0;
const LEGATO_HALF_WINDOW: usize = 2;
const FORMANT_SMOOTH_HALF_WINDOW: usize = 2;
const FORMANT_MIN_RATIO: f32 = 0.935;

/// Computes the per-frame pitch shift ratios and target MIDI curve from detected notes and
/// tuning parameters, preserving vibrato, note-attack scoops, glides/melismas, and bypasses.
pub fn compute_pitch_ratio_curve(
    frames: &[PitchFrame],
    notes: &[DetectedNote],
    params: &PitchTuneParams,
    hop_ms: f64,
) -> PitchCurveResult {
    let v2_params = PitchCurveV2Params {
        base: params,
        high_note_support: 0.0,
        sibilant_prob: &[],
    };
    compute_pitch_curve_v2(frames, notes, &v2_params, hop_ms).base
}

/// Computes Engine v2 pitch ratios, target MIDI contour, and per-frame formant scaling ratios
/// using 3-way `center + drift + vibrato` decomposition, sibilant attenuation, short/long note
/// humanization, legato inter-note smoothing, and high-note formant downshift.
pub fn compute_pitch_curve_v2(
    frames: &[PitchFrame],
    notes: &[DetectedNote],
    params: &PitchCurveV2Params<'_>,
    hop_ms: f64,
) -> PitchCurveV2Result {
    let n = frames.len();
    if n == 0 {
        return PitchCurveV2Result::default();
    }

    let mut voiced = vec![false; n];
    let mut midi = vec![0.0_f32; n];
    let mut target_midi = vec![0.0_f32; n];
    let mut all_voiced_midi: Vec<f32> = Vec::new();

    for (i, frame) in frames.iter().enumerate() {
        if is_voiced(frame) {
            let m = hz_to_midi(frame.frequency_hz);
            if m.is_finite() {
                voiced[i] = true;
                midi[i] = m;
                target_midi[i] = m;
                all_voiced_midi.push(m);
            }
        }
    }

    let Some(hop_ms) = sanitize_hop_ms(hop_ms) else {
        return PitchCurveV2Result {
            base: PitchCurveResult {
                ratios: vec![1.0; n],
                target_midi,
                median_abs_cents_before: 0.0,
                median_abs_cents_after: 0.0,
            },
            formant_ratios: vec![1.0; n],
        };
    };

    let amount = if params.base.amount.is_finite() {
        params.base.amount.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let speed = if params.base.speed.is_finite() {
        params.base.speed.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let high_note_support = if params.high_note_support.is_finite() {
        params.high_note_support.clamp(0.0, 1.0)
    } else {
        0.0
    };

    let singer_p75_midi = percentile_f32_mut(&mut all_voiced_midi, 0.75);
    let attack_tau_ms = 65.0_f32 * (1.0 - speed).powf(1.15);
    let hop_ms_f32 = hop_ms as f32;
    let hop_sec_f32 = (hop_ms_f32 * 0.001).max(1e-6);

    // Precompute macro pitch slope over continuous voiced runs (bridging < 30 ms micro-gaps)
    // using a point-reflected 9-frame moving average so vibrato and raw frame jitter do not
    // falsely trigger slope bypass while linear glides keep their exact slope to run edges.
    let global_slope_st_per_sec = if speed >= ELECTRO_SPEED_THRESHOLD {
        vec![0.0_f32; n]
    } else {
        compute_voiced_run_slopes(&voiced, &midi, hop_ms, hop_sec_f32)
    };

    let mut log2_ratio = vec![0.0_f32; n];
    let mut bypass_mask = vec![false; n];
    let mut before_settled_cents: Vec<f32> = Vec::new();
    let mut after_settled_cents: Vec<f32> = Vec::new();
    let mut before_all_cents: Vec<f32> = Vec::new();
    let mut after_all_cents: Vec<f32> = Vec::new();

    for note in notes {
        let start = note.start_frame.min(n);
        let end = note.end_frame.min(n);
        if start >= end {
            continue;
        }
        let len = end - start;

        let Some(midi_n) = build_interpolated_note_midi(&voiced[start..end], &midi[start..end])
        else {
            continue;
        };

        // Zero-phase dual-pass moving average (±10 frames, clamped to note bounds) for p_macro.
        let p_pass1 = moving_average_clamped(&midi_n, MACRO_HALF_WINDOW);
        let p_macro = moving_average_clamped(&p_pass1, MACRO_HALF_WINDOW);

        // Dynamic slope bypass from continuous-run macro slope (disabled in electro mode).
        let slope_gain = if speed >= ELECTRO_SPEED_THRESHOLD {
            vec![1.0_f32; len]
        } else {
            let mut raw_g = vec![1.0_f32; len];
            for (j, slot) in raw_g.iter_mut().enumerate() {
                let slope_st_per_sec = global_slope_st_per_sec[start + j];
                *slot = (1.0 - (slope_st_per_sec - SLOPE_LOW_ST_PER_SEC) / SLOPE_RANGE_ST_PER_SEC)
                    .clamp(0.0, 1.0);
            }
            let mut smoothed_g = vec![1.0_f32; len];
            for (j, slot) in smoothed_g.iter_mut().enumerate() {
                let lo = j.saturating_sub(1);
                let hi = (j + 1).min(len - 1);
                let sum: f32 = raw_g[lo..=hi].iter().sum();
                *slot = sum / (hi - lo + 1) as f32;
            }
            smoothed_g
        };

        let p_center = if note.median_midi.is_finite() && note.median_midi > 0.0 {
            note.median_midi
        } else {
            let mut tmp = midi_n.clone();
            median_f32_mut(&mut tmp)
        };
        let target_i32 = note.effective_target_midi as f32;
        let center_pull = amount;
        let drift_suppress = if note.mode == NoteTuneMode::Flatten {
            1.0
        } else {
            ((0.55 + 0.43 * amount) * amount).clamp(0.0, 0.98)
        };
        let vib_keep = if note.mode == NoteTuneMode::Flatten {
            0.0
        } else if speed < 0.60 {
            (1.0 - 0.16 * speed * speed).clamp(0.92, 1.0)
        } else {
            (0.94 - 0.80 * ((speed - 0.55) / 0.45).clamp(0.0, 1.0).powi(2)).clamp(0.14, 0.94)
        };

        let dur_ms = len as f32 * hop_ms_f32;
        let tau_scale = if dur_ms < 180.0 {
            0.55
        } else if dur_ms > 400.0 {
            1.15
        } else {
            1.0
        };
        let attack_tau = attack_tau_ms * tau_scale;

        for j in 0..len {
            let i = start + j;
            if note.mode == NoteTuneMode::Bypass {
                bypass_mask[i] = true;
                log2_ratio[i] = 0.0;
                if voiced[i] {
                    target_midi[i] = midi[i];
                }
                continue;
            }
            if !voiced[i] {
                continue;
            }

            let midi_i = midi[i];
            let drift = p_macro[j] - p_center;
            let raw_vib = midi_n[j] - p_macro[j];
            let vibrato = if note.mode == NoteTuneMode::Flatten {
                raw_vib
            } else {
                raw_vib.clamp(-VIBRATO_CLAMP_ST, VIBRATO_CLAMP_ST)
            };

            let t_in_note = j as f32 * hop_ms_f32;
            let attack_env = if attack_tau > 1.0 {
                1.0 - (-t_in_note / attack_tau).exp()
            } else {
                1.0
            };
            let sib = params.sibilant_prob.get(i).copied().map_or(0.0, |v| {
                if v.is_finite() {
                    v.clamp(0.0, 1.0)
                } else {
                    0.0
                }
            });
            let sib_fade = 1.0 - 0.85 * sib;
            let eff_env = attack_env * slope_gain[j] * sib_fade;

            // Algebraically equivalent to:
            //   p_center + (center_pull * eff_env) * (target_i32 - p_center)
            //            + (1.0 - drift_suppress * eff_env) * drift
            //            + (1.0 - (1.0 - vib_keep) * eff_env) * vibrato
            // while guaranteeing exact `desired_midi == midi_i` whenever `eff_env == 0.0`
            // even if `|midi_n[j] - p_macro[j]| > VIBRATO_CLAMP_ST` at glide boundaries.
            let delta_midi = eff_env
                * (center_pull * (target_i32 - p_center)
                    - drift_suppress * drift
                    - (1.0 - vib_keep) * vibrato);
            let desired_midi = midi_i + delta_midi;

            let lr = delta_midi / 12.0;
            log2_ratio[i] = if lr.is_finite() { lr } else { 0.0 };
            target_midi[i] = if desired_midi.is_finite() {
                desired_midi
            } else {
                midi_i
            };

            let p_macro_after = p_center
                + (center_pull * eff_env) * (target_i32 - p_center)
                + (1.0 - drift_suppress * eff_env) * drift;
            let bef_c = (p_macro[j] - target_i32).abs() * 100.0;
            let aft_c = (p_macro_after - target_i32).abs() * 100.0;
            if eff_env >= 0.5 {
                before_settled_cents.push(bef_c);
                after_settled_cents.push(aft_c);
            }
            before_all_cents.push(bef_c);
            after_all_cents.push(aft_c);
        }
    }

    // Legato Flex-Tune inter-note transition smoothing for adjacent non-bypassed notes
    // separated by < 25 ms when speed < 0.85.
    if speed < ELECTRO_SPEED_THRESHOLD && notes.len() >= 2 {
        let snapshot = log2_ratio.clone();
        for pair in notes.windows(2) {
            let a = pair[0];
            let b = pair[1];
            if a.mode == NoteTuneMode::Bypass || b.mode == NoteTuneMode::Bypass {
                continue;
            }
            let a_start = a.start_frame.min(n);
            let a_end = a.end_frame.min(n);
            let b_start = b.start_frame.min(n);
            let b_end = b.end_frame.min(n);
            if a_start >= a_end || b_start >= b_end || b_start < a_end {
                continue;
            }
            let gap_ms = (b_start - a_end) as f64 * hop_ms;
            if gap_ms >= LEGATO_MAX_GAP_MS {
                continue;
            }
            let win_lo = a_end.saturating_sub(LEGATO_HALF_WINDOW).max(a_start);
            let win_hi = (b_start + LEGATO_HALF_WINDOW).min(b_end);
            for idx in win_lo..win_hi {
                if !voiced[idx] || bypass_mask[idx] {
                    continue;
                }
                let k_lo = idx.saturating_sub(LEGATO_HALF_WINDOW).max(a_start);
                let k_hi = (idx + LEGATO_HALF_WINDOW).min(b_end.saturating_sub(1));
                let mut sum = 0.0_f32;
                let mut count = 0_usize;
                for k in k_lo..=k_hi {
                    if voiced[k] && !bypass_mask[k] {
                        sum += snapshot[k];
                        count += 1;
                    }
                }
                if count > 0 {
                    let smoothed_lr = sum / count as f32;
                    log2_ratio[idx] = smoothed_lr;
                    target_midi[idx] = midi[idx] + 12.0 * smoothed_lr;
                }
            }
        }
    }

    // Smooth log2_ratio across active voiced non-bypass frames with [0.25, 0.5, 0.25], clamping
    // across unvoiced or bypass boundaries so note edges never snap toward 0.0 for one frame.
    let mut ratios = vec![1.0_f32; n];
    for i in 0..n {
        if !voiced[i] || bypass_mask[i] {
            ratios[i] = 1.0;
            continue;
        }
        let curr = log2_ratio[i];
        let prev_idx = i.saturating_sub(1);
        let next_idx = (i + 1).min(n - 1);
        let prev = if voiced[prev_idx] && !bypass_mask[prev_idx] {
            log2_ratio[prev_idx]
        } else {
            curr
        };
        let next = if voiced[next_idx] && !bypass_mask[next_idx] {
            log2_ratio[next_idx]
        } else {
            curr
        };
        let smoothed = 0.25 * prev + 0.5 * curr + 0.25 * next;
        let ratio = 2.0_f32.powf(smoothed);
        ratios[i] = if ratio.is_finite() {
            ratio.clamp(0.5, 2.0)
        } else {
            1.0
        };
    }

    // Compute per-frame high-note formant compensation ratios, smoothed over 5 frames.
    let mut raw_formant = vec![1.0_f32; n];
    for i in 0..n {
        if !voiced[i] || bypass_mask[i] {
            raw_formant[i] = 1.0;
            continue;
        }
        let reg = ((target_midi[i] - singer_p75_midi) / 6.0).clamp(0.0, 1.0);
        let lift = ((ratios[i] - 1.0) / 0.10).clamp(0.0, 1.0);
        raw_formant[i] =
            (1.0 - high_note_support * (0.032 * reg + 0.024 * lift)).clamp(FORMANT_MIN_RATIO, 1.0);
    }

    let mut formant_ratios = vec![1.0_f32; n];
    for i in 0..n {
        if !voiced[i] || bypass_mask[i] {
            ratios[i] = 1.0;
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

    let (median_abs_cents_before, median_abs_cents_after) = if before_settled_cents.is_empty() {
        (
            median_f32_mut(&mut before_all_cents),
            median_f32_mut(&mut after_all_cents),
        )
    } else {
        (
            median_f32_mut(&mut before_settled_cents),
            median_f32_mut(&mut after_settled_cents),
        )
    };

    PitchCurveV2Result {
        base: PitchCurveResult {
            ratios,
            target_midi,
            median_abs_cents_before,
            median_abs_cents_after,
        },
        formant_ratios,
    }
}

fn moving_average_clamped(arr: &[f32], half_w: usize) -> Vec<f32> {
    let len = arr.len();
    if len == 0 || half_w == 0 {
        return arr.to_vec();
    }
    let mut prefix = Vec::with_capacity(len + 1);
    prefix.push(0.0_f64);
    for &v in arr {
        prefix.push(prefix[prefix.len() - 1] + f64::from(v));
    }
    let mut out = vec![0.0_f32; len];
    for (j, slot) in out.iter_mut().enumerate() {
        let lo = j.saturating_sub(half_w);
        let hi = (j + half_w).min(len - 1);
        *slot = ((prefix[hi + 1] - prefix[lo]) / (hi - lo + 1) as f64) as f32;
    }
    out
}

fn compute_voiced_run_slopes(
    voiced: &[bool],
    midi: &[f32],
    hop_ms: f64,
    hop_sec_f32: f32,
) -> Vec<f32> {
    let n = voiced.len();
    let mut slopes = vec![0.0_f32; n];
    let gap_bridge_frames = (GLIDE_GAP_BRIDGE_MS / hop_ms).round().max(1.0) as usize;

    let mut run_start: Option<usize> = None;
    let mut run_last: usize = 0;
    let mut gap = 0_usize;

    let mut flush_run = |start: usize, last: usize| {
        let end = last + 1;
        let len = end - start;
        if len <= 1 {
            return;
        }
        let Some(run_midi) = build_interpolated_note_midi(&voiced[start..end], &midi[start..end])
        else {
            return;
        };
        let smoothed = point_reflect_smooth(&run_midi, GLIDE_SMOOTH_HALF_WINDOW);
        for j in 0..len {
            let j_lo = j.saturating_sub(SLOPE_HALF_WINDOW);
            let j_hi = (j + SLOPE_HALF_WINDOW).min(len - 1);
            let dt = (j_hi - j_lo).max(1) as f32 * hop_sec_f32;
            slopes[start + j] = (smoothed[j_hi] - smoothed[j_lo]).abs() / dt;
        }
    };

    for (i, &is_v) in voiced.iter().enumerate() {
        if is_v {
            if let Some(st) = run_start
                && gap >= gap_bridge_frames
            {
                flush_run(st, run_last);
                run_start = Some(i);
            } else if run_start.is_none() {
                run_start = Some(i);
            }
            run_last = i;
            gap = 0;
        } else if run_start.is_some() {
            gap += 1;
        }
    }
    if let Some(st) = run_start {
        flush_run(st, run_last);
    }

    slopes
}

fn point_reflect_smooth(arr: &[f32], half_w: usize) -> Vec<f32> {
    let len = arr.len();
    if len <= 1 || half_w == 0 {
        return arr.to_vec();
    }
    let last = len - 1;
    let denom = (2 * half_w + 1) as f64;
    let mut out = vec![0.0_f32; len];
    for (j, slot) in out.iter_mut().enumerate() {
        let mut acc = 0.0_f64;
        for offset in -(half_w as isize)..=(half_w as isize) {
            let idx = j as isize + offset;
            let val = if idx < 0 {
                let mirror = (-idx as usize).min(last);
                2.0 * f64::from(arr[0]) - f64::from(arr[mirror])
            } else if (idx as usize) >= len {
                let over = (idx as usize) - last;
                let mirror = last.saturating_sub(over);
                2.0 * f64::from(arr[last]) - f64::from(arr[mirror])
            } else {
                f64::from(arr[idx as usize])
            };
            acc += val;
        }
        *slot = (acc / denom) as f32;
    }
    out
}

fn build_interpolated_note_midi(voiced: &[bool], midi: &[f32]) -> Option<Vec<f32>> {
    let first = voiced.iter().position(|&v| v)?;
    let last = voiced.iter().rposition(|&v| v)?;
    let len = voiced.len();
    let mut out = vec![0.0_f32; len];

    for slot in out.iter_mut().take(first) {
        *slot = midi[first];
    }
    for slot in out.iter_mut().skip(last + 1) {
        *slot = midi[last];
    }

    let mut prev_v = first;
    out[first] = midi[first];
    for j in (first + 1)..=last {
        if voiced[j] {
            out[j] = midi[j];
            if j > prev_v + 1 {
                let span = (j - prev_v) as f32;
                let m0 = midi[prev_v];
                let m1 = midi[j];
                for (offset, slot) in out[(prev_v + 1)..j].iter_mut().enumerate() {
                    let t = (offset + 1) as f32 / span;
                    *slot = m0 + t * (m1 - m0);
                }
            }
            prev_v = j;
        }
    }

    Some(out)
}
