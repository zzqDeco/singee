//! Offline mono-to-stereo studio vocal polish chain with phrase-aware VAD and reverb-send gating.

use std::f64::consts::TAU;

use crate::domain::{
    AccompanimentGlueContext, AccompanimentPocketCarverPort, MixError, VocalChainV2Params,
    VocalPitchTelemetry, VocalPolishChainParams, VocalPolishPort, VocalPolishV2Port,
    compute_active_rms,
};
use crate::infra::biquad::Biquad;
use singee_core_shared::limits::{EXPORT_LIMITER_LINEAR, soft_limit_export};

const REFERENCE_SAMPLE_RATE_HZ: f64 = 48_000.0;
const MAX_DELAY_SCALE: f64 = 16.0;
const BLOCK_MS: f64 = 20.0;

// Stage 1: downward noise-floor expander.
const EXPANDER_FLOOR_PERCENTILE: f64 = 0.15;
const EXPANDER_FLOOR_MULTIPLIER: f64 = 1.8;
const EXPANDER_ACTIVE_CAP_RATIO: f64 = 0.25;
const EXPANDER_MIN_THRESH: f64 = 1e-5;
const EXPANDER_BYPASS_ACTIVE_RMS: f64 = 1e-4;
const EXPANDER_DETECTOR_ATTACK_MS: f64 = 5.0;
const EXPANDER_DETECTOR_RELEASE_MS: f64 = 20.0;
const EXPANDER_GAIN_ATTACK_MS: f64 = 5.0;
const EXPANDER_GAIN_RELEASE_MS: f64 = 80.0;
const EXPANDER_RATIO: f64 = 3.0;
const EXPANDER_KNEE_DB: f64 = 6.0;
const EXPANDER_MAX_REDUCTION_DB: f64 = 10.0;
const EXPANDER_VOICED_RELAX_LO: f64 = 0.45;
const EXPANDER_VOICED_RELAX_HI: f64 = 0.55;

// Stage 1.5: F0-coupled vocal rider and high-note power support.
const RIDER_MIN_SUPPORT: f64 = 1e-3;
const RIDER_MIN_VOICED_FRAMES: usize = 6;
const RIDER_VOICED_CONF_MIN: f64 = 0.50;
const RIDER_VGATE_FLOOR: f64 = 0.45;
const RIDER_VGATE_SPAN: f64 = 0.25;
const RIDER_VGATE_ACTIVE_MIN: f64 = 0.01;
const RIDER_FRAME_RMS_RATIO_MIN: f64 = 0.08;
const RIDER_MAX_DEFICIT_DB: f64 = 16.0;
const RIDER_REG_MIN_SPAN_SEMITONES: f64 = 2.5;
const RIDER_ATTACK_MS: f64 = 65.0;
const RIDER_RELEASE_MS: f64 = 200.0;

// Stage 1.8: pitch-tracked 2x-oversampled tube chest harmonic synthesis.
const TUBE_BODY_HPF_HZ: f64 = 140.0;
const TUBE_BODY_LPF_HZ: f64 = 1_600.0;
const TUBE_HARM_HPF_HZ: f64 = 180.0;
const TUBE_HARM_LPF_HZ: f64 = 3_200.0;
const TUBE_ENV_ATTACK_MS: f64 = 20.0;
const TUBE_ENV_RELEASE_MS: f64 = 50.0;
const TUBE_DRIVE_SMOOTH_MS: f64 = 15.0;
const TUBE_NORM_FLOOR: f64 = 1e-4;
const TUBE_NORM_CLAMP: f64 = 2.5;
const TUBE_BLEND_GAIN: f64 = 0.26;

// Stage 2.5: 7-15 kHz voiced harmonic air bandwidth extension.
const AIR_MIN_SAMPLE_RATE_HZ: f64 = 24_000.0;
const AIR_ACTIVE_PARAM_THRESH: f64 = 0.10;
const AIR_MEAS_MID_HPF_HZ: f64 = 2_200.0;
const AIR_MEAS_MID_LPF_HZ: f64 = 5_500.0;
const AIR_MEAS_HI_HPF_HZ: f64 = 7_500.0;
const AIR_MEAS_HI_LPF_HZ: f64 = 14_000.0;
const AIR_SEED_HPF_HZ: f64 = 2_600.0;
const AIR_SEED_LPF_HZ: f64 = 5_600.0;
const AIR_OUT_HPF_HZ: f64 = 7_200.0;
const AIR_OUT_LPF_HZ: f64 = 15_000.0;
const AIR_ENV_ATTACK_MS: f64 = 15.0;
const AIR_ENV_RELEASE_MS: f64 = 45.0;
const AIR_GATE_SMOOTH_MS: f64 = 10.0;
const AIR_NORM_FLOOR: f64 = 1e-4;
const AIR_NORM_CLAMP: f64 = 2.5;
const AIR_BLEND_SCALE: f64 = 0.68;

// Stage 2: active spectral-tilt measurement and adaptive 6-band studio vocal EQ.
const TILT_MIN_SAMPLE_RATE_HZ: f64 = 16_000.0;
const TILT_LOW_MID_HZ: f64 = 280.0;
const TILT_LOW_MID_Q: f64 = 0.75;
const TILT_MID_HZ: f64 = 1_550.0;
const TILT_MID_Q: f64 = 1.60;
const TILT_PRES_HZ: f64 = 3_600.0;
const TILT_MAX_NYQUIST_RATIO: f64 = 0.42;
const TILT_PRES_Q: f64 = 0.70;
const TILT_ACTIVE_BLOCK_RATIO: f64 = 0.35;
const TILT_MIN_LOW_MID_ENERGY: f64 = 1e-14;
const TILT_MIN_MID_TO_LOW_MID_RATIO: f64 = 0.0015;
const TILT_PRES_ENERGY_FLOOR: f64 = 1e-18;
const TILT_NOMINAL_VOCAL_DB: f64 = 14.0;
const TILT_MAX_DEFICIT_DB: f64 = 24.0;
const TILT_NORM_DIVISOR_DB: f64 = 22.0;

// Stage 3: click-free split-band dynamic de-esser.
const DEESS_SIDECHAIN_HZ: f64 = 6_800.0;
const DEESS_SIDECHAIN_Q: f64 = 1.6;
const DEESS_SUBTRACT_HZ: f64 = 7_000.0;
const DEESS_SUBTRACT_Q: f64 = 1.8;
const DEESS_RATIO_THRESH: f64 = 0.32;
const DEESS_MIN_SC_ENV: f64 = 1e-4;
const DEESS_MAX_DIP_DB: f64 = 6.0;
const DEESS_RATIO: f64 = 3.0;
const DEESS_ATTACK_MS: f64 = 1.5;
const DEESS_RELEASE_MS: f64 = 25.0;

// Stage 3b: phrase-aware dual-band VAD gate (10 ms analysis frames).
const VAD_FRAME_MS: f64 = 10.0;
const VAD_FILTER_Q: f64 = 0.707;
const VAD_CORE_HPF_HZ: f64 = 120.0;
const VAD_CORE_LPF_HZ: f64 = 4_200.0;
const VAD_HF_HPF_HZ: f64 = 3_800.0;
const VAD_FLOOR_PERCENTILE: f64 = 0.20;
const VAD_ACTIVE_PERCENTILE: f64 = 0.85;
const VAD_NOISE_CAP_RATIO: f64 = 0.08;
const VAD_CORE_FLOOR_MULT: f64 = 3.0;
const VAD_CORE_ACTIVE_RATIO: f64 = 0.075;
const VAD_HF_FLOOR_MULT: f64 = 3.8;
const VAD_HF_ACTIVE_RATIO: f64 = 0.055;
const VAD_MIN_THRESH: f64 = 1e-5;
const VAD_HF_LINK_FRAMES: usize = 16;
const VAD_MIN_RUN_FRAMES: usize = 3;
const VAD_ISOLATION_FRAMES: usize = 8;
const VAD_FLOOR_BASE_DB: f64 = 16.0;
const VAD_V2_FLOOR_BASE_DB: f64 = 24.0;
const VAD_V2_VOICED_CONF_MIN: f64 = 0.55;
const VAD_FLOOR_RANGE_DB: f64 = 24.0;
const VAD_LOOKAHEAD_FRAMES: usize = 14;
const VAD_TAIL_HOLD_FRAMES: usize = 26;
const VAD_ATTACK_FRAMES: usize = 5;
const VAD_RELEASE_FRAMES: usize = 18;
const VAD_SMOOTH_MS: f64 = 8.0;

// Stage 4: optical soft-knee compressor + active-voiced RMS level matching.
const COMP_RATIO: f64 = 3.2;
const COMP_KNEE_DB: f64 = 6.0;
const COMP_THRESH_OFFSET_DB: f64 = 6.0;
const COMP_ATTACK_MS: f64 = 12.0;
const COMP_RELEASE_MS: f64 = 110.0;
const COMP_TARGET_MAKEUP_BOOST_DB: f64 = 1.2;
const COMP_MIN_MAKEUP: f64 = 0.25;
const COMP_MAX_MAKEUP: f64 = 4.0;
const PEAK_CATCH_ATTACK_MS: f64 = 2.0;
const PEAK_CATCH_RELEASE_MS: f64 = 35.0;
const PEAK_CATCH_RATIO: f64 = 4.0;
const PEAK_CATCH_THRESH_OFFSET_DB: f64 = 5.0;
const PEAK_CATCH_KNEE_DB: f64 = 2.0;

// Stage 5: stereo 4x4 Hadamard FDN plate reverb (48 kHz reference delays).
const REVERB_PREDELAY_SAMPLES_48K: usize = 1_344;
const REVERB_HPF_HZ: f64 = 220.0;
const REVERB_TANK_DELAYS_48K: [usize; 4] = [1_499, 1_877, 2_239, 2_683];
const REVERB_DAMP_LPF_HZ: f64 = 5_800.0;
const REVERB_RT60_SECS: f64 = 1.45;
const REVERB_WET_GAIN_SCALE: f64 = 0.34;
const REVERB_WET_GAIN_EXPONENT: f64 = 0.85;
const REVERB_TAP_NORM: f64 = 0.707;
const DENORMAL_FLOOR: f64 = 1e-30;
const ENV_DB_FLOOR: f64 = 1e-12;

