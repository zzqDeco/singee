//! Note segmentation, plateau-weighted pitch centering, octave-folded reference guidance,
//! local chord weighting, and intentional chromatic / blue-note preservation.

use super::{
    ChordFrame, DetectedNote, KeySegment, NoteOverride, NoteTuneMode, PitchFrame,
    ReferenceMelodyConfig, ScaleKind, active_key_at, hz_to_midi, is_voiced, median_f32,
    median_f32_mut, percentile_f32_mut, sanitize_hop_ms,
};

const GAP_SPLIT_MS: f64 = 30.0;
const STEP_SPLIT_ST: f32 = 0.85;
const STEP_SUSTAIN_MS: f64 = 50.0;
const MERGE_FRAGMENT_MS: f64 = 60.0;
const MERGE_MAX_DIFF_ST: f32 = 1.2;
const MIN_NOTE_MS: f64 = 20.0;
const MIN_VOICED_FRAMES: usize = 2;

const PLATEAU_MIN_SPAN_FRAMES: usize = 11;
const PLATEAU_MIN_VOICED_FRAMES: usize = 10;
const PLATEAU_TRIM_HEAD: usize = 4;
const PLATEAU_TRIM_TAIL: usize = 2;
const PLATEAU_MIN_REMAINING_VOICED: usize = 4;
const PLATEAU_SLOPE_NORM_ST_PER_SEC: f32 = 8.0;

const REF_CONFIDENCE_THRESHOLD: f32 = 0.50;
const REF_WINDOW_HALF_MS: f64 = 140.0;
const HIGH_NOTE_SUPPORT_MIN: f32 = 0.1;
const HIGH_NOTE_REG_MARGIN_ST: f32 = 1.5;
const HIGH_NOTE_LIFT_MIN_ST: f32 = 0.75;
const HIGH_NOTE_LIFT_BASE_MAX_ST: f32 = 1.40;
const HIGH_NOTE_LIFT_SUPPORT_GAIN_ST: f32 = 0.90;
const MELODY_CAPTURE_MAX_DIFF_ST: f32 = 1.65;

const CHORD_MAX_DIST_MS: f64 = 1000.0;
const CHORD_IN_SCALE_SALIENCE: f32 = 0.55;
const CHORD_IN_SCALE_BONUS_ST: f32 = 0.22;
const CHORD_ACCIDENTAL_SALIENCE: f32 = 0.78;
const CHORD_ACCIDENTAL_MAX_DIFF_ST: f32 = 0.42;
const SCALE_HYSTERESIS_ST: f32 = 0.14;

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
    segment_notes_guided(
        frames,
        key_segments,
        &[],
        None,
        overrides,
        hop_ms,
        chromatic_guard,
    )
}

