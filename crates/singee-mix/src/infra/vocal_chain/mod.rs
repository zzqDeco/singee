//! Offline mono-to-stereo studio vocal polish chain with phrase-aware VAD and reverb-send gating.

use std::f64::consts::TAU;

use crate::domain::{MixError, VocalPolishChainParams, VocalPolishPort, compute_active_rms};
use crate::infra::biquad::Biquad;
use singee_core_shared::limits::soft_limit_export;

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

        apply_downward_expander(&mut buf, sr, input_active_rms, f64::from(params.denoise));
        let tilt_deficit_db = measure_active_tilt_deficit_db(&buf, sr, input_active_rms);
        apply_five_band_eq(
            &mut buf,
            sr,
            f64::from(params.preset_warmth),
            f64::from(params.clarity),
            tilt_deficit_db,
        );
        apply_deesser(&mut buf, sr);
        let vad_gain =
            compute_phrase_vad_envelope(&buf, sr, input_active_rms, f64::from(params.denoise));
        apply_optical_compressor(&mut buf, sample_rate_hz, input_active_rms);
        render_stereo_reverb_and_limit(&buf, &vad_gain, sr, f64::from(params.reverb))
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

fn apply_downward_expander(buf: &mut [f64], sr: f64, input_active_rms: f64, denoise: f64) {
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

    for sample in buf.iter_mut() {
        let sq = *sample * *sample;
        let det_coeff = if sq > env_sq { det_att } else { det_rel };
        env_sq = det_coeff * env_sq + (1.0 - det_coeff) * sq;
        let env = env_sq.sqrt().max(ENV_DB_FLOOR);
        let under_db = thresh_db - 20.0 * env.log10();

        let gr_db = if under_db <= -half_knee {
            0.0
        } else if under_db < half_knee {
            let t = under_db + half_knee;
            slope * (t * t) / (2.0 * EXPANDER_KNEE_DB)
        } else {
            slope * under_db
        }
        .min(max_reduction_db);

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

fn measure_active_tilt_deficit_db(buf: &[f64], sr: f64, input_active_rms: f64) -> f64 {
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
    (tilt_db - TILT_NOMINAL_VOCAL_DB).clamp(0.0, TILT_MAX_DEFICIT_DB)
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

fn compute_phrase_vad_envelope(
    buf: &[f64],
    sr: f64,
    input_active_rms: f64,
    denoise: f64,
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

    let core_active: Vec<bool> = core_rms.iter().map(|&r| r >= core_thresh).collect();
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
    let floor_db = VAD_FLOOR_BASE_DB + VAD_FLOOR_RANGE_DB * denoise.clamp(0.0, 1.0);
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

fn apply_optical_compressor(buf: &mut [f64], sample_rate_hz: u32, input_active_rms: f64) {
    if !input_active_rms.is_finite() || input_active_rms <= ENV_DB_FLOOR {
        return;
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
    }
}

fn render_stereo_reverb_and_limit(buf: &[f64], vad_gain: &[f64], sr: f64, reverb: f64) -> Vec<f32> {
    debug_assert_eq!(buf.len(), vad_gain.len());
    let mut out = Vec::with_capacity(buf.len() * 2);
    if reverb <= 0.0 {
        for (&sample, &g) in buf.iter().zip(vad_gain) {
            let limited = soft_limit_export(f64_to_finite_f32(sample * g));
            out.push(limited);
            out.push(limited);
        }
        return out;
    }

    let wet_gain = REVERB_WET_GAIN_SCALE * reverb.powf(REVERB_WET_GAIN_EXPONENT);
    let delay_scale = (sr / REFERENCE_SAMPLE_RATE_HZ).min(MAX_DELAY_SCALE);
    let pre_delay_len =
        ((REVERB_PREDELAY_SAMPLES_48K as f64 * delay_scale).round() as usize).max(1);
    let tank_lens =
        REVERB_TANK_DELAYS_48K.map(|len| ((len as f64 * delay_scale).round() as usize).max(1));
    let gains = tank_lens.map(|len| 10.0_f64.powf(-3.0 * (len as f64) / (sr * REVERB_RT60_SECS)));

    let hpf_fc = REVERB_HPF_HZ.min(0.45 * sr);
    let lpf_fc = REVERB_DAMP_LPF_HZ.min(0.45 * sr);
    let hpf_pole = (-TAU * hpf_fc / sr).exp();
    let lpf_pole = (-TAU * lpf_fc / sr).exp();

    let mut pre_buf = vec![0.0_f64; pre_delay_len];
    let mut pre_idx = 0usize;
    let mut hpf_lp = 0.0_f64;

    let mut tanks = tank_lens.map(|len| vec![0.0_f64; len]);
    let mut tank_idx = [0usize; 4];
    let mut damp = [0.0_f64; 4];

    for (&dry, &g) in buf.iter().zip(vad_gain) {
        let dry_out = dry * g;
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

        out.push(soft_limit_export(f64_to_finite_f32(
            dry_out + wet_l * wet_gain,
        )));
        out.push(soft_limit_export(f64_to_finite_f32(
            dry_out + wet_r * wet_gain,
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
