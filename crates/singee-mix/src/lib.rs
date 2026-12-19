//! Non-destructive vocal chain, mixing, loudness balancing, and denoising ports.

pub mod adapter;
pub mod app;
pub mod domain;
pub mod infra;

#[cfg(test)]
mod tests {
    use std::f64::consts::{PI, TAU};

    use crate::adapter::{
        self, DenoiserPort, GainSettings, MixError, VocalChainPreset, VocalPolishChainParams,
        VocalPolishPort, compute_active_rms, compute_auto_balance,
    };
    use crate::infra::{Biquad, NoopDenoiser, StudioVocalChainProcessor};

    const SR: u32 = 48_000;
    const EXPORT_PEAK_LIMIT: f32 = 0.891_250_9;

    fn sine_wave(freq_hz: f64, rms_dbfs: f64, len: usize, sr: u32) -> Vec<f32> {
        let peak = 10.0_f64.powf(rms_dbfs / 20.0) * 2.0_f64.sqrt();
        (0..len)
            .map(|i| (peak * (TAU * freq_hz * i as f64 / f64::from(sr)).sin()) as f32)
            .collect()
    }

    fn rms_linear(samples: &[f32]) -> f64 {
        if samples.is_empty() {
            return 0.0;
        }
        let sum_sq: f64 = samples.iter().map(|&s| f64::from(s) * f64::from(s)).sum();
        (sum_sq / samples.len() as f64).sqrt()
    }

    fn deinterleave_left(stereo: &[f32]) -> Vec<f32> {
        stereo
            .as_chunks::<2>()
            .0
            .iter()
            .map(|pair| pair[0])
            .collect()
    }

    #[test]
    fn output_length_is_exact_and_finite_with_empty_short_and_non_finite_inputs() {
        let params = VocalPolishChainParams {
            preset_warmth: f32::NAN,
            clarity: f32::INFINITY,
            reverb: -0.5,
            denoise: 2.0,
        };

        assert!(StudioVocalChainProcessor::process_mono_to_stereo(&[], SR, &params).is_empty());

        let short = [0.1_f32, f32::NAN, f32::NEG_INFINITY];
        let short_out = StudioVocalChainProcessor::process_mono_to_stereo(&short, SR, &params);
        assert_eq!(short_out.len(), short.len() * 2);
        assert!(short_out.iter().all(|s| s.is_finite()));

        let mut noisy = sine_wave(440.0, -18.0, 4_096, SR);
        noisy[0] = f32::NAN;
        noisy[17] = f32::INFINITY;
        noisy[1024] = f32::NEG_INFINITY;
        noisy[4095] = f32::NAN;
        let reverb_params = VocalPolishChainParams::for_preset(VocalChainPreset::PopKtv);
        let out = StudioVocalChainProcessor::process_mono_to_stereo(&noisy, SR, &reverb_params);
        assert_eq!(out.len(), noisy.len() * 2);
        assert!(out.iter().all(|s| s.is_finite()));

        let port = StudioVocalChainProcessor;
        assert_eq!(
            port.process_mono_to_stereo(&noisy, 0, &reverb_params),
            Err(MixError::InvalidSampleRate)
        );
        let zero_sr_direct =
            StudioVocalChainProcessor::process_mono_to_stereo(&short, 0, &reverb_params);
        assert_eq!(zero_sr_direct.len(), short.len() * 2);
        assert!(zero_sr_direct.iter().all(|s| s.is_finite()));
    }

    #[test]
    fn reverb_controls_stereo_decorrelation() {
        for sample_rate in [SR, 44_100] {
            let input = sine_wave(330.0, -18.0, sample_rate as usize / 2, sample_rate);
            let mut dry_params = VocalPolishChainParams::for_preset(VocalChainPreset::Studio);
            dry_params.reverb = 0.0;
            let dry_out =
                StudioVocalChainProcessor::process_mono_to_stereo(&input, sample_rate, &dry_params);
            assert_eq!(dry_out.len(), input.len() * 2);
            assert!(dry_out.as_chunks::<2>().0.iter().all(|lr| lr[0] == lr[1]));

            let wet_params = VocalPolishChainParams::for_preset(VocalChainPreset::LightElectro);
            let wet_out =
                StudioVocalChainProcessor::process_mono_to_stereo(&input, sample_rate, &wet_params);
            assert_eq!(wet_out.len(), input.len() * 2);
            let max_diff = wet_out
                .as_chunks::<2>()
                .0
                .iter()
                .map(|lr| (lr[0] - lr[1]).abs())
                .fold(0.0_f32, f32::max);
            assert!(
                max_diff > 1e-4,
                "expected stereo decorrelation at {sample_rate} Hz, got max |L-R| = {max_diff}"
            );
        }
    }