/// Segments a frame-level pitch contour into discrete notes with plateau-weighted perceptual
/// pitch centering, optional octave-folded reference melody guidance (including high-note lift
/// and improvisation escape), local chord weighting, chromatic guard, and user overrides.
pub fn segment_notes_guided(
    frames: &[PitchFrame],
    key_segments: &[KeySegment],
    chords: &[ChordFrame],
    ref_guide: Option<ReferenceMelodyConfig<'_>>,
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
    let mut all_voiced_midi: Vec<f32> = Vec::new();
    for (i, frame) in frames.iter().enumerate() {
        if is_voiced(frame) {
            let m = hz_to_midi(frame.frequency_hz);
            if m.is_finite() {
                voiced[i] = true;
                midi[i] = m;
                all_voiced_midi.push(m);
            }
        }
    }

    let singer_p75_midi = percentile_f32_mut(&mut all_voiced_midi, 0.75);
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
    let mut weighted_scratch: Vec<(f32, f32)> = Vec::new();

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
                            spans.push(build_span(
                                start_f,
                                end_f,
                                frames,
                                &voiced,
                                &midi,
                                hop_ms,
                                &mut weighted_scratch,
                            ));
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
                            spans.push(build_span(
                                start_f,
                                end_f,
                                frames,
                                &voiced,
                                &midi,
                                hop_ms,
                                &mut weighted_scratch,
                            ));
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
            spans.push(build_span(
                start_f,
                end_f,
                frames,
                &voiced,
                &midi,
                hop_ms,
                &mut weighted_scratch,
            ));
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
                            frames,
                            &voiced,
                            &midi,
                            hop_ms,
                            &mut weighted_scratch,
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
                            frames,
                            &voiced,
                            &midi,
                            hop_ms,
                            &mut weighted_scratch,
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
                            frames,
                            &voiced,
                            &midi,
                            hop_ms,
                            &mut weighted_scratch,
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

    // 5. Build DetectedNote records with 3-zone guided target selection, chord guidance,
    //    chromatic guard, and overrides.
    let alignment_offset_ms = ref_guide
        .map(|rg| {
            if rg.alignment_offset_ms.is_finite() {
                rg.alignment_offset_ms
            } else {
                0.0
            }
        })
        .unwrap_or(0.0);

    let mut notes = Vec::with_capacity(spans.len());
    let mut prev_target: Option<i32> = None;
    let mut voiced_midis: Vec<f32> = Vec::new();
    let mut deviations: Vec<f32> = Vec::new();
    let mut ref_midis: Vec<f32> = Vec::new();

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
        let bgm_mid_ms = mid_ms + alignment_offset_ms;

        let (root_pc, scale) = active_key_at(key_segments, mid_ms, 0, ScaleKind::Chromatic);

        voiced_midis.clear();
        for idx in span.start..span.end {
            if voiced[idx] {
                voiced_midis.push(midi[idx]);
            }
        }
        let median_midi = span.median_midi;

        let reference_midi = ref_guide.and_then(|rg| {
            if rg.ref_frames.is_empty() {
                return None;
            }
            let narrow_lo = bgm_mid_ms - REF_WINDOW_HALF_MS;
            let narrow_hi = bgm_mid_ms + REF_WINDOW_HALF_MS;
            gather_ref_midis(&rg, narrow_lo, narrow_hi, &mut ref_midis);
            if ref_midis.is_empty() {
                let wide_lo = start_ms + alignment_offset_ms - REF_WINDOW_HALF_MS;
                let wide_hi = end_ms + alignment_offset_ms + REF_WINDOW_HALF_MS;
                gather_ref_midis(&rg, wide_lo, wide_hi, &mut ref_midis);
            }
            if ref_midis.is_empty() {
                return None;
            }
            let ref_raw_midi = median_f32_mut(&mut ref_midis);
            let octave_shift = 12.0 * ((median_midi - ref_raw_midi) / 12.0).round();
            let projected_ref = ref_raw_midi + octave_shift;
            projected_ref.is_finite().then_some(projected_ref)
        });

        let nearest_chord = find_nearest_chord(chords, bgm_mid_ms);
        let mut chromatic_preserved = false;

        let auto_target_midi = if let (Some(rg), Some(projected_ref)) = (ref_guide, reference_midi) {
            let support = if rg.high_note_support.is_finite() {
                rg.high_note_support.clamp(0.0, 1.0)
            } else {
                0.0
            };
            let delta_up = projected_ref - median_midi;
            let lift_max = HIGH_NOTE_LIFT_BASE_MAX_ST + HIGH_NOTE_LIFT_SUPPORT_GAIN_ST * support;

            if support > HIGH_NOTE_SUPPORT_MIN
                && median_midi >= singer_p75_midi - HIGH_NOTE_REG_MARGIN_ST
                && delta_up >= HIGH_NOTE_LIFT_MIN_ST
                && delta_up <= lift_max
            {
                // Zone 1: High-Note Upward Lift Zone.
                projected_ref.clamp(-1_000_000.0, 1_000_000.0).round() as i32
            } else if delta_up.abs() <= MELODY_CAPTURE_MAX_DIFF_ST {
                // Zone 2: Melody Capture Zone.
                projected_ref.clamp(-1_000_000.0, 1_000_000.0).round() as i32
            } else {
                // Zone 3: Improvisation / Local Chord Fallback.
                snap_with_chord_and_guard(
                    median_midi,
                    root_pc,
                    scale,
                    prev_target,
                    nearest_chord,
                    &voiced_midis,
                    duration_ms,
                    chromatic_guard,
                    &mut deviations,
                    &mut chromatic_preserved,
                )
            }
        } else {
            snap_with_chord_and_guard(
                median_midi,
                root_pc,
                scale,
                prev_target,
                nearest_chord,
                &voiced_midis,
                duration_ms,
                chromatic_guard,
                &mut deviations,
                &mut chromatic_preserved,
            )
        };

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
            reference_midi,
        });
    }

    notes
}