// Stage 5b: accompaniment-aware organic glue constants (spectral tilt, macro rider, ER + ducking, Mid carving).
const GLUE_EPS: f64 = 1e-4;
const BGM_MACRO_WIN_MS: f64 = 400.0;
const BGM_MACRO_HOP_MS: f64 = 200.0;
const BGM_MACRO_GATE_DB: f64 = -26.0;
const BGM_MACRO_MIN_GATE: f64 = 1e-4;
const BGM_MACRO_ATTACK_MS: f64 = 220.0;
const BGM_MACRO_RELEASE_MS: f64 = 380.0;
const ER_HPF_HZ: f64 = 240.0;
const ER_TAPS_L_48K: [(usize, f64); 4] = [(547, 0.42), (887, -0.31), (1_327, 0.24), (1_787, 0.17)];
const ER_TAPS_R_48K: [(usize, f64); 4] = [(613, 0.40), (977, 0.30), (1_439, -0.23), (1_871, 0.16)];
const ER_GAIN_SCALE: f64 = 0.13;
const REVERB_DUCK_ATTACK_MS: f64 = 12.0;
const REVERB_DUCK_RELEASE_MS: f64 = 185.0;
const REVERB_DUCK_MAX_DB: f64 = 4.2;
const POCKET_VOCAL_PRES_HZ: f64 = 1_850.0;
const POCKET_VOCAL_PRES_Q: f64 = 0.70;
const POCKET_BGM_MID_HZ: f64 = 1_950.0;
const POCKET_BGM_MID_Q: f64 = 0.75;
const POCKET_SC_ATTACK_MS: f64 = 8.0;
const POCKET_SC_RELEASE_MS: f64 = 95.0;
const POCKET_CUT_SMOOTH_MS: f64 = 6.0;
const POCKET_MAX_CUT_DB: f64 = 2.8;
const POCKET_MIN_VOCAL_REF: f64 = 0.015;

/// Pure-Rust studio vocal polish chain: expander, adaptive 6-band studio EQ,
/// split-band de-esser, phrase-aware VAD gate, optical compressor with active-RMS
/// matching, gated-send 4x4 Hadamard FDN plate reverb, and export limiter.
#[derive(Debug, Default, Clone, Copy)]
pub struct StudioVocalChainProcessor;

impl StudioVocalChainProcessor {
    /// Processes mono PCM into interleaved stereo PCM of exact length `input.len() * 2`.
    ///
    /// Returns an empty vector when `input` is empty. Non-finite samples are sanitized to `0.0`
    /// and every output sample is passed through [`soft_limit_export`]. If `sample_rate_hz` is
    /// `0`, returns sanitized, limited dual-mono samples without panicking (call via
    /// [`VocalPolishPort`] to receive `Err(MixError::InvalidSampleRate)`).
    pub fn process_mono_to_stereo(
        input: &[f32],
        sample_rate_hz: u32,
        params: &VocalPolishChainParams,
    ) -> Vec<f32> {
        if input.is_empty() {
            return Vec::new();
        }
        if sample_rate_hz == 0 {
            let mut out = Vec::with_capacity(input.len() * 2);
            for &sample in input {
                let limited = soft_limit_export(if sample.is_finite() { sample } else { 0.0 });
                out.push(limited);
                out.push(limited);
            }
            return out;
        }

        let params = params.clamped();
        let sr = f64::from(sample_rate_hz);
        let clean: Vec<f32> = input
            .iter()
            .map(|&sample| if sample.is_finite() { sample } else { 0.0 })
            .collect();
        let input_active_rms = compute_active_rms(&clean, sample_rate_hz);

        let mut buf: Vec<f64> = clean.into_iter().map(f64::from).collect();

        apply_downward_expander(
            &mut buf,
            sr,
            input_active_rms,
            f64::from(params.denoise),
            None,
        );
        let tilt_deficit_db =
            measure_active_tilt_deficit_db(&buf, sr, input_active_rms, TILT_NOMINAL_VOCAL_DB);
        apply_five_band_eq(
            &mut buf,
            sr,
            f64::from(params.preset_warmth),
            f64::from(params.clarity),
            tilt_deficit_db,
        );
        apply_deesser(&mut buf, sr);
        let vad_gain = compute_phrase_vad_envelope_ex(
            &buf,
            sr,
            input_active_rms,
            f64::from(params.denoise),
            VAD_FLOOR_BASE_DB,
            None,
        );
        let post_comp_rms = apply_optical_compressor(&mut buf, sample_rate_hz, input_active_rms);
        render_glued_space_and_limit(
            &buf,
            &vad_gain,
            sr,
            f64::from(params.reverb),
            0.0,
            REVERB_DAMP_LPF_HZ,
            post_comp_rms,
        )
    }

    /// Processes mono PCM into interleaved stereo PCM using the v2 vocal chain.
    pub fn process_v2(
        input: &[f32],
        sample_rate_hz: u32,
        params: &VocalChainV2Params,
        telemetry: Option<&VocalPitchTelemetry<'_>>,
    ) -> Vec<f32> {
        Self::process_glued(input, sample_rate_hz, params, telemetry, None)
    }

    /// Processes mono PCM into interleaved stereo PCM using the accompaniment-aware organic glue
    /// v2 vocal chain: voiced-protected expander, F0-coupled high-note vocal rider, tube chest
    /// harmonics, BGM-matched adaptive tilt EQ & harmonic air, de-esser, phrase-aware VAD gate,
    /// optical compressor + peak catcher, BGM-coupled macro vocal rider, 8-tap stereo early
    /// reflections, and vocal-ducked track-damped Hadamard plate reverb.
    pub fn process_glued(
        input: &[f32],
        sample_rate_hz: u32,
        params: &VocalChainV2Params,
        telemetry: Option<&VocalPitchTelemetry<'_>>,
        bgm_context: Option<&AccompanimentGlueContext<'_>>,
    ) -> Vec<f32> {
        if input.is_empty() {
            return Vec::new();
        }
        if sample_rate_hz == 0 {
            let mut out = Vec::with_capacity(input.len() * 2);
            for &sample in input {
                let limited = soft_limit_export(if sample.is_finite() { sample } else { 0.0 });
                out.push(limited);
                out.push(limited);
            }
            return out;
        }

        let params = params.clamped();
        let sr = f64::from(sample_rate_hz);
        let mix_glue = f64::from(params.mix_glue);
        let clean: Vec<f32> = input
            .iter()
            .map(|&sample| if sample.is_finite() { sample } else { 0.0 })
            .collect();
        let input_active_rms = compute_active_rms(&clean, sample_rate_hz);

        let aligned_bgm = bgm_context
            .filter(|ctx| {
                !ctx.aligned_bgm_mono.is_empty()
                    && ctx.bgm_sample_rate_hz == sample_rate_hz
                    && mix_glue > GLUE_EPS
            })
            .map(|ctx| ctx.aligned_bgm_mono);

        let bgm_profile = aligned_bgm
            .and_then(|bgm| measure_bgm_spectral_profile(bgm, sample_rate_hz, mix_glue))
            .unwrap_or_default();

        let mut buf: Vec<f64> = clean.into_iter().map(f64::from).collect();

        // Stage 1: Downward expander (relaxed on high-confidence voiced frames).
        apply_downward_expander(
            &mut buf,
            sr,
            input_active_rms,
            f64::from(params.base.denoise),
            telemetry,
        );

        // Stages 1.5 & 1.8: F0-coupled vocal rider + tube chest harmonic synthesis.
        let high_note_support = f64::from(params.high_note_support);
        if let Some(analysis) = (high_note_support > RIDER_MIN_SUPPORT)
            .then(|| analyze_pitch_telemetry(&buf, telemetry))
            .flatten()
        {
            apply_vocal_rider_high_note_support(&mut buf, sr, &analysis, high_note_support);
            apply_tube_chest_harmonics(&mut buf, sr, &analysis, high_note_support);
        }

        // Stage 2: BGM-matched adaptive 6-band studio tilt EQ.
        let tilt_deficit_db = measure_active_tilt_deficit_db(
            &buf,
            sr,
            input_active_rms,
            bgm_profile.nominal_vocal_tilt_db,
        );
        apply_five_band_eq(
            &mut buf,
            sr,
            f64::from(params.base.preset_warmth),
            f64::from(params.base.clarity),
            tilt_deficit_db,
        );

        // Stage 2.5: 7-15.5 kHz voiced harmonic air bandwidth extension (BGM warmth-scaled).
        apply_harmonic_air_extension(
            &mut buf,
            sr,
            input_active_rms,
            f64::from(params.base.clarity),
            f64::from(params.room_clarity),
            bgm_profile.air_ceiling_scale,
            telemetry,
        );

        // Stage 3 & 3b: De-esser + phrase-aware dual-band VAD gate.
        apply_deesser(&mut buf, sr);
        let vad_gain = compute_phrase_vad_envelope_ex(
            &buf,
            sr,
            input_active_rms,
            f64::from(params.base.denoise),
            VAD_V2_FLOOR_BASE_DB,
            telemetry,
        );

        // Stage 4: Optical compressor + gentle fast peak-catcher.
        let post_comp_rms = apply_optical_compressor(&mut buf, sample_rate_hz, input_active_rms);
        apply_peak_catcher(&mut buf, sr, post_comp_rms);

        // Stage 4.5: BGM-coupled macro vocal rider (tucks in quiet verses, lifts in loud choruses).
        if let Some(bgm) = aligned_bgm {
            apply_bgm_macro_vocal_rider(&mut buf, &vad_gain, sr, bgm, mix_glue);
        }

        // Stage 5: 8-tap stereo early reflections + vocal-ducked track-damped Hadamard plate reverb.
        render_glued_space_and_limit(
            &buf,
            &vad_gain,
            sr,
            f64::from(params.base.reverb),
            mix_glue,
            bgm_profile.reverb_damp_hz,
            post_comp_rms,
        )
    }

