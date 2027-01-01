//! Pitch analysis, musical key estimation, and non-destructive tuning ports.

pub mod adapter;
pub mod app;
pub mod domain;
pub mod infra;

#[cfg(test)]
mod tests {
    use std::f64::consts::TAU;

    use crate::adapter;
    use crate::domain::{
        ChordFrame, HOP_MS, KeySegment, MusicAnalyzerPort, NoteOverride, NoteTuneMode,
        PitchCurveV2Params, PitchError, PitchEstimatorPort, PitchFrame, PitchTuneParams,
        ReferenceMelodyConfig, ScaleKind, active_key_at, compute_pitch_curve_v2,
        compute_pitch_ratio_curve, estimate_key_from_f0, hz_to_midi, midi_to_hz, segment_notes,
        segment_notes_guided,
    };
    use crate::infra::yin::{YinScratch, yin_difference_fft};
    use crate::infra::{
        ChromaKeyAnalyzer, FormantPreservingPitchShifter, Radix2Fft, YinViterbiPitchEstimator,
        compute_sibilant_mask,
    };

    const SR: u32 = 48_000;
    const HOP_SAMPLES: usize = 480;

    fn median_f32(vals: &[f32]) -> f32 {
        assert!(!vals.is_empty());
        let mut sorted = vals.to_vec();
        sorted.sort_by(f32::total_cmp);
        let m = sorted.len() / 2;
        if sorted.len() % 2 == 1 {
            sorted[m]
        } else {
            0.5 * (sorted[m - 1] + sorted[m])
        }
    }

    fn synth_harmonic_tone(
        f0_hz: f64,
        harmonics: &[(usize, f64)],
        duration_sec: f64,
        sr: u32,
    ) -> Vec<f32> {
        let n = (duration_sec * f64::from(sr)).round() as usize;
        let mut out = vec![0.0_f32; n];
        for (i, slot) in out.iter_mut().enumerate() {
            let t = i as f64 / f64::from(sr);
            let mut acc = 0.0_f64;
            for &(h, amp) in harmonics {
                acc += amp * (TAU * f0_hz * h as f64 * t).sin();
            }
            *slot = acc as f32;
        }
        out
    }

    fn formant_gain(freq_hz: f64) -> f64 {
        // Broad vocal-like formant peaks around 950 Hz (dominant) and 2200 Hz.
        let f1 = (-0.5 * ((freq_hz - 950.0) / 220.0).powi(2)).exp();
        let f2 = 0.45 * (-0.5 * ((freq_hz - 2200.0) / 300.0).powi(2)).exp();
        0.15 + f1 + f2
    }

    fn band_power(samples: &[f32], sr: u32, low_hz: f64, high_hz: f64) -> f64 {
        let fft_len = 4096_usize;
        let fft = Radix2Fft::new(fft_len);
        let start = samples.len() / 3;
        let mut re = vec![0.0_f64; fft_len];
        let mut im = vec![0.0_f64; fft_len];
        for (i, slot) in re.iter_mut().enumerate() {
            let s = samples.get(start + i).copied().unwrap_or(0.0);
            let w = 0.5 * (1.0 - (TAU * i as f64 / fft_len as f64).cos());
            *slot = f64::from(s) * w;
        }
        fft.forward_f64(&mut re, &mut im);
        let mut power = 0.0;
        for k in 1..=(fft_len / 2) {
            let hz = k as f64 * f64::from(sr) / fft_len as f64;
            if (low_hz..=high_hz).contains(&hz) {
                power += re[k] * re[k] + im[k] * im[k];
            }
        }
        power
    }

    #[test]
    fn test_1_yin_difference_fft_matches_naive() {
        let win = 2048;
        let half = 1024;
        let tau_max = 738;
        let mut x = vec![0.0_f64; win];
        let mut state = 0x1234_5678_9abc_def0_u64;
        for (i, slot) in x.iter_mut().enumerate() {
            state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
            let noise = ((state >> 33) as f64 / (1_u64 << 31) as f64) - 1.0;
            let tone = (TAU * 317.5 * i as f64 / f64::from(SR)).sin();
            *slot = 0.6 * tone + 0.4 * noise;
        }

        let fft = Radix2Fft::new(4096);
        let mut scratch = YinScratch::new(4096, win);
        let mut fft_d = vec![0.0_f64; tau_max + 1];
        yin_difference_fft(&fft, &x, half, tau_max, &mut fft_d, &mut scratch);

        let mut max_err = 0.0_f64;
        for tau in 0..=tau_max {
            let mut naive = 0.0_f64;
            for j in 0..half {
                let diff = x[j] - x[j + tau];
                naive += diff * diff;
            }
            let err = (fft_d[tau] - naive).abs();
            if err > max_err {
                max_err = err;
            }
        }
        assert!(max_err < 1e-4, "max FFT YIN diff error was {max_err}");
    }

    #[test]
    fn test_2_yin_viterbi_accuracy_and_sibilance_gate() {
        let estimator = YinViterbiPitchEstimator::new();
        let saw_harmonics: Vec<(usize, f64)> = (1..=8).map(|h| (h, 0.5 / h as f64)).collect();

        for target_hz in [220.0_f64, 440.0_f64] {
            let sine = synth_harmonic_tone(target_hz, &[(1, 0.5)], 0.4, SR);
            let saw = synth_harmonic_tone(target_hz, &saw_harmonics, 0.4, SR);

            for (label, signal) in [("sine", sine), ("saw", saw)] {
                let frames = estimator.estimate_f0(&signal, SR).expect("valid signal");
                let interior = &frames[6..(frames.len() - 6)];
                let voiced_hz: Vec<f32> = interior
                    .iter()
                    .filter(|f| f.frequency_hz > 0.0 && f.confidence >= 0.45)
                    .map(|f| f.frequency_hz)
                    .collect();
                assert!(
                    voiced_hz.len() == interior.len(),
                    "{label} {target_hz} Hz had unvoiced interior frames ({}/{})",
                    voiced_hz.len(),
                    interior.len()
                );
                let med_hz = f64::from(median_f32(&voiced_hz));
                let cents_err = (1200.0 * (med_hz / target_hz).log2()).abs();
                assert!(
                    cents_err < 2.0,
                    "{label} {target_hz} Hz estimated {med_hz:.3} Hz ({cents_err:.3} cents)"
                );
            }
        }

        // High-ZCR alternating / white noise burst must be marked unvoiced.
        let mut state = 0xdead_beef_cafe_babe_u64;
        let noise: Vec<f32> = (0..(SR / 4))
            .map(|_| {
                state = state
                    .wrapping_mul(2862933555777941757)
                    .wrapping_add(3037000493);
                (((state >> 33) as f32 / (1_u64 << 31) as f32) - 1.0) * 0.5
            })
            .collect();
        let noise_frames = estimator.estimate_f0(&noise, SR).expect("valid noise");
        assert!(
            noise_frames.iter().all(|f| f.frequency_hz == 0.0),
            "expected all high-ZCR noise frames to be unvoiced"
        );
    }

    #[test]
    fn test_3_chroma_key_analyzer_c_and_g_major() {
        let analyzer = ChromaKeyAnalyzer::new();
        let make_chord = |midis: &[f32]| -> Vec<f32> {
            let n = SR as usize; // 1.0 s
            let mut buf = vec![0.0_f32; n];
            for (i, slot) in buf.iter_mut().enumerate() {
                let t = i as f64 / f64::from(SR);
                let mut acc = 0.0_f64;
                for &m in midis {
                    let hz = f64::from(midi_to_hz(m));
                    acc += 0.25 * (TAU * hz * t).sin();
                }
                *slot = acc as f32;
            }
            buf
        };

        // C major: C4, E4, G4, C5 (root_pc = 0)
        let c_maj = make_chord(&[60.0, 64.0, 67.0, 72.0]);
        let est_c = analyzer.estimate_key(&c_maj, SR).expect("C major");
        assert_eq!(est_c.root_pc(), 0, "expected C (0), got {est_c:?}");
        assert!(!est_c.is_minor, "expected major, got {est_c:?}");
        assert!(est_c.confidence > 0.5);

        // G major: G3, B3, D4, G4 (root_pc = 7)
        let g_maj = make_chord(&[55.0, 59.0, 62.0, 67.0]);
        let est_g = analyzer.estimate_key(&g_maj, SR).expect("G major");
        assert_eq!(est_g.root_pc(), 7, "expected G (7), got {est_g:?}");
        assert!(!est_g.is_minor, "expected major, got {est_g:?}");
        assert!(est_g.confidence > 0.5);
    }