    #[test]
    fn quiet_vocal_phrase_exits_near_target_makeup_level() {
        let len = SR as usize;
        let input = sine_wave(440.0, -36.0, len, SR);
        let params = VocalPolishChainParams::for_preset(VocalChainPreset::Natural);

        let out = StudioVocalChainProcessor::process_mono_to_stereo(&input, SR, &params);
        let left = deinterleave_left(&out);
        let out_active_rms = compute_active_rms(&left, SR);
        let out_db = 20.0 * out_active_rms.log10();

        assert!(
            (out_db - (-34.8)).abs() <= 3.0,
            "expected output active RMS within ±3 dB of -34.8 dBFS, got {out_db:.2} dBFS"
        );
    }

    #[test]
    fn deesser_attenuates_sibilance_burst_relative_to_400hz_tone() {
        let body_len = SR as usize / 2;
        let sib_len = SR as usize / 2;
        let mut input = sine_wave(400.0, -18.0, body_len, SR);
        input.extend(sine_wave(7_000.0, -18.0, sib_len, SR));

        let params = VocalPolishChainParams {
            preset_warmth: 0.0,
            clarity: 0.0,
            reverb: 0.0,
            denoise: 0.0,
        };
        let out = StudioVocalChainProcessor::process_mono_to_stereo(&input, SR, &params);
        let left = deinterleave_left(&out);

        let body_rms = rms_linear(&left[body_len / 2..body_len - 1_000]);
        let sib_rms = rms_linear(&left[body_len + 4_000..body_len + sib_len - 1_000]);
        let body_db = 20.0 * body_rms.log10();
        let sib_db = 20.0 * sib_rms.log10();
        let diff_db = body_db - sib_db;

        assert!(
            diff_db >= 1.5,
            "expected 7.0 kHz burst attenuated below 400 Hz tone, body={body_db:.2} dBFS, sib={sib_db:.2} dBFS, diff={diff_db:.2} dB"
        );
    }

    #[test]
    fn overdrive_peak_is_strictly_bounded_by_export_ceiling() {
        let input = sine_wave(1_000.0, 18.0, SR as usize / 2, SR);
        let params = VocalPolishChainParams::for_preset(VocalChainPreset::LightElectro);

        let out = StudioVocalChainProcessor::process_mono_to_stereo(&input, SR, &params);
        let peak = out.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
        assert!(out.iter().all(|s| s.is_finite()));
        assert!(
            peak <= EXPORT_PEAK_LIMIT,
            "expected peak <= {EXPORT_PEAK_LIMIT}, got {peak}"
        );
        assert!(
            peak > 0.8,
            "expected overdriven signal to engage limiter, got {peak}"
        );
    }

