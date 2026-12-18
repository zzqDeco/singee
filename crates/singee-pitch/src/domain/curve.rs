//! Per-frame pitch-ratio curve generation with vibrato preservation and slope bypass.

use super::{
    DetectedNote, NoteTuneMode, PitchCurveResult, PitchFrame, PitchTuneParams, hz_to_midi,
    is_voiced, median_f32_mut, sanitize_hop_ms,
};

const SMOOTH_HALF_WINDOW: usize = 8;
const GLIDE_SMOOTH_HALF_WINDOW: usize = 4;
const GLIDE_GAP_BRIDGE_MS: f64 = 30.0;
const VIBRATO_CLAMP_ST: f32 = 0.65;
const ELECTRO_SPEED_THRESHOLD: f32 = 0.85;
const SLOPE_HALF_WINDOW: usize = 3;
const SLOPE_LOW_ST_PER_SEC: f32 = 5.0;
const SLOPE_RANGE_ST_PER_SEC: f32 = 6.0;

/// Computes the per-frame pitch shift ratios and target MIDI curve from detected notes and
/// tuning parameters, preserving vibrato, note-attack scoops, glides/melismas, and bypasses.
pub fn compute_pitch_ratio_curve(
    frames: &[PitchFrame],
    notes: &[DetectedNote],
    params: &PitchTuneParams,
    hop_ms: f64,
) -> PitchCurveResult {
    let n = frames.len();
    if n == 0 {
        return PitchCurveResult::default();
    }

    let mut voiced = vec![false; n];
    let mut midi = vec![0.0_f32; n];
    let mut target_midi = vec![0.0_f32; n];

    for (i, frame) in frames.iter().enumerate() {
        if is_voiced(frame) {
            let m = hz_to_midi(frame.frequency_hz);
            if m.is_finite() {
                voiced[i] = true;
                midi[i] = m;
                target_midi[i] = m;
            }
        }
    }

    let Some(hop_ms) = sanitize_hop_ms(hop_ms) else {
        return PitchCurveResult {
            ratios: vec![1.0; n],
            target_midi,
            median_abs_cents_before: 0.0,
            median_abs_cents_after: 0.0,
        };
    };

    let amount = if params.amount.is_finite() {
        params.amount.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let speed = if params.speed.is_finite() {
        params.speed.clamp(0.0, 1.0)
    } else {
        0.0
    };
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

        // 17-frame (±8) centered moving average clamped to note bounds.
        let mut prefix = Vec::with_capacity(len + 1);
        prefix.push(0.0_f64);
        for &m in &midi_n {
            prefix.push(prefix[prefix.len() - 1] + f64::from(m));
        }
        let mut p_smooth = vec![0.0_f32; len];
        for (j, slot) in p_smooth.iter_mut().enumerate() {
            let lo = j.saturating_sub(SMOOTH_HALF_WINDOW);
            let hi = (j + SMOOTH_HALF_WINDOW).min(len - 1);
            *slot = ((prefix[hi + 1] - prefix[lo]) / (hi - lo + 1) as f64) as f32;
        }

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

        let target_i32 = note.effective_target_midi as f32;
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
            let vibrato = (midi_i - p_smooth[j]).clamp(-VIBRATO_CLAMP_ST, VIBRATO_CLAMP_ST);
            let t_in_note = j as f32 * hop_ms_f32;
            let attack_env = if attack_tau_ms > 1.0 {
                1.0 - (-t_in_note / attack_tau_ms).exp()
            } else {
                1.0
            };
            let vib_keep = if note.mode == NoteTuneMode::Flatten {
                0.0
            } else if speed < 0.50 {
                (1.0 - 0.40 * speed * speed).clamp(0.90, 1.0)
            } else {
                (1.0 - 0.95 * ((speed - 0.35) / 0.65).powi(2)).clamp(0.10, 0.92)
            };

            let base_target = target_i32 + vibrato * vib_keep;
            let eff_amount = amount * attack_env * slope_gain[j];
            let desired_midi = midi_i + eff_amount * (base_target - midi_i);

            let lr = (desired_midi - midi_i) / 12.0;
            log2_ratio[i] = if lr.is_finite() { lr } else { 0.0 };
            target_midi[i] = if desired_midi.is_finite() {
                desired_midi
            } else {
                midi_i
            };

            let p_center_after = p_smooth[j] + eff_amount * (target_i32 - p_smooth[j]);
            let bef_c = (p_smooth[j] - target_i32).abs() * 100.0;
            let aft_c = (p_center_after - target_i32).abs() * 100.0;
            if attack_env * slope_gain[j] >= 0.5 {
                before_settled_cents.push(bef_c);
                after_settled_cents.push(aft_c);
            }
            before_all_cents.push(bef_c);
            after_all_cents.push(aft_c);
        }
    }

    // Smooth log2_ratio across all frames with [0.25, 0.5, 0.25], clamping at slice ends.
    let mut ratios = vec![1.0_f32; n];
    for i in 0..n {
        if !voiced[i] || bypass_mask[i] {
            ratios[i] = 1.0;
            continue;
        }
        let prev = log2_ratio[i.saturating_sub(1)];
        let curr = log2_ratio[i];
        let next = log2_ratio[(i + 1).min(n - 1)];
        let smoothed = 0.25 * prev + 0.5 * curr + 0.25 * next;
        let ratio = 2.0_f32.powf(smoothed);
        ratios[i] = if ratio.is_finite() {
            ratio.clamp(0.5, 2.0)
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

    PitchCurveResult {
        ratios,
        target_midi,
        median_abs_cents_before,
        median_abs_cents_after,
    }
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
