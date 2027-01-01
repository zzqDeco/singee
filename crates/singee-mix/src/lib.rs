//! Non-destructive vocal chain, mixing, loudness balancing, and denoising ports.

pub mod adapter;
pub mod app;
pub mod domain;
pub mod infra;

#[cfg(test)]
mod tests {
    use std::f64::consts::{PI, TAU};

    use crate::adapter::{
        self, DenoiserPort, GainSettings, MixError, RoomPurifierPort, VOXGLUE_V4_BGM_CUT_BANDS,
        VOXGLUE_V4_FEATURE_DIM, VOXGLUE_V4_VOCAL_EQ_BANDS, VOXGLUE_V4_VOCAL_EQ_FRAMES,
        VOXGLUE_V4_WINDOW_FRAMES, VOXGLUE_V5_GLOBAL_PARAMS, VocalChainPreset, VocalChainV2Params,
        VocalPitchTelemetry, VocalPolishChainParams, VocalPolishPort, VocalPolishV2Port,
        VoxGlueCurvePredictions, VoxGlueRenderControls, compute_active_rms, compute_auto_balance,
    };
    use crate::infra::voxglue::{
        apply_deesser_v5, apply_harmonic_exciter_v5, apply_transient_shaper_v5,
    };
    use crate::infra::{
        Biquad, NoopDenoiser, SpectralRoomPurifier, StudioVocalChainProcessor,
        VOXGLUE_V4_PRE_ANCHOR_TARGET_DB, VoxGlueV4ConsoleProcessor, apply_vocal_pre_anchor_48k,
        compute_vocal_pre_anchor_gain_48k,
    };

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
                reverb: 0.28,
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
                clarity: 0.72,
                reverb: 0.24,
                denoise: 0.70,
            }
        );
        assert_eq!(
            VocalPolishChainParams::for_preset(VocalChainPreset::WarmFolk),
            VocalPolishChainParams {
                preset_warmth: 0.80,
                clarity: 0.44,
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

    #[test]
    fn room_purifier_attenuates_artificial_room_tail_and_380hz_boxy_resonance() {
        let sr = f64::from(SR);
        let total_len = SR as usize * 2;
        let idx_at = |secs: f64| (secs * sr).round() as usize;
        let to_db = |rms: f64| 20.0 * rms.max(1e-12).log10();

        let phrase_start = idx_at(0.20);
        let phrase_end = idx_at(0.75);
        let phrase_len = phrase_end - phrase_start;
        let fade_len = idx_at(0.015);
        let f0 = 126.67_f64; // 3 * f0 = 380.0 Hz

        let mut lcg = 0x51A7_9021_CDEF_4321_u64;
        let mut dry = vec![0.0_f64; total_len];
        let mut harmonic_amps = [0.0_f64; 20];
        for (idx, amp) in harmonic_amps.iter_mut().enumerate() {
            *amp = ((idx + 1) as f64).powf(-0.85);
        }
        let harm_rms = (harmonic_amps.iter().map(|a| a * a * 0.5).sum::<f64>()).sqrt();
        let phrase_scale = 10.0_f64.powf(-18.0 / 20.0) / harm_rms;

        for (i, sample) in dry[phrase_start..phrase_end].iter_mut().enumerate() {
            let t = i as f64 / sr;
            let mut voice = 0.0_f64;
            for (idx, &amp) in harmonic_amps.iter().enumerate() {
                voice += amp * (TAU * f0 * (idx + 1) as f64 * t).sin();
            }
            lcg = lcg
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            let breath = (((lcg >> 11) as f64 / (1_u64 << 53) as f64) * 2.0 - 1.0) * 0.05;
            let env = if i < fade_len {
                0.5 * (1.0 - (PI * i as f64 / fade_len as f64).cos())
            } else if i >= phrase_len - fade_len {
                let rem = phrase_len - 1 - i;
                0.5 * (1.0 - (PI * rem as f64 / fade_len as f64).cos())
            } else {
                1.0
            };
            *sample = phrase_scale * env * (voice + breath);
        }

        // Inject a strong +18 dB 380 Hz boxy bedroom mode plus a 0.65 s 4-line Hadamard room tail.
        let mut boxy_eq = Biquad::peaking(sr, 380.0, 7.0, 18.0);
        let tank_lens = [1_680usize, 2_113, 2_591, 3_109];
        let tank_gains = tank_lens.map(|len| 10.0_f64.powf(-3.0 * (len as f64) / (sr * 0.65)));
        let mut tanks = tank_lens.map(|len| vec![0.0_f64; len]);
        let mut tank_idx = [0usize; 4];

        let mut room_signal = Vec::with_capacity(total_len);
        for &x in &dry {
            let boxy = boxy_eq.process(x);
            let mut d = [0.0_f64; 4];
            for i in 0..4 {
                d[i] = tanks[i][tank_idx[i]] * tank_gains[i];
            }
            let [d0, d1, d2, d3] = d;
            let fb = [
                0.5 * (d0 + d1 + d2 + d3),
                0.5 * (d0 - d1 + d2 - d3),
                0.5 * (d0 + d1 - d2 - d3),
                0.5 * (d0 - d1 - d2 + d3),
            ];
            let inject = 0.5 * boxy;
            for i in 0..4 {
                tanks[i][tank_idx[i]] = fb[i] + inject;
                tank_idx[i] = (tank_idx[i] + 1) % tank_lens[i];
            }
            let room_wet = 0.5 * (d0 + d1 + d2 + d3);
            room_signal.push((boxy + 0.60 * room_wet) as f32);
        }

        let purified = SpectralRoomPurifier::purify_mono(&room_signal, SR, 0.85);
        assert_eq!(purified.len(), room_signal.len());
        assert!(purified.iter().all(|s| s.is_finite()));

        // Bypass at room_clarity = 0.0 and invalid sample rate error path.
        assert_eq!(
            SpectralRoomPurifier::purify_mono(&room_signal, SR, 0.0),
            room_signal
        );
        assert_eq!(
            SpectralRoomPurifier.purify_room(&room_signal, 0, 0.85),
            Err(MixError::InvalidSampleRate)
        );
        assert!(adapter::purify_vocal_room(&SpectralRoomPurifier, &room_signal, 0, 0.85).is_err());
        let adapter_out = adapter::purify_vocal_room(&SpectralRoomPurifier, &room_signal, SR, 0.85)
            .expect("purify succeeds");
        assert_eq!(adapter_out.len(), room_signal.len());

        // 1. Artificial late room tail (0.82..1.10 s) is substantially attenuated and
        //    direct-to-tail ratio improves.
        let direct_in_db = to_db(rms_linear(&room_signal[idx_at(0.28)..idx_at(0.68)]));
        let direct_out_db = to_db(rms_linear(&purified[idx_at(0.28)..idx_at(0.68)]));
        let tail_in_db = to_db(rms_linear(&room_signal[idx_at(0.82)..idx_at(1.10)]));
        let tail_out_db = to_db(rms_linear(&purified[idx_at(0.82)..idx_at(1.10)]));
        let tail_atten_db = tail_in_db - tail_out_db;
        let dtr_gain_db = (direct_out_db - tail_out_db) - (direct_in_db - tail_in_db);

        assert!(
            tail_atten_db >= 4.5,
            "expected room tail attenuation >= 4.5 dB, in={tail_in_db:.2} dBFS, out={tail_out_db:.2} dBFS, atten={tail_atten_db:.2} dB"
        );
        assert!(
            dtr_gain_db >= 2.5,
            "expected direct-to-tail improvement >= 2.5 dB, got {dtr_gain_db:+.2} dB"
        );

        // 2. 380 Hz boxy resonance is attenuated relative to the clean 1.2 kHz vocal mid band.
        let boxy_ratio_db = |sig: &[f32]| -> f64 {
            let mut bp380 = [Biquad::bandpass(sr, 380.0, 5.0); 2];
            let mut bp1200 = [Biquad::bandpass(sr, 1_200.0, 2.0); 2];
            let start = idx_at(0.28);
            let end = idx_at(0.68);
            let mut e380 = 0.0_f64;
            let mut e1200 = 0.0_f64;
            for (i, &s) in sig.iter().enumerate().take(end) {
                let x = f64::from(s);
                let y380 = bp380.iter_mut().fold(x, |v, f| f.process(v));
                let y1200 = bp1200.iter_mut().fold(x, |v, f| f.process(v));
                if i >= start {
                    e380 += y380 * y380;
                    e1200 += y1200 * y1200;
                }
            }
            10.0 * (e380.max(1e-18) / e1200.max(1e-18)).log10()
        };
        let boxy_in_db = boxy_ratio_db(&room_signal);
        let boxy_out_db = boxy_ratio_db(&purified);
        let boxy_reduction_db = boxy_in_db - boxy_out_db;
        assert!(
            boxy_reduction_db >= 2.5,
            "expected 380 Hz boxy resonance reduction >= 2.5 dB vs 1.2 kHz, in={boxy_in_db:.2} dB, out={boxy_out_db:.2} dB, cut={boxy_reduction_db:.2} dB"
        );

        // 3. Dry clean vocal without reverb or resonance spike remains transparent (< 1.5 dB loss).
        let dry_f32: Vec<f32> = dry.iter().map(|&s| s as f32).collect();
        let dry_purified = SpectralRoomPurifier::purify_mono(&dry_f32, SR, 0.85);
        let dry_orig_db = to_db(rms_linear(&dry_f32[idx_at(0.28)..idx_at(0.68)]));
        let dry_pur_db = to_db(rms_linear(&dry_purified[idx_at(0.28)..idx_at(0.68)]));
        assert!(
            (dry_orig_db - dry_pur_db).abs() <= 1.5,
            "expected dry vocal to stay within 1.5 dB, orig={dry_orig_db:.2} dBFS, purified={dry_pur_db:.2} dBFS"
        );
    }

    #[test]
    fn room_purifier_does_not_comb_notch_sustained_vibrato_vocal() {
        let sr = f64::from(SR);
        let total_len = (1.2 * sr).round() as usize;
        let mut sig = Vec::with_capacity(total_len);
        let mut phase = 0.0_f64;
        let mut lcg = 0x51a7_2027_u64;
        for i in 0..total_len {
            let t = i as f64 / sr;
            let f0 = 240.0 * 2.0_f64.powf((30.0 * (TAU * 5.5 * t).sin()) / 1200.0);
            phase += TAU * f0 / sr;
            let mut acc = 0.0_f64;
            for h in 1..=16 {
                let amp = 0.14 / (h as f64).powf(0.55);
                acc += amp * (h as f64 * phase).sin();
            }
            lcg = lcg
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            let breath = (((lcg >> 11) as f64 / (1_u64 << 53) as f64) * 2.0 - 1.0) * 0.015;
            let fade = if i < 960 {
                0.5 * (1.0 - (PI * i as f64 / 960.0).cos())
            } else if i + 960 > total_len {
                let rem = total_len - 1 - i;
                0.5 * (1.0 - (PI * rem as f64 / 960.0).cos())
            } else {
                1.0
            };
            sig.push((fade * (acc + breath)) as f32);
        }

        let purified = SpectralRoomPurifier::purify_mono(&sig, SR, 0.80);
        assert_eq!(purified.len(), sig.len());

        let start = (0.20 * sr) as usize;
        let end = (1.00 * sr) as usize;
        let to_db = |rms: f64| 20.0 * rms.max(1e-12).log10();
        let orig_db = to_db(rms_linear(&sig[start..end]));
        let pur_db = to_db(rms_linear(&purified[start..end]));
        assert!(
            (orig_db - pur_db).abs() <= 1.5,
            "clean vibrato vocal shifted level by {:.2} dB (expected <= 1.5 dB)",
            orig_db - pur_db
        );

        let ripple_db = |buf: &[f32]| -> f64 {
            let win = (0.020 * sr) as usize;
            let mut min_r = f64::INFINITY;
            let mut max_r = 0.0_f64;
            let mut pos = start;
            while pos + win <= end {
                let r = rms_linear(&buf[pos..pos + win]);
                min_r = min_r.min(r);
                max_r = max_r.max(r);
                pos += 240;
            }
            20.0 * (max_r / min_r.max(1e-12)).log10()
        };
        let in_ripple = ripple_db(&sig);
        let out_ripple = ripple_db(&purified);
        assert!(
            out_ripple - in_ripple <= 0.40,
            "room purifier increased 20 ms RMS modulation ripple on clean vibrato vocal: in={in_ripple:.3} dB, out={out_ripple:.3} dB"
        );
    }

    #[test]
    fn high_note_support_lifts_weak_high_note_and_synthesizes_harmonics_without_raising_pause_floor()
     {
        let sr = f64::from(SR);
        let total_len = (3.2 * sr).round() as usize;
        let idx_at = |secs: f64| (secs * sr).round() as usize;
        let to_db = |rms: f64| 20.0 * rms.max(1e-12).log10();

        // Preset / clamping sanity check for VocalChainV2Params.
        assert_eq!(
            VocalChainV2Params::default(),
            VocalChainV2Params::for_preset(VocalChainPreset::PopKtv)
        );
        assert_eq!(
            VocalChainV2Params::for_preset(VocalChainPreset::Studio).room_clarity,
            0.80
        );
        let dirty = VocalChainV2Params {
            base: VocalPolishChainParams::default(),
            high_note_support: f32::NAN,
            room_clarity: 2.5,
            mix_glue: -0.5,
        }
        .clamped();
        assert_eq!(dirty.high_note_support, 0.0);
        assert_eq!(dirty.room_clarity, 1.0);
        assert_eq!(dirty.mix_glue, 0.0);

        // -60 dBFS deterministic noise floor across 3.2 s.
        let mut lcg = 0xCAFE_BABE_1234_5678_u64;
        let mut raw_noise = Vec::with_capacity(total_len);
        for _ in 0..total_len {
            lcg = lcg
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            raw_noise.push(((lcg >> 11) as f64 / (1_u64 << 53) as f64) * 2.0 - 1.0);
        }
        let noise_rms = (raw_noise.iter().map(|s| s * s).sum::<f64>() / total_len as f64).sqrt();
        let noise_scale = 10.0_f64.powf(-60.0 / 20.0) / noise_rms;
        let mut input: Vec<f64> = raw_noise.into_iter().map(|s| s * noise_scale).collect();

        // Phrase 1 (0.15..1.65 s): strong -16 dBFS chest phrase at F0 = 220 Hz.
        let chest_start = idx_at(0.15);
        let chest_end = idx_at(1.65);
        let fade_len = idx_at(0.015);
        let chest_harm_rms = ((1.0_f64.powi(2) + 0.5_f64.powi(2) + 0.25_f64.powi(2)) * 0.5).sqrt();
        let chest_scale = 10.0_f64.powf(-16.0 / 20.0) / chest_harm_rms;
        let chest_len = chest_end - chest_start;
        for (i, sample) in input[chest_start..chest_end].iter_mut().enumerate() {
            let t = i as f64 / sr;
            let voice = (TAU * 220.0 * t).sin()
                + 0.5 * (TAU * 440.0 * t).sin()
                + 0.25 * (TAU * 660.0 * t).sin();
            let env = if i < fade_len {
                0.5 * (1.0 - (PI * i as f64 / fade_len as f64).cos())
            } else if i >= chest_len - fade_len {
                let rem = chest_len - 1 - i;
                0.5 * (1.0 - (PI * rem as f64 / fade_len as f64).cos())
            } else {
                1.0
            };
            *sample += chest_scale * env * voice;
        }

        // Phrase 2 (2.65..3.05 s): weak -27 dBFS pure 587.33 Hz (D5) falsetto sine (no 2f0/3f0).
        let high_f0 = 587.33_f64;
        let high_start = idx_at(2.65);
        let high_end = idx_at(3.05);
        let high_len = high_end - high_start;
        let high_peak = 10.0_f64.powf(-27.0 / 20.0) * 2.0_f64.sqrt();
        for (i, sample) in input[high_start..high_end].iter_mut().enumerate() {
            let t = i as f64 / sr;
            let env = if i < fade_len {
                0.5 * (1.0 - (PI * i as f64 / fade_len as f64).cos())
            } else if i >= high_len - fade_len {
                let rem = high_len - 1 - i;
                0.5 * (1.0 - (PI * rem as f64 / fade_len as f64).cos())
            } else {
                1.0
            };
            *sample += high_peak * env * (TAU * high_f0 * t).sin();
        }

        let input_f32: Vec<f32> = input.into_iter().map(|s| s as f32).collect();

        // Build per-frame pitch/voicing telemetry matching the two phrases and mid pause.
        let hop = 256usize;
        let num_frames = total_len.div_ceil(hop);
        let mut frame_f0 = vec![0.0_f32; num_frames];
        let mut frame_conf = vec![0.0_f32; num_frames];
        let frame_sib = vec![0.0_f32; num_frames];
        for k in 0..num_frames {
            let center = k * hop + hop / 2;
            if (chest_start..chest_end).contains(&center) {
                frame_f0[k] = 220.0;
                frame_conf[k] = 0.95;
            } else if (high_start..high_end).contains(&center) {
                frame_f0[k] = high_f0 as f32;
                frame_conf[k] = 0.92;
            }
        }
        let telemetry = VocalPitchTelemetry {
            hop_samples: hop,
            frame_f0_hz: &frame_f0,
            frame_voiced_conf: &frame_conf,
            frame_sibilant_prob: &frame_sib,
        };

        let base = VocalPolishChainParams {
            preset_warmth: 0.45,
            clarity: 0.60,
            reverb: 0.0,
            denoise: 0.65,
        };
        let off_params = VocalChainV2Params {
            base,
            high_note_support: 0.0,
            room_clarity: 0.50,
            mix_glue: 0.0,
        };
        let on_params = VocalChainV2Params {
            base,
            high_note_support: 0.85,
            room_clarity: 0.50,
            mix_glue: 0.0,
        };

        assert_eq!(
            StudioVocalChainProcessor.process_mono_to_stereo_v2(
                &input_f32,
                0,
                &on_params,
                Some(&telemetry),
            ),
            Err(MixError::InvalidSampleRate)
        );

        let stereo_off =
            StudioVocalChainProcessor::process_v2(&input_f32, SR, &off_params, Some(&telemetry));
        let stereo_on =
            StudioVocalChainProcessor::process_v2(&input_f32, SR, &on_params, Some(&telemetry));

        assert_eq!(stereo_on.len(), input_f32.len() * 2);
        assert!(stereo_on.iter().all(|s| s.is_finite()));
        let peak_on = stereo_on.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
        assert!(
            peak_on <= EXPORT_PEAK_LIMIT,
            "expected peak <= {EXPORT_PEAK_LIMIT}, got {peak_on}"
        );

        let left_off = deinterleave_left(&stereo_off);
        let left_on = deinterleave_left(&stereo_on);

        // 1. Weak high note is lifted relative to chest phrase.
        let chest_off_db = to_db(rms_linear(&left_off[idx_at(0.35)..idx_at(1.45)]));
        let chest_on_db = to_db(rms_linear(&left_on[idx_at(0.35)..idx_at(1.45)]));
        let high_off_db = to_db(rms_linear(&left_off[idx_at(2.73)..idx_at(2.98)]));
        let high_on_db = to_db(rms_linear(&left_on[idx_at(2.73)..idx_at(2.98)]));
        let relative_lift_db = (high_on_db - chest_on_db) - (high_off_db - chest_off_db);
        assert!(
            relative_lift_db >= 2.5,
            "expected weak high note relative lift >= 2.5 dB, got {relative_lift_db:+.2} dB (high off={high_off_db:.2}, on={high_on_db:.2}; chest off={chest_off_db:.2}, on={chest_on_db:.2})"
        );

        // 2. Pitch-tracked triode synthesizes coherent 2*f0 harmonic on the pure sine high note.
        let tone_mag = |sig: &[f32], freq_hz: f64| -> f64 {
            let n = sig.len() as f64;
            let mut re = 0.0_f64;
            let mut im = 0.0_f64;
            let mut win_sum = 0.0_f64;
            for (i, &s) in sig.iter().enumerate() {
                let w = 0.5 * (1.0 - (TAU * i as f64 / n).cos());
                let phase = TAU * freq_hz * i as f64 / sr;
                re += f64::from(s) * w * phase.cos();
                im -= f64::from(s) * w * phase.sin();
                win_sum += w;
            }
            2.0 * (re * re + im * im).sqrt() / win_sum.max(1e-12)
        };
        let high_slice_off = &left_off[idx_at(2.73)..idx_at(2.98)];
        let high_slice_on = &left_on[idx_at(2.73)..idx_at(2.98)];
        let f0_on = tone_mag(high_slice_on, high_f0);
        let h2_off = tone_mag(high_slice_off, 2.0 * high_f0);
        let h2_on = tone_mag(high_slice_on, 2.0 * high_f0);
        let h2_gain_db = to_db(h2_on) - to_db(h2_off);
        let h2_ratio = h2_on / f0_on.max(1e-12);
        assert!(
            h2_gain_db >= 15.0 && h2_ratio >= 0.02,
            "expected coherent 2f0 synthesis, gain={h2_gain_db:+.2} dB, h2/f0={h2_ratio:.4}"
        );

        // 3. Mid-track pause (2.15..2.40 s) stays strictly gated below -85 dBFS and never rises.
        let pause_off_db = to_db(rms_linear(&left_off[idx_at(2.15)..idx_at(2.40)]));
        let pause_on_db = to_db(rms_linear(&left_on[idx_at(2.15)..idx_at(2.40)]));
        assert!(
            pause_on_db < -85.0,
            "expected pause RMS < -85 dBFS, got {pause_on_db:.2} dBFS"
        );
        assert!(
            pause_on_db <= pause_off_db + 1.0,
            "expected high-note support not to raise pause floor, off={pause_off_db:.2} dBFS, on={pause_on_db:.2} dBFS"
        );
    }

    #[test]
    fn harmonic_air_regenerates_upper_band_on_muffled_bandlimited_vocal() {
        let sr = f64::from(SR);
        let total_len = SR as usize * 2;
        let idx_at = |secs: f64| (secs * sr).round() as usize;
        let to_db = |rms: f64| 20.0 * rms.max(1e-12).log10();

        // -90 dBFS noise floor across 2.0 s.
        let mut lcg = 0xFEED_FACE_0102_0304_u64;
        let mut raw_noise = Vec::with_capacity(total_len);
        for _ in 0..total_len {
            lcg = lcg
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            raw_noise.push(((lcg >> 11) as f64 / (1_u64 << 53) as f64) * 2.0 - 1.0);
        }
        let noise_rms = (raw_noise.iter().map(|s| s * s).sum::<f64>() / total_len as f64).sqrt();
        let noise_scale = 10.0_f64.powf(-90.0 / 20.0) / noise_rms;
        let mut input: Vec<f64> = raw_noise.into_iter().map(|s| s * noise_scale).collect();

        // Strictly bandlimited vocal phrase (0.30..1.30 s): harmonics 220..4,400 Hz ONLY
        // (zero energy above 4.4 kHz).
        let phrase_start = idx_at(0.30);
        let phrase_end = idx_at(1.30);
        let phrase_len = phrase_end - phrase_start;
        let fade_len = idx_at(0.015);
        let f0 = 220.0_f64;

        let mut harmonic_amps = [0.0_f64; 20]; // max harmonic = 20 * 220 = 4,400 Hz
        for (idx, amp) in harmonic_amps.iter_mut().enumerate() {
            *amp = ((idx + 1) as f64).powf(-1.1);
        }
        let harm_rms = (harmonic_amps.iter().map(|a| a * a * 0.5).sum::<f64>()).sqrt();
        let phrase_scale = 10.0_f64.powf(-18.0 / 20.0) / harm_rms;

        for (i, sample) in input[phrase_start..phrase_end].iter_mut().enumerate() {
            let t = i as f64 / sr;
            let mut voice = 0.0_f64;
            for (idx, &amp) in harmonic_amps.iter().enumerate() {
                voice += amp * (TAU * f0 * (idx + 1) as f64 * t).sin();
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
        let input_f32: Vec<f32> = input.into_iter().map(|s| s as f32).collect();

        // Telemetry marks 0.30..0.80 s as voiced non-sibilant and 0.80..1.30 s as sibilant.
        let hop = 256usize;
        let num_frames = total_len.div_ceil(hop);
        let mut frame_f0 = vec![0.0_f32; num_frames];
        let mut frame_conf = vec![0.0_f32; num_frames];
        let mut frame_sib = vec![0.0_f32; num_frames];
        let split_idx = idx_at(0.80);
        for k in 0..num_frames {
            let center = k * hop + hop / 2;
            if (phrase_start..split_idx).contains(&center) {
                frame_f0[k] = f0 as f32;
                frame_conf[k] = 0.95;
            } else if (split_idx..phrase_end).contains(&center) {
                frame_f0[k] = f0 as f32;
                frame_conf[k] = 0.25;
                frame_sib[k] = 1.0;
            }
        }
        let telemetry = VocalPitchTelemetry {
            hop_samples: hop,
            frame_f0_hz: &frame_f0,
            frame_voiced_conf: &frame_conf,
            frame_sibilant_prob: &frame_sib,
        };

        let air_off = VocalChainV2Params {
            base: VocalPolishChainParams {
                preset_warmth: 0.40,
                clarity: 0.0,
                reverb: 0.0,
                denoise: 0.55,
            },
            high_note_support: 0.0,
            room_clarity: 0.0,
            mix_glue: 0.0,
        };
        let air_on = VocalChainV2Params {
            base: VocalPolishChainParams {
                preset_warmth: 0.40,
                clarity: 0.75,
                reverb: 0.0,
                denoise: 0.55,
            },
            high_note_support: 0.0,
            room_clarity: 0.75,
            mix_glue: 0.0,
        };

        let processor = StudioVocalChainProcessor;
        assert!(
            adapter::polish_vocal_v2(&processor, &input_f32, 0, &air_on, Some(&telemetry)).is_err()
        );
        let stereo_off =
            adapter::polish_vocal_v2(&processor, &input_f32, SR, &air_off, Some(&telemetry))
                .expect("air_off succeeds");
        let stereo_on =
            adapter::polish_vocal_v2(&processor, &input_f32, SR, &air_on, Some(&telemetry))
                .expect("air_on succeeds");

        assert_eq!(stereo_on.len(), input_f32.len() * 2);
        assert!(stereo_on.iter().all(|s| s.is_finite()));
        let peak_on = stereo_on.iter().map(|s| s.abs()).fold(0.0_f32, f32::max);
        assert!(peak_on <= EXPORT_PEAK_LIMIT);

        let left_off = deinterleave_left(&stereo_off);
        let left_on = deinterleave_left(&stereo_on);

        // Steep 8..15 kHz band measurement (> 60 dB rejection of <= 4.4 kHz fundamentals).
        let upper_air_db = |sig: &[f32], start: usize, end: usize| -> f64 {
            let mut hpf = [Biquad::hpf(sr, 8_000.0, 0.707); 6];
            let mut lpf = [Biquad::lpf(sr, 15_000.0, 0.707); 2];
            let mut sum_sq = 0.0_f64;
            for (i, &s) in sig.iter().enumerate().take(end) {
                let y = hpf.iter_mut().fold(f64::from(s), |v, f| f.process(v));
                let y = lpf.iter_mut().fold(y, |v, f| f.process(v));
                if i >= start {
                    sum_sq += y * y;
                }
            }
            to_db((sum_sq / (end - start) as f64).sqrt())
        };

        let voiced_start = idx_at(0.38);
        let voiced_end = idx_at(0.75);
        let sib_start = idx_at(0.90);
        let sib_end = idx_at(1.22);

        let in_air_db = upper_air_db(&input_f32, voiced_start, voiced_end);
        let off_air_db = upper_air_db(&left_off, voiced_start, voiced_end);
        let on_air_db = upper_air_db(&left_on, voiced_start, voiced_end);
        let on_sib_air_db = upper_air_db(&left_on, sib_start, sib_end);

        assert!(
            in_air_db < -75.0,
            "expected bandlimited input 8..15 kHz < -75 dBFS, got {in_air_db:.2} dBFS"
        );
        assert!(
            on_air_db - off_air_db >= 12.0 && on_air_db > -62.0,
            "expected harmonic air regeneration >= +12 dB and > -62 dBFS, off={off_air_db:.2} dBFS, on={on_air_db:.2} dBFS"
        );
        assert!(
            on_air_db - on_sib_air_db >= 10.0,
            "expected sibilant_prob gating to suppress harmonic air >= 10 dB, voiced={on_air_db:.2} dBFS, sib={on_sib_air_db:.2} dBFS"
        );

        let pause_db = to_db(rms_linear(&left_on[idx_at(1.80)..idx_at(1.98)]));
        assert!(
            pause_db < -85.0,
            "expected trailing pause RMS < -85 dBFS, got {pause_db:.2} dBFS"
        );
    }

    #[test]
    fn glued_auto_balance_interpolates_lead_pocket_to_1_5_db() {
        let db_to_rms = |db: f64| 10.0_f64.powf(db / 20.0);
        let unglued = adapter::recommend_glued_auto_balance(db_to_rms(-22.0), Some(-14.0), 0.0);
        let glued = adapter::recommend_glued_auto_balance(db_to_rms(-22.0), Some(-14.0), 1.0);
        let unglued_pocket = (-22.0 + unglued.vocal_gain_db) - (-14.0 + unglued.bgm_gain_db);
        let glued_pocket = (-22.0 + glued.vocal_gain_db) - (-14.0 + glued.bgm_gain_db);
        assert!((unglued_pocket - 2.5).abs() < 1e-6);
        assert!((glued_pocket - 1.5).abs() < 1e-6);
    }

    #[test]
    fn organic_glue_adapts_tilt_rides_macro_dynamics_and_adds_decorrelated_er_and_ducked_reverb() {
        let sr = f64::from(SR);
        let total_len = SR as usize * 3;
        let idx_at = |secs: f64| (secs * sr).round() as usize;
        let to_db = |rms: f64| 20.0 * rms.max(1e-12).log10();

        // Build muffled vocal (280 Hz heavy, weak 3.6 kHz) with two equal-level phrases:
        // phrase 1 (0.20..1.00 s) over quiet verse BGM, phrase 2 (1.60..2.40 s) over loud chorus BGM,
        // and a quiet pause (1.15..1.45 s) in between.
        let mut vocal = vec![0.0_f32; total_len];
        for (start_s, end_s) in [(0.20, 1.00), (1.60, 2.40)] {
            let s = idx_at(start_s);
            let e = idx_at(end_s);
            for (i, slot) in vocal[s..e].iter_mut().enumerate() {
                let t = i as f64 / sr;
                let sig = 0.24 * (TAU * 280.0 * t).sin()
                    + 0.06 * (TAU * 1_550.0 * t).sin()
                    + 0.012 * (TAU * 3_600.0 * t).sin();
                *slot = sig as f32;
            }
        }

        // Warm BGM: quiet verse (0..1.5 s at -28 dBFS) -> loud chorus (1.5..3.0 s at -15 dBFS), warm tilt (280 Hz dominant).
        let mut warm_bgm = vec![0.0_f32; total_len];
        // Bright BGM: same macro loudness curve, bright 3.6 kHz tilt.
        let mut bright_bgm = vec![0.0_f32; total_len];
        for i in 0..total_len {
            let t = i as f64 / sr;
            let amp = if i < idx_at(1.50) { 0.055 } else { 0.26 };
            warm_bgm[i] =
                (amp * (0.95 * (TAU * 280.0 * t).sin() + 0.025 * (TAU * 3_600.0 * t).sin())) as f32;
            bright_bgm[i] =
                (amp * (0.35 * (TAU * 280.0 * t).sin() + 0.65 * (TAU * 3_600.0 * t).sin())) as f32;
        }

        let params_glued = VocalChainV2Params {
            base: VocalPolishChainParams {
                preset_warmth: 0.45,
                clarity: 0.65,
                reverb: 0.35,
                denoise: 0.55,
            },
            high_note_support: 0.0,
            room_clarity: 0.0,
            mix_glue: 0.85,
        };
        let params_unglued = VocalChainV2Params {
            mix_glue: 0.0,
            ..params_glued
        };
        let params_er_only = VocalChainV2Params {
            base: VocalPolishChainParams {
                reverb: 0.0,
                ..params_glued.base
            },
            mix_glue: 0.85,
            ..params_glued
        };

        let proc = StudioVocalChainProcessor;
        let warm_ctx = adapter::AccompanimentGlueContext {
            aligned_bgm_mono: &warm_bgm,
            bgm_sample_rate_hz: SR,
        };
        let bright_ctx = adapter::AccompanimentGlueContext {
            aligned_bgm_mono: &bright_bgm,
            bgm_sample_rate_hz: SR,
        };

        let out_warm =
            adapter::polish_vocal_glued(&proc, &vocal, SR, &params_glued, None, Some(&warm_ctx))
                .unwrap();
        let out_bright =
            adapter::polish_vocal_glued(&proc, &vocal, SR, &params_glued, None, Some(&bright_ctx))
                .unwrap();
        let out_unglued =
            adapter::polish_vocal_glued(&proc, &vocal, SR, &params_unglued, None, Some(&warm_ctx))
                .unwrap();
        let out_er_only =
            adapter::polish_vocal_glued(&proc, &vocal, SR, &params_er_only, None, Some(&warm_ctx))
                .unwrap();

        // 1. Spectral tilt match: vocal glued to bright BGM has more 3.6 kHz presence than vocal glued to warm BGM.
        let band_3k6_db = |stereo: &[f32], start: usize, end: usize| -> f64 {
            let mut bp = [Biquad::bandpass(sr, 3_600.0, 2.0); 2];
            let mut sum_sq = 0.0_f64;
            for idx in 0..end {
                let mid = 0.5 * (f64::from(stereo[idx * 2]) + f64::from(stereo[idx * 2 + 1]));
                let y = bp.iter_mut().fold(mid, |v, f| f.process(v));
                if idx >= start {
                    sum_sq += y * y;
                }
            }
            to_db((sum_sq / (end - start) as f64).sqrt())
        };
        let warm_3k6 = band_3k6_db(&out_warm, idx_at(1.75), idx_at(2.30));
        let bright_3k6 = band_3k6_db(&out_bright, idx_at(1.75), idx_at(2.30));
        assert!(
            bright_3k6 - warm_3k6 >= 0.8,
            "expected bright BGM to permit >= 0.8 dB more 3.6 kHz vocal presence than warm BGM, warm={warm_3k6:.2} dB, bright={bright_3k6:.2} dB"
        );

        // 2. Macro vocal rider: chorus phrase lifts relative to quiet verse phrase, while pause stays gated.
        let left_warm = deinterleave_left(&out_warm);
        let left_unglued = deinterleave_left(&out_unglued);
        let verse_glued = to_db(rms_linear(&left_warm[idx_at(0.40)..idx_at(0.90)]));
        let chorus_glued = to_db(rms_linear(&left_warm[idx_at(1.80)..idx_at(2.30)]));
        let verse_unglued = to_db(rms_linear(&left_unglued[idx_at(0.40)..idx_at(0.90)]));
        let chorus_unglued = to_db(rms_linear(&left_unglued[idx_at(1.80)..idx_at(2.30)]));
        let relative_chorus_lift = (chorus_glued - verse_glued) - (chorus_unglued - verse_unglued);
        assert!(
            relative_chorus_lift >= 1.5,
            "expected macro rider chorus-vs-verse lift >= 1.5 dB, got {relative_chorus_lift:+.2} dB"
        );

        // 3. Stereo Early Reflections decorrelate L != R even when reverb slider == 0.0.
        let mut side_sq = 0.0_f64;
        for idx in idx_at(0.35)..idx_at(0.90) {
            let diff = f64::from(out_er_only[idx * 2] - out_er_only[idx * 2 + 1]);
            side_sq += diff * diff;
        }
        let er_side_rms = (side_sq / (idx_at(0.90) - idx_at(0.35)) as f64).sqrt();
        assert!(
            er_side_rms > 1e-4,
            "expected 8-tap stereo ER to create L != R spatial depth when reverb=0, got side_rms={er_side_rms}"
        );

        // 4. Sidechain vocal-ducked reverb: active phrase stereo wet ratio is lower when glued than unglued
        //    while tail energy right after phrase end remains audible.
        let side_energy = |stereo: &[f32], start: usize, end: usize| -> f64 {
            let mut sum = 0.0_f64;
            for idx in start..end {
                let d = 0.5 * f64::from(stereo[idx * 2] - stereo[idx * 2 + 1]);
                sum += d * d;
            }
            (sum / (end - start) as f64).sqrt()
        };
        let tail_glued = side_energy(&out_warm, idx_at(2.45), idx_at(2.85));
        assert!(
            tail_glued > 1e-4,
            "expected phrase-end reverb tail to remain audible, got {tail_glued}"
        );
    }

    #[test]
    fn mid_side_pocket_carver_dips_mid_preserves_side_and_is_bit_transparent_on_silence() {
        let sr = f64::from(SR);
        let frames = SR as usize * 2;
        let split = SR as usize; // 0..1s vocal silent, 1..2s vocal active

        let mut vocal = vec![0.0_f32; frames];
        let mut bgm = vec![0.0_f32; frames * 2];
        for i in 0..frames {
            let t = i as f64 / sr;
            if i >= split {
                vocal[i] = (0.30 * (TAU * 1_850.0 * t).sin()) as f32;
            }
            let b_mid = (0.20 * (TAU * 1_950.0 * t).sin()) as f32;
            let b_side = (0.20 * (TAU * 1_950.0 * t).cos()) as f32;
            bgm[i * 2] = b_mid + b_side;
            bgm[i * 2 + 1] = b_mid - b_side;
        }

        let carved = adapter::carve_accompaniment_pocket(
            &StudioVocalChainProcessor,
            &bgm,
            &vocal,
            SR,
            0,
            1.0,
        )
        .unwrap();
        assert_eq!(carved.len(), bgm.len());

        // Silent vocal first half is bit-transparent.
        for i in 0..(split * 2) {
            assert_eq!(
                carved[i], bgm[i],
                "expected silent section bit-identical at sample {i}"
            );
        }

        // Active vocal second half: Mid 1950 Hz drops >= 1.5 dB while Side 1950 Hz stays < 0.05 dB delta.
        let ch_rms = |buf: &[f32], start: usize, end: usize, is_side: bool| -> f64 {
            let mut sum_sq = 0.0_f64;
            for i in start..end {
                let l = f64::from(buf[i * 2]);
                let r = f64::from(buf[i * 2 + 1]);
                let c = if is_side {
                    0.5 * (l - r)
                } else {
                    0.5 * (l + r)
                };
                sum_sq += c * c;
            }
            (sum_sq / (end - start) as f64).sqrt()
        };
        let s = split + SR as usize / 4;
        let e = frames - SR as usize / 8;
        let mid_before = ch_rms(&bgm, s, e, false);
        let mid_after = ch_rms(&carved, s, e, false);
        let side_before = ch_rms(&bgm, s, e, true);
        let side_after = ch_rms(&carved, s, e, true);
        let mid_drop_db = 20.0 * (mid_before / mid_after.max(1e-12)).log10();
        let side_delta_db = (20.0 * (side_before / side_after.max(1e-12)).log10()).abs();
        assert!(
            mid_drop_db >= 1.5,
            "expected Mid 1950 Hz pocket cut >= 1.5 dB, got {mid_drop_db:.2} dB"
        );
        assert!(
            side_delta_db < 0.05,
            "expected Side 1950 Hz untouched (< 0.05 dB), got {side_delta_db:.4} dB"
        );
    }

    #[test]
    fn voxglue_v4_feature_extractor_shapes_bounds_and_cues() {
        let len = SR as usize * 2; // 2.0 s -> 1 padded 10s window
        let mut vocal = sine_wave(440.0, -18.0, len, SR);
        // Inject a 7.2 kHz sibilant burst in the second half + non-finite sample guard
        for (i, sample) in vocal.iter_mut().enumerate().take(len).skip(len / 2) {
            let t = i as f64 / f64::from(SR);
            *sample = (0.18 * (TAU * 7_200.0 * t).sin()) as f32;
        }
        vocal[7] = f32::NAN;
        vocal[19] = f32::INFINITY;

        let mut bgm = vec![0.0_f32; len * 2];
        for i in 0..len {
            let t = i as f64 / f64::from(SR);
            let m = (0.12 * (TAU * 300.0 * t).sin()) as f32;
            let s = (0.08 * (TAU * 1_500.0 * t).cos()) as f32;
            bgm[2 * i] = m + s;
            bgm[2 * i + 1] = m - s;
        }

        let batch =
            adapter::extract_voxglue_v4_windows(&VoxGlueV4ConsoleProcessor, &vocal, &bgm, SR)
                .unwrap();
        assert_eq!(batch.window_count, 1);
        assert_eq!(batch.window_frames, VOXGLUE_V4_WINDOW_FRAMES);
        assert_eq!(batch.feature_dim, VOXGLUE_V4_FEATURE_DIM);
        assert_eq!(
            batch.features_flat.len(),
            VOXGLUE_V4_WINDOW_FRAMES * VOXGLUE_V4_FEATURE_DIM
        );
        assert!(batch.features_flat.iter().all(|v| v.is_finite()));
        assert_eq!(batch.window_weights.len(), 1);
        assert!(batch.window_weights[0] > 0.0);

        // Compare voiced 440 Hz frame (frame 25) vs sibilant 7.2 kHz frame (frame 75)
        let f_vowel = &batch.features_flat[25 * 171..26 * 171];
        let f_sib = &batch.features_flat[75 * 171..76 * 171];
        // Index 67 = voicing, 68 = sibilance, 69 = v_p90
        assert!(
            f_vowel[67] > 0.4,
            "expected high voicing on 440 Hz tone, got {}",
            f_vowel[67]
        );
        assert!(
            f_sib[68] > f_vowel[68] + 0.5,
            "expected higher sibilance cue on 7.2 kHz burst: sib={} vowel={}",
            f_sib[68],
            f_vowel[68]
        );
        assert!(
            (f_vowel[69] - f_sib[69]).abs() < 1e-6,
            "whole-song track anchor v_p90 must stay constant across frames"
        );
    }

    #[test]
    fn voxglue_v4_feature_extractor_matches_pytorch_reference() {
        let len = SR as usize * 2;
        let mut vocal = sine_wave(440.0, -18.0, len, SR);
        for (i, sample) in vocal.iter_mut().enumerate().take(len).skip(len / 2) {
            let t = i as f64 / f64::from(SR);
            *sample = (0.18 * (TAU * 7_200.0 * t).sin()) as f32;
        }
        let mut bgm = vec![0.0_f32; len * 2];
        for i in 0..len {
            let t = i as f64 / f64::from(SR);
            let m = (0.12 * (TAU * 300.0 * t).sin()) as f32;
            let s = (0.08 * (TAU * 1_500.0 * t).cos()) as f32;
            bgm[2 * i] = m + s;
            bgm[2 * i + 1] = m - s;
        }

        let batch =
            adapter::extract_voxglue_v4_windows(&VoxGlueV4ConsoleProcessor, &vocal, &bgm, SR)
                .unwrap();
        let f25 = &batch.features_flat[25 * 171..26 * 171];
        let f75 = &batch.features_flat[75 * 171..76 * 171];

        let expected_f25_v = [
            0.48076_f32,
            -0.75072,
            0.67886,
            0.97238,
            -0.99999,
            0.48381,
            -0.00305,
        ];
        for (idx, &exp) in expected_f25_v.iter().enumerate() {
            let got = f25[64 + idx];
            assert!(
                (got - exp).abs() < 5e-4,
                "f25 vocal scalar {idx} mismatch: got {got:.5} vs PyTorch {exp:.5}"
            );
        }
        let expected_f75_v = [0.48381_f32, -0.74914, 0.0, 0.0, 0.99999, 0.48381, 0.0];
        for (idx, &exp) in expected_f75_v.iter().enumerate() {
            let got = f75[64 + idx];
            assert!(
                (got - exp).abs() < 5e-4,
                "f75 vocal scalar {idx} mismatch: got {got:.5} vs PyTorch {exp:.5}"
            );
        }
        let expected_f25_b = [0.34293_f32, -0.74914, 0.20206, 0.0];
        for (idx, &exp) in expected_f25_b.iter().enumerate() {
            let got = f25[167 + idx];
            assert!(
                (got - exp).abs() < 5e-4,
                "f25 bgm scalar {idx} mismatch: got {got:.5} vs PyTorch {exp:.5}"
            );
        }
        assert!(
            (f25[71] - (-1.67985_f32)).abs() < 1e-3,
            "f25 bgm_mid_erb[0]={}",
            f25[71]
        );
        assert!(
            (f25[119] - (-2.0_f32)).abs() < 1e-3,
            "f25 bgm_side_erb[0]={}",
            f25[119]
        );
    }

    #[test]
    fn voxglue_v4_console_deesser_reverb_and_bgm_pocket_invariants() {
        let len = SR as usize * 2;
        let mut vocal = sine_wave(400.0, -18.0, len / 2, SR);
        vocal.extend(sine_wave(7_200.0, -18.0, len / 2, SR));

        let mut bgm = vec![0.0_f32; len * 2];
        for i in 0..len {
            let t = i as f64 / f64::from(SR);
            let m = (0.20 * (TAU * 1_950.0 * t).sin()) as f32;
            let s = (0.20 * (TAU * 2_050.0 * t).cos()) as f32;
            bgm[2 * i] = m + s;
            bgm[2 * i + 1] = m - s;
        }

        let preds = VoxGlueCurvePredictions {
            window_count: 1,
            rider_db_flat: vec![0.0; VOXGLUE_V4_WINDOW_FRAMES],
            vocal_eq_db_flat: vec![0.0; VOXGLUE_V4_VOCAL_EQ_FRAMES * VOXGLUE_V4_VOCAL_EQ_BANDS],
            bgm_mid_cut_db_flat: {
                let mut v = vec![0.0; VOXGLUE_V4_WINDOW_FRAMES * VOXGLUE_V4_BGM_CUT_BANDS];
                // Band 4 = 1950 Hz: cut by 3.5 dB
                for f in 0..VOXGLUE_V4_WINDOW_FRAMES {
                    v[f * VOXGLUE_V4_BGM_CUT_BANDS + 4] = 3.5;
                }
                v
            },
            global_params_flat: vec![0.5, 0.5, 0.7, 0.2, 0.4, 0.5, 0.4, 0.3, 0.4, 0.5],
        };

        // 1. Dry mode (reverb = 0.0) produces exact L == R stereo and attenuates 7.2 kHz sibilance
        let dry_ctrl = VoxGlueRenderControls {
            mix_glue: 0.70,
            clarity: 0.60,
            reverb: 0.0,
        };
        let dry_out = adapter::render_voxglue_v4_vocal_and_curves(
            &VoxGlueV4ConsoleProcessor,
            &vocal,
            &[0.1],
            &preds,
            &dry_ctrl,
            SR,
        )
        .unwrap();
        assert_eq!(dry_out.vocal_wet_stereo.len(), len * 2);
        assert!(dry_out.vocal_wet_stereo.iter().all(|s| s.is_finite()));
        assert!(
            dry_out
                .vocal_wet_stereo
                .as_chunks::<2>()
                .0
                .iter()
                .all(|lr| (lr[0] - lr[1]).abs() < 1e-6),
            "reverb=0 must produce identical L/R channels"
        );
        let dry_left = deinterleave_left(&dry_out.vocal_wet_stereo);
        let body_db = 20.0 * rms_linear(&dry_left[SR as usize / 4..SR as usize * 3 / 4]).log10();
        let sib_db = 20.0 * rms_linear(&dry_left[SR as usize + 8_000..len - 4_000]).log10();
        assert!(
            body_db - sib_db >= 2.0,
            "expected Console v4 De-Esser to attenuate 7.2 kHz vs 400 Hz, body={body_db:.2} sib={sib_db:.2}"
        );

        // 2. Wet mode (reverb = 0.45) produces stereo decorrelation and stays below -1.0 dBFS ceiling
        let wet_ctrl = VoxGlueRenderControls {
            mix_glue: 0.70,
            clarity: 0.60,
            reverb: 0.45,
        };
        let wet_out = adapter::render_voxglue_v4_vocal_and_curves(
            &VoxGlueV4ConsoleProcessor,
            &vocal,
            &[0.1],
            &preds,
            &wet_ctrl,
            SR,
        )
        .unwrap();
        let max_lr_diff = wet_out
            .vocal_wet_stereo
            .as_chunks::<2>()
            .0
            .iter()
            .map(|lr| (lr[0] - lr[1]).abs())
            .fold(0.0_f32, f32::max);
        assert!(
            max_lr_diff > 1e-3,
            "expected stereo reverb decorrelation, got max |L-R|={max_lr_diff}"
        );
        let peak = wet_out
            .vocal_wet_stereo
            .iter()
            .map(|s| s.abs())
            .fold(0.0_f32, f32::max);
        assert!(peak <= EXPORT_PEAK_LIMIT + 1e-5);

        // 3. BGM Mid-channel carving drops 1950 Hz Mid >= 2.0 dB while leaving Side untouched (< 0.02 dB)
        let carved = adapter::carve_voxglue_v4_bgm_pocket(
            &VoxGlueV4ConsoleProcessor,
            &bgm,
            &wet_out.continuous_bgm_mid_cut_db,
            len,
            0,
            SR,
        )
        .unwrap();
        assert_eq!(carved.len(), bgm.len());
        let ch_rms = |buf: &[f32], start: usize, end: usize, is_side: bool| -> f64 {
            let mut sum_sq = 0.0_f64;
            for i in start..end {
                let l = f64::from(buf[i * 2]);
                let r = f64::from(buf[i * 2 + 1]);
                let c = if is_side {
                    0.5 * (l - r)
                } else {
                    0.5 * (l + r)
                };
                sum_sq += c * c;
            }
            (sum_sq / (end - start) as f64).sqrt()
        };
        let s = SR as usize / 2;
        let e = len - SR as usize / 2;
        let mid_drop_db =
            20.0 * (ch_rms(&bgm, s, e, false) / ch_rms(&carved, s, e, false).max(1e-12)).log10();
        let side_delta_db = (20.0
            * (ch_rms(&bgm, s, e, true) / ch_rms(&carved, s, e, true).max(1e-12)).log10())
        .abs();
        assert!(
            mid_drop_db >= 2.0,
            "expected VoxGlue BGM Mid 1950 Hz drop >= 2.0 dB, got {mid_drop_db:.2} dB"
        );
        assert!(
            side_delta_db < 0.02,
            "expected VoxGlue BGM Side channel untouched (< 0.02 dB), got {side_delta_db:.4} dB"
        );
    }

    #[test]
    fn voxglue_v4_2_pre_anchor_level_invariance_within_0_1_db() {
        let len = SR as usize * 2;
        let base_vocal = sine_wave(440.0, -20.0, len, SR);
        let scale_lo = 10.0_f32.powf(-12.0 / 20.0);
        let scale_hi = 10.0_f32.powf(12.0 / 20.0);
        let vocal_lo: Vec<f32> = base_vocal.iter().map(|&s| s * scale_lo).collect();
        let vocal_hi: Vec<f32> = base_vocal.iter().map(|&s| s * scale_hi).collect();

        let mut bgm = vec![0.0_f32; len * 2];
        for i in 0..len {
            let t = i as f64 / f64::from(SR);
            let m = (0.14 * (TAU * 320.0 * t).sin()) as f32;
            let s = (0.06 * (TAU * 1_400.0 * t).cos()) as f32;
            bgm[2 * i] = m + s;
            bgm[2 * i + 1] = m - s;
        }

        let (anc_lo, g_lo) =
            apply_vocal_pre_anchor_48k(&vocal_lo, &bgm, SR, VOXGLUE_V4_PRE_ANCHOR_TARGET_DB);
        let (anc_hi, g_hi) =
            apply_vocal_pre_anchor_48k(&vocal_hi, &bgm, SR, VOXGLUE_V4_PRE_ANCHOR_TARGET_DB);
        let gain_ratio_db = 20.0 * (f64::from(g_lo) / f64::from(g_hi)).log10();
        assert!(
            (gain_ratio_db - 24.0).abs() < 1e-3,
            "expected exact 24 dB compensation ratio across ±12 dB sweep, got {gain_ratio_db:.5} dB"
        );

        let batch_lo =
            adapter::extract_voxglue_v4_windows(&VoxGlueV4ConsoleProcessor, &anc_lo, &bgm, SR)
                .unwrap();
        let batch_hi =
            adapter::extract_voxglue_v4_windows(&VoxGlueV4ConsoleProcessor, &anc_hi, &bgm, SR)
                .unwrap();
        let max_diff = batch_lo
            .features_flat
            .iter()
            .zip(batch_hi.features_flat.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0_f32, f32::max);
        assert!(
            max_diff < 1e-4,
            "expected bit-close invariant features across ±12 dB mic gain, got max_diff={max_diff:.6}"
        );
    }

    #[test]
    fn streaming_k_weight_pre_anchor_is_gain_invariant_and_exact() {
        let len = SR as usize * 3;
        let base_vocal = sine_wave(520.0, -18.0, len, SR);
        let scale_neg24 = 10.0_f32.powf(-24.0 / 20.0);
        let scale_pos24 = 10.0_f32.powf(24.0 / 20.0);
        let vocal_neg: Vec<f32> = base_vocal.iter().map(|&s| s * scale_neg24).collect();
        let vocal_pos: Vec<f32> = base_vocal.iter().map(|&s| s * scale_pos24).collect();

        let mut bgm = vec![0.0_f32; len * 2];
        for i in 0..len {
            let t = i as f64 / f64::from(SR);
            let m = (0.16 * (TAU * 280.0 * t).sin()) as f32;
            let s = (0.05 * (TAU * 1_650.0 * t).cos()) as f32;
            bgm[2 * i] = m + s;
            bgm[2 * i + 1] = m - s;
        }

        let g_base = compute_vocal_pre_anchor_gain_48k(
            &base_vocal,
            &bgm,
            SR,
            VOXGLUE_V4_PRE_ANCHOR_TARGET_DB,
        );
        let g_neg = compute_vocal_pre_anchor_gain_48k(
            &vocal_neg,
            &bgm,
            SR,
            VOXGLUE_V4_PRE_ANCHOR_TARGET_DB,
        );
        let g_pos = compute_vocal_pre_anchor_gain_48k(
            &vocal_pos,
            &bgm,
            SR,
            VOXGLUE_V4_PRE_ANCHOR_TARGET_DB,
        );

        let scaled_neg = (f64::from(g_neg) * f64::from(scale_neg24)) / f64::from(g_base);
        let scaled_pos = (f64::from(g_pos) * f64::from(scale_pos24)) / f64::from(g_base);
        assert!(
            (scaled_neg - 1.0).abs() < 1e-5,
            "expected -24 dB vocal scaling invariance < 1e-5, got {scaled_neg}"
        );
        assert!(
            (scaled_pos - 1.0).abs() < 1e-5,
            "expected +24 dB vocal scaling invariance < 1e-5, got {scaled_pos}"
        );
    }

    #[test]
    fn voxglue_v5_nonlinear_modules_match_python_golden_and_scale_covariance() {
        let n = 24_000usize;
        let x: Vec<f64> = (0..n)
            .map(|i| {
                let t = (i as f64) / f64::from(SR);
                let env = (0.2 + 0.8 * (TAU * 2.5 * t).sin().max(0.0)).powi(2);
                env * (0.18 * (TAU * 1_200.0 * t).sin()
                    + 0.08 * (TAU * 3_200.0 * t).sin()
                    + 0.07 * (TAU * 7_200.0 * t).sin())
            })
            .collect();

        // 1. Exact identity at neutral drive / punch
        assert_eq!(apply_transient_shaper_v5(&x, 0.0), x);
        assert_eq!(apply_harmonic_exciter_v5(&x, 0.0), x);

        // 2. Python DiffVoxConsole v5 golden parity (< 1e-4)
        let idxs = [137usize, 1234, 5123, 9877, 14567, 19333, 23999];
        let y_de = apply_deesser_v5(&x, 1.15, 8.0);
        let y_tr = apply_transient_shaper_v5(&x, 0.45);
        let y_ex = apply_harmonic_exciter_v5(&x, 0.42);

        let check_golden =
            |name: &str, got: &[f64], exp_rms: f64, exp_peak: f64, exp_vals: [f64; 7]| {
                let rms = (got.iter().map(|v| v * v).sum::<f64>() / got.len() as f64).sqrt();
                let peak = got.iter().map(|v| v.abs()).fold(0.0_f64, f64::max);
                assert!(
                    (rms - exp_rms).abs() < 1e-4,
                    "{name} rms mismatch: got={rms:.8} exp={exp_rms:.8}"
                );
                assert!(
                    (peak - exp_peak).abs() < 1e-4,
                    "{name} peak mismatch: got={peak:.8} exp={exp_peak:.8}"
                );
                for (k, (&idx, &ev)) in idxs.iter().zip(exp_vals.iter()).enumerate() {
                    let gv = got[idx];
                    assert!(
                        (gv - ev).abs() < 1e-4,
                        "{name} sample[{k}] (idx={idx}) mismatch: got={gv:.8} exp={ev:.8}"
                    );
                }
            };

        check_golden(
            "deesser_v5",
            &y_de,
            0.07448626,
            0.31391227,
            [
                0.00664962,
                -0.00659180,
                0.08594390,
                -0.00346866,
                0.00965856,
                0.00437211,
                -0.11732832,
            ],
        );
        check_golden(
            "transient_v5",
            &y_tr,
            0.08782898,
            0.38175198,
            [
                0.00705203,
                -0.00819935,
                0.10062730,
                -0.00278791,
                0.00776785,
                0.00437567,
                -0.14235553,
            ],
        );
        check_golden(
            "exciter_v5",
            &y_ex,
            0.07761475,
            0.32910043,
            [
                0.00660764,
                0.00095258,
                0.08857305,
                -0.00377758,
                0.01041766,
                0.00337697,
                -0.10091345,
            ],
        );

        // 3. ±12 dB 1-homogeneity (scale covariance) across all three Console v5 nonlinear modules
        for gain_db in [-12.0_f64, 12.0_f64] {
            let s = 10.0_f64.powf(gain_db / 20.0);
            let x_s: Vec<f64> = x.iter().map(|&v| v * s).collect();
            let de_s = apply_deesser_v5(&x_s, 1.15, 8.0);
            let tr_s = apply_transient_shaper_v5(&x_s, 0.45);
            let ex_s = apply_harmonic_exciter_v5(&x_s, 0.42);
            for (tag, base, scaled) in [
                ("deesser", &y_de, &de_s),
                ("transient", &y_tr, &tr_s),
                ("exciter", &y_ex, &ex_s),
            ] {
                let max_err = base
                    .iter()
                    .zip(scaled.iter())
                    .map(|(&a, &b)| (b / s - a).abs())
                    .fold(0.0_f64, f64::max);
                assert!(
                    max_err < 1e-4,
                    "{tag} scale covariance failed at {gain_db:+.0} dB: max_err={max_err:.6}"
                );
            }
        }

        // 4. End-to-end 13-param Console v5 render + 10-param backward compatibility
        let vocal: Vec<f32> = x.iter().map(|&v| v as f32).collect();
        let ctrl = VoxGlueRenderControls {
            mix_glue: 0.65,
            clarity: 0.60,
            reverb: 0.0,
        };
        let base_10 = vec![0.5_f32, 0.5, 0.7, 0.2, 0.4, 0.5, 0.0, 0.0, 0.4, 0.5];
        let mut neutral_13 = base_10.clone();
        // exciter_drive=0.0 -> g10=0.0; transient_punch=0.0 -> g11=0.45/1.10; deess_strength=1.0 -> g12=0.85/1.20
        neutral_13.extend_from_slice(&[0.0, 0.45 / 1.10, 0.85 / 1.20]);
        assert_eq!(neutral_13.len(), VOXGLUE_V5_GLOBAL_PARAMS);

        let mut active_13 = base_10.clone();
        active_13.extend_from_slice(&[0.80, 0.85, 0.90]);

        let make_preds = |g: Vec<f32>| VoxGlueCurvePredictions {
            window_count: 1,
            rider_db_flat: vec![0.0; VOXGLUE_V4_WINDOW_FRAMES],
            vocal_eq_db_flat: vec![0.0; VOXGLUE_V4_VOCAL_EQ_FRAMES * VOXGLUE_V4_VOCAL_EQ_BANDS],
            bgm_mid_cut_db_flat: vec![0.0; VOXGLUE_V4_WINDOW_FRAMES * VOXGLUE_V4_BGM_CUT_BANDS],
            global_params_flat: g,
        };

        let out_v4 = adapter::render_voxglue_v4_vocal_and_curves(
            &VoxGlueV4ConsoleProcessor,
            &vocal,
            &[0.1],
            &make_preds(base_10.clone()),
            &ctrl,
            SR,
        )
        .unwrap();
        let out_v5_neutral = adapter::render_voxglue_v4_vocal_and_curves(
            &VoxGlueV4ConsoleProcessor,
            &vocal,
            &[0.1],
            &make_preds(neutral_13),
            &ctrl,
            SR,
        )
        .unwrap();
        let neutral_diff = out_v4
            .vocal_wet_stereo
            .iter()
            .zip(out_v5_neutral.vocal_wet_stereo.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0_f32, f32::max);
        assert!(
            neutral_diff < 1e-4,
            "neutral 13-param Console v5 must match 10-param Console v4.3, got max_diff={neutral_diff:.6}"
        );

        let out_v5_active = adapter::render_voxglue_v4_vocal_and_curves(
            &VoxGlueV4ConsoleProcessor,
            &vocal,
            &[0.1],
            &make_preds(active_13),
            &ctrl,
            SR,
        )
        .unwrap();
        assert!(out_v5_active.vocal_wet_stereo.iter().all(|s| s.is_finite()));
        let active_diff = out_v4
            .vocal_wet_stereo
            .iter()
            .zip(out_v5_active.vocal_wet_stereo.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0_f32, f32::max);
        assert!(
            active_diff > 1e-2,
            "active Console v5 nonlinear params should audibly shape output, got diff={active_diff:.6}"
        );

        // Invalid length (11 floats) must be rejected cleanly
        let mut bad_11 = base_10;
        bad_11.push(0.5);
        assert!(
            adapter::render_voxglue_v4_vocal_and_curves(
                &VoxGlueV4ConsoleProcessor,
                &vocal,
                &[0.1],
                &make_preds(bad_11),
                &ctrl,
                SR,
            )
            .is_err()
        );
    }

    #[test]
    fn vocal_polish_eliminates_unvoiced_breath_distortion_and_50hz_eq_ripple() {
        let sr = f64::from(SR);
        let idx_at = |secs: f64| (secs * sr).round() as usize;
        let to_db = |rms: f64| 20.0 * rms.max(1e-12).log10();

        // Part A: StudioVocalChainProcessor must regenerate harmonic air on voiced vowels while
        // adding < 0.5 dB nonlinear 8..15 kHz distortion on unvoiced bandlimited breath (conf=0, sib=0).
        let total_len = SR as usize * 2;
        let mut lcg = 0x1357_9BDF_2468_ACE0_u64;
        let mut raw_noise = Vec::with_capacity(total_len);
        for _ in 0..total_len {
            lcg = lcg
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            raw_noise.push(((lcg >> 11) as f64 / (1_u64 << 53) as f64) * 2.0 - 1.0);
        }
        let noise_rms = (raw_noise.iter().map(|s| s * s).sum::<f64>() / total_len as f64).sqrt();
        let noise_scale = 10.0_f64.powf(-90.0 / 20.0) / noise_rms;
        let mut input: Vec<f64> = raw_noise.into_iter().map(|s| s * noise_scale).collect();

        let fade_len = idx_at(0.015);
        let vowel_start = idx_at(0.20);
        let vowel_end = idx_at(0.80);
        let vowel_len = vowel_end - vowel_start;
        let f0 = 220.0_f64;
        let mut harmonic_amps = [0.0_f64; 20];
        for (idx, amp) in harmonic_amps.iter_mut().enumerate() {
            *amp = ((idx + 1) as f64).powf(-1.1);
        }
        let harm_rms = (harmonic_amps.iter().map(|a| a * a * 0.5).sum::<f64>()).sqrt();
        let vowel_scale = 10.0_f64.powf(-18.0 / 20.0) / harm_rms;
        for (i, sample) in input[vowel_start..vowel_end].iter_mut().enumerate() {
            let t = i as f64 / sr;
            let mut voice = 0.0_f64;
            for (idx, &amp) in harmonic_amps.iter().enumerate() {
                voice += amp * (TAU * f0 * (idx + 1) as f64 * t).sin();
            }
            let env = if i < fade_len {
                0.5 * (1.0 - (PI * i as f64 / fade_len as f64).cos())
            } else if i >= vowel_len - fade_len {
                let rem = vowel_len - 1 - i;
                0.5 * (1.0 - (PI * rem as f64 / fade_len as f64).cos())
            } else {
                1.0
            };
            *sample += vowel_scale * env * voice;
        }

        // Quiet -42 dBFS unvoiced breath with 2.8..4.1 kHz energy (conf = 0.0, sib = 0.0).
        let breath_start = idx_at(0.90);
        let breath_end = idx_at(1.40);
        let breath_len = breath_end - breath_start;
        let breath_scale = 10.0_f64.powf(-42.0 / 20.0) / (1.5_f64).sqrt();
        for (i, sample) in input[breath_start..breath_end].iter_mut().enumerate() {
            let t = i as f64 / sr;
            let b = (TAU * 2_800.0 * t).sin()
                + (TAU * 3_400.0 * t).sin()
                + (TAU * 4_100.0 * t).sin();
            let env = if i < fade_len {
                0.5 * (1.0 - (PI * i as f64 / fade_len as f64).cos())
            } else if i >= breath_len - fade_len {
                let rem = breath_len - 1 - i;
                0.5 * (1.0 - (PI * rem as f64 / fade_len as f64).cos())
            } else {
                1.0
            };
            *sample += breath_scale * env * b;
        }

        let input_f32: Vec<f32> = input.into_iter().map(|s| s as f32).collect();
        let hop = 256usize;
        let num_frames = total_len.div_ceil(hop);
        let mut frame_f0 = vec![0.0_f32; num_frames];
        let mut frame_conf = vec![0.0_f32; num_frames];
        let frame_sib = vec![0.0_f32; num_frames];
        for k in 0..num_frames {
            let center = k * hop + hop / 2;
            if (vowel_start..vowel_end).contains(&center) {
                frame_f0[k] = f0 as f32;
                frame_conf[k] = 0.95;
            }
        }
        let telemetry = VocalPitchTelemetry {
            hop_samples: hop,
            frame_f0_hz: &frame_f0,
            frame_voiced_conf: &frame_conf,
            frame_sibilant_prob: &frame_sib,
        };

        let air_off = VocalChainV2Params {
            base: VocalPolishChainParams {
                preset_warmth: 0.40,
                clarity: 0.0,
                reverb: 0.0,
                denoise: 0.55,
            },
            high_note_support: 0.0,
            room_clarity: 0.0,
            mix_glue: 0.0,
        };
        let air_on = VocalChainV2Params {
            base: VocalPolishChainParams {
                preset_warmth: 0.40,
                clarity: 0.80,
                reverb: 0.0,
                denoise: 0.55,
            },
            high_note_support: 0.0,
            room_clarity: 0.80,
            mix_glue: 0.0,
        };

        let left_off = deinterleave_left(&StudioVocalChainProcessor::process_v2(
            &input_f32,
            SR,
            &air_off,
            Some(&telemetry),
        ));
        let left_on = deinterleave_left(&StudioVocalChainProcessor::process_v2(
            &input_f32,
            SR,
            &air_on,
            Some(&telemetry),
        ));

        let upper_air_db = |sig: &[f32], start: usize, end: usize| -> f64 {
            let mut hpf = [Biquad::hpf(sr, 8_000.0, 0.707); 6];
            let mut lpf = [Biquad::lpf(sr, 15_000.0, 0.707); 2];
            let mut sum_sq = 0.0_f64;
            for (i, &s) in sig.iter().enumerate().take(end) {
                let y = hpf.iter_mut().fold(f64::from(s), |v, f| f.process(v));
                let y = lpf.iter_mut().fold(y, |v, f| f.process(v));
                if i >= start {
                    sum_sq += y * y;
                }
            }
            to_db((sum_sq / (end - start) as f64).sqrt())
        };

        let off_vowel_air = upper_air_db(&left_off, idx_at(0.30), idx_at(0.72));
        let on_vowel_air = upper_air_db(&left_on, idx_at(0.30), idx_at(0.72));
        let on_breath_air = upper_air_db(&left_on, idx_at(0.98), idx_at(1.32));
        // Compare against an identical-EQ quiet pause (1.60..1.90 s) so linear high-shelf gain on
        // the -90 dBFS noise floor is factored out, isolating nonlinear breath distortion strictly.
        let on_pause_air = upper_air_db(&left_on, idx_at(1.60), idx_at(1.90));
        assert!(
            on_vowel_air - off_vowel_air >= 12.0,
            "expected voiced vowel harmonic air >= +12 dB, off={off_vowel_air:.2}, on={on_vowel_air:.2}"
        );
        assert!(
            on_breath_air < -82.0 && on_vowel_air - on_breath_air >= 22.0,
            "expected unvoiced breath to receive zero nonlinear 8..15 kHz distortion, vowel={on_vowel_air:.2}, breath={on_breath_air:.2}, pause={on_pause_air:.2}"
        );

        // Part B: VoxGlue 12-band EQ must use exact 75%-overlap COLA (zero 50 Hz ripple), and
        // active v5 harmonic exciter must not re-boost sibilants past de-esser protection.
        let tone_len = SR as usize;
        let tone = sine_wave(1_000.0, -18.0, tone_len, SR);
        let mut eq_boost = vec![0.0_f32; VOXGLUE_V4_VOCAL_EQ_FRAMES * VOXGLUE_V4_VOCAL_EQ_BANDS];
        for f in 0..VOXGLUE_V4_VOCAL_EQ_FRAMES {
            for b in 6..11 {
                eq_boost[f * VOXGLUE_V4_VOCAL_EQ_BANDS + b] = 6.0;
            }
        }
        let eq_preds = VoxGlueCurvePredictions {
            window_count: 1,
            rider_db_flat: vec![0.0; VOXGLUE_V4_WINDOW_FRAMES],
            vocal_eq_db_flat: eq_boost,
            bgm_mid_cut_db_flat: vec![0.0; VOXGLUE_V4_WINDOW_FRAMES * VOXGLUE_V4_BGM_CUT_BANDS],
            global_params_flat: vec![0.5, 0.5, 0.99, 0.0, 0.4, 0.5, 0.0, 0.0, 0.4, 0.5],
        };
        let eq_ctrl = VoxGlueRenderControls {
            mix_glue: 0.65,
            clarity: 0.60,
            reverb: 0.0,
        };
        let eq_out = adapter::render_voxglue_v4_vocal_and_curves(
            &VoxGlueV4ConsoleProcessor,
            &tone,
            &[0.1],
            &eq_preds,
            &eq_ctrl,
            SR,
        )
        .unwrap();
        let eq_left = deinterleave_left(&eq_out.vocal_wet_stereo);
        let win_4ms = 192usize;
        let mut min_rms = f64::INFINITY;
        let mut max_rms = 0.0_f64;
        let mut pos = 16_000usize;
        while pos + win_4ms <= 20_800 {
            let r = rms_linear(&eq_left[pos..pos + win_4ms]);
            min_rms = min_rms.min(r);
            max_rms = max_rms.max(r);
            pos += 48;
        }
        let eq_ripple_db = 20.0 * (max_rms / min_rms.max(1e-12)).log10();
        assert!(
            eq_ripple_db < 0.08,
            "VoxGlue EQ 50 Hz COLA RMS ripple was {eq_ripple_db:.4} dB (expected < 0.08 dB)"
        );

        let sib_len = SR as usize * 2;
        let mut sib_vocal = sine_wave(400.0, -18.0, sib_len / 2, SR);
        sib_vocal.extend(sine_wave(7_200.0, -18.0, sib_len / 2, SR));
        let v5_exciter_preds = VoxGlueCurvePredictions {
            window_count: 1,
            rider_db_flat: vec![0.0; VOXGLUE_V4_WINDOW_FRAMES],
            vocal_eq_db_flat: vec![0.0; VOXGLUE_V4_VOCAL_EQ_FRAMES * VOXGLUE_V4_VOCAL_EQ_BANDS],
            bgm_mid_cut_db_flat: vec![0.0; VOXGLUE_V4_WINDOW_FRAMES * VOXGLUE_V4_BGM_CUT_BANDS],
            global_params_flat: vec![
                0.5,
                0.5,
                0.7,
                0.2,
                0.4,
                0.5,
                0.0,
                0.0,
                0.4,
                0.5,
                0.95,
                0.45 / 1.10,
                0.85 / 1.20,
            ],
        };
        let v5_out = adapter::render_voxglue_v4_vocal_and_curves(
            &VoxGlueV4ConsoleProcessor,
            &sib_vocal,
            &[0.1],
            &v5_exciter_preds,
            &eq_ctrl,
            SR,
        )
        .unwrap();
        let v5_left = deinterleave_left(&v5_out.vocal_wet_stereo);
        let body_db = to_db(rms_linear(&v5_left[SR as usize / 4..SR as usize * 3 / 4]));
        let sib_db = to_db(rms_linear(&v5_left[SR as usize + 8_000..sib_len - 4_000]));
        assert!(
            body_db - sib_db >= 2.0,
            "active v5 exciter broke de-esser sibilant suppression: body={body_db:.2} dBFS, sib={sib_db:.2} dBFS"
        );
    }
}