    /// Dynamically carves a transparent Mid-channel vocal pocket (`900 Hz - 3.6 kHz`) in
    /// interleaved stereo accompaniment PCM while leaving the stereo Side channel intact.
    pub fn carve_mid_pocket_stereo_pcm(
        bgm_interleaved_stereo: &[f32],
        vocal_mid: &[f32],
        sample_rate_hz: u32,
        alignment_offset_frames: i64,
        mix_glue: f32,
    ) -> Vec<f32> {
        let glue = if mix_glue.is_finite() {
            f64::from(mix_glue.clamp(0.0, 1.0))
        } else {
            0.0
        };
        if bgm_interleaved_stereo.is_empty()
            || sample_rate_hz == 0
            || !bgm_interleaved_stereo.len().is_multiple_of(2)
            || glue <= GLUE_EPS
            || vocal_mid.is_empty()
        {
            return bgm_interleaved_stereo
                .iter()
                .map(|&s| if s.is_finite() { s } else { 0.0 })
                .collect();
        }

        let sr = f64::from(sample_rate_hz);
        let vocal_pres_ref = measure_vocal_presence_ref(vocal_mid, sr);
        let mut vocal_pres_bp = Biquad::bandpass(sr, POCKET_VOCAL_PRES_HZ, POCKET_VOCAL_PRES_Q);
        let mut bgm_mid_bp = Biquad::bandpass(sr, POCKET_BGM_MID_HZ, POCKET_BGM_MID_Q);

        let sc_att = smoothing_coeff(POCKET_SC_ATTACK_MS * 0.5, sr);
        let sc_rel = smoothing_coeff(POCKET_SC_RELEASE_MS * 0.5, sr);
        let cut_smooth = smoothing_coeff(POCKET_CUT_SMOOTH_MS, sr);

        let num_bgm_frames = bgm_interleaved_stereo.len() / 2;
        let vocal_len = vocal_mid.len() as i64;
        let mut out = Vec::with_capacity(bgm_interleaved_stereo.len());
        let mut env_sq = 0.0_f64;
        let mut cut_weight = 0.0_f64;

        for frame_idx in 0..num_bgm_frames {
            let raw_l = bgm_interleaved_stereo[frame_idx * 2];
            let raw_r = bgm_interleaved_stereo[frame_idx * 2 + 1];
            let l = f64::from(if raw_l.is_finite() { raw_l } else { 0.0 });
            let r = f64::from(if raw_r.is_finite() { raw_r } else { 0.0 });

            let v_idx = frame_idx as i64 - alignment_offset_frames;
            let v_sample = if v_idx >= 0 && v_idx < vocal_len {
                let s = vocal_mid[v_idx as usize];
                f64::from(if s.is_finite() { s } else { 0.0 })
            } else {
                0.0
            };

            let v_pres = vocal_pres_bp.process(v_sample);
            let v_sq = v_pres * v_pres;
            let sc_c = if v_sq > env_sq { sc_att } else { sc_rel };
            env_sq = sc_c * env_sq + (1.0 - sc_c) * v_sq;
            let v_env = env_sq.sqrt();
            let act = if v_env < 1e-5 {
                0.0
            } else {
                let ratio = v_env / vocal_pres_ref;
                (ratio / (0.65 + ratio)).clamp(0.0, 1.0)
            };
            let cut_db = POCKET_MAX_CUT_DB * glue * act;
            let target_weight = 1.0 - 10.0_f64.powf(-cut_db / 20.0);
            cut_weight = cut_smooth * cut_weight + (1.0 - cut_smooth) * target_weight;
            if cut_weight < 1e-7 {
                cut_weight = 0.0;
            }

            let mid = 0.5 * (l + r);
            let side = 0.5 * (l - r);
            let mid_band = bgm_mid_bp.process(mid);
            if cut_weight == 0.0 {
                out.push(f64_to_finite_f32(l));
                out.push(f64_to_finite_f32(r));
            } else {
                let mid_carved = mid - cut_weight * mid_band;
                let out_l = f64_to_finite_f32(mid_carved + side);
                let out_r = f64_to_finite_f32(mid_carved - side);
                out.push(if out_l.abs() > EXPORT_LIMITER_LINEAR {
                    soft_limit_export(out_l)
                } else {
                    out_l
                });
                out.push(if out_r.abs() > EXPORT_LIMITER_LINEAR {
                    soft_limit_export(out_r)
                } else {
                    out_r
                });
            }
        }

        out
    }
}

impl VocalPolishPort for StudioVocalChainProcessor {
    fn process_mono_to_stereo(
        &self,
        input: &[f32],
        sample_rate_hz: u32,
        params: &VocalPolishChainParams,
    ) -> Result<Vec<f32>, MixError> {
        if sample_rate_hz == 0 {
            return Err(MixError::InvalidSampleRate);
        }
        Ok(Self::process_mono_to_stereo(input, sample_rate_hz, params))
    }
}

impl VocalPolishV2Port for StudioVocalChainProcessor {
    fn process_mono_to_stereo_v2(
        &self,
        input: &[f32],
        sample_rate_hz: u32,
        params: &VocalChainV2Params,
        telemetry: Option<&VocalPitchTelemetry<'_>>,
    ) -> Result<Vec<f32>, MixError> {
        if sample_rate_hz == 0 {
            return Err(MixError::InvalidSampleRate);
        }
        Ok(Self::process_v2(input, sample_rate_hz, params, telemetry))
    }

    fn process_mono_to_stereo_glued(
        &self,
        input: &[f32],
        sample_rate_hz: u32,
        params: &VocalChainV2Params,
        telemetry: Option<&VocalPitchTelemetry<'_>>,
        bgm_context: Option<&AccompanimentGlueContext<'_>>,
    ) -> Result<Vec<f32>, MixError> {
        if sample_rate_hz == 0 {
            return Err(MixError::InvalidSampleRate);
        }
        Ok(Self::process_glued(
            input,
            sample_rate_hz,
            params,
            telemetry,
            bgm_context,
        ))
    }
}

impl AccompanimentPocketCarverPort for StudioVocalChainProcessor {
    fn carve_mid_pocket_stereo(
        &self,
        bgm_interleaved_stereo: &[f32],
        vocal_mid: &[f32],
        sample_rate_hz: u32,
        alignment_offset_frames: i64,
        mix_glue: f32,
    ) -> Result<Vec<f32>, MixError> {
        if sample_rate_hz == 0 {
            return Err(MixError::InvalidSampleRate);
        }
        Ok(Self::carve_mid_pocket_stereo_pcm(
            bgm_interleaved_stereo,
            vocal_mid,
            sample_rate_hz,
            alignment_offset_frames,
            mix_glue,
        ))
    }
}

#[derive(Debug, Clone, Copy)]
struct BgmSpectralProfile {
    nominal_vocal_tilt_db: f64,
    air_ceiling_scale: f64,
    reverb_damp_hz: f64,
}

impl Default for BgmSpectralProfile {
    fn default() -> Self {
        Self {
            nominal_vocal_tilt_db: TILT_NOMINAL_VOCAL_DB,
            air_ceiling_scale: 1.0,
            reverb_damp_hz: REVERB_DAMP_LPF_HZ,
        }
    }
}

fn measure_bgm_spectral_profile(
    aligned_bgm_mono: &[f32],
    sample_rate_hz: u32,
    mix_glue: f64,
) -> Option<BgmSpectralProfile> {
    let sr = f64::from(sample_rate_hz);
    if aligned_bgm_mono.is_empty()
        || sr < TILT_MIN_SAMPLE_RATE_HZ
        || !sr.is_finite()
        || mix_glue <= GLUE_EPS
    {
        return None;
    }

    let bgm_active_rms = compute_active_rms(aligned_bgm_mono, sample_rate_hz);
    if !bgm_active_rms.is_finite() || bgm_active_rms < EXPANDER_BYPASS_ACTIVE_RMS {
        return None;
    }

    let block_len = ((sr * 0.020).round() as usize).max(1);
    let skip_first_block = aligned_bgm_mono.len() >= 2 * block_len;
    let active_rms_thresh = TILT_ACTIVE_BLOCK_RATIO * bgm_active_rms;

    let mut low_mid_bp = [Biquad::bandpass(sr, TILT_LOW_MID_HZ, TILT_LOW_MID_Q); 2];
    let mut pres_bp = [Biquad::bandpass(
        sr,
        TILT_PRES_HZ.min(TILT_MAX_NYQUIST_RATIO * sr),
        TILT_PRES_Q,
    ); 3];

    let mut low_mid_sum = 0.0_f64;
    let mut pres_sum = 0.0_f64;
    let mut active_blocks = 0usize;

    for (block_idx, chunk) in aligned_bgm_mono.chunks(block_len).enumerate() {
        let mut bb_sum_sq = 0.0_f64;
        let mut lm_sum_sq = 0.0_f64;
        let mut pres_sum_sq = 0.0_f64;
        for &sample in chunk {
            let x = f64::from(if sample.is_finite() { sample } else { 0.0 });
            bb_sum_sq += x * x;
            let lm = low_mid_bp.iter_mut().fold(x, |v, f| f.process(v));
            let p = pres_bp.iter_mut().fold(x, |v, f| f.process(v));
            lm_sum_sq += lm * lm;
            pres_sum_sq += p * p;
        }
        if skip_first_block && block_idx == 0 {
            continue;
        }
        let block_rms = (bb_sum_sq / chunk.len() as f64).sqrt();
        if block_rms >= active_rms_thresh {
            low_mid_sum += lm_sum_sq;
            pres_sum += pres_sum_sq;
            active_blocks += 1;
        }
    }

    if active_blocks == 0 || low_mid_sum <= TILT_MIN_LOW_MID_ENERGY {
        return None;
    }

    let bgm_tilt_db = 10.0 * (low_mid_sum / pres_sum.max(TILT_PRES_ENERGY_FLOOR)).log10();
    if !bgm_tilt_db.is_finite() {
        return None;
    }

    let tilt_shift = ((bgm_tilt_db - TILT_NOMINAL_VOCAL_DB) * 0.55).clamp(-3.5, 4.5);
    let nominal_vocal_tilt_db = TILT_NOMINAL_VOCAL_DB + mix_glue * tilt_shift;
    let warm_excess = ((bgm_tilt_db - TILT_NOMINAL_VOCAL_DB) / 8.0).clamp(-0.5, 1.0);
    let air_ceiling_scale = (1.0 - 0.35 * mix_glue * warm_excess).clamp(0.55, 1.15);
    let reverb_damp_hz = (REVERB_DAMP_LPF_HZ - mix_glue * 1_600.0 * warm_excess.max(0.0)
        + mix_glue * 400.0 * (-warm_excess).max(0.0))
    .clamp(3_800.0, 6_000.0);

    Some(BgmSpectralProfile {
        nominal_vocal_tilt_db,
        air_ceiling_scale,
        reverb_damp_hz,
    })
}