    #[test]
    fn auto_balance_targets_clamping_and_pocket_preservation() {
        let db_to_rms = |db: f64| 10.0_f64.powf(db / 20.0);

        // Normal targets without clamping.
        let normal = compute_auto_balance(db_to_rms(-22.0), Some(-14.0));
        assert!((normal.vocal_gain_db - 4.0).abs() < 1e-6);
        assert!((normal.bgm_gain_db - (-6.5)).abs() < 1e-6);

        // Quiet recording: BGM hits +15 dB clamp (-42.8 -> -27.8), vocal tracks -25.3 (+2.5 dB pocket).
        let quiet = compute_auto_balance(db_to_rms(-35.9), Some(-42.8));
        assert!((quiet.bgm_gain_db - 15.0).abs() < 1e-6);
        assert!((quiet.vocal_gain_db - 10.6).abs() < 1e-6);
        let quiet_pocket = (-35.9 + quiet.vocal_gain_db) - (-42.8 + quiet.bgm_gain_db);
        assert!((quiet_pocket - 2.5).abs() < 1e-6);

        // Loud vocal hits -15 dB clamp (-1.0 -> -16.0), BGM shifts to -18.5 (+2.5 dB pocket).
        let loud_vocal = compute_auto_balance(db_to_rms(-1.0), Some(-14.0));
        assert!((loud_vocal.vocal_gain_db - (-15.0)).abs() < 1e-6);
        assert!((loud_vocal.bgm_gain_db - (-4.5)).abs() < 1e-6);
        let loud_pocket = (-1.0 + loud_vocal.vocal_gain_db) - (-14.0 + loud_vocal.bgm_gain_db);
        assert!((loud_pocket - 2.5).abs() < 1e-6);

        // Extreme clamping bounds and missing/non-finite inputs.
        let extreme_low = compute_auto_balance(db_to_rms(-80.0), Some(-80.0));
        assert_eq!(extreme_low.vocal_gain_db, 15.0);
        assert_eq!(extreme_low.bgm_gain_db, 15.0);

        let extreme_low_pocket = compute_auto_balance(db_to_rms(-80.0), Some(-90.0));
        assert_eq!(extreme_low_pocket.bgm_gain_db, 15.0);
        assert!((extreme_low_pocket.vocal_gain_db - 7.5).abs() < 1e-6);

        let extreme_high = compute_auto_balance(db_to_rms(0.0), Some(0.0));
        assert_eq!(extreme_high.vocal_gain_db, -15.0);
        assert_eq!(extreme_high.bgm_gain_db, -15.0);

        let no_bgm = compute_auto_balance(db_to_rms(-24.0), None);
        assert!((no_bgm.vocal_gain_db - 6.0).abs() < 1e-6);
        assert_eq!(no_bgm.bgm_gain_db, 0.0);

        let invalid = compute_auto_balance(0.0, Some(f64::NAN));
        assert_eq!(invalid.vocal_gain_db, 0.0);
        assert_eq!(invalid.bgm_gain_db, 0.0);
    }

    #[test]
    fn downward_expander_attenuates_quiet_floor_between_loud_phrases() {
        let phrase_len = SR as usize / 2;
        let gap_len = SR as usize / 2;
        let mut input = sine_wave(440.0, -16.0, phrase_len, SR);
        input.extend(sine_wave(500.0, -56.0, gap_len, SR));
        input.extend(sine_wave(440.0, -16.0, phrase_len, SR));

        let no_denoise = VocalPolishChainParams {
            preset_warmth: 0.0,
            clarity: 0.0,
            reverb: 0.0,
            denoise: 0.0,
        };
        let full_denoise = VocalPolishChainParams {
            denoise: 1.0,
            ..no_denoise
        };

        let out_off = deinterleave_left(&StudioVocalChainProcessor::process_mono_to_stereo(
            &input,
            SR,
            &no_denoise,
        ));
        let out_on = deinterleave_left(&StudioVocalChainProcessor::process_mono_to_stereo(
            &input,
            SR,
            &full_denoise,
        ));

        let gap_start = phrase_len + gap_len / 2;
        let gap_end = phrase_len + gap_len - 1_000;
        let floor_off_db = 20.0 * rms_linear(&out_off[gap_start..gap_end]).log10();
        let floor_on_db = 20.0 * rms_linear(&out_on[gap_start..gap_end]).log10();
        let reduction_db = floor_off_db - floor_on_db;

        assert!(
            reduction_db >= 5.0,
            "expected expander to attenuate gap floor by >= 5 dB, off={floor_off_db:.2} dBFS, on={floor_on_db:.2} dBFS, reduction={reduction_db:.2} dB"
        );
    }

