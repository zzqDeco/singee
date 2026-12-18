//! Note segmentation and intentional chromatic / blue-note preservation.

use super::{
    DetectedNote, KeySegment, NoteOverride, NoteTuneMode, PitchFrame, ScaleKind, active_key_at,
    hz_to_midi, is_voiced, median_f32, median_f32_mut, sanitize_hop_ms,
};

const GAP_SPLIT_MS: f64 = 30.0;
const STEP_SPLIT_ST: f32 = 0.85;
const STEP_SUSTAIN_MS: f64 = 50.0;
const MERGE_FRAGMENT_MS: f64 = 60.0;
const MERGE_MAX_DIFF_ST: f32 = 1.2;
const MIN_NOTE_MS: f64 = 20.0;
const MIN_VOICED_FRAMES: usize = 2;

const CHROMATIC_GUARD_MIN_MS: f64 = 140.0;
const CHROMATIC_GUARD_MAX_OFFSET_CENTS: f32 = 22.0;
const CHROMATIC_GUARD_MAX_MAD_CENTS: f32 = 18.0;
const MAD_TO_SIGMA: f32 = 1.4826;
const ANCHOR_WINDOW_FRAMES: usize = 32;

#[derive(Debug, Clone, Copy)]
struct RawSpan {
    start: usize,
    end: usize,
    voiced_count: usize,
    median_midi: f32,
}