fn apply_bgm_macro_vocal_rider(
    buf: &mut [f64],
    vad_gain: &[f64],
    sr: f64,
    aligned_bgm_mono: &[f32],
    mix_glue: f64,
) {
    if buf.is_empty() || aligned_bgm_mono.is_empty() || sr <= 0.0 || mix_glue <= GLUE_EPS {
        return;
    }
    let win = ((sr * BGM_MACRO_WIN_MS * 0.001).round() as usize).max(1);
    let hop = ((sr * BGM_MACRO_HOP_MS * 0.001).round() as usize).max(1);
    let num_hops = buf.len().div_ceil(hop);
    if num_hops < 2 {
        return;
    }

    let mut hop_rms = Vec::with_capacity(num_hops);
    for m in 0..num_hops {
        let center = m * hop + hop / 2;
        let start = center.saturating_sub(win / 2);
        let end = (start + win).min(aligned_bgm_mono.len());
        if start >= end {
            hop_rms.push(0.0);
            continue;
        }
        let mut sum_sq = 0.0_f64;
        for &s in &aligned_bgm_mono[start..end] {
            if s.is_finite() {
                let v = f64::from(s);
                sum_sq += v * v;
            }
        }
        hop_rms.push((sum_sq / (end - start) as f64).sqrt());
    }

    let mut sorted = hop_rms.clone();
    sorted.sort_by(f64::total_cmp);
    let p90 = percentile_sorted(&sorted, 0.90);
    let gate = (p90 * 10.0_f64.powf(BGM_MACRO_GATE_DB / 20.0)).max(BGM_MACRO_MIN_GATE);

    let mut active_rms: Vec<f64> = hop_rms.iter().copied().filter(|&r| r >= gate).collect();
    if active_rms.len() < 2 {
        return;
    }
    active_rms.sort_by(f64::total_cmp);
    let med_rms = percentile_sorted(&active_rms, 0.50);
    if med_rms <= BGM_MACRO_MIN_GATE {
        return;
    }
    let bgm_med_db = 20.0 * med_rms.log10();

    let mut hop_gain = Vec::with_capacity(num_hops);
    for &r in &hop_rms {
        let ride_db = if r >= gate {
            let block_db = 20.0 * r.log10();
            let delta_db = (block_db - bgm_med_db).clamp(-9.0, 7.0);
            mix_glue * (delta_db * 0.24).clamp(-1.8, 2.0)
        } else {
            0.0
        };
        hop_gain.push(10.0_f64.powf(ride_db / 20.0));
    }

    let att = smoothing_coeff(BGM_MACRO_ATTACK_MS, sr);
    let rel = smoothing_coeff(BGM_MACRO_RELEASE_MS, sr);
    let inv_hop = 1.0 / hop as f64;
    let last_hop = num_hops - 1;
    let mut state = hop_gain[0];

    for (n, sample) in buf.iter_mut().enumerate() {
        let m = (n / hop).min(last_hop);
        let next_m = (m + 1).min(last_hop);
        let frac = (n % hop) as f64 * inv_hop;
        let target = hop_gain[m] + (hop_gain[next_m] - hop_gain[m]) * frac;
        let coeff = if target > state { att } else { rel };
        state = coeff * state + (1.0 - coeff) * target;
        let vg = vad_gain.get(n).copied().unwrap_or(1.0).clamp(0.0, 1.0);
        let effective = 1.0 + (state - 1.0) * vg;
        *sample *= effective;
    }
}

fn measure_vocal_presence_ref(vocal_mid: &[f32], sr: f64) -> f64 {
    let mut bp = Biquad::bandpass(sr, POCKET_VOCAL_PRES_HZ, POCKET_VOCAL_PRES_Q);
    let block_len = ((sr * 0.020).round() as usize).max(1);
    let mut block_rms = Vec::with_capacity(vocal_mid.len().div_ceil(block_len));
    for chunk in vocal_mid.chunks(block_len) {
        let mut sum_sq = 0.0_f64;
        for &s in chunk {
            let x = f64::from(if s.is_finite() { s } else { 0.0 });
            let y = bp.process(x);
            sum_sq += y * y;
        }
        block_rms.push((sum_sq / chunk.len() as f64).sqrt());
    }
    block_rms.retain(|&r| r > 1e-4);
    if block_rms.is_empty() {
        return POCKET_MIN_VOCAL_REF;
    }
    block_rms.sort_by(f64::total_cmp);
    percentile_sorted(&block_rms, 0.85).max(POCKET_MIN_VOCAL_REF)
}

fn apply_downward_expander(
    buf: &mut [f64],
    sr: f64,
    input_active_rms: f64,
    denoise: f64,
    telemetry: Option<&VocalPitchTelemetry<'_>>,
) {
    if input_active_rms < EXPANDER_BYPASS_ACTIVE_RMS || denoise <= 0.0 {
        return;
    }

    let p15 = block_rms_percentile(buf, sr, EXPANDER_FLOOR_PERCENTILE);
    let thresh = (p15 * EXPANDER_FLOOR_MULTIPLIER)
        .min(input_active_rms * EXPANDER_ACTIVE_CAP_RATIO)
        .max(EXPANDER_MIN_THRESH);
    let thresh_db = 20.0 * thresh.log10();
    let max_reduction_db = EXPANDER_MAX_REDUCTION_DB * denoise;
    let slope = EXPANDER_RATIO - 1.0;
    let half_knee = EXPANDER_KNEE_DB * 0.5;

    // Halve time constants for squared-envelope tracking so sqrt(env_sq) matches the target times.
    let det_att = smoothing_coeff(EXPANDER_DETECTOR_ATTACK_MS * 0.5, sr);
    let det_rel = smoothing_coeff(EXPANDER_DETECTOR_RELEASE_MS * 0.5, sr);
    let gain_att = smoothing_coeff(EXPANDER_GAIN_ATTACK_MS, sr);
    let gain_rel = smoothing_coeff(EXPANDER_GAIN_RELEASE_MS, sr);

    let mut env_sq = p15 * p15;
    let mut gain = 1.0_f64;

    for (n, sample) in buf.iter_mut().enumerate() {
        let sq = *sample * *sample;
        let det_coeff = if sq > env_sq { det_att } else { det_rel };
        env_sq = det_coeff * env_sq + (1.0 - det_coeff) * sq;
        let env = env_sq.sqrt().max(ENV_DB_FLOOR);
        let under_db = thresh_db - 20.0 * env.log10();

        let mut gr_db = if under_db <= -half_knee {
            0.0
        } else if under_db < half_knee {
            let t = under_db + half_knee;
            slope * (t * t) / (2.0 * EXPANDER_KNEE_DB)
        } else {
            slope * under_db
        }
        .min(max_reduction_db);

        if let Some(conf) = sample_voiced_conf(telemetry, n) {
            let relax = 1.0
                - ((conf - EXPANDER_VOICED_RELAX_LO)
                    / (EXPANDER_VOICED_RELAX_HI - EXPANDER_VOICED_RELAX_LO))
                    .clamp(0.0, 1.0);
            gr_db *= relax;
        }

        let target_gain = 10.0_f64.powf(-gr_db / 20.0);
        let g_coeff = if target_gain > gain {
            gain_att
        } else {
            gain_rel
        };
        gain = g_coeff * gain + (1.0 - g_coeff) * target_gain;
        *sample *= gain;
    }
}

struct PitchFrameAnalysis {
    hop_samples: usize,
    voiced_count: usize,
    p78_rms: f64,
    frame_rms: Vec<f64>,
    frame_v_gate: Vec<f64>,
    frame_reg: Vec<f64>,
}

fn analyze_pitch_telemetry(
    buf: &[f64],
    telemetry: Option<&VocalPitchTelemetry<'_>>,
) -> Option<PitchFrameAnalysis> {
    let t = telemetry?;
    if t.hop_samples == 0 || buf.is_empty() {
        return None;
    }
    let num_frames = t.frame_f0_hz.len().min(t.frame_voiced_conf.len());
    if num_frames == 0 {
        return None;
    }

    let mut frame_rms = Vec::with_capacity(num_frames);
    let mut frame_v_gate = Vec::with_capacity(num_frames);
    let mut frame_midi = Vec::with_capacity(num_frames);
    let mut voiced_midis = Vec::new();
    let mut voiced_rms = Vec::new();

    for k in 0..num_frames {
        let f0 = sanitize_pos_f64(t.frame_f0_hz[k]);
        let conf = sanitize_unit_f64(t.frame_voiced_conf[k]);
        let sib = if k < t.frame_sibilant_prob.len() {
            sanitize_unit_f64(t.frame_sibilant_prob[k])
        } else {
            0.0
        };
        let v_gate = ((conf - RIDER_VGATE_FLOOR) / RIDER_VGATE_SPAN).clamp(0.0, 1.0)
            * (1.0 - sib).clamp(0.0, 1.0);

        let start = k.saturating_mul(t.hop_samples);
        let end = start.saturating_add(t.hop_samples).min(buf.len());
        let rms = if start < end {
            let mut sum_sq = 0.0_f64;
            for &s in &buf[start..end] {
                sum_sq += s * s;
            }
            (sum_sq / (end - start) as f64).sqrt()
        } else {
            0.0
        };

        let midi = if f0 > 0.0 {
            let m = 69.0 + 12.0 * (f0 / 440.0).log2();
            if m.is_finite() { Some(m) } else { None }
        } else {
            None
        };

        if let Some(m) = midi.filter(|_| conf >= RIDER_VOICED_CONF_MIN && start < end) {
            voiced_midis.push(m);
            voiced_rms.push(rms);
        }

        frame_rms.push(rms);
        frame_v_gate.push(v_gate);
        frame_midi.push(midi);
    }

    voiced_midis.sort_by(f64::total_cmp);
    voiced_rms.sort_by(f64::total_cmp);
    let voiced_count = voiced_midis.len();

    let p50_midi = percentile_sorted(&voiced_midis, 0.50);
    let p75_midi = percentile_sorted(&voiced_midis, 0.75);
    let p90_midi = percentile_sorted(&voiced_midis, 0.90);
    let p78_rms = percentile_sorted(&voiced_rms, 0.78);

    // If >= 25% of voiced frames occupy the upper register plateau (p90 - p75 < 1 st),
    // anchor the register knee at p50 when pitch spans at least 2.5 semitones.
    let reg_base_midi =
        if p90_midi - p75_midi < 1.0 && p90_midi - p50_midi >= RIDER_REG_MIN_SPAN_SEMITONES {
            p50_midi
        } else {
            p75_midi
        };
    let reg_span = (p90_midi - reg_base_midi).max(RIDER_REG_MIN_SPAN_SEMITONES);

    let mut frame_reg = Vec::with_capacity(num_frames);
    for midi in frame_midi {
        let reg = if voiced_count >= RIDER_MIN_VOICED_FRAMES {
            midi.map_or(0.0, |m| ((m - reg_base_midi) / reg_span).clamp(0.0, 1.0))
        } else {
            0.0
        };
        frame_reg.push(reg);
    }

    Some(PitchFrameAnalysis {
        hop_samples: t.hop_samples,
        voiced_count,
        p78_rms,
        frame_rms,
        frame_v_gate,
        frame_reg,
    })
}

