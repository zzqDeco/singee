//! Non-destructive vocal chain, mixing, loudness balancing, and denoising ports.

pub mod adapter;
pub mod app;
pub mod domain;
pub mod infra;

#[cfg(test)]
mod tests {
    use std::f64::consts::TAU;

    use crate::adapter::{
        self, DenoiserPort, GainSettings, MixError, VocalChainPreset, VocalPolishChainParams,
        VocalPolishPort, compute_active_rms, compute_auto_balance,
    };
    use crate::infra::{NoopDenoiser, StudioVocalChainProcessor};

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
}