    #[test]
    fn test_4_estimate_key_from_f0_g_major_sharp() {
        // G major melody emphasized on tonic/dominant/mediant, shifted +35 cents sharp.
        let melody_midi = [
            67.0, 67.0, 71.0, 74.0, 74.0, 76.0, 74.0, 71.0, 69.0, 71.0, 72.0, 71.0, 69.0, 66.0,
            67.0, 67.0, 74.0, 71.0, 67.0,
        ];
        let mut f0_hz = Vec::new();
        let mut conf = Vec::new();
        for &m in &melody_midi {
            let hz = midi_to_hz(m + 0.35);
            for _ in 0..10 {
                f0_hz.push(hz);
                conf.push(0.95);
            }
        }
        let est = estimate_key_from_f0(&f0_hz, &conf);
        assert_eq!(est.root_pc(), 7, "expected G (7), got {est:?}");
        assert!(!est.is_minor, "expected G major, got {est:?}");
        assert!(est.confidence > 0.5);
    }

    #[test]
    fn test_5_chromatic_blue_note_guard() {
        // Steady 250 ms Bb4 (MIDI 70) with gentle ±4 cents variation, out of C major.
        let key_segments = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 1000.0,
            root_pc: 0,
            scale: ScaleKind::Major,
        }];
        let frames: Vec<PitchFrame> = (0..25)
            .map(|i| {
                let jitter_st = if i % 2 == 0 { 0.04 } else { -0.04 };
                PitchFrame {
                    time_ms: i as f64 * HOP_MS,
                    frequency_hz: midi_to_hz(70.0 + jitter_st),
                    confidence: 0.95,
                }
            })
            .collect();

        let guarded = segment_notes(&frames, &key_segments, &[], HOP_MS, true);
        assert_eq!(guarded.len(), 1);
        assert!(guarded[0].chromatic_preserved);
        assert_eq!(guarded[0].auto_target_midi, 70);
        assert_eq!(guarded[0].effective_target_midi, 70);

        let unguarded = segment_notes(&frames, &key_segments, &[], HOP_MS, false);
        assert_eq!(unguarded.len(), 1);
        assert!(!unguarded[0].chromatic_preserved);
        assert!(
            unguarded[0].auto_target_midi == 69 || unguarded[0].auto_target_midi == 71,
            "expected Bb4 snapped to A4 (69) or B4 (71), got {}",
            unguarded[0].auto_target_midi
        );

        // Verify NoteOverride and Bypass/Flatten application as well.
        let overridden = segment_notes(
            &frames,
            &key_segments,
            &[NoteOverride {
                note_id: 0,
                semitone_offset: 2,
                mode: NoteTuneMode::Flatten,
            }],
            HOP_MS,
            true,
        );
        assert_eq!(overridden[0].effective_target_midi, 72);
        assert_eq!(overridden[0].mode, NoteTuneMode::Flatten);
    }

    #[test]
    fn test_6_pitch_bend_slope_bypass() {
        let key_segments = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 5000.0,
            root_pc: 0,
            scale: ScaleKind::Chromatic,
        }];

        // Note gliding smoothly upward at 12 st/s (0.12 st per 10 ms frame) for 300 ms.
        let glide_frames: Vec<PitchFrame> = (0..30)
            .map(|i| PitchFrame {
                time_ms: i as f64 * HOP_MS,
                frequency_hz: midi_to_hz(60.0 + 0.12 * i as f32),
                confidence: 0.95,
            })
            .collect();
        let glide_notes = segment_notes(&glide_frames, &key_segments, &[], HOP_MS, true);
        let params = PitchTuneParams {
            amount: 1.0,
            speed: 0.45,
            key_segments: key_segments.clone(),
            overrides: Vec::new(),
        };
        let glide_curve = compute_pitch_ratio_curve(&glide_frames, &glide_notes, &params, HOP_MS);
        for (i, &r) in glide_curve.ratios.iter().enumerate() {
            assert!(
                (r - 1.0).abs() < 0.005,
                "glide frame {i} ratio {r} deviated from 1.0"
            );
        }

        // Steady off-pitch note (+45 cents) should be pulled noticeably toward target.
        let steady_frames: Vec<PitchFrame> = (0..40)
            .map(|i| PitchFrame {
                time_ms: i as f64 * HOP_MS,
                frequency_hz: midi_to_hz(69.45),
                confidence: 0.95,
            })
            .collect();
        let steady_notes = segment_notes(&steady_frames, &key_segments, &[], HOP_MS, true);
        let steady_curve =
            compute_pitch_ratio_curve(&steady_frames, &steady_notes, &params, HOP_MS);
        let tail_ratio = steady_curve.ratios[35];
        assert!(
            tail_ratio < 0.985,
            "steady off-pitch note was not pulled down (ratio={tail_ratio})"
        );

        // Sustained off-pitch note (+40 cents) with realistic 6 Hz, ±18 cent vibrato (~6.8 st/s
        // instantaneous peak slope) must NOT falsely trip slope bypass under PopKtv (0.65 / 0.45).
        let vib_frames: Vec<PitchFrame> = (0..80)
            .map(|i| {
                let t = i as f64 * (HOP_MS * 0.001);
                let vib_st = 0.18 * (TAU * 6.0 * t).sin() as f32;
                PitchFrame {
                    time_ms: i as f64 * HOP_MS,
                    frequency_hz: midi_to_hz(69.40 + vib_st),
                    confidence: 0.95,
                }
            })
            .collect();
        let vib_notes = segment_notes(&vib_frames, &key_segments, &[], HOP_MS, true);
        assert_eq!(vib_notes.len(), 1);
        let pop_params = PitchTuneParams {
            amount: 0.65,
            speed: 0.45,
            key_segments,
            overrides: Vec::new(),
        };
        let vib_curve = compute_pitch_ratio_curve(&vib_frames, &vib_notes, &pop_params, HOP_MS);
        assert!(
            vib_curve.median_abs_cents_after < 16.0,
            "vibrato note center error remained too high: {:.2} cents (before={:.2})",
            vib_curve.median_abs_cents_after,
            vib_curve.median_abs_cents_before
        );
    }

    #[test]
    fn test_7_unity_stft_reconstruction() {
        let shifter = FormantPreservingPitchShifter::new();
        let input = synth_harmonic_tone(330.0, &[(1, 0.4), (2, 0.25), (3, 0.15)], 0.5, SR);
        let num_frames = input.len().div_ceil(HOP_SAMPLES);
        let f0 = vec![330.0_f32; num_frames];
        let ratios = vec![1.0_f32; num_frames];

        let output = shifter.shift_mono(&input, SR, &f0, &ratios, HOP_SAMPLES);
        assert_eq!(output.len(), input.len());

        let max_err = input
            .iter()
            .zip(output.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0_f32, f32::max);
        assert!(max_err < 1e-3, "unity max reconstruction error: {max_err}");
    }

    #[test]
    fn test_8_end_to_end_detuned_vocal_and_pop_ktv() {
        let detuned_hz = 440.0 * 2.0_f64.powf(45.0 / 1200.0);
        let harmonics: Vec<(usize, f64)> = (1..=6)
            .map(|h| {
                let freq = detuned_hz * h as f64;
                (h, 0.2 * formant_gain(freq))
            })
            .collect();
        let input = synth_harmonic_tone(detuned_hz, &harmonics, 0.8, SR);

        let estimator = YinViterbiPitchEstimator::new();
        let shifter = FormantPreservingPitchShifter::new();
        let frames = adapter::estimate_f0(&estimator, &input, SR).expect("estimate_f0");

        let key_segments = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 2000.0,
            root_pc: 0,
            scale: ScaleKind::Major,
        }];
        let notes = adapter::segment_detected_notes(&frames, &key_segments, &[], HOP_MS, true);
        assert_eq!(notes.len(), 1, "expected 1 continuous note, got {notes:?}");
        assert_eq!(notes[0].effective_target_midi, 69);

        let f0_track: Vec<f32> = frames.iter().map(|f| f.frequency_hz).collect();

        // Hard tuning: amount = 1.0, speed = 0.90 -> < 6 cents residual.
        let hard_params = PitchTuneParams {
            amount: 1.0,
            speed: 0.90,
            key_segments: key_segments.clone(),
            overrides: Vec::new(),
        };
        let hard_curve = adapter::build_pitch_curve(&frames, &notes, &hard_params, HOP_MS);
        let shifted_hard =
            shifter.shift_mono(&input, SR, &f0_track, &hard_curve.ratios, HOP_SAMPLES);
        assert_eq!(shifted_hard.len(), input.len());
        assert!(shifted_hard.iter().all(|s| s.is_finite()));
        let peak = shifted_hard.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
        assert!(peak.is_finite() && peak > 0.05 && peak < 2.0);

        let re_hard = estimator.estimate_f0(&shifted_hard, SR).expect("re-est");
        let steady_hard_cents: Vec<f32> = re_hard[20..65]
            .iter()
            .filter(|f| f.frequency_hz > 0.0)
            .map(|f| (hz_to_midi(f.frequency_hz) - 69.0).abs() * 100.0)
            .collect();
        let med_hard_err = median_f32(&steady_hard_cents);
        assert!(
            med_hard_err < 6.0,
            "hard-tuned median pitch error was {med_hard_err:.2} cents"
        );

        // Dominant formant band (~700..1200 Hz, harmonic 2) remains stronger than neighbor bands.
        let p_low = band_power(&shifted_hard, SR, 300.0, 600.0);
        let p_formant = band_power(&shifted_hard, SR, 700.0, 1200.0);
        let p_mid = band_power(&shifted_hard, SR, 1200.0, 1600.0);
        assert!(
            p_formant > p_low && p_formant > p_mid,
            "formant peak not preserved: low={p_low:.2}, formant={p_formant:.2}, mid={p_mid:.2}"
        );

        // Gentle PopKtv preset: amount = 0.65, speed = 0.45 -> ~12–20 cents residual.
        let pop_params = PitchTuneParams {
            amount: 0.65,
            speed: 0.45,
            key_segments,
            overrides: Vec::new(),
        };
        let pop_curve = adapter::build_pitch_curve(&frames, &notes, &pop_params, HOP_MS);
        let shifted_pop = shifter.shift_mono(&input, SR, &f0_track, &pop_curve.ratios, HOP_SAMPLES);
        assert!(shifted_pop.iter().all(|s| s.is_finite()));

        let re_pop = estimator.estimate_f0(&shifted_pop, SR).expect("re-est pop");
        let steady_pop_cents: Vec<f32> = re_pop[30..70]
            .iter()
            .filter(|f| f.frequency_hz > 0.0)
            .map(|f| (hz_to_midi(f.frequency_hz) - 69.0).abs() * 100.0)
            .collect();
        let med_pop_err = median_f32(&steady_pop_cents);
        assert!(
            (12.0..=20.0).contains(&med_pop_err),
            "PopKtv median pitch error was {med_pop_err:.2} cents (expected 12-20 cents)"
        );
    }

    #[test]
    fn test_9_empty_and_nan_inf_safety() {
        let estimator = YinViterbiPitchEstimator::new();
        let analyzer = ChromaKeyAnalyzer::new();
        let shifter = FormantPreservingPitchShifter::new();

        // Empty and zero sample rate.
        assert_eq!(estimator.estimate_f0(&[], SR), Err(PitchError::EmptyInput));
        assert_eq!(
            estimator.estimate_f0(&[0.1], 0),
            Err(PitchError::EngineUnavailable)
        );
        assert_eq!(analyzer.estimate_key(&[], SR), Err(PitchError::EmptyInput));
        assert_eq!(
            analyzer.estimate_key(&[0.1], 0),
            Err(PitchError::EngineUnavailable)
        );
        assert!(
            shifter
                .shift_mono(&[], SR, &[], &[], HOP_SAMPLES)
                .is_empty()
        );

        // Short & non-finite audio.
        let weird = vec![f32::NAN, f32::INFINITY, f32::NEG_INFINITY, 0.25, -0.25];
        let frames = estimator.estimate_f0(&weird, SR).expect("sanitized");
        assert!(frames.iter().all(|f| {
            f.time_ms.is_finite() && f.frequency_hz.is_finite() && f.confidence.is_finite()
        }));

        let key = analyzer.estimate_key(&weird, SR).expect("sanitized key");
        assert!(key.confidence.is_finite() && (0.0..=1.0).contains(&key.confidence));
        assert!(key.root_midi < 12);

        let shifted = shifter.shift_mono(&weird, SR, &[f32::NAN], &[f32::INFINITY], HOP_SAMPLES);
        assert_eq!(shifted.len(), weird.len());
        assert!(shifted.iter().all(|s| s.is_finite()));

        // Domain conversions and helpers with non-finite/empty inputs.
        assert_eq!(hz_to_midi(0.0), 0.0);
        assert_eq!(hz_to_midi(-100.0), 0.0);
        assert_eq!(hz_to_midi(f32::NAN), 0.0);
        assert_eq!(hz_to_midi(f32::INFINITY), 0.0);
        assert_eq!(midi_to_hz(f32::NAN), 0.0);
        assert_eq!(
            active_key_at(&[], f64::NAN, 7, ScaleKind::Minor),
            (7, ScaleKind::Minor)
        );
        assert!(segment_notes(&[], &[], &[], HOP_MS, true).is_empty());
        assert!(segment_notes(&frames, &[], &[], 0.0, true).is_empty());

        let curve = compute_pitch_ratio_curve(
            &[PitchFrame {
                time_ms: f64::NAN,
                frequency_hz: f32::NAN,
                confidence: f32::INFINITY,
            }],
            &[],
            &PitchTuneParams {
                amount: f32::NAN,
                speed: f32::INFINITY,
                ..PitchTuneParams::default()
            },
            HOP_MS,
        );
        assert_eq!(curve.ratios, vec![1.0]);
        assert!(curve.median_abs_cents_before.is_finite());
        assert!(curve.median_abs_cents_after.is_finite());

        // Adapter round-trip on empty frame slice.
        let k_empty = adapter::estimate_key_from_frames(&[]);
        assert_eq!(k_empty.confidence, 0.0);

        // Scale sticky hysteresis sanity check.
        assert_eq!(ScaleKind::Chromatic.snap_midi(60.55, 0, Some(60)), 60);
        assert_eq!(ScaleKind::Chromatic.snap_midi(60.65, 0, Some(60)), 61);
        assert_eq!(ScaleKind::Major.snap_midi(60.9, 0, Some(61)), 60); // 61 not in C major
    }

    #[test]
    fn test_10_segmentation_rules_bypass_and_44k1() {
        let key_segments = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 5000.0,
            root_pc: 0,
            scale: ScaleKind::Major,
        }];

        // 1-frame isolated blip (discarded), 30 ms gap, 100 ms C4, 100 ms D4 (step split),
        // 30 ms gap, 150 ms E4+40c (Bypass override).
        let mut frames = Vec::new();
        let mut push_f = |hz: f32, conf: f32, count: usize| {
            for _ in 0..count {
                let idx = frames.len();
                frames.push(PitchFrame {
                    time_ms: idx as f64 * HOP_MS,
                    frequency_hz: hz,
                    confidence: conf,
                });
            }
        };
        push_f(midi_to_hz(60.0), 0.9, 1); // blip (< 20 ms)
        push_f(0.0, 0.0, 4); // 40 ms gap
        push_f(midi_to_hz(60.0), 0.95, 10); // note 0: C4
        push_f(midi_to_hz(62.0), 0.95, 10); // note 1: D4 (step +2 st sustained)
        push_f(0.0, 0.0, 3); // 30 ms gap
        push_f(midi_to_hz(64.4), 0.95, 15); // note 2: E4 + 40c (bypassed)

        let notes = segment_notes(
            &frames,
            &key_segments,
            &[NoteOverride {
                note_id: 2,
                semitone_offset: 0,
                mode: NoteTuneMode::Bypass,
            }],
            HOP_MS,
            true,
        );
        assert_eq!(notes.len(), 3, "got notes: {notes:?}");
        assert_eq!(notes[0].auto_target_midi, 60);
        assert_eq!(notes[1].auto_target_midi, 62);
        assert_eq!(notes[2].mode, NoteTuneMode::Bypass);

        let params = PitchTuneParams {
            amount: 1.0,
            speed: 0.9,
            key_segments,
            overrides: Vec::new(),
        };
        let curve = compute_pitch_ratio_curve(&frames, &notes, &params, HOP_MS);
        for (i, frame) in frames.iter().enumerate() {
            if frame.frequency_hz == 0.0 || (i >= notes[2].start_frame && i < notes[2].end_frame) {
                assert_eq!(
                    curve.ratios[i], 1.0,
                    "unvoiced or bypassed frame {i} must stay at ratio 1.0"
                );
            }
        }

        // Non-48 kHz sample rate (44.1 kHz) YIN accuracy.
        let sr_44 = 44_100_u32;
        let tone = synth_harmonic_tone(330.0, &[(1, 0.5), (2, 0.25)], 0.35, sr_44);
        let est = YinViterbiPitchEstimator::new();
        let f44 = est.estimate_f0(&tone, sr_44).expect("44.1 kHz");
        let mid_hz: Vec<f32> = f44[6..(f44.len() - 6)]
            .iter()
            .filter(|f| f.frequency_hz > 0.0)
            .map(|f| f.frequency_hz)
            .collect();
        let err_cents = (1200.0 * (f64::from(median_f32(&mid_hz)) / 330.0).log2()).abs();
        assert!(err_cents < 2.0, "44.1 kHz error was {err_cents:.2} cents");
    }

    fn spectral_centroid(samples: &[f32], sr: u32, low_hz: f64, high_hz: f64) -> f64 {
        let fft_len = 4096_usize;
        let fft = Radix2Fft::new(fft_len);
        let start = samples.len() / 3;
        let mut re = vec![0.0_f64; fft_len];
        let mut im = vec![0.0_f64; fft_len];
        for (i, slot) in re.iter_mut().enumerate() {
            let s = samples.get(start + i).copied().unwrap_or(0.0);
            let w = 0.5 * (1.0 - (TAU * i as f64 / fft_len as f64).cos());
            *slot = f64::from(s) * w;
        }
        fft.forward_f64(&mut re, &mut im);
        let mut num = 0.0_f64;
        let mut den = 0.0_f64;
        for k in 1..=(fft_len / 2) {
            let hz = k as f64 * f64::from(sr) / fft_len as f64;
            if (low_hz..=high_hz).contains(&hz) {
                let power = re[k] * re[k] + im[k] * im[k];
                num += hz * power;
                den += power;
            }
        }
        if den > 0.0 { num / den } else { 0.0 }
    }

    #[test]
    fn test_11_zero_comb_filtering_across_unity_ratio_crossings() {
        let f0_hz = 300.0_f64;
        let harmonics: Vec<(usize, f64)> = (1..=6)
            .map(|h| (h, 0.2 * formant_gain(f0_hz * h as f64)))
            .collect();
        let input = synth_harmonic_tone(f0_hz, &harmonics, 1.0, SR);
        let num_frames = input.len().div_ceil(HOP_SAMPLES);
        let f0 = vec![f0_hz as f32; num_frames];
        let ratios: Vec<f32> = (0..num_frames)
            .map(|k| {
                let t = (k * HOP_SAMPLES) as f64 / f64::from(SR);
                1.0 + 0.006 * (TAU * 2.5 * t).sin() as f32
            })
            .collect();

        let shifter = FormantPreservingPitchShifter::new();
        let output = shifter.shift_mono_v2(&input, SR, &f0, &ratios, None, None, HOP_SAMPLES);
        assert_eq!(output.len(), input.len());
        assert!(output.iter().all(|s| s.is_finite()));

        let win_samples = (0.020 * f64::from(SR)).round() as usize; // 20 ms
        let start = (0.15 * f64::from(SR)) as usize;
        let end = (0.85 * f64::from(SR)) as usize;
        let mut min_rms = f64::INFINITY;
        let mut max_rms = 0.0_f64;
        let mut pos = start;
        while pos + win_samples <= end {
            let energy: f64 = output[pos..(pos + win_samples)]
                .iter()
                .map(|&s| f64::from(s) * f64::from(s))
                .sum();
            let rms = (energy / win_samples as f64).sqrt();
            if rms < min_rms {
                min_rms = rms;
            }
            if rms > max_rms {
                max_rms = rms;
            }
            pos += 240;
        }

        assert!(min_rms > 0.05, "unexpectedly silent output RMS: {min_rms}");
        let ripple_db = 20.0 * (max_rms / min_rms).log10();
        assert!(
            ripple_db < 0.35,
            "unity-crossing 20 ms RMS ripple was {ripple_db:.3} dB (expected < 0.35 dB)"
        );
    }

    #[test]
    fn test_12_three_way_center_drift_vibrato_decomposition() {
        let key_segments = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 3000.0,
            root_pc: 0,
            scale: ScaleKind::Major,
        }];

        // 1.4 s sustained A4 with +42c offset, -32c linear drift sag, and 6 Hz ±20c vibrato.
        let n_frames = 140_usize;
        let mut raw_midi = Vec::with_capacity(n_frames);
        let mut frames = Vec::with_capacity(n_frames);
        for i in 0..n_frames {
            let t_sec = i as f64 * (HOP_MS * 0.001);
            let drift_st = 0.16 - 0.32 * (i as f32 / (n_frames - 1) as f32);
            let vib_st = 0.20 * (TAU * 6.0 * t_sec).sin() as f32;
            let m = 69.0 + 0.42 + drift_st + vib_st;
            raw_midi.push(m);
            frames.push(PitchFrame {
                time_ms: i as f64 * HOP_MS,
                frequency_hz: midi_to_hz(m),
                confidence: 0.95,
            });
        }

        let notes = segment_notes(&frames, &key_segments, &[], HOP_MS, true);
        assert_eq!(notes.len(), 1);
        assert_eq!(notes[0].effective_target_midi, 69);

        let base_params = PitchTuneParams {
            amount: 0.90,
            speed: 0.45,
            key_segments,
            overrides: Vec::new(),
        };
        let v2_params = PitchCurveV2Params {
            base: &base_params,
            high_note_support: 0.0,
            sibilant_prob: &[],
        };
        let curve = compute_pitch_curve_v2(&frames, &notes, &v2_params, HOP_MS);

        // Evaluate over settled interior 30..130 (1.0 s = exact 6 cycles of 6 Hz vibrato).
        let lo = 30_usize;
        let hi = 130_usize;
        let len = (hi - lo) as f64;
        let after_midi: Vec<f64> = (lo..hi)
            .map(|i| f64::from(raw_midi[i]) + 12.0 * f64::from(curve.base.ratios[i]).log2())
            .collect();
        let before_midi: Vec<f64> = (lo..hi).map(|i| f64::from(raw_midi[i])).collect();

        let linear_fit = |ys: &[f64]| -> (f64, f64) {
            let mean_x = 0.5 * (ys.len() - 1) as f64;
            let mean_y = ys.iter().sum::<f64>() / ys.len() as f64;
            let mut num = 0.0_f64;
            let mut den = 0.0_f64;
            for (idx, &y) in ys.iter().enumerate() {
                let dx = idx as f64 - mean_x;
                num += dx * (y - mean_y);
                den += dx * dx;
            }
            let slope = if den > 0.0 { num / den } else { 0.0 };
            let intercept = mean_y - slope * mean_x;
            (intercept, slope)
        };

        let mean_after = after_midi.iter().sum::<f64>() / len;
        let center_residual_cents = (mean_after - 69.0).abs() * 100.0;
        assert!(
            center_residual_cents < 6.0,
            "center residual was {center_residual_cents:.2} cents (expected < 6.0 cents)"
        );

        let (b_int, b_slope) = linear_fit(&before_midi);
        let (a_int, a_slope) = linear_fit(&after_midi);
        let drift_reduction = 1.0 - (a_slope.abs() / b_slope.abs().max(1e-9));
        assert!(
            drift_reduction >= 0.75,
            "drift reduction was {:.1}% (expected >= 75%)",
            drift_reduction * 100.0
        );

        let p2p_residual = |ys: &[f64], intercept: f64, slope: f64| -> f64 {
            let mut min_v = f64::INFINITY;
            let mut max_v = f64::NEG_INFINITY;
            for (idx, &y) in ys.iter().enumerate() {
                let r = y - (intercept + slope * idx as f64);
                if r < min_v {
                    min_v = r;
                }
                if r > max_v {
                    max_v = r;
                }
            }
            max_v - min_v
        };
        let vib_before_p2p = p2p_residual(&before_midi, b_int, b_slope);
        let vib_after_p2p = p2p_residual(&after_midi, a_int, a_slope);
        let vib_retention = vib_after_p2p / vib_before_p2p.max(1e-9);
        assert!(
            vib_retention >= 0.85,
            "vibrato p2p retention was {:.1}% (expected >= 85%)",
            vib_retention * 100.0
        );
    }

    #[test]
    fn test_13_reference_melody_octave_fold_high_note_lift_and_improv_escape() {
        let key_segments = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 5000.0,
            root_pc: 0,
            scale: ScaleKind::Major,
        }];

        // Build vocal contour with 5 notes (200 ms each, 50 ms gaps):
        //   0: C4+20c (60.20), ref C5 (72.0) -> octave-folded capture to 60
        //   1: E4+25c (64.25), ref E5 (76.0) -> octave-folded capture to 64
        //   2: G4     (67.00), ref G5 (79.0) -> octave-folded capture to 67
        //   3: strained high note 70.10, ref C6 (84.0 -> folded 72.0, +1.90 st up) -> high-note lift to 72
        //   4: improv harmony G4 (67.05), ref C5 (72.0, +4.95 st) -> improv escape keeps 67
        let mut vocal_frames = Vec::new();
        let mut ref_frames = Vec::new();
        let align_offset_ms = 200.0_f64;

        let segments: [(f32, f32); 5] = [
            (60.20, 72.0),
            (64.25, 76.0),
            (67.00, 79.0),
            (70.10, 84.0),
            (67.05, 72.0),
        ];

        // Pad reference before vocal t = 0 so ref_frames starts at t = 0 ms.
        for k in 0..20 {
            ref_frames.push(PitchFrame {
                time_ms: k as f64 * HOP_MS,
                frequency_hz: 0.0,
                confidence: 0.0,
            });
        }

        for &(v_midi, r_midi) in &segments {
            for _ in 0..20 {
                let idx = vocal_frames.len();
                vocal_frames.push(PitchFrame {
                    time_ms: idx as f64 * HOP_MS,
                    frequency_hz: midi_to_hz(v_midi),
                    confidence: 0.95,
                });
                let r_idx = ref_frames.len();
                ref_frames.push(PitchFrame {
                    time_ms: r_idx as f64 * HOP_MS,
                    frequency_hz: midi_to_hz(r_midi),
                    confidence: 0.90,
                });
            }
            for _ in 0..5 {
                let idx = vocal_frames.len();
                vocal_frames.push(PitchFrame {
                    time_ms: idx as f64 * HOP_MS,
                    frequency_hz: 0.0,
                    confidence: 0.0,
                });
                let r_idx = ref_frames.len();
                ref_frames.push(PitchFrame {
                    time_ms: r_idx as f64 * HOP_MS,
                    frequency_hz: 0.0,
                    confidence: 0.0,
                });
            }
        }

        let ref_cfg = ReferenceMelodyConfig {
            ref_frames: &ref_frames,
            ref_hop_ms: HOP_MS,
            alignment_offset_ms: align_offset_ms,
            high_note_support: 0.80,
        };
        let guided = adapter::segment_detected_notes_guided(
            &vocal_frames,
            &key_segments,
            &[],
            Some(ref_cfg),
            &[],
            HOP_MS,
            false,
        );
        assert_eq!(guided.len(), 5, "expected 5 notes, got {guided:?}");

        // 1. Octave folding: C5 (72) projected into singer's octave -> ~60.
        let ref0 = guided[0]
            .reference_midi
            .expect("note 0 must have reference_midi");
        assert!(
            (ref0 - 60.0).abs() < 0.05,
            "expected octave-folded ref ~60.0, got {ref0}"
        );
        assert_eq!(guided[0].auto_target_midi, 60);
        assert_eq!(guided[1].auto_target_midi, 64);
        assert_eq!(guided[2].auto_target_midi, 67);

        // 2. High-note upward lift: 70.10 lifted +1.90 st to C5 (72) when high_note_support=0.80.
        assert_eq!(
            guided[3].auto_target_midi, 72,
            "expected high-note upward lift to 72, got {:?}",
            guided[3]
        );

        // Without high_note_support, +1.90 st (> 1.65) falls back to C major scale snap (71).
        let no_lift_cfg = ReferenceMelodyConfig {
            high_note_support: 0.0,
            ..ref_cfg
        };
        let no_lift = segment_notes_guided(
            &vocal_frames,
            &key_segments,
            &[],
            Some(no_lift_cfg),
            &[],
            HOP_MS,
            false,
        );
        assert_eq!(no_lift[3].auto_target_midi, 71);

        // 3. Improvisation escape: G4 (67.05) stays 67 despite C5 (72) reference.
        assert_eq!(
            guided[4].auto_target_midi, 67,
            "expected improv escape to preserve 67, got {:?}",
            guided[4]
        );

        // 4. Local chord accidental support: Bb4 (70.20) in C Major snapped to 70 when chord
        //    salience for Bb (pc = 10) >= 0.78 even with chromatic_guard = false.
        let bb_frames: Vec<PitchFrame> = (0..20)
            .map(|i| PitchFrame {
                time_ms: i as f64 * HOP_MS,
                frequency_hz: midi_to_hz(70.20),
                confidence: 0.95,
            })
            .collect();
        let mut salience = [0.0_f32; 12];
        salience[10] = 0.90;
        let chords = [ChordFrame {
            time_ms: 100.0,
            chroma_salience: salience,
        }];
        let bb_notes =
            segment_notes_guided(&bb_frames, &key_segments, &chords, None, &[], HOP_MS, false);
        assert_eq!(bb_notes.len(), 1);
        assert_eq!(bb_notes[0].auto_target_midi, 70);
        assert_eq!(bb_notes[0].reference_midi, None);

        // 5. Key-modulation Viterbi timeline: 8 s C major -> 8 s G major, and stray-flip absorb.
        let c_chroma = [1.0, 0.0, 0.2, 0.0, 0.9, 0.3, 0.0, 0.9, 0.0, 0.2, 0.0, 0.2];
        let g_chroma = [0.2, 0.0, 0.9, 0.0, 0.2, 0.0, 0.3, 1.0, 0.0, 0.2, 0.0, 0.9];
        let mut mod_windows = Vec::new();
        for w in 0..32 {
            let start = w as f64 * 500.0;
            let end = start + 2000.0;
            mod_windows.push((start, end, if w < 16 { c_chroma } else { g_chroma }));
        }
        let mod_segs = adapter::decode_key_timeline_viterbi(&mod_windows);
        assert_eq!(
            mod_segs.len(),
            2,
            "expected 2 key segments, got {mod_segs:?}"
        );
        assert_eq!(
            (mod_segs[0].root_pc, mod_segs[0].scale),
            (0, ScaleKind::Major)
        );
        assert_eq!(
            (mod_segs[1].root_pc, mod_segs[1].scale),
            (7, ScaleKind::Major)
        );

        // 2-second stray G-major flip inside 16 s C-major track is absorbed.
        let mut stray_windows = Vec::new();
        for w in 0..32 {
            let start = w as f64 * 500.0;
            let end = start + 2000.0;
            let ch = if (14..18).contains(&w) {
                g_chroma
            } else {
                c_chroma
            };
            stray_windows.push((start, end, ch));
        }
        let stray_segs = adapter::decode_key_timeline_viterbi(&stray_windows);
        assert_eq!(
            stray_segs.len(),
            1,
            "expected stray flip absorbed into 1 segment, got {stray_segs:?}"
        );
        assert_eq!(
            (stray_segs[0].root_pc, stray_segs[0].scale),
            (0, ScaleKind::Major)
        );

        // 6. ChromaKeyAnalyzer::analyze_timeline produces valid key segments and normalized chords.
        let analyzer = ChromaKeyAnalyzer::new();
        let c_chord_audio = {
            let n = (SR as usize) * 3; // 3.0 s C-major chord
            let mut buf = vec![0.0_f32; n];
            for (i, slot) in buf.iter_mut().enumerate() {
                let t = i as f64 / f64::from(SR);
                let mut acc = 0.0_f64;
                for &m in &[60.0_f32, 64.0, 67.0, 72.0] {
                    acc += 0.25 * (TAU * f64::from(midi_to_hz(m)) * t).sin();
                }
                *slot = acc as f32;
            }
            buf
        };
        let (tl_keys, tl_chords) = analyzer
            .analyze_timeline(&c_chord_audio, SR)
            .expect("analyze_timeline");
        assert!(!tl_keys.is_empty());
        assert_eq!(
            (tl_keys[0].root_pc, tl_keys[0].scale),
            (0, ScaleKind::Major)
        );
        assert!(!tl_chords.is_empty());
        assert!(tl_chords.iter().all(|cf| {
            cf.time_ms.is_finite()
                && cf
                    .chroma_salience
                    .iter()
                    .all(|&v| v.is_finite() && (0.0..=1.0).contains(&v))
        }));
        assert!(
            tl_chords[0].chroma_salience[0] >= 0.8
                && tl_chords[0].chroma_salience[4] >= 0.5
                && tl_chords[0].chroma_salience[7] >= 0.5,
            "expected C/E/G chord salience in first window, got {:?}",
            tl_chords[0].chroma_salience
        );
    }

    #[test]
    fn test_14_sibilant_mask_and_formant_downshift() {
        // Part A: Sibilant mask separates clean voiced vowel (< 0.20) from 7 kHz burst (>= 0.70).
        let vowel_hz = 261.63_f64;
        let vowel_harmonics: Vec<(usize, f64)> = (1..=8)
            .map(|h| (h, 0.2 * formant_gain(vowel_hz * h as f64)))
            .collect();
        let mut signal = synth_harmonic_tone(vowel_hz, &vowel_harmonics, 0.5, SR);

        let burst_len = (SR / 2) as usize;
        let mut state = 0x1234_5678_9abc_def0_u64;
        let mut lp = 0.0_f64;
        for i in 0..burst_len {
            state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
            let r = ((state >> 33) as f64 / (1_u64 << 31) as f64) - 1.0;
            lp = 0.85 * lp + 0.15 * r;
            let t = i as f64 / f64::from(SR);
            signal.push((0.6 * lp * (TAU * 7_000.0 * t).sin()) as f32);
        }

        let estimator = YinViterbiPitchEstimator::new();
        let frames = estimator.estimate_f0(&signal, SR).expect("estimate_f0");
        let mask = compute_sibilant_mask(&signal, SR, HOP_SAMPLES, &frames);
        assert_eq!(mask.len(), frames.len());
        assert!(
            mask.iter()
                .all(|&v| v.is_finite() && (0.0..=1.0).contains(&v))
        );

        let vowel_med = median_f32(&mask[10..40]);
        let burst_med = median_f32(&mask[60..90]);
        assert!(
            vowel_med < 0.20,
            "expected clean vowel sibilant prob < 0.20, got {vowel_med:.3}"
        );
        assert!(
            burst_med >= 0.70,
            "expected 7 kHz burst sibilant prob >= 0.70, got {burst_med:.3}"
        );

        // Edge-case safety on empty / zero-SR / non-finite buffers.
        assert!(compute_sibilant_mask(&[], SR, HOP_SAMPLES, &[]).is_empty());
        assert_eq!(
            compute_sibilant_mask(&signal, 0, HOP_SAMPLES, &frames[..4]),
            vec![0.0; 4]
        );
        assert_eq!(
            compute_sibilant_mask(&signal, SR, 0, &frames[..4]),
            vec![0.0; 4]
        );
        let nan_mask = compute_sibilant_mask(
            &[f32::NAN, f32::INFINITY, f32::NEG_INFINITY, 0.1],
            SR,
            HOP_SAMPLES,
            &frames[..2],
        );
        assert!(
            nan_mask
                .iter()
                .all(|v| v.is_finite() && (0.0..=1.0).contains(v))
        );

        // Part B: Formant ratio generation in compute_pitch_curve_v2 & formant downshift in shifter.
        let key_segments = vec![KeySegment {
            start_ms: 0.0,
            end_ms: 2000.0,
            root_pc: 0,
            scale: ScaleKind::Major,
        }];
        let mut phrase_frames = Vec::new();
        let mut push_p = |hz: f32, conf: f32, count: usize| {
            for _ in 0..count {
                let idx = phrase_frames.len();
                phrase_frames.push(PitchFrame {
                    time_ms: idx as f64 * HOP_MS,
                    frequency_hz: hz,
                    confidence: conf,
                });
            }
        };
        push_p(midi_to_hz(60.0), 0.95, 30);
        push_p(0.0, 0.0, 4);
        push_p(midi_to_hz(64.0), 0.95, 30);
        push_p(0.0, 0.0, 4);
        push_p(midi_to_hz(70.5), 0.95, 20); // high note lifted to 72 with override/target
        push_p(0.0, 0.0, 5); // unvoiced tail

        let phrase_notes = segment_notes(
            &phrase_frames,
            &key_segments,
            &[NoteOverride {
                note_id: 2,
                semitone_offset: 1,
                mode: NoteTuneMode::Auto,
            }],
            HOP_MS,
            false,
        );
        let base_params = PitchTuneParams {
            amount: 0.90,
            speed: 0.60,
            key_segments,
            overrides: Vec::new(),
        };
        let v2_params = PitchCurveV2Params {
            base: &base_params,
            high_note_support: 0.90,
            sibilant_prob: &[],
        };
        let v2_curve =
            adapter::build_pitch_curve_v2(&phrase_frames, &phrase_notes, &v2_params, HOP_MS);
        assert_eq!(v2_curve.formant_ratios.len(), phrase_frames.len());
        let high_formant = median_f32(&v2_curve.formant_ratios[74..86]);
        assert!(
            (0.935..0.975).contains(&high_formant),
            "expected high-note formant downshift in (0.935..0.975), got {high_formant:.4}"
        );
        for (i, frame) in phrase_frames.iter().enumerate() {
            if frame.frequency_hz == 0.0 {
                assert_eq!(v2_curve.base.ratios[i], 1.0);
                assert_eq!(v2_curve.formant_ratios[i], 1.0);
            }
        }

        // Verify shifter actually shifts spectral centroid downward when formant_ratios = 0.85
        // while keeping F0 steady at 440 Hz.
        let tone_hz = 440.0_f64;
        let tone_harmonics: Vec<(usize, f64)> = (1..=8)
            .map(|h| (h, 0.2 * formant_gain(tone_hz * h as f64)))
            .collect();
        let tone = synth_harmonic_tone(tone_hz, &tone_harmonics, 0.5, SR);
        let n_f = tone.len().div_ceil(HOP_SAMPLES);
        let f0_vec = vec![tone_hz as f32; n_f];
        let ones = vec![1.0_f32; n_f];
        let formants_down = vec![0.85_f32; n_f];

        let shifter = FormantPreservingPitchShifter::new();
        let shifted_unity =
            shifter.shift_mono_v2(&tone, SR, &f0_vec, &ones, Some(&ones), None, HOP_SAMPLES);
        let shifted_down = shifter.shift_mono_v2(
            &tone,
            SR,
            &f0_vec,
            &ones,
            Some(&formants_down),
            None,
            HOP_SAMPLES,
        );

        let c_unity = spectral_centroid(&shifted_unity, SR, 200.0, 4000.0);
        let c_down = spectral_centroid(&shifted_down, SR, 200.0, 4000.0);
        assert!(
            c_down < c_unity * 0.94,
            "expected formant downshift to lower spectral centroid: unity={c_unity:.1} Hz, down={c_down:.1} Hz"
        );

        let re_f0 = estimator.estimate_f0(&shifted_down, SR).expect("re-est");
        let mid_hz: Vec<f32> = re_f0[12..38]
            .iter()
            .filter(|f| f.frequency_hz > 0.0)
            .map(|f| f.frequency_hz)
            .collect();
        let f0_err_cents = (1200.0 * (f64::from(median_f32(&mid_hz)) / tone_hz).log2()).abs();
        assert!(
            f0_err_cents < 5.0,
            "formant downshift drifted F0 by {f0_err_cents:.2} cents (expected < 5 cents)"
        );
    }

    #[test]
    fn test_15_v3_fullband_harmonic_shift_and_glottal_coherence() {
        // Synthesize a bright glottal pulse train at 330 Hz with 22 phase-aligned harmonics
        // (330 Hz .. 7,260 Hz, spanning well above the legacy 5 kHz crossover), plus an unvoiced
        // high-band sibilant tail.
        let f0_hz = 330.0_f64;
        let harmonics: Vec<(usize, f64)> = (1..=22)
            .map(|h| (h, 0.25 / (h as f64).powf(0.45)))
            .collect();
        let mut signal = synth_harmonic_tone(f0_hz, &harmonics, 0.8, SR);
        let voiced_len = signal.len();
        let mut rng_state = 0x9e37_79b9_7f4a_7c15_u64;
        for i in 0..(SR as usize / 4) {
            rng_state = rng_state.wrapping_mul(6364136223846793005).wrapping_add(1);
            let r = ((rng_state >> 33) as f64 / (1_u64 << 31) as f64) - 1.0;
            let t = i as f64 / f64::from(SR);
            signal.push((0.15 * r * (TAU * 7_500.0 * t).sin()) as f32);
        }

        let num_frames = signal.len().div_ceil(HOP_SAMPLES);
        let voiced_frames = voiced_len.div_ceil(HOP_SAMPLES);
        let f0_track: Vec<f32> = (0..num_frames)
            .map(|i| if i < voiced_frames { f0_hz as f32 } else { 0.0 })
            .collect();
        let ratio = 2.0_f32.powf(2.0 / 12.0); // +2.0 semitones (~1.12246)
        let ratios = vec![ratio; num_frames];

        let shifter = FormantPreservingPitchShifter::new();
        let out = shifter.shift_mono_v2(&signal, SR, &f0_track, &ratios, None, None, HOP_SAMPLES);
        assert_eq!(out.len(), signal.len());
        assert!(out.iter().all(|s| s.is_finite()));

        // Spectral check in 5,200..8,000 Hz: energy at shifted harmonics (h * 370.4 Hz) must
        // dominate unshifted ghost harmonics (h * 330 Hz) by >= 20 dB. Skip coincident pairs
        // where a shifted harmonic falls within 40 Hz of an unshifted one (e.g. 16*370.4 ≈ 18*330).
        let shifted_f0 = f0_hz * f64::from(ratio);
        let mut shifted_power = 0.0_f64;
        let mut ghost_power = 0.0_f64;
        let mut shifted_count = 0_usize;
        let mut ghost_count = 0_usize;
        for h in 15..=21 {
            let f_sh = h as f64 * shifted_f0;
            if (5_200.0..=7_900.0).contains(&f_sh) {
                let nearest_un = (f_sh / f0_hz).round() * f0_hz;
                if (f_sh - nearest_un).abs() >= 45.0 {
                    shifted_power += band_power(&out[..voiced_len], SR, f_sh - 25.0, f_sh + 25.0);
                    shifted_count += 1;
                }
            }
            let f_un = h as f64 * f0_hz;
            if (5_200.0..=7_900.0).contains(&f_un) {
                let nearest_sh = (f_un / shifted_f0).round() * shifted_f0;
                if (f_un - nearest_sh).abs() >= 45.0 {
                    ghost_power += band_power(&out[..voiced_len], SR, f_un - 25.0, f_un + 25.0);
                    ghost_count += 1;
                }
            }
        }
        assert!(
            shifted_count > 0 && ghost_count > 0 && shifted_power > 0.0,
            "expected non-coincident shifted ({shifted_count}) and ghost ({ghost_count}) high-band bins"
        );
        let avg_shifted = shifted_power / shifted_count as f64;
        let avg_ghost = ghost_power / ghost_count as f64;
        let suppression_db = 10.0 * (avg_shifted / avg_ghost.max(1e-12)).log10();
        assert!(
            suppression_db >= 20.0,
            "high-band ghost harmonic suppression was {suppression_db:.2} dB (expected >= 20 dB)"
        );

        // Crest factor check on steady interior confirms glottal-epoch vertical phase coherence.
        let interior_start = voiced_len / 4;
        let interior_end = (voiced_len * 3) / 4;
        let crest_factor = |buf: &[f32]| -> f64 {
            let peak = buf.iter().map(|s| s.abs() as f64).fold(0.0_f64, f64::max);
            let rms = (buf
                .iter()
                .map(|&s| f64::from(s) * f64::from(s))
                .sum::<f64>()
                / buf.len().max(1) as f64)
                .sqrt();
            peak / rms.max(1e-12)
        };
        let in_cf = crest_factor(&signal[interior_start..interior_end]);
        let out_cf = crest_factor(&out[interior_start..interior_end]);
        assert!(
            out_cf >= 0.80 * in_cf,
            "shifted glottal crest factor {out_cf:.3} fell below 80% of input {in_cf:.3}"
        );
    }

    #[test]
    fn test_16_low_male_vocal_pitch_shift_suppresses_ghost_harmonics_and_beating() {
        // Low male vocal F0 = 120 Hz (bin_f0 = 5.12 bins @ 48 kHz / 2048 FFT) with 35 harmonics
        // up to 4.2 kHz, followed by a 0.2 s unvoiced breath tail.
        let f0_hz = 120.0_f64;
        let harmonics: Vec<(usize, f64)> = (1..=35)
            .map(|h| {
                let freq = f0_hz * h as f64;
                (h, 0.16 * formant_gain(freq) / (h as f64).powf(0.25))
            })
            .collect();
        let mut signal = synth_harmonic_tone(f0_hz, &harmonics, 0.8, SR);
        let voiced_len = signal.len();
        let mut rng_state = 0x51a7_9021_cdef_1234_u64;
        for _ in 0..(SR as usize / 5) {
            rng_state = rng_state.wrapping_mul(6364136223846793005).wrapping_add(1);
            let r = ((rng_state >> 33) as f64 / (1_u64 << 31) as f64) - 1.0;
            signal.push((0.025 * r) as f32);
        }

        let num_frames = signal.len().div_ceil(HOP_SAMPLES);
        let voiced_frames = voiced_len.div_ceil(HOP_SAMPLES);
        let f0_track: Vec<f32> = (0..num_frames)
            .map(|i| if i < voiced_frames { f0_hz as f32 } else { 0.0 })
            .collect();
        let ratio = 2.0_f32.powf(0.5 / 12.0); // +50 cents (~1.0293)
        let ratios = vec![ratio; num_frames];

        let shifter = FormantPreservingPitchShifter::new();
        let out = shifter.shift_mono_v2(&signal, SR, &f0_track, &ratios, None, None, HOP_SAMPLES);
        assert_eq!(out.len(), signal.len());
        assert!(out.iter().all(|s| s.is_finite()));

        // 1. Non-coincident unshifted ghost harmonics (h * 120 Hz >= 35 Hz away from any shifted
        //    harmonic m * 123.5 Hz in 900..4,200 Hz) must be suppressed >= 20 dB below shifted peaks.
        let shifted_f0 = f0_hz * f64::from(ratio);
        let mut shifted_power = 0.0_f64;
        let mut ghost_power = 0.0_f64;
        let mut shifted_count = 0_usize;
        let mut ghost_count = 0_usize;
        for h in 8..=34 {
            let f_sh = h as f64 * shifted_f0;
            if (900.0..=4_200.0).contains(&f_sh) {
                let nearest_un = (f_sh / f0_hz).round() * f0_hz;
                if (f_sh - nearest_un).abs() >= 35.0 {
                    shifted_power += band_power(&out[..voiced_len], SR, f_sh - 16.0, f_sh + 16.0);
                    shifted_count += 1;
                }
            }
            let f_un = h as f64 * f0_hz;
            if (900.0..=4_200.0).contains(&f_un) {
                let nearest_sh = (f_un / shifted_f0).round() * shifted_f0;
                if (f_un - nearest_sh).abs() >= 35.0 {
                    ghost_power += band_power(&out[..voiced_len], SR, f_un - 16.0, f_un + 16.0);
                    ghost_count += 1;
                }
            }
        }
        assert!(
            shifted_count > 0 && ghost_count > 0 && shifted_power > 0.0,
            "expected non-coincident shifted ({shifted_count}) and ghost ({ghost_count}) low-F0 harmonics"
        );
        let avg_shifted = shifted_power / shifted_count as f64;
        let avg_ghost = ghost_power / ghost_count as f64;
        let suppression_db = 10.0 * (avg_shifted / avg_ghost.max(1e-12)).log10();
        assert!(
            suppression_db >= 20.0,
            "low-F0 male ghost harmonic suppression was {suppression_db:.2} dB (expected >= 20 dB)"
        );

        // 2. Sliding 3-pitch-period (~24.3 ms) RMS ripple in settled interior must stay < 0.60 dB (zero beating buzz).
        let win_samples = (3.0 * f64::from(SR) / shifted_f0).round() as usize;
        let start = (0.15 * f64::from(SR)) as usize;
        let end = (0.65 * f64::from(SR)) as usize;
        let mut min_rms = f64::INFINITY;
        let mut max_rms = 0.0_f64;
        let mut pos = start;
        while pos + win_samples <= end {
            let energy: f64 = out[pos..(pos + win_samples)]
                .iter()
                .map(|&s| f64::from(s) * f64::from(s))
                .sum();
            let rms = (energy / win_samples as f64).sqrt();
            min_rms = min_rms.min(rms);
            max_rms = max_rms.max(rms);
            pos += 240;
        }
        let ripple_db = 20.0 * (max_rms / min_rms.max(1e-12)).log10();
        assert!(
            ripple_db < 0.60,
            "low-F0 shifted interior 20 ms RMS ripple was {ripple_db:.3} dB (expected < 0.60 dB)"
        );

        // 3. Voiced-to-unvoiced release boundary (0.78..0.84 s) must not spike above interior peak.
        let interior_peak = out[start..end]
            .iter()
            .map(|s| s.abs())
            .fold(0.0_f32, f32::max);
        let rel_start = (0.78 * f64::from(SR)) as usize;
        let rel_end = (0.84 * f64::from(SR)) as usize;
        let release_peak = out[rel_start..rel_end]
            .iter()
            .map(|s| s.abs())
            .fold(0.0_f32, f32::max);
        assert!(
            release_peak <= 1.15 * interior_peak,
            "voiced-to-unvoiced release peak {release_peak:.4} exceeded 1.15x interior peak {interior_peak:.4}"
        );
    }

    #[test]
    fn test_17_micro_shift_20_cents_suppresses_ghost_beating_and_ripple() {
        // 230 Hz 20-harmonic sustained vocal shifted by +19.8 cents (previously inside the
        // < 43-cent UNITY_COMP_BLEND_EPS de-ghosting bypass zone where H10 ghost + shifted
        // harmonics created 26.4 Hz dual-peak ring modulation).
        let f0_hz = 230.0_f64;
        let harmonics: Vec<(usize, f64)> = (1..=20)
            .map(|h| {
                let freq = f0_hz * h as f64;
                (h, 0.18 * formant_gain(freq) / (h as f64).powf(0.30))
            })
            .collect();
        let signal = synth_harmonic_tone(f0_hz, &harmonics, 1.0, SR);
        let num_frames = signal.len().div_ceil(HOP_SAMPLES);
        let f0_track = vec![f0_hz as f32; num_frames];
        let ratio = 2.0_f32.powf(19.8 / 1200.0);
        let ratios = vec![ratio; num_frames];

        let shifter = FormantPreservingPitchShifter::new();
        let out = shifter.shift_mono_v2(&signal, SR, &f0_track, &ratios, None, None, HOP_SAMPLES);
        assert_eq!(out.len(), signal.len());
        assert!(out.iter().all(|s| s.is_finite()));

        // Check sliding 3-pitch-period RMS ripple in settled interior (0.15..0.85 s).
        let shifted_f0 = f0_hz * f64::from(ratio);
        let win_samples = (3.0 * f64::from(SR) / shifted_f0).round() as usize;
        let start = (0.15 * f64::from(SR)) as usize;
        let end = (0.85 * f64::from(SR)) as usize;
        let mut min_rms = f64::INFINITY;
        let mut max_rms = 0.0_f64;
        let mut pos = start;
        while pos + win_samples <= end {
            let energy: f64 = out[pos..(pos + win_samples)]
                .iter()
                .map(|&s| f64::from(s) * f64::from(s))
                .sum();
            let rms = (energy / win_samples as f64).sqrt();
            min_rms = min_rms.min(rms);
            max_rms = max_rms.max(rms);
            pos += 160;
        }
        let ripple_db = 20.0 * (max_rms / min_rms.max(1e-12)).log10();
        assert!(
            ripple_db < 0.60,
            "+19.8c micro-shift interior RMS ripple was {ripple_db:.3} dB (expected < 0.60 dB)"
        );

        // Verify H10 shifted (~2326 Hz) dominates unshifted ghost (~2300 Hz) cleanly via DFT.
        let interior = &out[start..end];
        let goertzel_power = |freq: f64| -> f64 {
            let w = TAU * freq / f64::from(SR);
            let mut re_s = 0.0_f64;
            let mut im_s = 0.0_f64;
            let m = interior.len() as f64;
            for (i, &x) in interior.iter().enumerate() {
                let win = 0.5 * (1.0 - (TAU * i as f64 / m).cos());
                let v = f64::from(x) * win;
                let ang = w * i as f64;
                re_s += v * ang.cos();
                im_s += v * ang.sin();
            }
            re_s * re_s + im_s * im_s
        };
        let p_sh = goertzel_power(10.0 * shifted_f0);
        let p_gh = goertzel_power(10.0 * f0_hz);
        let ghost_suppression_db = 10.0 * (p_sh / p_gh.max(1e-12)).log10();
        assert!(
            ghost_suppression_db >= 22.0,
            "+19.8c micro-shift H10 ghost suppression was {ghost_suppression_db:.2} dB (expected >= 22 dB)"
        );
    }

    #[test]
    fn test_18_vibrato_crossing_unity_has_no_phase_yank_or_click() {
        // 260 Hz 18-harmonic vocal modulated across ratio = 1.0 by ±35 cents at 5.5 Hz
        // (11 unity crossings/sec), plus slight H1 perturbation to verify integer-harmonic
        // PLL stability without phase-yanking glitches.
        let f0_hz = 260.0_f64;
        let harmonics: Vec<(usize, f64)> = (1..=18)
            .map(|h| {
                let freq = f0_hz * h as f64;
                (h, 0.16 * formant_gain(freq) / (h as f64).powf(0.30))
            })
            .collect();
        let mut signal = synth_harmonic_tone(f0_hz, &harmonics, 1.0, SR);
        // Inject mild low-frequency noise near H1 so raw single-bin H1 phase has realistic jitter.
        let mut rng_state = 0x1234_5678_9abc_def0_u64;
        for s in &mut signal {
            rng_state = rng_state.wrapping_mul(6364136223846793005).wrapping_add(1);
            let r = ((rng_state >> 33) as f64 / (1_u64 << 31) as f64) - 1.0;
            *s += (0.0025 * r) as f32;
        }

        let num_frames = signal.len().div_ceil(HOP_SAMPLES);
        let f0_track = vec![f0_hz as f32; num_frames];
        let ratios_cross: Vec<f32> = (0..num_frames)
            .map(|f| {
                let t = f as f64 * HOP_SAMPLES as f64 / f64::from(SR);
                let cents = 35.0 * (TAU * 5.5 * t).sin();
                2.0_f32.powf((cents / 1200.0) as f32)
            })
            .collect();
        let ratios_offset: Vec<f32> = (0..num_frames)
            .map(|f| {
                let t = f as f64 * HOP_SAMPLES as f64 / f64::from(SR);
                let cents = 60.0 + 35.0 * (TAU * 5.5 * t).sin();
                2.0_f32.powf((cents / 1200.0) as f32)
            })
            .collect();

        let shifter = FormantPreservingPitchShifter::new();
        let out_cross =
            shifter.shift_mono_v2(&signal, SR, &f0_track, &ratios_cross, None, None, HOP_SAMPLES);
        let out_offset = shifter.shift_mono_v2(
            &signal,
            SR,
            &f0_track,
            &ratios_offset,
            None,
            None,
            HOP_SAMPLES,
        );
        assert_eq!(out_cross.len(), signal.len());
        assert!(out_cross.iter().all(|s| s.is_finite()));

        // Compare high-frequency 2nd-difference peak-to-RMS ratio (click/chirp detector) in settled
        // interior: crossing unity must not spike above the non-crossing shifted baseline.
        let d2_crest = |buf: &[f32]| -> f64 {
            let s0 = (0.15 * f64::from(SR)) as usize;
            let s1 = (0.85 * f64::from(SR)) as usize;
            let mut max_d2 = 0.0_f64;
            let mut sq_sum = 0.0_f64;
            let mut cnt = 0_usize;
            for i in (s0 + 1)..(s1 - 1) {
                let d2 = (f64::from(buf[i + 1]) - 2.0 * f64::from(buf[i]) + f64::from(buf[i - 1]))
                    .abs();
                max_d2 = max_d2.max(d2);
                sq_sum += d2 * d2;
                cnt += 1;
            }
            let rms_d2 = (sq_sum / cnt.max(1) as f64).sqrt();
            max_d2 / rms_d2.max(1e-12)
        };
        let crest_cross = d2_crest(&out_cross);
        let crest_offset = d2_crest(&out_offset);
        assert!(
            crest_cross <= crest_offset * 1.45 + 1.0,
            "unity-crossing vibrato d2 crest {crest_cross:.2} spiked vs non-crossing baseline {crest_offset:.2}"
        );

        // Interior RMS ripple on unity-crossing vibrato must stay smooth (< 1.5 dB).
        let win_samples = (0.025 * f64::from(SR)) as usize;
        let start = (0.15 * f64::from(SR)) as usize;
        let end = (0.85 * f64::from(SR)) as usize;
        let mut min_rms = f64::INFINITY;
        let mut max_rms = 0.0_f64;
        let mut pos = start;
        while pos + win_samples <= end {
            let energy: f64 = out_cross[pos..(pos + win_samples)]
                .iter()
                .map(|&s| f64::from(s) * f64::from(s))
                .sum();
            let rms = (energy / win_samples as f64).sqrt();
            min_rms = min_rms.min(rms);
            max_rms = max_rms.max(rms);
            pos += 160;
        }
        let ripple_db = 20.0 * (max_rms / min_rms.max(1e-12)).log10();
        assert!(
            ripple_db < 1.5,
            "unity-crossing vibrato RMS ripple was {ripple_db:.3} dB (expected < 1.5 dB)"
        );
    }
}