fn apply_vocal_rider_high_note_support(
    buf: &mut [f64],
    sr: f64,
    analysis: &PitchFrameAnalysis,
    high_note_support: f64,
) {
    if analysis.voiced_count < RIDER_MIN_VOICED_FRAMES
        || high_note_support <= RIDER_MIN_SUPPORT
        || !analysis.p78_rms.is_finite()
        || analysis.p78_rms <= ENV_DB_FLOOR
    {
        return;
    }

    let num_frames = analysis.frame_rms.len();
    let mut frame_target_gain = Vec::with_capacity(num_frames);
    let min_note_rms = analysis.p78_rms * RIDER_FRAME_RMS_RATIO_MIN;

    for k in 0..num_frames {
        let v_gate = analysis.frame_v_gate[k];
        let reg = analysis.frame_reg[k];
        let rms = analysis.frame_rms[k];
        let lift_db = if v_gate > RIDER_VGATE_ACTIVE_MIN && rms > min_note_rms {
            let deficit_db =
                (20.0 * (analysis.p78_rms / rms).log10()).clamp(0.0, RIDER_MAX_DEFICIT_DB);
            let max_lift_db = (2.5 + 5.0 * reg) * high_note_support;
            (v_gate * deficit_db * (0.30 + 0.55 * reg) * high_note_support).min(max_lift_db)
        } else {
            0.0
        };
        frame_target_gain.push(10.0_f64.powf(lift_db / 20.0));
    }

    let att = smoothing_coeff(RIDER_ATTACK_MS, sr);
    let rel = smoothing_coeff(RIDER_RELEASE_MS, sr);
    let hop = analysis.hop_samples;
    let inv_hop = 1.0 / hop as f64;
    let mut gain = 1.0_f64;

    for (n, sample) in buf.iter_mut().enumerate() {
        let k = n / hop;
        let target = if k < num_frames {
            let g0 = frame_target_gain[k];
            let g1 = if k + 1 < num_frames {
                frame_target_gain[k + 1]
            } else {
                1.0
            };
            let frac = (n % hop) as f64 * inv_hop;
            g0 + (g1 - g0) * frac
        } else {
            1.0
        };
        let coeff = if target > gain { att } else { rel };
        gain = coeff * gain + (1.0 - coeff) * target;
        *sample *= gain;
    }
}

fn apply_tube_chest_harmonics(
    buf: &mut [f64],
    sr: f64,
    analysis: &PitchFrameAnalysis,
    high_note_support: f64,
) {
    if buf.is_empty() || high_note_support <= RIDER_MIN_SUPPORT {
        return;
    }

    let mut body_hpf = Biquad::hpf(sr, TUBE_BODY_HPF_HZ, 0.707);
    let mut body_lpf = Biquad::lpf(sr, TUBE_BODY_LPF_HZ.min(0.42 * sr), 0.707);
    let mut harm_hpf = Biquad::hpf(sr, TUBE_HARM_HPF_HZ, 0.707);
    let mut harm_lpf = Biquad::lpf(sr, TUBE_HARM_LPF_HZ.min(0.42 * sr), 0.707);
    let mut aa_lpf = [Biquad::lpf(2.0 * sr, (0.38 * sr).min(16_000.0), 0.707); 2];

    let env_att = smoothing_coeff(TUBE_ENV_ATTACK_MS * 0.5, sr);
    let env_rel = smoothing_coeff(TUBE_ENV_RELEASE_MS * 0.5, sr);
    let drive_smooth = smoothing_coeff(TUBE_DRIVE_SMOOTH_MS, sr);
    let hop = analysis.hop_samples;
    let inv_hop = 1.0 / hop as f64;
    let num_frames = analysis.frame_v_gate.len();
    let norm_floor = (0.06 * analysis.p78_rms).max(TUBE_NORM_FLOOR);

    let mut env_sq = 0.0_f64;
    let mut prev_u = 0.0_f64;
    let mut drive_weight = 0.0_f64;

    for (n, sample) in buf.iter_mut().enumerate() {
        let x = *sample;
        let body = body_lpf.process(body_hpf.process(x));
        let sq = body * body;
        let ec = if sq > env_sq { env_att } else { env_rel };
        env_sq = ec * env_sq + (1.0 - ec) * sq;
        let slow_rms = env_sq.sqrt();

        let u = (body / (slow_rms + norm_floor)).clamp(-TUBE_NORM_CLAMP, TUBE_NORM_CLAMP);
        let u_mid = 0.5 * (prev_u + u);
        prev_u = u;
        let _ = aa_lpf
            .iter_mut()
            .fold(triode_shaper(u_mid), |v, f| f.process(v));
        let shaped = aa_lpf
            .iter_mut()
            .fold(triode_shaper(u), |v, f| f.process(v));
        let harmonics = harm_lpf.process(harm_hpf.process(shaped * slow_rms));

        let k = n / hop;
        let target_drive = if k < num_frames {
            let d0 = analysis.frame_v_gate[k]
                * (0.20 + 0.80 * analysis.frame_reg[k])
                * high_note_support;
            let d1 = if k + 1 < num_frames {
                analysis.frame_v_gate[k + 1]
                    * (0.20 + 0.80 * analysis.frame_reg[k + 1])
                    * high_note_support
            } else {
                0.0
            };
            let frac = (n % hop) as f64 * inv_hop;
            d0 + (d1 - d0) * frac
        } else {
            0.0
        };
        drive_weight = drive_smooth * drive_weight + (1.0 - drive_smooth) * target_drive;
        *sample = x + TUBE_BLEND_GAIN * drive_weight * harmonics;
    }
}

#[inline]
fn triode_shaper(u: f64) -> f64 {
    let quad = 0.32 * u * u;
    (1.4 * u + quad).tanh() - quad.tanh()
}

fn apply_harmonic_air_extension(
    buf: &mut [f64],
    sr: f64,
    input_active_rms: f64,
    clarity: f64,
    room_clarity: f64,
    air_ceiling_scale: f64,
    telemetry: Option<&VocalPitchTelemetry<'_>>,
) {
    if buf.is_empty()
        || sr < AIR_MIN_SAMPLE_RATE_HZ
        || !sr.is_finite()
        || !input_active_rms.is_finite()
        || input_active_rms < EXPANDER_BYPASS_ACTIVE_RMS
        || (clarity <= AIR_ACTIVE_PARAM_THRESH && room_clarity <= AIR_ACTIVE_PARAM_THRESH)
    {
        return;
    }

    let air_need = measure_air_need(buf, sr, input_active_rms);
    let blend =
        AIR_BLEND_SCALE * air_need * air_ceiling_scale * (0.65 * clarity + 0.35 * room_clarity);
    if blend <= 1e-6 {
        return;
    }

    let mut seed_hpf = Biquad::hpf(sr, AIR_SEED_HPF_HZ, 0.707);
    let mut seed_lpf = Biquad::lpf(sr, AIR_SEED_LPF_HZ.min(0.42 * sr), 0.707);
    let mut air_hpf = [Biquad::hpf(sr, AIR_OUT_HPF_HZ, 0.707); 2];
    let mut air_lpf = Biquad::lpf(sr, AIR_OUT_LPF_HZ.min(0.44 * sr), 0.707);
    let mut aa_lpf = [Biquad::lpf(2.0 * sr, (0.38 * sr).min(16_500.0), 0.707); 2];

    let env_att = smoothing_coeff(AIR_ENV_ATTACK_MS * 0.5, sr);
    let env_rel = smoothing_coeff(AIR_ENV_RELEASE_MS * 0.5, sr);
    let gate_smooth = smoothing_coeff(AIR_GATE_SMOOTH_MS, sr);
    let ref_seed_floor = (0.005 * input_active_rms).max(AIR_NORM_FLOOR);

    let mut env_sq = 0.0_f64;
    let mut prev_u = 0.0_f64;
    let mut air_gate = sample_air_gate(telemetry, 0);

    for (n, sample) in buf.iter_mut().enumerate() {
        let x = *sample;
        let seed = seed_lpf.process(seed_hpf.process(x));
        let sq = seed * seed;
        let ec = if sq > env_sq { env_att } else { env_rel };
        env_sq = ec * env_sq + (1.0 - ec) * sq;
        let slow_rms = env_sq.sqrt();

        let u = (seed / (slow_rms + ref_seed_floor)).clamp(-AIR_NORM_CLAMP, AIR_NORM_CLAMP);
        let u_mid = 0.5 * (prev_u + u);
        prev_u = u;
        let _ = aa_lpf
            .iter_mut()
            .fold(air_exciter(u_mid), |v, f| f.process(v));
        let shaped = aa_lpf
            .iter_mut()
            .fold(air_exciter(u), |v, f| f.process(v));
        let level_gate = slow_rms / (slow_rms + 0.5 * ref_seed_floor);
        let raw_air = shaped * slow_rms * level_gate;
        let air = air_lpf.process(air_hpf.iter_mut().fold(raw_air, |v, f| f.process(v)));

        let target_gate = sample_air_gate(telemetry, n);
        air_gate = gate_smooth * air_gate + (1.0 - gate_smooth) * target_gate;
        *sample = x + blend * air_gate * air;
    }
}

fn measure_air_need(buf: &[f64], sr: f64, input_active_rms: f64) -> f64 {
    let block_len = ((sr * 0.020).round() as usize).max(1);
    let skip_first_block = buf.len() >= 2 * block_len;
    let active_rms_thresh = TILT_ACTIVE_BLOCK_RATIO * input_active_rms;

    let mut mid_hpf = Biquad::hpf(sr, AIR_MEAS_MID_HPF_HZ, 0.707);
    let mut mid_lpf = Biquad::lpf(sr, AIR_MEAS_MID_LPF_HZ.min(0.42 * sr), 0.707);
    let mut hi_hpf = [Biquad::hpf(sr, AIR_MEAS_HI_HPF_HZ, 0.707); 2];
    let mut hi_lpf = Biquad::lpf(sr, AIR_MEAS_HI_LPF_HZ.min(0.44 * sr), 0.707);

    let mut mid_sum = 0.0_f64;
    let mut hi_sum = 0.0_f64;
    let mut active_blocks = 0usize;

    for (block_idx, chunk) in buf.chunks(block_len).enumerate() {
        let mut bb_sum_sq = 0.0_f64;
        let mut mid_sum_sq = 0.0_f64;
        let mut hi_sum_sq = 0.0_f64;

        for &sample in chunk {
            let x = if sample.is_finite() { sample } else { 0.0 };
            bb_sum_sq += x * x;
            let m = mid_lpf.process(mid_hpf.process(x));
            let h = hi_lpf.process(hi_hpf.iter_mut().fold(x, |v, f| f.process(v)));
            mid_sum_sq += m * m;
            hi_sum_sq += h * h;
        }

        if skip_first_block && block_idx == 0 {
            continue;
        }

        let block_rms = (bb_sum_sq / chunk.len() as f64).sqrt();
        if block_rms >= active_rms_thresh {
            mid_sum += mid_sum_sq;
            hi_sum += hi_sum_sq;
            active_blocks += 1;
        }
    }

    if active_blocks == 0 || mid_sum <= 1e-16 {
        return 0.25;
    }

    let air_ratio_db = 10.0 * (hi_sum.max(1e-18) / mid_sum).log10();
    if !air_ratio_db.is_finite() {
        return 0.25;
    }
    let deficit = (-10.0 - air_ratio_db).clamp(0.0, 14.0) / 14.0;
    0.25 + 0.75 * deficit
}