fn gather_ref_midis(
    rg: &ReferenceMelodyConfig<'_>,
    lo_ms: f64,
    hi_ms: f64,
    out: &mut Vec<f32>,
) {
    out.clear();
    if rg.ref_frames.is_empty() || !lo_ms.is_finite() || !hi_ms.is_finite() || hi_ms < lo_ms {
        return;
    }
    let hop_fallback = if rg.ref_hop_ms.is_finite() && rg.ref_hop_ms > 0.0 {
        rg.ref_hop_ms
    } else {
        10.0
    };
    let time_of = |idx: usize| -> f64 {
        let t = rg.ref_frames[idx].time_ms;
        if t.is_finite() {
            t
        } else {
            idx as f64 * hop_fallback
        }
    };

    // Binary search for starting index assuming non-decreasing frame times.
    let mut left = 0_usize;
    let mut right = rg.ref_frames.len();
    while left < right {
        let mid = left + (right - left) / 2;
        if time_of(mid) < lo_ms {
            left = mid + 1;
        } else {
            right = mid;
        }
    }

    for idx in left..rg.ref_frames.len() {
        let t = time_of(idx);
        if t > hi_ms {
            break;
        }
        let rf = rg.ref_frames[idx];
        if rf.frequency_hz.is_finite()
            && rf.frequency_hz > 0.0
            && rf.confidence.is_finite()
            && rf.confidence >= REF_CONFIDENCE_THRESHOLD
        {
            let m = hz_to_midi(rf.frequency_hz);
            if m.is_finite() {
                out.push(m);
            }
        }
    }
}

fn find_nearest_chord(chords: &[ChordFrame], time_ms: f64) -> Option<ChordFrame> {
    if chords.is_empty() || !time_ms.is_finite() {
        return None;
    }
    let mut best: Option<(f64, ChordFrame)> = None;
    for &cf in chords {
        if !cf.time_ms.is_finite() {
            continue;
        }
        let dist = (cf.time_ms - time_ms).abs();
        if dist <= CHORD_MAX_DIST_MS && best.is_none_or(|(best_dist, _)| dist < best_dist) {
            best = Some((dist, cf));
        }
    }
    best.map(|(_, cf)| cf)
}

#[inline]
fn sanitize_salience(val: f32) -> f32 {
    if val.is_finite() {
        val.clamp(0.0, 1.0)
    } else {
        0.0
    }
}

#[allow(clippy::too_many_arguments)]
fn snap_with_chord_and_guard(
    median_midi: f32,
    root_pc: u8,
    scale: ScaleKind,
    prev_target: Option<i32>,
    nearest_chord: Option<ChordFrame>,
    voiced_midis: &[f32],
    duration_ms: f64,
    chromatic_guard: bool,
    deviations: &mut Vec<f32>,
    chromatic_preserved: &mut bool,
) -> i32 {
    let clamped = if median_midi.is_finite() {
        median_midi.clamp(-1_000_000.0, 1_000_000.0)
    } else {
        60.0 + f32::from(root_pc % 12)
    };
    let nearest_semi = clamped.round() as i32;

    let mut auto_target_midi = if let Some(cf) = nearest_chord {
        let nearest_pc = nearest_semi.rem_euclid(12) as usize;
        let nearest_sal = sanitize_salience(cf.chroma_salience[nearest_pc]);
        if !scale.contains_midi(nearest_semi, root_pc)
            && nearest_sal >= CHORD_ACCIDENTAL_SALIENCE
            && (clamped - nearest_semi as f32).abs() <= CHORD_ACCIDENTAL_MAX_DIFF_ST
        {
            nearest_semi
        } else {
            snap_midi_with_chord(clamped, scale, root_pc, prev_target, &cf)
        }
    } else {
        scale.snap_midi(median_midi, root_pc, prev_target)
    };

    if chromatic_guard
        && duration_ms >= CHROMATIC_GUARD_MIN_MS
        && !scale.contains_midi(nearest_semi, root_pc)
        && auto_target_midi != nearest_semi
    {
        let interior = if voiced_midis.len() > 6 {
            &voiced_midis[2..voiced_midis.len() - 2]
        } else {
            voiced_midis
        };
        let med_interior = median_f32(interior);
        deviations.clear();
        deviations.extend(interior.iter().map(|&m| (m - med_interior).abs()));
        let mad_cents = MAD_TO_SIGMA * median_f32_mut(deviations) * 100.0;
        let center_offset_cents = (clamped - nearest_semi as f32).abs() * 100.0;
        if center_offset_cents <= CHROMATIC_GUARD_MAX_OFFSET_CENTS
            && mad_cents < CHROMATIC_GUARD_MAX_MAD_CENTS
        {
            auto_target_midi = nearest_semi;
            *chromatic_preserved = true;
        }
    }

    auto_target_midi
}