    #[test]
    fn phrase_vad_gate_silences_pauses_preserves_onset_and_gates_reverb_send() {
        let sr = f64::from(SR);
        let total_len = SR as usize * 5;
        let idx_at = |secs: f64| (secs * sr).round() as usize;
        let to_db = |rms: f64| 20.0 * rms.max(1e-12).log10();

        // Deterministic continuous colored hiss + mains hum normalized to -52 dBFS.
        let mut rng_state = 0x9E37_79B9_7F4A_7C15_u64;
        let mut lp_state = 0.0_f64;
        let mut noise = Vec::with_capacity(total_len);
        for i in 0..total_len {
            rng_state ^= rng_state << 13;
            rng_state ^= rng_state >> 7;
            rng_state ^= rng_state << 17;
            let white = (rng_state as f64 / u64::MAX as f64) * 2.0 - 1.0;
            lp_state = 0.85 * lp_state + 0.15 * white;
            let t = i as f64 / sr;
            let hum = 0.6 * (TAU * 60.0 * t).sin() + 0.4 * (TAU * 120.0 * t).sin();
            noise.push(0.45 * white + 0.80 * lp_state + 0.08 * hum);
        }
        let noise_rms = (noise.iter().map(|s| s * s).sum::<f64>() / total_len as f64).sqrt();
        let noise_floor_db = -52.0;
        let noise_scale = 10.0_f64.powf(noise_floor_db / 20.0) / noise_rms;
        let mut input: Vec<f64> = noise.into_iter().map(|s| s * noise_scale).collect();

        // Add loud -24 dBFS 300 Hz + harmonics vocal phrases at 0.5..1.1 s and 2.4..3.0 s.
        let vocal_target_rms = 10.0_f64.powf(-24.0 / 20.0);
        let harm_rms = ((1.0_f64.powi(2) + 0.5_f64.powi(2) + 0.25_f64.powi(2)) * 0.5).sqrt();
        let vocal_scale = vocal_target_rms / harm_rms;
        for (start_s, end_s) in [(0.5, 1.1), (2.4, 3.0)] {
            for (i, sample) in input[idx_at(start_s)..idx_at(end_s)].iter_mut().enumerate() {
                let t = i as f64 / sr;
                let voice = (TAU * 300.0 * t).sin()
                    + 0.5 * (TAU * 600.0 * t).sin()
                    + 0.25 * (TAU * 900.0 * t).sin();
                *sample += vocal_scale * voice;
            }
        }

        // Add soft -36 dBFS 100 ms 5 kHz pre-onset consonant/breath immediately before phrase 2.
        let breath_peak = 10.0_f64.powf(-36.0 / 20.0) * 2.0_f64.sqrt();
        for (i, sample) in input[idx_at(2.30)..idx_at(2.40)].iter_mut().enumerate() {
            let t = i as f64 / sr;
            *sample += breath_peak * (TAU * 5_000.0 * t).sin();
        }

        let input_f32: Vec<f32> = input.into_iter().map(|s| s as f32).collect();
        let base_pop = VocalPolishChainParams {
            denoise: 0.65,
            clarity: 0.70,
            reverb: 0.40,
            ..VocalPolishChainParams::for_preset(VocalChainPreset::PopKtv)
        };
        let dry_on = VocalPolishChainParams {
            reverb: 0.0,
            ..base_pop
        };
        let wet_off = VocalPolishChainParams {
            denoise: 0.0,
            ..base_pop
        };
        let dry_off = VocalPolishChainParams {
            denoise: 0.0,
            reverb: 0.0,
            ..base_pop
        };

        let out_wet_on = deinterleave_left(&StudioVocalChainProcessor::process_mono_to_stereo(
            &input_f32, SR, &base_pop,
        ));
        let out_dry_on = deinterleave_left(&StudioVocalChainProcessor::process_mono_to_stereo(
            &input_f32, SR, &dry_on,
        ));
        let out_wet_off = deinterleave_left(&StudioVocalChainProcessor::process_mono_to_stereo(
            &input_f32, SR, &wet_off,
        ));
        let out_dry_off = deinterleave_left(&StudioVocalChainProcessor::process_mono_to_stereo(
            &input_f32, SR, &dry_off,
        ));

        // 1. Mid-track pause (1.8..2.1 s, dry) on the 4.0 s slice is >= 25 dB below -52 dBFS
        //    (and >= 35 dB below the matching denoise = 0.0 output).
        let short_dry_on = deinterleave_left(&StudioVocalChainProcessor::process_mono_to_stereo(
            &input_f32[..idx_at(4.0)],
            SR,
            &dry_on,
        ));
        let short_dry_off = deinterleave_left(&StudioVocalChainProcessor::process_mono_to_stereo(
            &input_f32[..idx_at(4.0)],
            SR,
            &dry_off,
        ));
        let short_mid_on_db = to_db(rms_linear(&short_dry_on[idx_at(1.8)..idx_at(2.1)]));
        let short_mid_off_db = to_db(rms_linear(&short_dry_off[idx_at(1.8)..idx_at(2.1)]));
        assert!(
            noise_floor_db - short_mid_on_db >= 25.0,
            "expected 4 s dry pause (1.8..2.1 s) >= 25 dB below -52 dBFS, got {short_mid_on_db:.2} dBFS"
        );
        assert!(
            short_mid_off_db - short_mid_on_db >= 35.0,
            "expected 4 s dry pause >= 35 dB below denoise=0.0, on={short_mid_on_db:.2} dBFS, off={short_mid_off_db:.2} dBFS"
        );

        // 2. On the 5.0 s buffer, dry mid-pause (1.8..2.1 s) and wet late pause (4.6..4.9 s, well
        //    past phrase 2's 1.45 s RT60 tail) are both attenuated >= 25 dB vs denoise = 0.0,
        //    with the wet late pause sitting right on the gated dry floor (no hiss fed to reverb)
        //    while the earlier post-phrase reverb tail (3.6..3.8 s) still decays naturally.
        let mid_dry_on_db = to_db(rms_linear(&out_dry_on[idx_at(1.8)..idx_at(2.1)]));
        let mid_dry_off_db = to_db(rms_linear(&out_dry_off[idx_at(1.8)..idx_at(2.1)]));
        let late_wet_on_db = to_db(rms_linear(&out_wet_on[idx_at(4.6)..idx_at(4.9)]));
        let late_wet_off_db = to_db(rms_linear(&out_wet_off[idx_at(4.6)..idx_at(4.9)]));
        let tail_wet_on_db = to_db(rms_linear(&out_wet_on[idx_at(3.6)..idx_at(3.8)]));
        let tail_dry_on_db = to_db(rms_linear(&out_dry_on[idx_at(3.6)..idx_at(3.8)]));
        assert!(
            mid_dry_off_db - mid_dry_on_db >= 25.0,
            "expected 5 s dry pause >= 25 dB below denoise=0.0, on={mid_dry_on_db:.2} dBFS, off={mid_dry_off_db:.2} dBFS"
        );
        assert!(
            late_wet_off_db - late_wet_on_db >= 25.0,
            "expected late wet pause (4.6..4.9 s) >= 25 dB below denoise=0.0, on={late_wet_on_db:.2} dBFS, off={late_wet_off_db:.2} dBFS"
        );
        assert!(
            (late_wet_on_db - mid_dry_on_db).abs() <= 1.0,
            "expected gated reverb send to leave late wet pause near dry floor, wet={late_wet_on_db:.2} dBFS, dry={mid_dry_on_db:.2} dBFS"
        );
        assert!(
            tail_wet_on_db - tail_dry_on_db >= 2.0,
            "expected natural post-phrase reverb tail at 3.6..3.8 s, wet={tail_wet_on_db:.2} dBFS, dry={tail_dry_on_db:.2} dBFS"
        );

        // 3. Soft -36 dBFS pre-onset breath (2.30..2.40 s) retains >= 0.75x of its level vs
        //    denoise = 0.0 (and >= 0.90x relative to the active phrase's compressor makeup ratio).
        let breath_wet_ratio = rms_linear(&out_wet_on[idx_at(2.30)..idx_at(2.40)])
            / rms_linear(&out_wet_off[idx_at(2.30)..idx_at(2.40)]).max(1e-12);
        let breath_dry_ratio = rms_linear(&out_dry_on[idx_at(2.30)..idx_at(2.40)])
            / rms_linear(&out_dry_off[idx_at(2.30)..idx_at(2.40)]).max(1e-12);
        let phrase_dry_ratio = rms_linear(&out_dry_on[idx_at(2.5)..idx_at(2.9)])
            / rms_linear(&out_dry_off[idx_at(2.5)..idx_at(2.9)]).max(1e-12);
        let breath_normalized_ratio = breath_dry_ratio / phrase_dry_ratio.max(1e-12);
        assert!(
            breath_wet_ratio >= 0.75,
            "expected wet pre-onset breath ratio >= 0.75, got {breath_wet_ratio:.3}"
        );
        assert!(
            breath_dry_ratio >= 0.75,
            "expected dry pre-onset breath ratio >= 0.75, got {breath_dry_ratio:.3}"
        );
        assert!(
            breath_normalized_ratio >= 0.90,
            "expected makeup-normalized pre-onset breath ratio >= 0.90, got {breath_normalized_ratio:.3}"
        );
    }

