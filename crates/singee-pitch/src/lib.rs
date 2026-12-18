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
        HOP_MS, KeySegment, MusicAnalyzerPort, NoteOverride, NoteTuneMode, PitchError,
        PitchEstimatorPort, PitchFrame, PitchTuneParams, ScaleKind, active_key_at,
        compute_pitch_ratio_curve, estimate_key_from_f0, hz_to_midi, midi_to_hz, segment_notes,
    };
    use crate::infra::yin::{YinScratch, yin_difference_fft};
    use crate::infra::{
        ChromaKeyAnalyzer, FormantPreservingPitchShifter, Radix2Fft, YinViterbiPitchEstimator,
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
}