fn snap_midi_with_chord(
    clamped_midi: f32,
    scale: ScaleKind,
    root_pc: u8,
    prev_target: Option<i32>,
    chord: &ChordFrame,
) -> i32 {
    let root = root_pc % 12;
    let valid_prev = prev_target.filter(|&p| scale.contains_midi(p, root));
    let center = clamped_midi.round() as i32;

    let eff_dist = |cand: i32| -> f32 {
        let raw = (cand as f32 - clamped_midi).abs();
        let pc = cand.rem_euclid(12) as usize;
        let sal = sanitize_salience(chord.chroma_salience[pc]);
        if sal >= CHORD_IN_SCALE_SALIENCE {
            raw - CHORD_IN_SCALE_BONUS_ST
        } else {
            raw
        }
    };

    let mut best_cand = center;
    let mut best_eff = f32::INFINITY;
    for offset in -12..=12 {
        let cand = center + offset;
        if !scale.contains_midi(cand, root) {
            continue;
        }
        let d = eff_dist(cand);
        if d < best_eff {
            best_eff = d;
            best_cand = cand;
        }
    }

    if let Some(prev) = valid_prev
        && eff_dist(prev) <= best_eff + SCALE_HYSTERESIS_ST
    {
        return prev;
    }

    best_cand
}

fn build_span(
    start: usize,
    end: usize,
    frames: &[PitchFrame],
    voiced: &[bool],
    midi: &[f32],
    hop_ms: f64,
    weighted: &mut Vec<(f32, f32)>,
) -> RawSpan {
    let mut voiced_count = 0_usize;
    for &is_v in &voiced[start..end] {
        if is_v {
            voiced_count += 1;
        }
    }

    if voiced_count == 0 {
        return RawSpan {
            start,
            end,
            voiced_count: 0,
            median_midi: 0.0,
        };
    }

    let mut trim_start = start;
    let mut trim_end = end;
    if end.saturating_sub(start) >= PLATEAU_MIN_SPAN_FRAMES
        && voiced_count >= PLATEAU_MIN_VOICED_FRAMES
    {
        let cand_start = start + PLATEAU_TRIM_HEAD;
        let cand_end = end.saturating_sub(PLATEAU_TRIM_TAIL);
        if cand_start < cand_end {
            let trimmed_voiced = voiced[cand_start..cand_end]
                .iter()
                .filter(|&&v| v)
                .count();
            if trimmed_voiced >= PLATEAU_MIN_REMAINING_VOICED {
                trim_start = cand_start;
                trim_end = cand_end;
            }
        }
    }

    let hop_sec = ((hop_ms * 0.001) as f32).max(1e-6);
    weighted.clear();
    for i in trim_start..trim_end {
        if !voiced[i] {
            continue;
        }
        let prev_v = (start..i).rev().find(|&idx| voiced[idx]).unwrap_or(i);
        let next_v = ((i + 1)..end).find(|&idx| voiced[idx]).unwrap_or(i);
        let slope_st_per_sec = if next_v > prev_v {
            let dt = (next_v - prev_v) as f32 * hop_sec;
            (midi[next_v] - midi[prev_v]).abs() / dt
        } else {
            0.0
        };
        let conf = frames[i].confidence.clamp(0.0, 1.0);
        let slope_term = slope_st_per_sec / PLATEAU_SLOPE_NORM_ST_PER_SEC;
        let w = (conf * conf) / (1.0 + slope_term * slope_term);
        weighted.push((midi[i], if w.is_finite() { w.max(0.0) } else { 0.0 }));
    }

    let median_midi = weighted_median_f32(weighted);
    RawSpan {
        start,
        end,
        voiced_count,
        median_midi,
    }
}

fn weighted_median_f32(pairs: &mut [(f32, f32)]) -> f32 {
    if pairs.is_empty() {
        return 0.0;
    }
    if pairs.len() == 1 {
        return pairs[0].0;
    }
    pairs.sort_by(|a, b| a.0.total_cmp(&b.0));

    let total_w: f64 = pairs.iter().map(|&(_, w)| f64::from(w.max(0.0))).sum();
    if total_w <= 1e-12 || !total_w.is_finite() {
        let mid = pairs.len() / 2;
        return if pairs.len() % 2 == 1 {
            pairs[mid].0
        } else {
            0.5 * (pairs[mid - 1].0 + pairs[mid].0)
        };
    }

    let half = 0.5 * total_w;
    let mut acc = 0.0_f64;
    for idx in 0..pairs.len() {
        acc += f64::from(pairs[idx].1.max(0.0));
        if acc >= half {
            if (acc - half).abs() <= 1e-12 && idx + 1 < pairs.len() {
                return 0.5 * (pairs[idx].0 + pairs[idx + 1].0);
            }
            return pairs[idx].0;
        }
    }
    pairs[pairs.len() - 1].0
}