#[inline]
fn air_exciter(u: f64) -> f64 {
    let s = (1.75 * u).clamp(-3.0, 3.0).tanh();
    let s2 = s * s;
    let s3 = s2 * s;
    1.85 * s2 + 3.00 * s3
}

fn measure_active_tilt_deficit_db(
    buf: &[f64],
    sr: f64,
    input_active_rms: f64,
    nominal_tilt_db: f64,
) -> f64 {
    if buf.is_empty()
        || sr < TILT_MIN_SAMPLE_RATE_HZ
        || !sr.is_finite()
        || !input_active_rms.is_finite()
        || input_active_rms < EXPANDER_BYPASS_ACTIVE_RMS
    {
        return 0.0;
    }

    let block_len = ((sr * 0.020).round() as usize).max(1);
    let skip_first_block = buf.len() >= 2 * block_len;
    let active_rms_thresh = TILT_ACTIVE_BLOCK_RATIO * input_active_rms;

    let mut low_mid_bp = [Biquad::bandpass(sr, TILT_LOW_MID_HZ, TILT_LOW_MID_Q); 2];
    let mut mid_bp =
        [Biquad::bandpass(sr, TILT_MID_HZ.min(TILT_MAX_NYQUIST_RATIO * sr), TILT_MID_Q); 3];
    let mut pres_bp = [Biquad::bandpass(
        sr,
        TILT_PRES_HZ.min(TILT_MAX_NYQUIST_RATIO * sr),
        TILT_PRES_Q,
    ); 3];

    let mut low_mid_sum = 0.0_f64;
    let mut mid_sum = 0.0_f64;
    let mut pres_sum = 0.0_f64;
    let mut active_blocks = 0usize;

    for (block_idx, chunk) in buf.chunks(block_len).enumerate() {
        let mut bb_sum_sq = 0.0_f64;
        let mut lm_sum_sq = 0.0_f64;
        let mut mid_sum_sq = 0.0_f64;
        let mut pres_sum_sq = 0.0_f64;

        for &sample in chunk {
            let x = if sample.is_finite() { sample } else { 0.0 };
            bb_sum_sq += x * x;
            let lm = low_mid_bp.iter_mut().fold(x, |v, f| f.process(v));
            let m = mid_bp.iter_mut().fold(x, |v, f| f.process(v));
            let p = pres_bp.iter_mut().fold(x, |v, f| f.process(v));
            lm_sum_sq += lm * lm;
            mid_sum_sq += m * m;
            pres_sum_sq += p * p;
        }

        if skip_first_block && block_idx == 0 {
            continue;
        }

        let block_rms = (bb_sum_sq / chunk.len() as f64).sqrt();
        if block_rms >= active_rms_thresh {
            low_mid_sum += lm_sum_sq;
            mid_sum += mid_sum_sq;
            pres_sum += pres_sum_sq;
            active_blocks += 1;
        }
    }

    if active_blocks == 0
        || low_mid_sum <= TILT_MIN_LOW_MID_ENERGY
        || mid_sum < TILT_MIN_MID_TO_LOW_MID_RATIO * low_mid_sum
    {
        return 0.0;
    }

    let tilt_db = 10.0 * (low_mid_sum / pres_sum.max(TILT_PRES_ENERGY_FLOOR)).log10();
    if !tilt_db.is_finite() {
        return 0.0;
    }
    let nominal = if nominal_tilt_db.is_finite() {
        nominal_tilt_db
    } else {
        TILT_NOMINAL_VOCAL_DB
    };
    (tilt_db - nominal).clamp(0.0, TILT_MAX_DEFICIT_DB)
}

/// Applies adaptive 6-band studio vocal EQ (HPF, mud, body, focus, presence, and optional air shelf).
fn apply_five_band_eq(buf: &mut [f64], sr: f64, warmth: f64, clarity: f64, tilt_deficit_db: f64) {
    let tilt_norm = if tilt_deficit_db.is_finite() {
        (tilt_deficit_db / TILT_NORM_DIVISOR_DB).clamp(0.0, 1.0)
    } else {
        0.0
    };
    let clarity_scale = 0.55 + 0.45 * clarity;

    let mut hpf = Biquad::hpf(sr, 85.0 + 30.0 * tilt_norm, 0.707);
    let mut mud = Biquad::peaking(
        sr,
        260.0 + 15.0 * tilt_norm,
        1.2 - 0.15 * tilt_norm,
        -1.8 - 3.8 * tilt_norm,
    );
    let mut body = Biquad::peaking(
        sr,
        175.0,
        0.9,
        warmth * 2.0 * (1.0 - 0.85 * tilt_norm) - 1.2 * tilt_norm,
    );
    let mut focus = Biquad::peaking(
        sr,
        1_850.0_f64.min(0.42 * sr),
        0.95,
        3.0 * tilt_norm * clarity_scale,
    );
    let mut presence = Biquad::peaking(
        sr,
        (3_200.0 + 200.0 * tilt_norm).min(0.43 * sr),
        0.85 - 0.05 * tilt_norm,
        clarity * (3.6 + 0.2 * tilt_norm) + 6.8 * tilt_norm * clarity_scale,
    );
    let air_hz = 9_500.0 - 1_000.0 * tilt_norm;
    let mut air = (air_hz < 0.45 * sr).then(|| {
        Biquad::high_shelf(
            sr,
            air_hz,
            0.707,
            clarity * 4.5 + 5.5 * tilt_norm * clarity_scale,
        )
    });

    for sample in buf.iter_mut() {
        let mut x = hpf.process(*sample);
        x = mud.process(x);
        x = body.process(x);
        x = focus.process(x);
        x = presence.process(x);
        if let Some(air_filter) = air.as_mut() {
            x = air_filter.process(x);
        }
        *sample = x;
    }
}

fn apply_deesser(buf: &mut [f64], sr: f64) {
    if DEESS_SUBTRACT_HZ >= 0.45 * sr {
        return;
    }

    let mut sc_bp = Biquad::bandpass(sr, DEESS_SIDECHAIN_HZ, DEESS_SIDECHAIN_Q);
    let mut sib_bp = Biquad::bandpass(sr, DEESS_SUBTRACT_HZ, DEESS_SUBTRACT_Q);

    let env_att = smoothing_coeff(DEESS_ATTACK_MS * 0.5, sr);
    let env_rel = smoothing_coeff(DEESS_RELEASE_MS * 0.5, sr);
    let dip_att = smoothing_coeff(DEESS_ATTACK_MS, sr);
    let dip_rel = smoothing_coeff(DEESS_RELEASE_MS, sr);
    let slope = 1.0 - 1.0 / DEESS_RATIO;

    let mut sc_env_sq = 0.0_f64;
    let mut bb_env_sq = 0.0_f64;
    let mut dip_lin = 1.0_f64;

    for sample in buf.iter_mut() {
        let x = *sample;
        let sc = sc_bp.process(x);
        let sib = sib_bp.process(x);

        let sc_sq = sc * sc;
        let sc_c = if sc_sq > sc_env_sq { env_att } else { env_rel };
        sc_env_sq = sc_c * sc_env_sq + (1.0 - sc_c) * sc_sq;

        let bb_sq = x * x;
        let bb_c = if bb_sq > bb_env_sq { env_att } else { env_rel };
        bb_env_sq = bb_c * bb_env_sq + (1.0 - bb_c) * bb_sq;

        let sc_env = sc_env_sq.sqrt();
        let bb_env = bb_env_sq.sqrt();
        let ref_env = DEESS_RATIO_THRESH * bb_env;

        let target_dip_lin = if sc_env > ref_env && sc_env > DEESS_MIN_SC_ENV {
            let over_db = 20.0 * (sc_env / ref_env.max(ENV_DB_FLOOR)).log10();
            let dip_db = (over_db * slope).clamp(0.0, DEESS_MAX_DIP_DB);
            10.0_f64.powf(-dip_db / 20.0)
        } else {
            1.0
        };

        let d_coeff = if target_dip_lin < dip_lin {
            dip_att
        } else {
            dip_rel
        };
        dip_lin = d_coeff * dip_lin + (1.0 - d_coeff) * target_dip_lin;
        *sample = x - sib * (1.0 - dip_lin);
    }
}