    #[test]
    fn presets_adapter_wrappers_and_legacy_types_work() {
        assert_eq!(
            VocalPolishChainParams::for_preset(VocalChainPreset::Natural),
            VocalPolishChainParams {
                preset_warmth: 0.40,
                clarity: 0.50,
                reverb: 0.30,
                denoise: 0.55,
            }
        );
        assert_eq!(
            VocalPolishChainParams::for_preset(VocalChainPreset::PopKtv),
            VocalPolishChainParams::for_preset(VocalChainPreset::Custom)
        );
        assert_eq!(
            VocalPolishChainParams::for_preset(VocalChainPreset::Studio),
            VocalPolishChainParams {
                preset_warmth: 0.50,
                clarity: 0.70,
                reverb: 0.24,
                denoise: 0.70,
            }
        );
        assert_eq!(
            VocalPolishChainParams::for_preset(VocalChainPreset::WarmFolk),
            VocalPolishChainParams {
                preset_warmth: 0.80,
                clarity: 0.42,
                reverb: 0.32,
                denoise: 0.55,
            }
        );
        assert_eq!(
            VocalPolishChainParams::for_preset(VocalChainPreset::LightElectro),
            VocalPolishChainParams {
                preset_warmth: 0.30,
                clarity: 0.80,
                reverb: 0.44,
                denoise: 0.70,
            }
        );

        let gains = GainSettings {
            vocal_gain_db: 1.5,
            bgm_gain_db: -2.0,
        };
        assert_eq!(gains.vocal_gain_db, 1.5);
        assert_eq!(
            NoopDenoiser.denoise(&[0.0], SR),
            Err(MixError::EngineUnavailable)
        );

        let processor = StudioVocalChainProcessor;
        let samples = sine_wave(440.0, -20.0, 2_048, SR);
        let rms = adapter::measure_active_rms(&samples, SR).expect("valid sample rate");
        assert!(rms > 0.05);
        assert!(adapter::measure_active_rms(&samples, 0).is_err());

        let rec = adapter::recommend_auto_balance(rms, Some(-20.5));
        assert!((rec.vocal_gain_db - 2.0).abs() < 0.2);

        let polished = adapter::polish_vocal(
            &processor,
            &samples,
            SR,
            &VocalPolishChainParams::for_preset(VocalChainPreset::PopKtv),
        )
        .expect("polish succeeds");
        assert_eq!(polished.len(), samples.len() * 2);
        assert!(
            adapter::polish_vocal(&processor, &samples, 0, &VocalPolishChainParams::default())
                .is_err()
        );
    }