/// Segments a frame-level pitch contour into discrete notes, assigning automatic scale targets,
/// optional chromatic/blue-note preservation, and user overrides.
pub fn segment_notes(
    frames: &[PitchFrame],
    key_segments: &[KeySegment],
    overrides: &[NoteOverride],
    hop_ms: f64,
    chromatic_guard: bool,
) -> Vec<DetectedNote> {
    let Some(hop_ms) = sanitize_hop_ms(hop_ms) else {
        return Vec::new();
    };
    if frames.is_empty() {
        return Vec::new();
    }

    let n = frames.len();
    let mut voiced = vec![false; n];
    let mut midi = vec![0.0_f32; n];
    for (i, frame) in frames.iter().enumerate() {
        if is_voiced(frame) {
            let m = hz_to_midi(frame.frequency_hz);
            if m.is_finite() {
                voiced[i] = true;
                midi[i] = m;
            }
        }
    }

    let gap_split_frames = (GAP_SPLIT_MS / hop_ms).round().max(1.0) as usize;
    let step_sustain_frames = (STEP_SUSTAIN_MS / hop_ms).round().max(1.0) as usize;

    // 1. Collect voiced indices split on unvoiced gaps >= GAP_SPLIT_MS.
    let mut coarse_runs: Vec<Vec<usize>> = Vec::new();
    let mut current_run: Vec<usize> = Vec::new();
    let mut unvoiced_gap = 0_usize;

    for (i, &is_v) in voiced.iter().enumerate() {
        if is_v {
            if !current_run.is_empty() && unvoiced_gap >= gap_split_frames {
                coarse_runs.push(std::mem::take(&mut current_run));
            }
            unvoiced_gap = 0;
            current_run.push(i);
        } else if !current_run.is_empty() {
            unvoiced_gap += 1;
        }
    }
    if !current_run.is_empty() {
        coarse_runs.push(current_run);
    }

    // 2. Split each coarse run on sustained pitch steps >= 0.85 st lasting >= 50 ms.
    let mut spans: Vec<RawSpan> = Vec::new();
    let mut scratch: Vec<f32> = Vec::new();

    for run in &coarse_runs {
        let mut span_start_k = 0_usize;
        let mut pending_start_k: Option<usize> = None;
        let mut pending_sign = 0.0_f32;

        for k in 0..run.len() {
            let m = midi[run[k]];
            let settled_end = pending_start_k.unwrap_or(k);
            if settled_end <= span_start_k {
                continue;
            }

            let anchor_start = span_start_k.max(settled_end.saturating_sub(ANCHOR_WINDOW_FRAMES));
            scratch.clear();
            scratch.extend(run[anchor_start..settled_end].iter().map(|&idx| midi[idx]));
            let anchor = median_f32_mut(&mut scratch);

            let diff = m - anchor;
            if diff.abs() >= STEP_SPLIT_ST {
                let sign = diff.signum();
                match pending_start_k {
                    Some(ps) if sign == pending_sign => {
                        if k - ps + 1 >= step_sustain_frames {
                            let start_f = run[span_start_k];
                            let end_f = run[ps - 1] + 1;
                            spans.push(build_span(start_f, end_f, &voiced, &midi, &mut scratch));
                            span_start_k = ps;
                            pending_start_k = None;
                        }
                    }
                    _ => {
                        pending_start_k = Some(k);
                        pending_sign = sign;
                        if step_sustain_frames <= 1 {
                            let start_f = run[span_start_k];
                            let end_f = run[k - 1] + 1;
                            spans.push(build_span(start_f, end_f, &voiced, &midi, &mut scratch));
                            span_start_k = k;
                            pending_start_k = None;
                        }
                    }
                }
            } else {
                pending_start_k = None;
            }
        }

        if span_start_k < run.len() {
            let start_f = run[span_start_k];
            let end_f = run[run.len() - 1] + 1;
            spans.push(build_span(start_f, end_f, &voiced, &midi, &mut scratch));
        }
    }

    // 3. Merge short fragments (< 60 ms) into adjacent span if gap < 30 ms and |d_midi| <= 1.2 st.
    loop {
        let mut merged_any = false;
        let mut idx = 0;
        while idx < spans.len() {
            let dur_ms = (spans[idx].end - spans[idx].start) as f64 * hop_ms;
            if dur_ms < MERGE_FRAGMENT_MS {
                let left_diff = if idx > 0 {
                    let gap_frames = spans[idx].start.saturating_sub(spans[idx - 1].end);
                    if (gap_frames as f64) * hop_ms < GAP_SPLIT_MS {
                        let d = (spans[idx].median_midi - spans[idx - 1].median_midi).abs();
                        (d <= MERGE_MAX_DIFF_ST).then_some(d)
                    } else {
                        None
                    }
                } else {
                    None
                };

                let right_diff = if idx + 1 < spans.len() {
                    let gap_frames = spans[idx + 1].start.saturating_sub(spans[idx].end);
                    if (gap_frames as f64) * hop_ms < GAP_SPLIT_MS {
                        let d = (spans[idx].median_midi - spans[idx + 1].median_midi).abs();
                        (d <= MERGE_MAX_DIFF_ST).then_some(d)
                    } else {
                        None
                    }
                } else {
                    None
                };

                match (left_diff, right_diff) {
                    (Some(ld), Some(rd)) if rd < ld => {
                        let new_span = build_span(
                            spans[idx].start,
                            spans[idx + 1].end,
                            &voiced,
                            &midi,
                            &mut scratch,
                        );
                        spans[idx] = new_span;
                        spans.remove(idx + 1);
                        merged_any = true;
                        continue;
                    }
                    (Some(_), _) => {
                        let new_span = build_span(
                            spans[idx - 1].start,
                            spans[idx].end,
                            &voiced,
                            &midi,
                            &mut scratch,
                        );
                        spans[idx - 1] = new_span;
                        spans.remove(idx);
                        merged_any = true;
                        continue;
                    }
                    (None, Some(_)) => {
                        let new_span = build_span(
                            spans[idx].start,
                            spans[idx + 1].end,
                            &voiced,
                            &midi,
                            &mut scratch,
                        );
                        spans[idx] = new_span;
                        spans.remove(idx + 1);
                        merged_any = true;
                        continue;
                    }
                    (None, None) => {}
                }
            }
            idx += 1;
        }
        if !merged_any {
            break;
        }
    }

    // 4. Discard isolated blips (< 20 ms or < 2 voiced frames).
    spans.retain(|s| {
        let dur_ms = (s.end - s.start) as f64 * hop_ms;
        dur_ms >= MIN_NOTE_MS && s.voiced_count >= MIN_VOICED_FRAMES
    });

    // 5. Build DetectedNote records with key snapping, chromatic guard, and overrides.
    let mut notes = Vec::with_capacity(spans.len());
    let mut prev_target: Option<i32> = None;
    let mut voiced_midis: Vec<f32> = Vec::new();
    let mut deviations: Vec<f32> = Vec::new();

    for (i, span) in spans.iter().enumerate() {
        let note_id = i as u32;
        let start_ms = if frames[span.start].time_ms.is_finite() {
            frames[span.start].time_ms
        } else {
            span.start as f64 * hop_ms
        };
        let duration_ms = (span.end - span.start) as f64 * hop_ms;
        let end_ms = start_ms + duration_ms;
        let mid_ms = 0.5 * (start_ms + end_ms);

        let (root_pc, scale) = active_key_at(key_segments, mid_ms, 0, ScaleKind::Chromatic);

        voiced_midis.clear();
        for idx in span.start..span.end {
            if voiced[idx] {
                voiced_midis.push(midi[idx]);
            }
        }
        let median_midi = span.median_midi;

        let mut auto_target_midi = scale.snap_midi(median_midi, root_pc, prev_target);
        let mut chromatic_preserved = false;

        if chromatic_guard && duration_ms >= CHROMATIC_GUARD_MIN_MS {
            let nearest_semi = median_midi.clamp(-1_000_000.0, 1_000_000.0).round() as i32;
            if !scale.contains_midi(nearest_semi, root_pc) {
                let interior = if voiced_midis.len() > 6 {
                    &voiced_midis[2..voiced_midis.len() - 2]
                } else {
                    &voiced_midis[..]
                };
                let med_interior = median_f32(interior);
                deviations.clear();
                deviations.extend(interior.iter().map(|&m| (m - med_interior).abs()));
                let mad_cents = MAD_TO_SIGMA * median_f32_mut(&mut deviations) * 100.0;
                let center_offset_cents = (median_midi - nearest_semi as f32).abs() * 100.0;
                if center_offset_cents <= CHROMATIC_GUARD_MAX_OFFSET_CENTS
                    && mad_cents < CHROMATIC_GUARD_MAX_MAD_CENTS
                {
                    auto_target_midi = nearest_semi;
                    chromatic_preserved = true;
                }
            }
        }

        prev_target = Some(auto_target_midi);

        let (effective_target_midi, mode) =
            if let Some(ov) = overrides.iter().rev().find(|ov| ov.note_id == note_id) {
                let shifted = auto_target_midi
                    .saturating_add(ov.semitone_offset.clamp(-24, 24))
                    .clamp(24, 108);
                (shifted, ov.mode)
            } else {
                (auto_target_midi, NoteTuneMode::Auto)
            };

        notes.push(DetectedNote {
            note_id,
            start_ms,
            end_ms,
            start_frame: span.start,
            end_frame: span.end,
            median_midi,
            auto_target_midi,
            effective_target_midi,
            mode,
            chromatic_preserved,
        });
    }

    notes
}

fn build_span(
    start: usize,
    end: usize,
    voiced: &[bool],
    midi: &[f32],
    scratch: &mut Vec<f32>,
) -> RawSpan {
    scratch.clear();
    for i in start..end {
        if voiced[i] {
            scratch.push(midi[i]);
        }
    }
    let voiced_count = scratch.len();
    let median_midi = median_f32_mut(scratch);
    RawSpan {
        start,
        end,
        voiced_count,
        median_midi,
    }
}