fn compute_phrase_vad_envelope_ex(
    buf: &[f64],
    sr: f64,
    input_active_rms: f64,
    denoise: f64,
    floor_base_db: f64,
    telemetry: Option<&VocalPitchTelemetry<'_>>,
) -> Vec<f64> {
    if buf.is_empty()
        || !sr.is_finite()
        || sr <= 0.0
        || !input_active_rms.is_finite()
        || input_active_rms < EXPANDER_BYPASS_ACTIVE_RMS
        || !denoise.is_finite()
        || denoise <= 0.0
    {
        return vec![1.0; buf.len()];
    }

    let hop = ((sr * VAD_FRAME_MS * 0.001).round() as usize).max(1);
    let num_frames = buf.len().div_ceil(hop);

    let mut core_hpf = Biquad::hpf(sr, VAD_CORE_HPF_HZ, VAD_FILTER_Q);
    let core_lpf_hz = VAD_CORE_LPF_HZ.min(0.449 * sr);
    let mut core_lpf = Biquad::lpf(sr, core_lpf_hz, VAD_FILTER_Q);
    let mut hf_hpf =
        (VAD_HF_HPF_HZ < 0.45 * sr).then(|| Biquad::hpf(sr, VAD_HF_HPF_HZ, VAD_FILTER_Q));

    let mut core_rms = Vec::with_capacity(num_frames);
    let mut hf_rms = Vec::with_capacity(num_frames);
    for chunk in buf.chunks(hop) {
        let mut core_sum_sq = 0.0_f64;
        let mut hf_sum_sq = 0.0_f64;
        for &sample in chunk {
            let x = if sample.is_finite() { sample } else { 0.0 };
            let core = core_lpf.process(core_hpf.process(x));
            core_sum_sq += core * core;
            if let Some(filter) = hf_hpf.as_mut() {
                let hf = filter.process(x);
                hf_sum_sq += hf * hf;
            }
        }
        let inv_len = 1.0 / chunk.len() as f64;
        core_rms.push((core_sum_sq * inv_len).sqrt());
        hf_rms.push((hf_sum_sq * inv_len).sqrt());
    }

    let mut core_sorted = core_rms.clone();
    core_sorted.sort_by(f64::total_cmp);
    let core_p20 = percentile_sorted(&core_sorted, VAD_FLOOR_PERCENTILE);
    let active_start = core_sorted.partition_point(|&v| v <= VAD_MIN_THRESH);
    let core_p85 = if active_start < core_sorted.len() {
        percentile_sorted(&core_sorted[active_start..], VAD_ACTIVE_PERCENTILE)
    } else {
        input_active_rms
    };

    let mut hf_sorted = hf_rms.clone();
    hf_sorted.sort_by(f64::total_cmp);
    let hf_p20 = percentile_sorted(&hf_sorted, VAD_FLOOR_PERCENTILE);

    let noise_floor = core_p20.min(core_p85 * VAD_NOISE_CAP_RATIO);
    let core_thresh = (noise_floor * VAD_CORE_FLOOR_MULT)
        .max(core_p85 * VAD_CORE_ACTIVE_RATIO)
        .max(VAD_MIN_THRESH);
    let hf_thresh = (hf_p20 * VAD_HF_FLOOR_MULT)
        .max(core_p85 * VAD_HF_ACTIVE_RATIO)
        .max(VAD_MIN_THRESH);

    let mut core_active: Vec<bool> = core_rms.iter().map(|&r| r >= core_thresh).collect();
    if let Some(t) = telemetry.filter(|t| t.hop_samples > 0 && !t.frame_voiced_conf.is_empty()) {
        let voiced_rms_floor = (noise_floor * 2.0).max(VAD_MIN_THRESH);
        for (f_idx, active_slot) in core_active.iter_mut().enumerate() {
            if !*active_slot && core_rms[f_idx] >= voiced_rms_floor {
                let center_sample = f_idx * hop + hop / 2;
                let t_idx = center_sample / t.hop_samples;
                if t_idx < t.frame_voiced_conf.len()
                    && sanitize_unit_f64(t.frame_voiced_conf[t_idx]) >= VAD_V2_VOICED_CONF_MIN
                {
                    *active_slot = true;
                }
            }
        }
    }
    let mut raw_active = vec![false; num_frames];
    for t in 0..num_frames {
        if core_active[t] {
            raw_active[t] = true;
        } else if hf_rms[t] >= hf_thresh {
            let lo = t.saturating_sub(VAD_HF_LINK_FRAMES);
            let hi = (t + VAD_HF_LINK_FRAMES).min(num_frames - 1);
            raw_active[t] = core_active[lo..=hi].iter().any(|&a| a);
        }
    }

    // Reject isolated clicks/pops shorter than 30 ms with no nearby active frame within 80 ms.
    let mut active = raw_active.clone();
    let mut idx = 0usize;
    while idx < num_frames {
        if !raw_active[idx] {
            idx += 1;
            continue;
        }
        let run_start = idx;
        while idx < num_frames && raw_active[idx] {
            idx += 1;
        }
        let run_end = idx;
        if run_end - run_start < VAD_MIN_RUN_FRAMES {
            let left_lo = run_start.saturating_sub(VAD_ISOLATION_FRAMES);
            let right_hi = (run_end + VAD_ISOLATION_FRAMES).min(num_frames);
            let has_neighbor = raw_active[left_lo..run_start].iter().any(|&a| a)
                || raw_active[run_end..right_hi].iter().any(|&a| a);
            if !has_neighbor {
                active[run_start..run_end].fill(false);
            }
        }
    }

    if !active.iter().any(|&a| a) {
        return vec![1.0; buf.len()];
    }

    // Asymmetric phrase protection: 140 ms pre-onset look-ahead and 260 ms post-phrase tail hold.
    let mut hold = vec![false; num_frames];
    for (k, &is_active) in active.iter().enumerate() {
        if is_active {
            let lo = k.saturating_sub(VAD_LOOKAHEAD_FRAMES);
            let hi = (k + VAD_TAIL_HOLD_FRAMES).min(num_frames - 1);
            hold[lo..=hi].fill(true);
        }
    }

    // Linear ramp-down (180 ms) and ramp-in (50 ms / 5 frames) in dB, taking the higher gain on overlap.
    let floor_db = floor_base_db + VAD_FLOOR_RANGE_DB * denoise.clamp(0.0, 1.0);
    let mut frame_atten_db = vec![floor_db; num_frames];

    let rel_step = floor_db / VAD_RELEASE_FRAMES as f64;
    let mut atten = floor_db;
    for (t, &is_held) in hold.iter().enumerate() {
        atten = if is_held {
            0.0
        } else {
            (atten + rel_step).min(floor_db)
        };
        frame_atten_db[t] = atten;
    }

    let att_step = floor_db / VAD_ATTACK_FRAMES as f64;
    let mut atten = floor_db;
    for t in (0..num_frames).rev() {
        atten = if hold[t] {
            0.0
        } else {
            (atten + att_step).min(floor_db)
        };
        frame_atten_db[t] = frame_atten_db[t].min(atten);
    }

    let frame_gain: Vec<f64> = frame_atten_db
        .into_iter()
        .map(|atten_db| {
            if atten_db <= 0.0 {
                1.0
            } else {
                10.0_f64.powf(-atten_db / 20.0)
            }
        })
        .collect();

    let smooth = smoothing_coeff(VAD_SMOOTH_MS, sr);
    let inv_hop = 1.0 / hop as f64;
    let last_frame = num_frames - 1;
    let mut vad_gain = Vec::with_capacity(buf.len());
    let mut state = frame_gain[0];
    for n in 0..buf.len() {
        let f = (n / hop).min(last_frame);
        let next_f = (f + 1).min(last_frame);
        let frac = (n % hop) as f64 * inv_hop;
        let target = frame_gain[f] + (frame_gain[next_f] - frame_gain[f]) * frac;
        state = smooth * state + (1.0 - smooth) * target;
        vad_gain.push(state);
    }
    vad_gain
}

fn apply_optical_compressor(buf: &mut [f64], sample_rate_hz: u32, input_active_rms: f64) -> f64 {
    if !input_active_rms.is_finite() || input_active_rms <= ENV_DB_FLOOR {
        return 0.0;
    }

    let sr = f64::from(sample_rate_hz);
    let thresh_db = 20.0 * input_active_rms.log10() - COMP_THRESH_OFFSET_DB;
    let slope = 1.0 - 1.0 / COMP_RATIO;
    let half_knee = COMP_KNEE_DB * 0.5;
    let att = smoothing_coeff(COMP_ATTACK_MS * 0.5, sr);
    let rel = smoothing_coeff(COMP_RELEASE_MS * 0.5, sr);

    let mut env_sq = 0.0_f64;
    let mut post_f32 = Vec::with_capacity(buf.len());

    for sample in buf.iter_mut() {
        let sq = *sample * *sample;
        let coeff = if sq > env_sq { att } else { rel };
        env_sq = coeff * env_sq + (1.0 - coeff) * sq;
        let env = env_sq.sqrt().max(ENV_DB_FLOOR);
        let over_db = 20.0 * env.log10() - thresh_db;

        let gr_db = if over_db <= -half_knee {
            0.0
        } else if over_db < half_knee {
            let t = over_db + half_knee;
            slope * (t * t) / (2.0 * COMP_KNEE_DB)
        } else {
            slope * over_db
        };

        *sample *= 10.0_f64.powf(-gr_db / 20.0);
        post_f32.push(f64_to_finite_f32(*sample));
    }

    let post_active_rms = compute_active_rms(&post_f32, sample_rate_hz);
    if post_active_rms > ENV_DB_FLOOR {
        let target_rms = input_active_rms * 10.0_f64.powf(COMP_TARGET_MAKEUP_BOOST_DB / 20.0);
        let makeup = (target_rms / post_active_rms).clamp(COMP_MIN_MAKEUP, COMP_MAX_MAKEUP);
        for sample in buf.iter_mut() {
            *sample *= makeup;
        }
        return post_active_rms * makeup;
    }
    post_active_rms
}

fn apply_peak_catcher(buf: &mut [f64], sr: f64, active_rms: f64) {
    if !active_rms.is_finite() || active_rms <= ENV_DB_FLOOR {
        return;
    }

    let thresh_db = 20.0 * active_rms.log10() + PEAK_CATCH_THRESH_OFFSET_DB;
    let slope = 1.0 - 1.0 / PEAK_CATCH_RATIO;
    let half_knee = PEAK_CATCH_KNEE_DB * 0.5;
    let att = smoothing_coeff(PEAK_CATCH_ATTACK_MS, sr);
    let rel = smoothing_coeff(PEAK_CATCH_RELEASE_MS, sr);

    let mut env = 0.0_f64;
    for sample in buf.iter_mut() {
        let abs_x = sample.abs();
        let coeff = if abs_x > env { att } else { rel };
        env = coeff * env + (1.0 - coeff) * abs_x;
        let over_db = 20.0 * env.max(ENV_DB_FLOOR).log10() - thresh_db;
        let gr_db = if over_db <= -half_knee {
            0.0
        } else if over_db < half_knee {
            let t = over_db + half_knee;
            slope * (t * t) / (2.0 * PEAK_CATCH_KNEE_DB)
        } else {
            slope * over_db
        };
        if gr_db > 0.0 {
            *sample *= 10.0_f64.powf(-gr_db / 20.0);
        }
    }
}