    #[test]
    fn adaptive_tilt_eq_unmuffles_dark_laptop_mic_vocal_without_raising_pause_floor() {
        let sr = f64::from(SR);
        let total_len = SR as usize * 3;
        let idx_at = |secs: f64| (secs * sr).round() as usize;

        // 0.0..3.0 s deterministic LCG low-level noise floor (~-90 dBFS peak ~3e-5).
        let mut lcg = 0x1234_5678_9ABC_DEF0_u64;
        let mut input = Vec::with_capacity(total_len);
        for _ in 0..total_len {
            lcg = lcg
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            let unit = ((lcg >> 11) as f64 / (1_u64 << 53) as f64) * 2.0 - 1.0;
            input.push(unit * 3e-5);
        }

        // 1.0..2.4 s harmonic sung phrase (F0 = 220 Hz, k = 1..=35, 20 ms fade-in/out)
        // weighted with a steep dark off-axis tilt (~-36 dB 2-6 kHz vs 200-450 Hz)
        // while preserving realistic 800-2,000 Hz vowel formant energy.
        let phrase_start = idx_at(1.0);
        let phrase_end = idx_at(2.4);
        let phrase_len = phrase_end - phrase_start;
        let fade_len = idx_at(0.020);
        let f0 = 220.0_f64;

        let mut harmonic_amps = [0.0_f64; 35];
        for (idx, amp) in harmonic_amps.iter_mut().enumerate() {
            let k = (idx + 1) as f64;
            let freq = f0 * k;
            // Steep dark off-axis laptop mic rolloff (~-36 dB in 2-6 kHz vs 200-450 Hz)
            // plus a realistic vowel formant lobe in the 1.0-1.6 kHz core.
            let dark_slope = k.powf(-2.25);
            let formant = 0.055 * (-0.5 * ((freq - 1_280.0) / 190.0).powi(2)).exp();
            *amp = dark_slope + formant;
        }
        let harm_rms = (harmonic_amps.iter().map(|a| a * a * 0.5).sum::<f64>()).sqrt();
        let target_phrase_rms = 10.0_f64.powf(-18.0 / 20.0);
        let phrase_scale = target_phrase_rms / harm_rms;

        for (i, sample) in input[phrase_start..phrase_end].iter_mut().enumerate() {
            let t = i as f64 / sr;
            let mut voice = 0.0_f64;
            for (idx, &amp) in harmonic_amps.iter().enumerate() {
                let k = (idx + 1) as f64;
                voice += amp * (TAU * f0 * k * t).sin();
            }
            let env = if i < fade_len {
                0.5 * (1.0 - (PI * i as f64 / fade_len as f64).cos())
            } else if i >= phrase_len - fade_len {
                let rem = phrase_len - 1 - i;
                0.5 * (1.0 - (PI * rem as f64 / fade_len as f64).cos())
            } else {
                1.0
            };
            *sample += phrase_scale * env * voice;
        }

        let input_f32: Vec<f32> = input.iter().map(|&s| s as f32).collect();
        let params = VocalPolishChainParams {
            preset_warmth: 0.25,
            clarity: 0.60,
            reverb: 0.28,
            denoise: 0.45,
        };

        let stereo_out = StudioVocalChainProcessor::process_mono_to_stereo(&input_f32, SR, &params);
        assert_eq!(stereo_out.len(), input_f32.len() * 2);
        assert!(stereo_out.iter().all(|s| s.is_finite() && s.abs() <= 0.99));

        let mid_out: Vec<f32> = stereo_out
            .as_chunks::<2>()
            .0
            .iter()
            .map(|lr| 0.5 * (lr[0] + lr[1]))
            .collect();

        // Measure 2-6 kHz to 160-480 Hz energy ratio over 1.1..2.3 s using cascaded
        // Biquad::bandpass filters so low-mid boom skirts do not mask -36 dB presence energy.
        let band_ratio_db = |signal: &[f32]| -> f64 {
            let mut lm = [Biquad::bandpass(sr, 280.0, 0.75); 2];
            let mut pr = [Biquad::bandpass(sr, 3_600.0, 0.70); 3];
            let meas_start = idx_at(1.1);
            let meas_end = idx_at(2.3);
            let mut lm_energy = 0.0_f64;
            let mut pr_energy = 0.0_f64;
            for (i, &s) in signal.iter().enumerate().take(meas_end) {
                let x = f64::from(s);
                let l = lm.iter_mut().fold(x, |v, f| f.process(v));
                let p = pr.iter_mut().fold(x, |v, f| f.process(v));
                if i >= meas_start {
                    lm_energy += l * l;
                    pr_energy += p * p;
                }
            }
            10.0 * (pr_energy.max(1e-18) / lm_energy.max(1e-18)).log10()
        };

        let in_ratio_db = band_ratio_db(&input_f32);
        let out_ratio_db = band_ratio_db(&mid_out);
        let improvement_db = out_ratio_db - in_ratio_db;

        let pause_rms = rms_linear(&mid_out[idx_at(0.1)..idx_at(0.8)]);

        assert!(
            in_ratio_db <= -30.0,
            "expected synthesized dark mic input 2-6 kHz / 160-480 Hz <= -30 dB, got {in_ratio_db:.2} dB"
        );
        assert!(
            improvement_db >= 7.5,
            "expected adaptive tilt EQ ratio improvement >= +7.5 dB, got {improvement_db:+.2} dB (in={in_ratio_db:.2} dB, out={out_ratio_db:.2} dB)"
        );
        assert!(
            pause_rms < 1e-4,
            "expected pause RMS (0.1..0.8 s) < 1e-4 (-80 dBFS), got {pause_rms:.3e}"
        );
    }
}