fn render_glued_space_and_limit(
    buf: &[f64],
    vad_gain: &[f64],
    sr: f64,
    reverb: f64,
    mix_glue: f64,
    reverb_damp_hz: f64,
    post_comp_rms: f64,
) -> Vec<f32> {
    debug_assert_eq!(buf.len(), vad_gain.len());
    let mut out = Vec::with_capacity(buf.len() * 2);
    let has_reverb = reverb > 0.0;
    let has_er = mix_glue > GLUE_EPS;
    if !has_reverb && !has_er {
        for (&sample, &g) in buf.iter().zip(vad_gain) {
            let limited = soft_limit_export(f64_to_finite_f32(sample * g));
            out.push(limited);
            out.push(limited);
        }
        return out;
    }

    let wet_gain = if has_reverb {
        REVERB_WET_GAIN_SCALE * reverb.powf(REVERB_WET_GAIN_EXPONENT)
    } else {
        0.0
    };
    let er_gain = if has_er {
        ER_GAIN_SCALE * mix_glue * (0.40 + 0.60 * reverb.clamp(0.0, 1.0))
    } else {
        0.0
    };
    let delay_scale = (sr / REFERENCE_SAMPLE_RATE_HZ).min(MAX_DELAY_SCALE);
    let pre_delay_len =
        ((REVERB_PREDELAY_SAMPLES_48K as f64 * delay_scale).round() as usize).max(1);
    let tank_lens =
        REVERB_TANK_DELAYS_48K.map(|len| ((len as f64 * delay_scale).round() as usize).max(1));
    let gains = tank_lens.map(|len| 10.0_f64.powf(-3.0 * (len as f64) / (sr * REVERB_RT60_SECS)));

    let damp_hz = reverb_damp_hz.clamp(3_200.0, 6_200.0).min(0.45 * sr);
    let hpf_fc = REVERB_HPF_HZ.min(0.45 * sr);
    let hpf_pole = (-TAU * hpf_fc / sr).exp();
    let lpf_pole = (-TAU * damp_hz / sr).exp();

    let mut pre_buf = vec![0.0_f64; pre_delay_len];
    let mut pre_idx = 0usize;
    let mut hpf_lp = 0.0_f64;

    let mut tanks = tank_lens.map(|len| vec![0.0_f64; len]);
    let mut tank_idx = [0usize; 4];
    let mut damp = [0.0_f64; 4];

    // 8-tap decorrelated stereo Early Reflections (11-39 ms) anchoring dry vocal inside track depth.
    let er_taps_l =
        ER_TAPS_L_48K.map(|(d, g)| (((d as f64 * delay_scale).round() as usize).max(1), g));
    let er_taps_r =
        ER_TAPS_R_48K.map(|(d, g)| (((d as f64 * delay_scale).round() as usize).max(1), g));
    let er_buf_len = er_taps_l
        .iter()
        .chain(er_taps_r.iter())
        .map(|&(d, _)| d)
        .max()
        .unwrap_or(1)
        + 2;
    let mut er_buf = vec![0.0_f64; er_buf_len];
    let mut er_idx = 0usize;
    let mut er_hpf = Biquad::hpf(sr, ER_HPF_HZ.min(0.42 * sr), 0.707);
    let mut er_lpf = Biquad::lpf(sr, damp_hz.min(5_400.0).min(0.44 * sr), 0.707);

    // Sidechain vocal-ducked late reverb envelope (ducks during active syllables, blooms on tails).
    let duck_att = smoothing_coeff(REVERB_DUCK_ATTACK_MS * 0.5, sr);
    let duck_rel = smoothing_coeff(REVERB_DUCK_RELEASE_MS * 0.5, sr);
    let duck_ref_rms = post_comp_rms.max(1e-4);
    let mut duck_env_sq = 0.0_f64;

    for (&dry, &g) in buf.iter().zip(vad_gain) {
        let dry_out = dry * g;

        let (er_l, er_r) = if has_er {
            let er_in = er_lpf.process(er_hpf.process(dry_out));
            er_buf[er_idx] = er_in;
            let mut sum_l = 0.0_f64;
            for &(delay, tap_gain) in &er_taps_l {
                let ridx = (er_idx + er_buf_len - delay) % er_buf_len;
                sum_l += er_buf[ridx] * tap_gain;
            }
            let mut sum_r = 0.0_f64;
            for &(delay, tap_gain) in &er_taps_r {
                let ridx = (er_idx + er_buf_len - delay) % er_buf_len;
                sum_r += er_buf[ridx] * tap_gain;
            }
            er_idx += 1;
            if er_idx == er_buf_len {
                er_idx = 0;
            }
            (sum_l * er_gain, sum_r * er_gain)
        } else {
            (0.0, 0.0)
        };

        let (wet_l_out, wet_r_out) = if has_reverb {
            let reverb_send = dry * (g * g);
            let pre = pre_buf[pre_idx];
            pre_buf[pre_idx] = reverb_send;
            pre_idx += 1;
            if pre_idx == pre_delay_len {
                pre_idx = 0;
            }

            hpf_lp = hpf_pole * hpf_lp + (1.0 - hpf_pole) * pre;
            if hpf_lp.abs() < DENORMAL_FLOOR {
                hpf_lp = 0.0;
            }
            let inject = 0.5 * (pre - hpf_lp);

            let mut d = [0.0_f64; 4];
            for i in 0..4 {
                let raw = tanks[i][tank_idx[i]];
                let next_damp = (1.0 - lpf_pole) * raw + lpf_pole * damp[i];
                damp[i] = if next_damp.abs() < DENORMAL_FLOOR {
                    0.0
                } else {
                    next_damp
                };
                d[i] = damp[i] * gains[i];
            }

            let [d0, d1, d2, d3] = d;
            // Orthonormal 4x4 Hadamard feedback matrix.
            let fb = [
                0.5 * (d0 + d1 + d2 + d3),
                0.5 * (d0 - d1 + d2 - d3),
                0.5 * (d0 + d1 - d2 - d3),
                0.5 * (d0 - d1 - d2 + d3),
            ];

            for i in 0..4 {
                tanks[i][tank_idx[i]] = fb[i] + inject;
                tank_idx[i] += 1;
                if tank_idx[i] == tank_lens[i] {
                    tank_idx[i] = 0;
                }
            }

            let wet_l = 0.5 * (d0 + d2 - d1 + d3) * REVERB_TAP_NORM;
            let wet_r = 0.5 * (d0 - d2 + d1 + d3) * REVERB_TAP_NORM;

            let duck_gain = if mix_glue > GLUE_EPS {
                let sq = dry_out * dry_out;
                let dc = if sq > duck_env_sq { duck_att } else { duck_rel };
                duck_env_sq = dc * duck_env_sq + (1.0 - dc) * sq;
                let env = duck_env_sq.sqrt();
                let vocal_act =
                    ((env - 0.35 * duck_ref_rms) / (0.85 * duck_ref_rms)).clamp(0.0, 1.0);
                let duck_db = REVERB_DUCK_MAX_DB * mix_glue * vocal_act;
                10.0_f64.powf(-duck_db / 20.0)
            } else {
                1.0
            };

            (wet_l * wet_gain * duck_gain, wet_r * wet_gain * duck_gain)
        } else {
            (0.0, 0.0)
        };

        out.push(soft_limit_export(f64_to_finite_f32(
            dry_out + er_l + wet_l_out,
        )));
        out.push(soft_limit_export(f64_to_finite_f32(
            dry_out + er_r + wet_r_out,
        )));
    }

    out
}

fn block_rms_percentile(samples: &[f64], sr: f64, fraction: f64) -> f64 {
    if samples.is_empty() || sr <= 0.0 {
        return 0.0;
    }
    let block_len = ((sr * BLOCK_MS) / 1_000.0).round().max(1.0) as usize;
    let mut rms_values = Vec::with_capacity(samples.len().div_ceil(block_len));
    for chunk in samples.chunks(block_len) {
        let mut sum_sq = 0.0_f64;
        for &sample in chunk {
            sum_sq += sample * sample;
        }
        rms_values.push((sum_sq / chunk.len() as f64).sqrt());
    }
    rms_values.sort_by(f64::total_cmp);
    percentile_sorted(&rms_values, fraction)
}

fn percentile_sorted(sorted: &[f64], fraction: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    if sorted.len() == 1 {
        return sorted[0];
    }
    let pos = ((sorted.len() - 1) as f64) * fraction.clamp(0.0, 1.0);
    let lo = pos.floor() as usize;
    let hi = (lo + 1).min(sorted.len() - 1);
    let t = pos - lo as f64;
    sorted[lo] * (1.0 - t) + sorted[hi] * t
}

#[inline]
fn smoothing_coeff(time_ms: f64, sr: f64) -> f64 {
    (-1.0 / (time_ms * 0.001 * sr).max(1e-6)).exp()
}

#[inline]
fn f64_to_finite_f32(value: f64) -> f32 {
    if !value.is_finite() {
        0.0
    } else {
        value.clamp(-f64::from(f32::MAX), f64::from(f32::MAX)) as f32
    }
}

#[inline]
fn sanitize_unit_f64(value: f32) -> f64 {
    if !value.is_finite() || value <= 0.0 {
        0.0
    } else if value >= 1.0 {
        1.0
    } else {
        f64::from(value)
    }
}

#[inline]
fn sanitize_pos_f64(value: f32) -> f64 {
    if value.is_finite() && value > 0.0 {
        f64::from(value)
    } else {
        0.0
    }
}

#[inline]
fn sample_telemetry_linear(values: &[f32], hop: usize, sample_idx: usize) -> Option<f64> {
    if hop == 0 || values.is_empty() {
        return None;
    }
    let k = sample_idx / hop;
    if k >= values.len() {
        return Some(0.0);
    }
    let v0 = sanitize_unit_f64(values[k]);
    let v1 = if k + 1 < values.len() {
        sanitize_unit_f64(values[k + 1])
    } else {
        0.0
    };
    let frac = (sample_idx % hop) as f64 / hop as f64;
    Some(v0 + (v1 - v0) * frac)
}

#[inline]
fn sample_voiced_conf(
    telemetry: Option<&VocalPitchTelemetry<'_>>,
    sample_idx: usize,
) -> Option<f64> {
    let t = telemetry?;
    sample_telemetry_linear(t.frame_voiced_conf, t.hop_samples, sample_idx)
}

#[inline]
fn sample_air_gate(telemetry: Option<&VocalPitchTelemetry<'_>>, sample_idx: usize) -> f64 {
    let Some(t) = telemetry else {
        return 1.0;
    };
    if t.hop_samples == 0 {
        return 1.0;
    }
    let v_gate = sample_telemetry_linear(t.frame_voiced_conf, t.hop_samples, sample_idx)
        .map_or(1.0, |conf| ((conf - 0.35) / 0.25).clamp(0.0, 1.0));
    let s_gate = sample_telemetry_linear(t.frame_sibilant_prob, t.hop_samples, sample_idx)
        .map_or(1.0, |sib| (1.0 - sib).clamp(0.0, 1.0));
    v_gate * s_gate * s_gate
}
