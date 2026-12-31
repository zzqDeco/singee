//! Pure-Rust VoxGlue v4 171-dim acoustic feature extractor and DiffVoxConsole v4 DSP renderer.
//!
//! Zero external crate dependencies (pure iterative radix-2 FFT + minimum-phase cepstral EQ +
//! split-band De-Esser + optical vocal compressor + Abbey Road damped FDN/ER FFT convolution +
//! 75%-overlap Mid-channel BGM pocket carver). Strictly non-RT control/render-plane DSP.

use std::f64::consts::{PI, TAU};
use std::sync::OnceLock;

use crate::domain::{
    MixError, VOXGLUE_V4_BGM_CUT_BANDS, VOXGLUE_V4_FEATURE_DIM, VOXGLUE_V4_GLOBAL_PARAMS,
    VOXGLUE_V4_HOP_LENGTH, VOXGLUE_V4_OVERLAP_FRAMES, VOXGLUE_V4_SAMPLE_RATE_HZ,
    VOXGLUE_V4_VOCAL_EQ_BANDS, VOXGLUE_V4_VOCAL_EQ_FRAMES, VOXGLUE_V4_WINDOW_FRAMES,
    VOXGLUE_V5_GLOBAL_PARAMS, VoxGlueConsoleOutput, VoxGlueConsolePort, VoxGlueCurvePredictions,
    VoxGlueRenderControls, VoxGlueWindowBatch,
};

const N_FFT: usize = 2048;
const N_FREQS: usize = N_FFT / 2 + 1; // 1025
const HOP_LENGTH: usize = VOXGLUE_V4_HOP_LENGTH; // 960 (50 Hz @ 48 kHz)
const BGM_CARVE_HOP: usize = N_FFT / 4; // 512 (75% overlap COLA)
const WIN_FRAMES: usize = VOXGLUE_V4_WINDOW_FRAMES; // 500
const OV_FRAMES: usize = VOXGLUE_V4_OVERLAP_FRAMES; // 100
const WIN_SAMPLES: usize = WIN_FRAMES * HOP_LENGTH; // 480_000 (10.0 s)
const OV_SAMPLES: usize = OV_FRAMES * HOP_LENGTH; // 96_000 (2.0 s)
const HOP_SAMPLES: usize = WIN_SAMPLES - OV_SAMPLES; // 384_000 (8.0 s)
const ENV_HOP: usize = 480; // 10 ms @ 48 kHz
const REVERB_IR_LEN: usize = 96_000; // 2.0 s @ 48 kHz
const IR_FFT_LEN: usize = 131_072; // 2^17 (exact match to _smooth_conv_len(96_000))
const CONV_FFT_LEN: usize = 262_144; // 2^18 for overlap-add block convolution
const CONV_BLOCK_LEN: usize = CONV_FFT_LEN - REVERB_IR_LEN; // 166_144 samples per block

const NUM_VOCAL_ERB: usize = 64;
const NUM_BGM_ERB: usize = 48;

const EPS: f64 = 1e-8;
const DB_FLOOR: f64 = -80.0;
const DB_NORM_CENTER: f64 = -30.0;
const DB_NORM_SCALE: f64 = 25.0;
const LIMITER_CEILING: f64 = 0.891_250_938_133_745_6; // 10^(-1/20) = -1.0 dBFS

const VOCAL_EQ_CENTERS_HZ: [f64; VOXGLUE_V4_VOCAL_EQ_BANDS] = [
    80.0, 140.0, 250.0, 420.0, 700.0, 1150.0, 1850.0, 2900.0, 4500.0, 7000.0, 10500.0, 14000.0,
];

const BGM_MID_CUT_CENTERS_HZ: [f64; VOXGLUE_V4_BGM_CUT_BANDS] =
    [280.0, 460.0, 750.0, 1200.0, 1950.0, 3000.0, 4400.0, 6000.0];

/// Self-contained iterative radix-2 Cooley-Tukey FFT supporting arbitrary power-of-2 sizes.
pub(crate) struct Radix2Fft {
    n: usize,
    cos_table: Vec<f64>,
    sin_table: Vec<f64>,
    rfft_cos: Vec<f64>,
    rfft_sin: Vec<f64>,
}

impl Radix2Fft {
    pub(crate) fn new(n: usize) -> Self {
        assert!(
            n >= 2 && n.is_power_of_two(),
            "FFT size must be power of 2 >= 2"
        );
        let half = n / 2;
        let mut cos_table = vec![0.0_f64; half];
        let mut sin_table = vec![0.0_f64; half];
        for k in 0..half {
            let angle = TAU * (k as f64) / (n as f64);
            let (s, c) = angle.sin_cos();
            cos_table[k] = c;
            sin_table[k] = s;
        }
        let two_n = (2 * n) as f64;
        let mut rfft_cos = vec![0.0_f64; n];
        let mut rfft_sin = vec![0.0_f64; n];
        for k in 0..n {
            let angle = TAU * (k as f64) / two_n;
            let (s, c) = angle.sin_cos();
            rfft_cos[k] = c;
            rfft_sin[k] = s;
        }
        Self {
            n,
            cos_table,
            sin_table,
            rfft_cos,
            rfft_sin,
        }
    }

    pub(crate) fn transform(&self, re: &mut [f64], im: &mut [f64], inverse: bool) {
        let n = self.n;
        debug_assert_eq!(re.len(), n);
        debug_assert_eq!(im.len(), n);
        let half_n = n >> 1;

        let mut j = 0usize;
        for i in 1..n {
            let mut bit = half_n;
            while j & bit != 0 {
                j ^= bit;
                bit >>= 1;
            }
            j ^= bit;
            if i < j {
                re.swap(i, j);
                im.swap(i, j);
            }
        }

        let sign = if inverse { 1.0 } else { -1.0 };
        let mut len = 2usize;
        while len <= n {
            let half = len >> 1;
            let twiddle_step = n / len;
            let mut start = 0usize;
            while start < n {
                for k in 0..half {
                    let tw_idx = k * twiddle_step;
                    let w_re = self.cos_table[tw_idx];
                    let w_im = sign * self.sin_table[tw_idx];
                    let u_idx = start + k;
                    let v_idx = u_idx + half;
                    let v_re = re[v_idx];
                    let v_im = im[v_idx];
                    let t_re = w_re * v_re - w_im * v_im;
                    let t_im = w_re * v_im + w_im * v_re;
                    let u_re = re[u_idx];
                    let u_im = im[u_idx];
                    re[u_idx] = u_re + t_re;
                    im[u_idx] = u_im + t_im;
                    re[v_idx] = u_re - t_re;
                    im[v_idx] = u_im - t_im;
                }
                start += len;
            }
            len <<= 1;
        }

        if inverse {
            let inv_n = 1.0 / (n as f64);
            for (r, x) in re.iter_mut().zip(im.iter_mut()) {
                *r *= inv_n;
                *x *= inv_n;
            }
        }
    }

    /// Zero-allocation real-input forward FFT returning `n/2 + 1` complex bins `(re, im)` using
    /// caller-provided `n/2`-element scratch buffers and precomputed twiddles.
    pub(crate) fn rfft_via_half_with_scratch(
        half_fft: &Radix2Fft,
        input: &[f64],
        out_re: &mut [f64],
        out_im: &mut [f64],
        z_re: &mut [f64],
        z_im: &mut [f64],
    ) {
        let half = half_fft.n;
        let n = half * 2;
        debug_assert_eq!(input.len(), n);
        debug_assert_eq!(out_re.len(), half + 1);
        debug_assert_eq!(out_im.len(), half + 1);
        debug_assert_eq!(z_re.len(), half);
        debug_assert_eq!(z_im.len(), half);

        for i in 0..half {
            z_re[i] = input[2 * i];
            z_im[i] = input[2 * i + 1];
        }
        half_fft.transform(z_re, z_im, false);

        out_re[0] = z_re[0] + z_im[0];
        out_im[0] = 0.0;
        out_re[half] = z_re[0] - z_im[0];
        out_im[half] = 0.0;

        for k in 1..half {
            let nk = half - k;
            let xr = 0.5 * (z_re[k] + z_re[nk]);
            let xi = 0.5 * (z_im[k] - z_im[nk]);
            let yr = 0.5 * (z_im[k] + z_im[nk]);
            let yi = -0.5 * (z_re[k] - z_re[nk]);

            let c = half_fft.rfft_cos[k];
            let s = -half_fft.rfft_sin[k];
            out_re[k] = xr + (c * yr - s * yi);
            out_im[k] = xi + (s * yr + c * yi);
        }
    }

    /// Computes real-input forward FFT returning `n/2 + 1` complex bins `(re, im)` using an
    /// `n/2`-point complex FFT (2x faster than full complex FFT for real signals).
    pub(crate) fn rfft_via_half(
        half_fft: &Radix2Fft,
        input: &[f64],
        out_re: &mut [f64],
        out_im: &mut [f64],
    ) {
        let mut z_re = vec![0.0_f64; half_fft.n];
        let mut z_im = vec![0.0_f64; half_fft.n];
        Self::rfft_via_half_with_scratch(half_fft, input, out_re, out_im, &mut z_re, &mut z_im);
    }

    /// Zero-allocation conjugate-symmetric inverse real FFT from `n/2 + 1` bins into `n` real
    /// samples using caller-provided `n/2`-element scratch buffers and precomputed twiddles.
    pub(crate) fn irfft_via_half_with_scratch(
        half_fft: &Radix2Fft,
        spec_re: &[f64],
        spec_im: &[f64],
        out_real: &mut [f64],
        z_re: &mut [f64],
        z_im: &mut [f64],
    ) {
        let half = half_fft.n;
        let n = half * 2;
        debug_assert_eq!(spec_re.len(), half + 1);
        debug_assert_eq!(spec_im.len(), half + 1);
        debug_assert_eq!(out_real.len(), n);
        debug_assert_eq!(z_re.len(), half);
        debug_assert_eq!(z_im.len(), half);

        z_re[0] = 0.5 * (spec_re[0] + spec_re[half]);
        z_im[0] = 0.5 * (spec_re[0] - spec_re[half]);

        for k in 1..half {
            let nk = half - k;
            let ar = spec_re[k];
            let ai = spec_im[k];
            let br = spec_re[nk];
            let bi = -spec_im[nk];

            let even_r = 0.5 * (ar + br);
            let even_i = 0.5 * (ai + bi);
            let odd_r = 0.5 * (ar - br);
            let odd_i = 0.5 * (ai - bi);

            let c = half_fft.rfft_cos[k];
            let s = half_fft.rfft_sin[k];
            let w_odd_r = c * odd_r - s * odd_i;
            let w_odd_i = s * odd_r + c * odd_i;

            // Z[k] = E[k] + j * W_N^{+k} * O[k]
            z_re[k] = even_r - w_odd_i;
            z_im[k] = even_i + w_odd_r;
        }

        half_fft.transform(z_re, z_im, true);
        for i in 0..half {
            out_real[2 * i] = z_re[i];
            out_real[2 * i + 1] = z_im[i];
        }
    }

    /// Computes conjugate-symmetric inverse real FFT from `n/2 + 1` bins into `n` real samples.
    pub(crate) fn irfft_via_half(
        half_fft: &Radix2Fft,
        spec_re: &[f64],
        spec_im: &[f64],
        out_real: &mut [f64],
    ) {
        let mut z_re = vec![0.0_f64; half_fft.n];
        let mut z_im = vec![0.0_f64; half_fft.n];
        Self::irfft_via_half_with_scratch(
            half_fft, spec_re, spec_im, out_real, &mut z_re, &mut z_im,
        );
    }
}

struct VoxGluePrecomputedTables {
    fft_half_2048: Radix2Fft,
    fft_half_conv: Radix2Fft,
    hann_2048: [f64; N_FFT],
    // ERB filterbanks stored as compact sparse non-zero runs per band for fast matmul.
    erb_64: Vec<Vec<(usize, f64)>>,
    erb_48: Vec<Vec<(usize, f64)>>,
    // Subharmonic F0 & sibilance bin indices
    f0_bins: Vec<usize>,
    log_f0_grid: Vec<f64>,
    f0_idx1: Vec<usize>,
    f0_idx2: Vec<usize>,
    f0_idx3: Vec<usize>,
    sib_bins: Vec<usize>,
    // Minimum-phase cepstral EQ bases: [band][freq_bin] (heap-backed to keep thread stacks tiny)
    vocal_eq_real_basis: Vec<[f64; N_FREQS]>,
    vocal_eq_imag_basis: Vec<[f64; N_FREQS]>,
    bgm_cut_real_basis: Vec<[f64; N_FREQS]>,
    bgm_cut_imag_basis: Vec<[f64; N_FREQS]>,
    // Abbey Road v4 deterministic diffuse reverb carriers + 6.5 kHz LP 8-tap stereo ER
    rev_lo_l: Vec<f32>,
    rev_hi_l: Vec<f32>,
    rev_lo_r: Vec<f32>,
    rev_hi_r: Vec<f32>,
    er_ir_l: Vec<f32>,
    er_ir_r: Vec<f32>,
}

static TABLES: OnceLock<Box<VoxGluePrecomputedTables>> = OnceLock::new();

fn tables() -> &'static VoxGluePrecomputedTables {
    TABLES.get_or_init(|| Box::new(VoxGluePrecomputedTables::build()))
}

impl VoxGluePrecomputedTables {
    fn build() -> Self {
        let sr = f64::from(VOXGLUE_V4_SAMPLE_RATE_HZ);
        let fft_half_2048 = Radix2Fft::new(N_FFT / 2);
        let fft_half_ir = Radix2Fft::new(IR_FFT_LEN / 2);
        let fft_half_conv = Radix2Fft::new(CONV_FFT_LEN / 2);

        let mut hann_2048 = [0.0_f64; N_FFT];
        for (i, slot) in hann_2048.iter_mut().enumerate() {
            *slot = 0.5 * (1.0 - (TAU * (i as f64) / (N_FFT as f64)).cos());
        }

        let erb_64 = build_erb_filterbank_sparse(sr, N_FFT, NUM_VOCAL_ERB, 50.0, sr * 0.45);
        let erb_48 = build_erb_filterbank_sparse(sr, N_FFT, NUM_BGM_ERB, 50.0, sr * 0.45);

        let bin_hz = sr / (N_FFT as f64);
        let max_bin = N_FREQS - 1;
        let mut f0_bins = Vec::new();
        let mut log_f0_grid = Vec::new();
        let mut f0_idx1 = Vec::new();
        let mut f0_idx2 = Vec::new();
        let mut f0_idx3 = Vec::new();
        let mut sib_bins = Vec::new();
        let log_f0_denom = (1100.0_f64 / 55.0).log2();

        for k in 0..N_FREQS {
            let f = (k as f64) * (sr * 0.5) / ((N_FREQS - 1) as f64);
            if (70.0..=1100.0).contains(&f) {
                f0_bins.push(k);
                let lf = ((f.max(1.0) / 55.0).log2() / log_f0_denom).clamp(0.0, 1.0);
                log_f0_grid.push(lf);
                f0_idx1.push(((f / bin_hz).round() as usize).min(max_bin));
                f0_idx2.push((((2.0 * f) / bin_hz).round() as usize).min(max_bin));
                f0_idx3.push((((3.0 * f) / bin_hz).round() as usize).min(max_bin));
            }
            if (5200.0..=10500.0).contains(&f) {
                sib_bins.push(k);
            }
        }

        let (vocal_eq_real_basis, vocal_eq_imag_basis) =
            build_min_phase_bases(&fft_half_2048, sr, &VOCAL_EQ_CENTERS_HZ);
        let (bgm_cut_real_basis, bgm_cut_imag_basis) =
            build_min_phase_bases(&fft_half_2048, sr, &BGM_MID_CUT_CENTERS_HZ);

        // Deterministic decorrelated Gaussian reverb noise carriers (Abbey Road 220 Hz - 6.5 kHz)
        let mut rng = SplitMix64::new(2026_1224);
        let raw_l = rng.gaussian_vec(REVERB_IR_LEN);
        let raw_r = rng.gaussian_vec(REVERB_IR_LEN);

        let predelay = (0.028 * sr) as usize;
        let onset_samples = 0.015 * sr;
        let mut onset = vec![0.0_f64; REVERB_IR_LEN];
        for (i, slot) in onset.iter_mut().enumerate() {
            *slot = (((i as f64) - (predelay as f64)) / onset_samples).clamp(0.0, 1.0);
        }

        let ir_bins = IR_FFT_LEN / 2 + 1;
        let mut lo_mask = vec![0.0_f64; ir_bins];
        let mut hi_mask = vec![0.0_f64; ir_bins];
        let mut lp_er = vec![0.0_f64; ir_bins];
        for k in 0..ir_bins {
            let f = (k as f64) * (sr * 0.5) / ((ir_bins - 1) as f64);
            let hi = sigmoid((f - 3500.0) / 800.0);
            let lo = 1.0 - hi;
            let hp_abbey = 1.0 / (1.0 + (220.0 / f.max(1.0)).powi(4)).sqrt();
            let lp_abbey = 1.0 / (1.0 + (f / 6500.0).powi(4)).sqrt();
            let abbey = hp_abbey * lp_abbey;
            lo_mask[k] = lo * abbey;
            hi_mask[k] = hi * abbey;
            lp_er[k] = lp_abbey;
        }

        let (rev_lo_l, rev_hi_l) =
            split_reverb_carrier(&fft_half_ir, &raw_l, &lo_mask, &hi_mask, &onset);
        let (rev_lo_r, rev_hi_r) =
            split_reverb_carrier(&fft_half_ir, &raw_r, &lo_mask, &hi_mask, &onset);

        let er_taps_l = [(11.4, 0.42), (18.5, -0.31), (27.6, 0.24), (37.2, 0.17)];
        let er_taps_r = [(12.8, 0.40), (20.4, 0.30), (30.0, -0.23), (39.0, 0.16)];
        let er_ir_l = build_filtered_er(&fft_half_ir, &er_taps_l, &lp_er, sr);
        let er_ir_r = build_filtered_er(&fft_half_ir, &er_taps_r, &lp_er, sr);

        Self {
            fft_half_2048,
            fft_half_conv,
            hann_2048,
            erb_64,
            erb_48,
            f0_bins,
            log_f0_grid,
            f0_idx1,
            f0_idx2,
            f0_idx3,
            sib_bins,
            vocal_eq_real_basis,
            vocal_eq_imag_basis,
            bgm_cut_real_basis,
            bgm_cut_imag_basis,
            rev_lo_l,
            rev_hi_l,
            rev_lo_r,
            rev_hi_r,
            er_ir_l,
            er_ir_r,
        }
    }
}

struct SplitMix64 {
    state: u64,
}

impl SplitMix64 {
    fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    fn next_unit_open(&mut self) -> f64 {
        let bits = self.next_u64() >> 11;
        ((bits as f64) + 0.5) * (1.0 / ((1u64 << 53) as f64))
    }

    fn gaussian_vec(&mut self, len: usize) -> Vec<f64> {
        let mut out = Vec::with_capacity(len);
        while out.len() < len {
            let u1 = self.next_unit_open().max(1e-12);
            let u2 = self.next_unit_open();
            let r = (-2.0 * u1.ln()).sqrt();
            let theta = TAU * u2;
            out.push(r * theta.cos());
            if out.len() < len {
                out.push(r * theta.sin());
            }
        }
        out
    }
}

fn split_reverb_carrier(
    fft_half_ir: &Radix2Fft,
    raw: &[f64],
    lo_mask: &[f64],
    hi_mask: &[f64],
    onset: &[f64],
) -> (Vec<f32>, Vec<f32>) {
    let ir_bins = IR_FFT_LEN / 2 + 1;
    let mut padded = vec![0.0_f64; IR_FFT_LEN];
    padded[..raw.len()].copy_from_slice(raw);
    let mut spec_re = vec![0.0_f64; ir_bins];
    let mut spec_im = vec![0.0_f64; ir_bins];
    Radix2Fft::rfft_via_half(fft_half_ir, &padded, &mut spec_re, &mut spec_im);

    let mut filt_re = vec![0.0_f64; ir_bins];
    let mut filt_im = vec![0.0_f64; ir_bins];
    let mut time_buf = vec![0.0_f64; IR_FFT_LEN];

    for k in 0..ir_bins {
        filt_re[k] = spec_re[k] * lo_mask[k];
        filt_im[k] = spec_im[k] * lo_mask[k];
    }
    Radix2Fft::irfft_via_half(fft_half_ir, &filt_re, &filt_im, &mut time_buf);
    let mut lo = vec![0.0_f64; REVERB_IR_LEN];
    let mut lo_sq = 0.0_f64;
    for i in 0..REVERB_IR_LEN {
        let v = time_buf[i] * onset[i];
        lo[i] = v;
        lo_sq += v * v;
    }
    let inv_lo = 1.0 / (lo_sq.sqrt() + EPS);

    for k in 0..ir_bins {
        filt_re[k] = spec_re[k] * hi_mask[k];
        filt_im[k] = spec_im[k] * hi_mask[k];
    }
    Radix2Fft::irfft_via_half(fft_half_ir, &filt_re, &filt_im, &mut time_buf);
    let mut hi = vec![0.0_f64; REVERB_IR_LEN];
    let mut hi_sq = 0.0_f64;
    for i in 0..REVERB_IR_LEN {
        let v = time_buf[i] * onset[i];
        hi[i] = v;
        hi_sq += v * v;
    }
    let inv_hi = 1.0 / (hi_sq.sqrt() + EPS);

    (
        lo.into_iter().map(|v| (v * inv_lo) as f32).collect(),
        hi.into_iter().map(|v| (v * inv_hi) as f32).collect(),
    )
}

fn build_filtered_er(
    fft_half_ir: &Radix2Fft,
    taps: &[(f64, f64)],
    lp_er: &[f64],
    sr: f64,
) -> Vec<f32> {
    let ir_bins = IR_FFT_LEN / 2 + 1;
    let mut padded = vec![0.0_f64; IR_FFT_LEN];
    for &(ms, gain) in taps {
        let idx = ((ms * 0.001 * sr).round() as usize).clamp(1, REVERB_IR_LEN - 1);
        padded[idx] = gain;
    }
    let mut spec_re = vec![0.0_f64; ir_bins];
    let mut spec_im = vec![0.0_f64; ir_bins];
    Radix2Fft::rfft_via_half(fft_half_ir, &padded, &mut spec_re, &mut spec_im);
    for k in 0..ir_bins {
        spec_re[k] *= lp_er[k];
        spec_im[k] *= lp_er[k];
    }
    let mut time_buf = vec![0.0_f64; IR_FFT_LEN];
    Radix2Fft::irfft_via_half(fft_half_ir, &spec_re, &spec_im, &mut time_buf);
    time_buf[..REVERB_IR_LEN]
        .iter()
        .map(|&v| v as f32)
        .collect()
}

#[inline]
fn hz_to_erb(hz: f64) -> f64 {
    21.4 * (1.0 + 0.00437 * hz).log10()
}

#[inline]
fn erb_to_hz(erb: f64) -> f64 {
    (10.0_f64.powf(erb / 21.4) - 1.0) / 0.00437
}

fn build_erb_filterbank_sparse(
    sample_rate_hz: f64,
    n_fft: usize,
    num_bands: usize,
    f_min: f64,
    f_max: f64,
) -> Vec<Vec<(usize, f64)>> {
    let n_freqs = n_fft / 2 + 1;
    let max_hz = f_max.min(sample_rate_hz * 0.48);
    let freqs: Vec<f64> = (0..n_freqs)
        .map(|k| (k as f64) * (sample_rate_hz * 0.5) / ((n_freqs - 1) as f64))
        .collect();
    let erb_min = hz_to_erb(f_min);
    let erb_max = hz_to_erb(max_hz);
    let hz_points: Vec<f64> = (0..(num_bands + 2))
        .map(|i| {
            let t = (i as f64) / ((num_bands + 1) as f64);
            erb_to_hz(erb_min + t * (erb_max - erb_min))
        })
        .collect();

    let mut bands = Vec::with_capacity(num_bands);
    for b in 0..num_bands {
        let left = hz_points[b];
        let center = hz_points[b + 1];
        let right = hz_points[b + 2];
        let up_denom = (center - left).max(1e-6);
        let down_denom = (right - center).max(1e-6);
        let mut weights = Vec::new();
        let mut sum = 0.0_f64;
        for (k, &f) in freqs.iter().enumerate() {
            let up = (f - left) / up_denom;
            let down = (right - f) / down_denom;
            let tri = up.min(down).max(0.0);
            if tri > 0.0 {
                weights.push((k, tri));
                sum += tri;
            }
        }
        if sum > 1e-6 {
            let inv = 1.0 / sum;
            for (_, w) in &mut weights {
                *w *= inv;
            }
        } else {
            let mut best_k = 0usize;
            let mut best_dist = f64::INFINITY;
            for (k, &f) in freqs.iter().enumerate() {
                let d = (f - center).abs();
                if d < best_dist {
                    best_dist = d;
                    best_k = k;
                }
            }
            weights.clear();
            weights.push((best_k, 1.0));
        }
        bands.push(weights);
    }
    bands
}

fn build_min_phase_bases(
    fft_half_2048: &Radix2Fft,
    sr: f64,
    centers_hz: &[f64],
) -> (Vec<[f64; N_FREQS]>, Vec<[f64; N_FREQS]>) {
    let k_bands = centers_hz.len();
    let log10_over_20 = 10.0_f64.ln() / 20.0;
    let mut log_f = vec![0.0_f64; N_FREQS];
    for (k, slot) in log_f.iter_mut().enumerate() {
        let f = (k as f64) * (sr * 0.5) / ((N_FREQS - 1) as f64);
        *slot = f.max(20.0).log2();
    }
    let log_c: Vec<f64> = centers_hz.iter().map(|&hz| hz.max(20.0).log2()).collect();

    let mut lifter = vec![0.0_f64; N_FFT];
    lifter[0] = 1.0;
    for slot in &mut lifter[1..(N_FFT / 2)] {
        *slot = 2.0;
    }
    lifter[N_FFT / 2] = 1.0;

    let mut real_basis = vec![[0.0_f64; N_FREQS]; k_bands];
    let mut imag_basis = vec![[0.0_f64; N_FREQS]; k_bands];
    let mut mag_re = vec![0.0_f64; N_FREQS];
    let zero_im = vec![0.0_f64; N_FREQS];
    let mut cep = vec![0.0_f64; N_FFT];
    let mut out_re = vec![0.0_f64; N_FREQS];
    let mut out_im = vec![0.0_f64; N_FREQS];

    for i in 0..k_bands {
        let left = if i > 0 {
            log_c[i - 1]
        } else {
            log_c[i] - (log_c[i + 1] - log_c[i])
        };
        let center = log_c[i];
        let right = if i + 1 < k_bands {
            log_c[i + 1]
        } else {
            log_c[i] + (log_c[i] - log_c[i - 1])
        };
        let up_denom = (center - left).max(1e-4);
        let down_denom = (right - center).max(1e-4);
        for k in 0..N_FREQS {
            let lf = log_f[k];
            let mut tri = ((lf - left) / up_denom)
                .min((right - lf) / down_denom)
                .max(0.0);
            if i == 0 && lf < center {
                tri = 1.0;
            }
            if i + 1 == k_bands && lf > center {
                tri = 1.0;
            }
            mag_re[k] = tri * log10_over_20;
        }
        Radix2Fft::irfft_via_half(fft_half_2048, &mag_re, &zero_im, &mut cep);
        for n in 0..N_FFT {
            cep[n] *= lifter[n];
        }
        Radix2Fft::rfft_via_half(fft_half_2048, &cep, &mut out_re, &mut out_im);
        real_basis[i].copy_from_slice(&out_re);
        imag_basis[i].copy_from_slice(&out_im);
    }

    (real_basis, imag_basis)
}

#[inline]
fn sanitize_sample(x: f32) -> f64 {
    if x.is_finite() { f64::from(x) } else { 0.0 }
}

#[inline]
fn sigmoid(x: f64) -> f64 {
    if x >= 0.0 {
        1.0 / (1.0 + (-x).exp())
    } else {
        let e = x.exp();
        e / (1.0 + e)
    }
}

#[inline]
fn power_to_norm_db(power: f64) -> f64 {
    let db = (10.0 * power.max(EPS).log10()).clamp(DB_FLOOR, 12.0);
    (db - DB_NORM_CENTER) / DB_NORM_SCALE
}

#[inline]
fn amp_to_norm_db(amp: f64) -> f64 {
    let db = (20.0 * amp.max(EPS).log10()).clamp(DB_FLOOR, 6.0);
    (db - DB_NORM_CENTER) / DB_NORM_SCALE
}

#[inline]
fn differentiable_soft_limit(x: f64) -> f64 {
    let knee = 0.75 * LIMITER_CEILING;
    let headroom = LIMITER_CEILING - knee;
    let mag = x.abs();
    if mag <= knee {
        x
    } else {
        x.signum() * (knee + headroom * ((mag - knee) / headroom).tanh())
    }
}

fn quantile_linear(values: &[f64], q: f64) -> f64 {
    if values.is_empty() {
        return 0.0;
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(f64::total_cmp);
    if sorted.len() == 1 {
        return sorted[0];
    }
    let pos = ((sorted.len() - 1) as f64) * q.clamp(0.0, 1.0);
    let lo = pos.floor() as usize;
    let hi = (lo + 1).min(sorted.len() - 1);
    let frac = pos - (lo as f64);
    sorted[lo] * (1.0 - frac) + sorted[hi] * frac
}

fn compute_window_starts(n_total: usize) -> (Vec<usize>, usize) {
    if n_total <= WIN_SAMPLES {
        return (vec![0], WIN_SAMPLES);
    }
    let n_steps = (n_total - WIN_SAMPLES).div_ceil(HOP_SAMPLES);
    let starts: Vec<usize> = (0..=n_steps).map(|i| i * HOP_SAMPLES).collect();
    let n_pad = starts.last().copied().unwrap_or(0) + WIN_SAMPLES;
    (starts, n_pad)
}

fn compute_track_loudness_anchors(vocal_mono: &[f64], bgm_mid: &[f64]) -> (f64, f64) {
    let n_total = vocal_mono.len().min(bgm_mid.len());
    let n_frames = (n_total / HOP_LENGTH).max(1);
    let mut v_rms = Vec::with_capacity(n_frames);
    let mut b_rms = Vec::with_capacity(n_frames);
    let mut active_v = Vec::new();
    let mut v_max = 0.0_f64;
    for f in 0..n_frames {
        let start = f * HOP_LENGTH;
        let mut v_sq = 0.0_f64;
        let mut b_sq = 0.0_f64;
        for i in 0..HOP_LENGTH {
            let idx = start + i;
            let vs = if idx < vocal_mono.len() {
                vocal_mono[idx]
            } else {
                0.0
            };
            let bs = if idx < bgm_mid.len() {
                bgm_mid[idx]
            } else {
                0.0
            };
            v_sq += vs * vs;
            b_sq += bs * bs;
        }
        let vr = (v_sq / (HOP_LENGTH as f64)).max(EPS).sqrt();
        let br = (b_sq / (HOP_LENGTH as f64)).max(EPS).sqrt();
        if vr > v_max {
            v_max = vr;
        }
        v_rms.push(vr);
        b_rms.push(br);
    }
    let v_thr = (0.05 * v_max).max(1e-6);
    for &vr in &v_rms {
        if vr > v_thr {
            active_v.push(vr);
        }
    }
    let v_p90_lin = if active_v.len() >= 4 {
        quantile_linear(&active_v, 0.90)
    } else {
        quantile_linear(&v_rms, 0.90)
    };
    let b_p75_lin = quantile_linear(&b_rms, 0.75);
    (amp_to_norm_db(v_p90_lin), amp_to_norm_db(b_p75_lin))
}

fn stft_power_frames(
    t: &VoxGluePrecomputedTables,
    mono: &[f64],
    target_frames: usize,
) -> Vec<[f64; N_FREQS]> {
    let pad_total =
        ((target_frames.saturating_sub(1)) * HOP_LENGTH + N_FFT).saturating_sub(mono.len());
    let pad_left = pad_total / 2;

    let mut frame_buf = vec![0.0_f64; N_FFT];
    let mut out_re = vec![0.0_f64; N_FREQS];
    let mut out_im = vec![0.0_f64; N_FREQS];
    let mut z_re = vec![0.0_f64; N_FFT / 2];
    let mut z_im = vec![0.0_f64; N_FFT / 2];
    let mut power = vec![[0.0_f64; N_FREQS]; target_frames];
    let inv_nfft = 1.0 / (N_FFT as f64);

    for (frame_idx, p_row) in power.iter_mut().enumerate() {
        let base = frame_idx * HOP_LENGTH;
        for m in 0..N_FFT {
            let pos = base + m;
            let sample = if pos >= pad_left && pos - pad_left < mono.len() {
                mono[pos - pad_left]
            } else {
                0.0
            };
            frame_buf[m] = sample * t.hann_2048[m];
        }
        Radix2Fft::rfft_via_half_with_scratch(
            &t.fft_half_2048,
            &frame_buf,
            &mut out_re,
            &mut out_im,
            &mut z_re,
            &mut z_im,
        );
        for k in 0..N_FREQS {
            p_row[k] = (out_re[k] * out_re[k] + out_im[k] * out_im[k]) * inv_nfft;
        }
    }
    power
}

fn frame_rms_and_crest(mono: &[f64], target_frames: usize) -> (Vec<f64>, Vec<f64>) {
    let mut rms_norm = Vec::with_capacity(target_frames);
    let mut crest_norm = Vec::with_capacity(target_frames);
    for frame_idx in 0..target_frames {
        let start = frame_idx * HOP_LENGTH;
        let mut sq = 0.0_f64;
        let mut peak = 0.0_f64;
        for i in 0..HOP_LENGTH {
            let s = if start + i < mono.len() {
                mono[start + i]
            } else {
                0.0
            };
            sq += s * s;
            let a = s.abs();
            if a > peak {
                peak = a;
            }
        }
        let rms = (sq / (HOP_LENGTH as f64)).max(EPS).sqrt();
        let peak_clamped = peak.max(EPS);
        let crest_db = (20.0 * (peak_clamped / rms).max(1.0).log10()).clamp(0.0, 24.0);
        rms_norm.push(amp_to_norm_db(rms));
        crest_norm.push(crest_db / 12.0 - 1.0);
    }
    (rms_norm, crest_norm)
}

fn extract_window_features_v4(
    t: &VoxGluePrecomputedTables,
    v_win: &[f64],
    b_mid_win: &[f64],
    b_side_win: &[f64],
    v_p90: f64,
    b_p75: f64,
    out_flat: &mut Vec<f32>,
) {
    let v_power = stft_power_frames(t, v_win, WIN_FRAMES);
    let b_mid_power = stft_power_frames(t, b_mid_win, WIN_FRAMES);
    let b_side_power = stft_power_frames(t, b_side_win, WIN_FRAMES);

    let (v_rms, v_crest) = frame_rms_and_crest(v_win, WIN_FRAMES);
    let (b_rms, b_crest) = frame_rms_and_crest(b_mid_win, WIN_FRAMES);
    let (b_side_rms, _) = frame_rms_and_crest(b_side_win, WIN_FRAMES);

    let mut h_pow = [0.0_f64; N_FREQS];
    let f0_len = t.f0_bins.len();

    for frame in 0..WIN_FRAMES {
        let vp = &v_power[frame];
        let bmp = &b_mid_power[frame];
        let bsp = &b_side_power[frame];

        // 1. Vocal 64 ERB bands
        for band in &t.erb_64 {
            let mut sum = 0.0_f64;
            for &(k, w) in band {
                sum += vp[k] * w;
            }
            out_flat.push(power_to_norm_db(sum) as f32);
        }

        // 2. Vocal RMS, Crest, subharmonic F0, voicing, sibilance, v_p90, v_rel (7 scalars)
        // 3-bin max_pool1d (kernel_size=3, padding=1 with -inf padding at boundaries)
        h_pow[0] = vp[0].max(vp[1]);
        for k in 1..(N_FREQS - 1) {
            h_pow[k] = vp[k - 1].max(vp[k]).max(vp[k + 1]);
        }
        h_pow[N_FREQS - 1] = vp[N_FREQS - 2].max(vp[N_FREQS - 1]);

        let mut total_energy = 0.0_f64;
        for &p in vp {
            total_energy += p;
        }
        total_energy = total_energy.max(EPS);

        let mut band_energy = 0.0_f64;
        for &k in &t.f0_bins {
            band_energy += vp[k];
        }

        let mut sal_sum = 0.0_f64;
        let mut peak_val = f64::NEG_INFINITY;
        let mut peak_i = 0usize;
        for i in 0..f0_len {
            let s = vp[t.f0_idx1[i]] + 0.65 * h_pow[t.f0_idx2[i]] + 0.45 * h_pow[t.f0_idx3[i]];
            sal_sum += s;
            if s > peak_val {
                peak_val = s;
                peak_i = i;
            }
        }
        let sal_mean = sal_sum / (f0_len.max(1) as f64);
        let peak_ratio = (peak_val / (sal_mean + EPS)).clamp(1.0, 64.0);
        let band_share = (band_energy / total_energy).clamp(0.0, 1.0);
        let energy_gate = sigmoid((10.0 * total_energy.log10() + 52.0) / 5.0);
        let voicing =
            (sigmoid((peak_ratio - 4.0) / 2.5) * band_share.sqrt() * energy_gate).clamp(0.0, 1.0);
        let f0_norm = t.log_f0_grid[peak_i] * voicing;

        let mut sib_pow = 0.0_f64;
        for &k in &t.sib_bins {
            sib_pow += vp[k];
        }
        let sib_db = 10.0 * (sib_pow / total_energy).max(1e-6).log10();
        let v_sib = ((sib_db + 12.0) / 12.0).clamp(-1.0, 1.0) * energy_gate;
        let v_rel = (v_rms[frame] - v_p90).clamp(-2.0, 2.0);

        out_flat.push(v_rms[frame] as f32);
        out_flat.push(v_crest[frame] as f32);
        out_flat.push(f0_norm as f32);
        out_flat.push(voicing as f32);
        out_flat.push(v_sib as f32);
        out_flat.push(v_p90 as f32);
        out_flat.push(v_rel as f32);

        // 3. BGM Mid 48 ERB bands + Side 48 ERB bands
        for band in &t.erb_48 {
            let mut sum = 0.0_f64;
            for &(k, w) in band {
                sum += bmp[k] * w;
            }
            out_flat.push(power_to_norm_db(sum) as f32);
        }
        for band in &t.erb_48 {
            let mut sum = 0.0_f64;
            for &(k, w) in band {
                sum += bsp[k] * w;
            }
            out_flat.push(power_to_norm_db(sum) as f32);
        }

        // 4. BGM Mid RMS, Crest, Side RMS, b_rel (4 scalars)
        let b_rel = (b_rms[frame] - b_p75).clamp(-2.0, 2.0);
        out_flat.push(b_rms[frame] as f32);
        out_flat.push(b_crest[frame] as f32);
        out_flat.push(b_side_rms[frame] as f32);
        out_flat.push(b_rel as f32);
    }
}

#[derive(Debug, Clone, Copy)]
struct DecodedGlobalParams {
    vocal_gain_db: f64,
    bgm_gain_db: f64,
    comp_thresh_db: f64,
    comp_ratio: f64,
    comp_attack_ms: f64,
    comp_release_ms: f64,
    er_send: f64,
    reverb_send: f64,
    reverb_rt60_s: f64,
    reverb_damp_ratio: f64,
    exciter_drive: f64,
    transient_punch: f64,
    deess_strength: f64,
    is_v5: bool,
}

fn decode_global_params(raw: &[f64]) -> DecodedGlobalParams {
    let g = |i: usize| {
        let v = raw.get(i).copied().unwrap_or(0.5);
        if v.is_finite() {
            v.clamp(0.0, 1.0)
        } else {
            0.5
        }
    };
    let is_v5 = raw.len() >= VOXGLUE_V5_GLOBAL_PARAMS;
    DecodedGlobalParams {
        vocal_gain_db: -6.5 + 13.0 * g(0),
        bgm_gain_db: -12.0 + 24.0 * g(1),
        comp_thresh_db: -28.0 + 18.0 * g(2),
        comp_ratio: 1.5 + 3.5 * g(3),
        comp_attack_ms: 3.0 + 27.0 * g(4),
        comp_release_ms: 40.0 + 180.0 * g(5),
        er_send: 0.35 * g(6),
        reverb_send: 0.50 * g(7),
        reverb_rt60_s: 0.4 + 2.0 * g(8),
        reverb_damp_ratio: 0.2 + 0.7 * g(9),
        exciter_drive: if is_v5 { 0.55 * g(10) } else { 0.0 },
        transient_punch: if is_v5 { -0.45 + 1.10 * g(11) } else { 0.0 },
        deess_strength: if is_v5 { 0.15 + 1.20 * g(12) } else { 1.0 },
        is_v5,
    }
}

#[inline]
fn reflect_index(idx: isize, len: usize) -> usize {
    if len <= 1 {
        return 0;
    }
    let period = (len - 1) as isize;
    let mut i = idx;
    while i < 0 || i > period {
        if i < 0 {
            i = -i;
        }
        if i > period {
            i = 2 * period - i;
        }
    }
    i as usize
}

/// Applies time-varying minimum-phase EQ using `center=true` reflect-padded STFT + COLA iSTFT.
fn apply_min_phase_band_eq<const K: usize>(
    t: &VoxGluePrecomputedTables,
    mono: &[f64],
    band_gains_db: &[[f64; K]],
    real_basis: &[[f64; N_FREQS]],
    imag_basis: &[[f64; N_FREQS]],
    hop: usize,
) -> Vec<f64> {
    let n_samples = mono.len();
    if n_samples == 0 || band_gains_db.is_empty() {
        return mono.to_vec();
    }
    let pad = N_FFT / 2;
    let padded_len = n_samples + 2 * pad;
    let t_stft = (padded_len - N_FFT) / hop + 1;
    let t_eq = band_gains_db.len();

    let mut frame_buf = vec![0.0_f64; N_FFT];
    let mut spec_re = vec![0.0_f64; N_FREQS];
    let mut spec_im = vec![0.0_f64; N_FREQS];
    let mut time_buf = vec![0.0_f64; N_FFT];
    let mut z_re = vec![0.0_f64; N_FFT / 2];
    let mut z_im = vec![0.0_f64; N_FFT / 2];

    let mut acc = vec![0.0_f64; padded_len];
    let mut norm = vec![0.0_f64; padded_len];
    let mut gains = [0.0_f64; K];

    for frame_idx in 0..t_stft {
        let base = frame_idx * hop;
        for m in 0..N_FFT {
            let src = reflect_index((base + m) as isize - (pad as isize), n_samples);
            frame_buf[m] = mono[src] * t.hann_2048[m];
        }
        Radix2Fft::rfft_via_half_with_scratch(
            &t.fft_half_2048,
            &frame_buf,
            &mut spec_re,
            &mut spec_im,
            &mut z_re,
            &mut z_im,
        );

        // Linear interpolation with align_corners=true from t_eq -> t_stft
        if t_eq == 1 || t_stft <= 1 {
            gains = band_gains_db[0];
        } else {
            let pos = (frame_idx as f64) * ((t_eq - 1) as f64) / ((t_stft - 1) as f64);
            let lo = (pos.floor() as usize).min(t_eq - 1);
            let hi = (lo + 1).min(t_eq - 1);
            let frac = pos - (lo as f64);
            for b in 0..K {
                gains[b] = band_gains_db[lo][b] * (1.0 - frac) + band_gains_db[hi][b] * frac;
            }
        }

        for k in 0..N_FREQS {
            let mut log_mag = 0.0_f64;
            let mut phase = 0.0_f64;
            for b in 0..K {
                let g = gains[b];
                if g != 0.0 {
                    log_mag += g * real_basis[b][k];
                    phase += g * imag_basis[b][k];
                }
            }
            let mag = log_mag.clamp(-6.0, 6.0).exp();
            let (sin_p, cos_p) = phase.sin_cos();
            let h_re = mag * cos_p;
            let h_im = mag * sin_p;
            let sr = spec_re[k];
            let si = spec_im[k];
            spec_re[k] = sr * h_re - si * h_im;
            spec_im[k] = sr * h_im + si * h_re;
        }
        spec_im[0] = 0.0;
        spec_im[N_FREQS - 1] = 0.0;

        Radix2Fft::irfft_via_half_with_scratch(
            &t.fft_half_2048,
            &spec_re,
            &spec_im,
            &mut time_buf,
            &mut z_re,
            &mut z_im,
        );
        for m in 0..N_FFT {
            let w = t.hann_2048[m];
            acc[base + m] += time_buf[m] * w;
            norm[base + m] += w * w;
        }
    }

    let mut out = vec![0.0_f64; n_samples];
    for i in 0..n_samples {
        let d = norm[pad + i];
        out[i] = if d > 1e-11 { acc[pad + i] / d } else { 0.0 };
    }
    out
}

fn causal_exp_smooth(x: &[f64], tau_ms: f64) -> Vec<f64> {
    let t_len = x.len();
    if t_len == 0 {
        return Vec::new();
    }
    const K_LEN: usize = 48;
    let tau = tau_ms.max(2.0);
    let mut kernel = [0.0_f64; K_LEN];
    let mut k_sum = 0.0_f64;
    for (i, slot) in kernel.iter_mut().enumerate() {
        let lag = ((K_LEN - 1 - i) as f64) * 10.0;
        let w = (-lag / tau).exp();
        *slot = w;
        k_sum += w;
    }
    let inv_sum = 1.0 / k_sum.max(EPS);
    for slot in &mut kernel {
        *slot *= inv_sum;
    }

    let mut out = vec![0.0_f64; t_len];
    for (t, slot) in out.iter_mut().enumerate() {
        let mut acc = 0.0_f64;
        for (i, &w) in kernel.iter().enumerate() {
            let offset = (K_LEN - 1) - i;
            let src = t.saturating_sub(offset);
            acc += x[src] * w;
        }
        *slot = acc;
    }
    out
}

fn interp_linear_align_corners(src: &[f64], dst_len: usize) -> Vec<f64> {
    if dst_len == 0 {
        return Vec::new();
    }
    if src.is_empty() {
        return vec![0.0_f64; dst_len];
    }
    if src.len() == 1 || dst_len == 1 {
        return vec![src[0]; dst_len];
    }
    let mut out = vec![0.0_f64; dst_len];
    let scale = ((src.len() - 1) as f64) / ((dst_len - 1) as f64);
    for (i, slot) in out.iter_mut().enumerate() {
        let pos = (i as f64) * scale;
        let lo = (pos.floor() as usize).min(src.len() - 1);
        let hi = (lo + 1).min(src.len() - 1);
        let frac = pos - (lo as f64);
        *slot = src[lo] * (1.0 - frac) + src[hi] * frac;
    }
    out
}

fn build_blackman_sinc_lp31(cutoff_hz: f64) -> [f64; 31] {
    let fc = cutoff_hz / f64::from(VOXGLUE_V4_SAMPLE_RATE_HZ);
    let mut k = [0.0_f64; 31];
    let mut sum = 0.0_f64;
    for (i, slot) in k.iter_mut().enumerate() {
        let t = (i as f64) - 15.0;
        let x = 2.0 * fc * t;
        let sinc = if x.abs() < 1e-12 {
            1.0
        } else {
            (PI * x).sin() / (PI * x)
        };
        let phase = TAU * (i as f64) / 30.0;
        let blackman = 0.42 - 0.5 * phase.cos() + 0.08 * (2.0 * phase).cos();
        let v = 2.0 * fc * sinc * blackman;
        *slot = v;
        sum += v;
    }
    let inv = 1.0 / sum.max(EPS);
    for slot in &mut k {
        *slot *= inv;
    }
    k
}

fn deess_lp31_kernel() -> &'static [f64; 31] {
    static KERNEL: OnceLock<[f64; 31]> = OnceLock::new();
    KERNEL.get_or_init(|| build_blackman_sinc_lp31(5200.0))
}

fn exciter_lp31_kernel() -> &'static [f64; 31] {
    static KERNEL: OnceLock<[f64; 31]> = OnceLock::new();
    KERNEL.get_or_init(|| build_blackman_sinc_lp31(2800.0))
}

fn exciter_seed_top_lp31_kernel() -> &'static [f64; 31] {
    static KERNEL: OnceLock<[f64; 31]> = OnceLock::new();
    KERNEL.get_or_init(|| build_blackman_sinc_lp31(7500.0))
}

fn exciter_air_lp31_kernel() -> &'static [f64; 31] {
    static KERNEL: OnceLock<[f64; 31]> = OnceLock::new();
    KERNEL.get_or_init(|| build_blackman_sinc_lp31(15500.0))
}

fn conv_reflect_31(mono: &[f64], kernel: &[f64; 31]) -> Vec<f64> {
    let n = mono.len();
    let mut out = vec![0.0_f64; n];
    for i in 0..n {
        let mut sum = 0.0_f64;
        for (tap, &w) in kernel.iter().enumerate() {
            let offset = (tap as isize) - 15;
            sum += mono[reflect_index(i as isize + offset, n)] * w;
        }
        out[i] = sum;
    }
    out
}

pub(crate) fn apply_deesser_v5(mono: &[f64], deess_strength: f64, max_gr_db: f64) -> Vec<f64> {
    let n = mono.len();
    if n == 0 {
        return Vec::new();
    }
    // 31-tap Blackman-windowed sinc 5.2 kHz low-pass crossover (Console v4.3 / v5 parity)
    let lp31 = deess_lp31_kernel();
    let x_body = conv_reflect_31(mono, lp31);
    let mut x_hi = vec![0.0_f64; n];
    for i in 0..n {
        x_hi[i] = mono[i] - x_body[i];
    }

    let t_env = n.div_ceil(ENV_HOP);
    let mut rms_hi = vec![0.0_f64; t_env];
    let mut rms_bd = vec![0.0_f64; t_env];
    for e in 0..t_env {
        let start = e * ENV_HOP;
        let mut sh = 0.0_f64;
        let mut sb = 0.0_f64;
        for j in 0..ENV_HOP {
            let idx = start + j;
            if idx < n {
                sh += x_hi[idx] * x_hi[idx];
                sb += x_body[idx] * x_body[idx];
            }
        }
        rms_hi[e] = (sh / (ENV_HOP as f64)).max(EPS).sqrt();
        rms_bd[e] = (sb / (ENV_HOP as f64)).max(EPS).sqrt();
    }

    let env_hi = causal_exp_smooth(&rms_hi, 8.0);
    let env_bd = causal_exp_smooth(&rms_bd, 8.0);

    let hi_dbs: Vec<f64> = env_hi.iter().map(|&v| 20.0 * v.max(1e-6).log10()).collect();
    let bd_dbs: Vec<f64> = env_bd.iter().map(|&v| 20.0 * v.max(1e-6).log10()).collect();
    let bd_p90 = quantile_linear(&bd_dbs, 0.90);

    let strength = deess_strength.clamp(0.15, 1.35);
    let mut gain_env = vec![1.0_f64; t_env];
    for e in 0..t_env {
        let hi_db = hi_dbs[e];
        let bd_db = bd_dbs[e];
        let gate = sigmoid((hi_db - (bd_p90 - 26.0)) / 2.5);
        let excess = ((hi_db - bd_db) - 1.5).max(0.0);
        let gr_db = (0.65 * strength * excess * gate).clamp(0.0, max_gr_db);
        gain_env[e] = 10.0_f64.powf(-gr_db / 20.0);
    }

    let g_audio = interp_linear_align_corners(&gain_env, n);
    let mut out = vec![0.0_f64; n];
    for i in 0..n {
        out[i] = x_body[i] + x_hi[i] * g_audio[i];
    }
    out
}

pub(crate) fn apply_transient_shaper_v5(mono: &[f64], transient_punch: f64) -> Vec<f64> {
    let n = mono.len();
    if n == 0 || !transient_punch.is_finite() || transient_punch.abs() < 1e-6 {
        return mono.to_vec();
    }
    let t_env = n.div_ceil(ENV_HOP);
    let mut rms = vec![0.0_f64; t_env];
    for (e, slot) in rms.iter_mut().enumerate() {
        let start = e * ENV_HOP;
        let mut sq = 0.0_f64;
        for j in 0..ENV_HOP {
            let idx = start + j;
            if idx < n {
                sq += mono[idx] * mono[idx];
            }
        }
        *slot = (sq / (ENV_HOP as f64)).max(EPS).sqrt();
    }

    let fast_env = causal_exp_smooth(&rms, 5.0);
    let slow_env = causal_exp_smooth(&rms, 55.0);
    let fast_db: Vec<f64> = fast_env
        .iter()
        .map(|&v| 20.0 * v.max(1e-6).log10())
        .collect();
    let slow_db: Vec<f64> = slow_env
        .iter()
        .map(|&v| 20.0 * v.max(1e-6).log10())
        .collect();
    let slow_p90 = quantile_linear(&slow_db, 0.90);

    let punch = transient_punch.clamp(-0.60, 0.80);
    let mut tr_gain_env = vec![1.0_f64; t_env];
    for e in 0..t_env {
        let act_gate = sigmoid((slow_db[e] - (slow_p90 - 30.0)) / 3.0);
        let diff_db = (fast_db[e] - slow_db[e]).clamp(-6.0, 6.0) * act_gate;
        let tr_gain_db = punch * 4.5 * (diff_db / 3.5).tanh();
        tr_gain_env[e] = 10.0_f64.powf(tr_gain_db / 20.0);
    }

    let tr_gain = interp_linear_align_corners(&tr_gain_env, n);
    let mut out = vec![0.0_f64; n];
    for i in 0..n {
        out[i] = mono[i] * tr_gain[i];
    }
    out
}

#[cfg(test)]
pub(crate) fn apply_harmonic_exciter_v5(mono: &[f64], exciter_drive: f64) -> Vec<f64> {
    let n = mono.len();
    if n == 0 || !exciter_drive.is_finite() || exciter_drive <= 1e-6 {
        return mono.to_vec();
    }
    let lp31 = exciter_lp31_kernel();
    let x_lo = conv_reflect_31(mono, lp31);
    let mut x_hi = vec![0.0_f64; n];
    for i in 0..n {
        x_hi[i] = mono[i] - x_lo[i];
    }

    let t_env = n.div_ceil(ENV_HOP);
    let mut rms_hi = vec![0.0_f64; t_env];
    let mut rms_full = vec![0.0_f64; t_env];
    for e in 0..t_env {
        let start = e * ENV_HOP;
        let mut sh = 0.0_f64;
        let mut sf = 0.0_f64;
        for j in 0..ENV_HOP {
            let idx = start + j;
            if idx < n {
                sh += x_hi[idx] * x_hi[idx];
                sf += mono[idx] * mono[idx];
            }
        }
        rms_hi[e] = (sh / (ENV_HOP as f64)).max(EPS).sqrt();
        rms_full[e] = (sf / (ENV_HOP as f64)).max(EPS).sqrt();
    }

    let s_hi_q = quantile_linear(&rms_hi, 0.90);
    let s_full_q = quantile_linear(&rms_full, 0.90);
    let s_ref = s_hi_q.max(0.02 * s_full_q).max(1e-6);

    let mut h_odd = vec![0.0_f64; n];
    let mut e_sq = vec![0.0_f64; n];
    let mut e_sq_sum = 0.0_f64;
    for i in 0..n {
        let u = (x_hi[i] / s_ref).clamp(-6.0, 6.0);
        h_odd[i] = (1.6 * u).tanh();
        let es = (1.2 * u * u).tanh();
        e_sq[i] = es;
        e_sq_sum += es;
    }
    let e_sq_mean = e_sq_sum / (n as f64);

    let mut h_mix = vec![0.0_f64; n];
    for i in 0..n {
        h_mix[i] = 0.65 * h_odd[i] + 0.35 * (e_sq[i] - e_sq_mean);
    }

    let h_lo = conv_reflect_31(&h_mix, lp31);
    let drive = exciter_drive.clamp(0.0, 0.75);
    let scale = drive * s_ref;
    let mut out = vec![0.0_f64; n];
    for i in 0..n {
        out[i] = mono[i] + scale * (h_mix[i] - h_lo[i]);
    }
    out
}

/// Band-limited, 2x-oversampled, body- and anti-sibilant-gated Console v5 harmonic air exciter.
/// Eliminates Nyquist aliasing foldback, post-deesser sibilant fuzz, and noise-floor distortion.
pub(crate) fn apply_harmonic_exciter_v5_clean(mono: &[f64], exciter_drive: f64) -> Vec<f64> {
    let n = mono.len();
    if n == 0 || !exciter_drive.is_finite() || exciter_drive <= 1e-6 {
        return mono.to_vec();
    }

    let x_lo_2k8 = conv_reflect_31(mono, exciter_lp31_kernel());
    let x_lo_5k2 = conv_reflect_31(mono, deess_lp31_kernel());
    let x_lo_7k5 = conv_reflect_31(mono, exciter_seed_top_lp31_kernel());

    let mut x_seed = vec![0.0_f64; n];
    let mut x_hi5k = vec![0.0_f64; n];
    for i in 0..n {
        x_seed[i] = x_lo_7k5[i] - x_lo_2k8[i];
        x_hi5k[i] = mono[i] - x_lo_5k2[i];
    }

    let t_env = n.div_ceil(ENV_HOP);
    let mut rms_bd = vec![0.0_f64; t_env];
    let mut rms_hi5k = vec![0.0_f64; t_env];
    let mut rms_seed = vec![0.0_f64; t_env];
    let mut rms_full = vec![0.0_f64; t_env];
    for e in 0..t_env {
        let start = e * ENV_HOP;
        let mut s_bd = 0.0_f64;
        let mut s_hi = 0.0_f64;
        let mut s_sd = 0.0_f64;
        let mut s_fl = 0.0_f64;
        for j in 0..ENV_HOP {
            let idx = start + j;
            if idx < n {
                s_bd += x_lo_5k2[idx] * x_lo_5k2[idx];
                s_hi += x_hi5k[idx] * x_hi5k[idx];
                s_sd += x_seed[idx] * x_seed[idx];
                s_fl += mono[idx] * mono[idx];
            }
        }
        let inv_hop = 1.0 / (ENV_HOP as f64);
        rms_bd[e] = (s_bd * inv_hop).max(EPS).sqrt();
        rms_hi5k[e] = (s_hi * inv_hop).max(EPS).sqrt();
        rms_seed[e] = (s_sd * inv_hop).max(EPS).sqrt();
        rms_full[e] = (s_fl * inv_hop).max(EPS).sqrt();
    }

    let env_bd = causal_exp_smooth(&rms_bd, 10.0);
    let env_hi5k = causal_exp_smooth(&rms_hi5k, 10.0);
    let bd_dbs: Vec<f64> = env_bd.iter().map(|&v| 20.0 * v.max(1e-6).log10()).collect();
    let hi5k_dbs: Vec<f64> = env_hi5k
        .iter()
        .map(|&v| 20.0 * v.max(1e-6).log10())
        .collect();
    let bd_p90 = quantile_linear(&bd_dbs, 0.90);

    let mut gate_env = vec![0.0_f64; t_env];
    for e in 0..t_env {
        let act_gate = sigmoid((bd_dbs[e] - (bd_p90 - 22.0)) / 3.0);
        let sib_gate = 1.0 - sigmoid(((hi5k_dbs[e] - bd_dbs[e]) + 1.5) / 2.5);
        gate_env[e] = act_gate * sib_gate;
    }
    let gate_audio = interp_linear_align_corners(&gate_env, n);

    let s_ref = quantile_linear(&rms_seed, 0.90)
        .max(0.05 * quantile_linear(&rms_full, 0.90))
        .max(1e-6);

    #[inline]
    fn shaper(u: f64) -> f64 {
        let s = (1.35 * u).tanh();
        0.65 * s * s * s + 0.35 * s * s
    }

    let mut h_raw = vec![0.0_f64; n];
    for i in 0..n {
        let u_curr = (x_seed[i] / s_ref).clamp(-2.5, 2.5);
        let u_prev = if i > 0 {
            (x_seed[i - 1] / s_ref).clamp(-2.5, 2.5)
        } else {
            u_curr
        };
        let u_next = if i + 1 < n {
            (x_seed[i + 1] / s_ref).clamp(-2.5, 2.5)
        } else {
            u_curr
        };
        let u_mid_prev = 0.5 * (u_prev + u_curr);
        let u_mid_next = 0.5 * (u_curr + u_next);
        h_raw[i] = 0.25 * shaper(u_mid_prev) + 0.50 * shaper(u_curr) + 0.25 * shaper(u_mid_next);
    }

    let h_air_top = conv_reflect_31(&h_raw, exciter_air_lp31_kernel());
    let h_air_bot = conv_reflect_31(&h_raw, deess_lp31_kernel());
    let scale = exciter_drive.clamp(0.0, 0.55) * s_ref;
    let mut out = vec![0.0_f64; n];
    for i in 0..n {
        out[i] = mono[i] + scale * gate_audio[i] * (h_air_top[i] - h_air_bot[i]);
    }
    out
}

fn apply_compressor_v4(
    mono: &[f64],
    thresh_db: f64,
    ratio: f64,
    attack_ms: f64,
    release_ms: f64,
) -> (Vec<f64>, Vec<f64>) {
    let n = mono.len();
    if n == 0 {
        return (Vec::new(), Vec::new());
    }
    let t_env = n.div_ceil(ENV_HOP);
    let mut rms = vec![0.0_f64; t_env];
    for (e, slot) in rms.iter_mut().enumerate() {
        let start = e * ENV_HOP;
        let mut sq = 0.0_f64;
        for j in 0..ENV_HOP {
            let idx = start + j;
            if idx < n {
                sq += mono[idx] * mono[idx];
            }
        }
        *slot = (sq / (ENV_HOP as f64)).max(EPS).sqrt();
    }

    let fast_rms = causal_exp_smooth(&rms, attack_ms);
    let slow_rms = causal_exp_smooth(&rms, release_ms);

    let slope = 1.0 - 1.0 / ratio.max(1.01);
    let mut gr_db = vec![0.0_f64; t_env];
    let mut gr_act_sum = 0.0_f64;
    let mut gr_act_n = 0usize;
    for e in 0..t_env {
        let env_rms = fast_rms[e].max(slow_rms[e] * 0.92).max(1e-6);
        let over = 20.0 * env_rms.log10() - thresh_db;
        let gr = if over <= -3.0 {
            0.0
        } else if over < 3.0 {
            slope * (over + 3.0) * (over + 3.0) / 12.0
        } else {
            slope * over
        }
        .clamp(0.0, 18.0);
        gr_db[e] = gr;
        if gr > 0.25 {
            gr_act_sum += gr;
            gr_act_n += 1;
        }
    }

    let makeup_db = if gr_act_n >= 1 {
        (0.24 * (gr_act_sum / (gr_act_n as f64))).clamp(0.0, 5.0)
    } else {
        0.0
    };
    let gain_env: Vec<f64> = gr_db
        .iter()
        .map(|&gr| 10.0_f64.powf((makeup_db - gr) / 20.0))
        .collect();
    let gain_audio = interp_linear_align_corners(&gain_env, n);

    let ref_rms = quantile_linear(&rms, 0.90).max(1e-3);
    let activity: Vec<f64> = fast_rms
        .iter()
        .map(|&f| (f / (0.35 * ref_rms + f)).clamp(0.0, 1.0))
        .collect();

    let mut out = vec![0.0_f64; n];
    for i in 0..n {
        out[i] = mono[i] * gain_audio[i];
    }
    (out, activity)
}

struct PreparedSpaceIr {
    ir_l_re: Vec<f64>,
    ir_l_im: Vec<f64>,
    ir_r_re: Vec<f64>,
    ir_r_im: Vec<f64>,
    is_silent: bool,
}

fn prepare_space_ir(
    t: &VoxGluePrecomputedTables,
    er_send: f64,
    reverb_send: f64,
    rt60_s: f64,
    damp_ratio: f64,
) -> PreparedSpaceIr {
    let conv_bins = CONV_FFT_LEN / 2 + 1;
    if er_send.abs() < 1e-6 && reverb_send.abs() < 1e-6 {
        return PreparedSpaceIr {
            ir_l_re: Vec::new(),
            ir_l_im: Vec::new(),
            ir_r_re: Vec::new(),
            ir_r_im: Vec::new(),
            is_silent: true,
        };
    }

    let sr = f64::from(VOXGLUE_V4_SAMPLE_RATE_HZ);
    let rt60 = rt60_s.clamp(0.25, 3.0);
    let damp = damp_ratio.clamp(0.15, 0.95);
    let inv_tau_lo = -6.907_755_278_982_137 / rt60;
    let inv_tau_hi = -6.907_755_278_982_137 / (rt60 * damp);

    let mut late_l = vec![0.0_f64; REVERB_IR_LEN];
    let mut late_r = vec![0.0_f64; REVERB_IR_LEN];
    let mut norm_l_sq = 0.0_f64;
    let mut norm_r_sq = 0.0_f64;
    for i in 0..REVERB_IR_LEN {
        let sec = (i as f64) / sr;
        let d_lo = (inv_tau_lo * sec).exp();
        let d_hi = (inv_tau_hi * sec).exp();
        let ll = f64::from(t.rev_lo_l[i]) * d_lo + f64::from(t.rev_hi_l[i]) * d_hi;
        let lr = f64::from(t.rev_lo_r[i]) * d_lo + f64::from(t.rev_hi_r[i]) * d_hi;
        late_l[i] = ll;
        late_r[i] = lr;
        norm_l_sq += ll * ll;
        norm_r_sq += lr * lr;
    }
    let inv_l = 1.0 / (norm_l_sq.sqrt() + EPS);
    let inv_r = 1.0 / (norm_r_sq.sqrt() + EPS);

    let mut buf_l = vec![0.0_f64; CONV_FFT_LEN];
    let mut buf_r = vec![0.0_f64; CONV_FFT_LEN];
    for i in 0..REVERB_IR_LEN {
        buf_l[i] = er_send * f64::from(t.er_ir_l[i]) + reverb_send * (late_l[i] * inv_l);
        buf_r[i] = er_send * f64::from(t.er_ir_r[i]) + reverb_send * (late_r[i] * inv_r);
    }

    let mut ir_l_re = vec![0.0_f64; conv_bins];
    let mut ir_l_im = vec![0.0_f64; conv_bins];
    let mut ir_r_re = vec![0.0_f64; conv_bins];
    let mut ir_r_im = vec![0.0_f64; conv_bins];
    Radix2Fft::rfft_via_half(&t.fft_half_conv, &buf_l, &mut ir_l_re, &mut ir_l_im);
    Radix2Fft::rfft_via_half(&t.fft_half_conv, &buf_r, &mut ir_r_re, &mut ir_r_im);

    PreparedSpaceIr {
        ir_l_re,
        ir_l_im,
        ir_r_re,
        ir_r_im,
        is_silent: false,
    }
}

fn apply_space_and_duck_v4(
    t: &VoxGluePrecomputedTables,
    vocal_comp: &[f64],
    activity_env: &[f64],
    space_ir: &PreparedSpaceIr,
) -> (Vec<f64>, Vec<f64>) {
    let n = vocal_comp.len();
    if space_ir.is_silent || n == 0 {
        return (vocal_comp.to_vec(), vocal_comp.to_vec());
    }

    let conv_bins = CONV_FFT_LEN / 2 + 1;
    let mut wet_l = vec![0.0_f64; n];
    let mut wet_r = vec![0.0_f64; n];

    let mut in_buf = vec![0.0_f64; CONV_FFT_LEN];
    let mut v_re = vec![0.0_f64; conv_bins];
    let mut v_im = vec![0.0_f64; conv_bins];
    let mut prod_re = vec![0.0_f64; conv_bins];
    let mut prod_im = vec![0.0_f64; conv_bins];
    let mut out_buf = vec![0.0_f64; CONV_FFT_LEN];
    let mut z_re = vec![0.0_f64; CONV_FFT_LEN / 2];
    let mut z_im = vec![0.0_f64; CONV_FFT_LEN / 2];

    // Overlap-add partitioned linear convolution with exact 2^18 FFT blocks
    let mut offset = 0usize;
    while offset < n {
        let chunk_len = (n - offset).min(CONV_BLOCK_LEN);
        in_buf[..chunk_len].copy_from_slice(&vocal_comp[offset..offset + chunk_len]);
        in_buf[chunk_len..].fill(0.0);
        Radix2Fft::rfft_via_half_with_scratch(
            &t.fft_half_conv,
            &in_buf,
            &mut v_re,
            &mut v_im,
            &mut z_re,
            &mut z_im,
        );

        let write_len = (n - offset).min(chunk_len + REVERB_IR_LEN - 1);

        for k in 0..conv_bins {
            prod_re[k] = v_re[k] * space_ir.ir_l_re[k] - v_im[k] * space_ir.ir_l_im[k];
            prod_im[k] = v_re[k] * space_ir.ir_l_im[k] + v_im[k] * space_ir.ir_l_re[k];
        }
        Radix2Fft::irfft_via_half_with_scratch(
            &t.fft_half_conv,
            &prod_re,
            &prod_im,
            &mut out_buf,
            &mut z_re,
            &mut z_im,
        );
        for i in 0..write_len {
            wet_l[offset + i] += out_buf[i];
        }

        for k in 0..conv_bins {
            prod_re[k] = v_re[k] * space_ir.ir_r_re[k] - v_im[k] * space_ir.ir_r_im[k];
            prod_im[k] = v_re[k] * space_ir.ir_r_im[k] + v_im[k] * space_ir.ir_r_re[k];
        }
        Radix2Fft::irfft_via_half_with_scratch(
            &t.fft_half_conv,
            &prod_re,
            &prod_im,
            &mut out_buf,
            &mut z_re,
            &mut z_im,
        );
        for i in 0..write_len {
            wet_r[offset + i] += out_buf[i];
        }

        offset += chunk_len;
    }

    let duck_env = causal_exp_smooth(activity_env, 120.0);
    let duck_gain: Vec<f64> = duck_env
        .iter()
        .map(|&d| 10.0_f64.powf((-3.5 * d) / 20.0))
        .collect();
    let duck_audio = interp_linear_align_corners(&duck_gain, n);

    let mut out_l = vec![0.0_f64; n];
    let mut out_r = vec![0.0_f64; n];
    for i in 0..n {
        out_l[i] = vocal_comp[i] + wet_l[i] * duck_audio[i];
        out_r[i] = vocal_comp[i] + wet_r[i] * duck_audio[i];
    }
    (out_l, out_r)
}

/// Pure-Rust VoxGlue v4 feature extractor and DiffVoxConsole v4 DSP processor.
#[derive(Debug, Default, Clone, Copy)]
pub struct VoxGlueV4ConsoleProcessor;

impl VoxGlueConsolePort for VoxGlueV4ConsoleProcessor {
    fn extract_v4_windows(
        &self,
        vocal_mono: &[f32],
        aligned_bgm_stereo: &[f32],
        sample_rate_hz: u32,
    ) -> Result<VoxGlueWindowBatch, MixError> {
        if sample_rate_hz != VOXGLUE_V4_SAMPLE_RATE_HZ {
            return Err(MixError::InvalidSampleRate);
        }
        if aligned_bgm_stereo.len() != vocal_mono.len() * 2 {
            return Err(MixError::InvalidSampleRate);
        }
        let n_total = vocal_mono.len();
        if n_total == 0 {
            return Ok(VoxGlueWindowBatch {
                window_count: 0,
                window_frames: WIN_FRAMES,
                feature_dim: VOXGLUE_V4_FEATURE_DIM,
                features_flat: Vec::new(),
                window_weights: Vec::new(),
            });
        }

        let t = tables();
        let (starts, n_pad) = compute_window_starts(n_total);

        let mut v_full = vec![0.0_f64; n_pad];
        let mut b_mid_full = vec![0.0_f64; n_pad];
        let mut b_side_full = vec![0.0_f64; n_pad];
        for i in 0..n_total {
            v_full[i] = sanitize_sample(vocal_mono[i]);
            let bl = sanitize_sample(aligned_bgm_stereo[2 * i]);
            let br = sanitize_sample(aligned_bgm_stereo[2 * i + 1]);
            b_mid_full[i] = 0.5 * (bl + br);
            b_side_full[i] = 0.5 * (bl - br);
        }

        let (v_p90, b_p75) =
            compute_track_loudness_anchors(&v_full[..n_total], &b_mid_full[..n_total]);

        let window_count = starts.len();
        let mut features_flat =
            Vec::with_capacity(window_count * WIN_FRAMES * VOXGLUE_V4_FEATURE_DIM);
        let mut window_weights = Vec::with_capacity(window_count);

        for &st in &starts {
            let vw = &v_full[st..st + WIN_SAMPLES];
            let bmw = &b_mid_full[st..st + WIN_SAMPLES];
            let bsw = &b_side_full[st..st + WIN_SAMPLES];
            extract_window_features_v4(t, vw, bmw, bsw, v_p90, b_p75, &mut features_flat);

            let mut sq = 0.0_f64;
            for &s in vw {
                sq += s * s;
            }
            let rms = (sq / (WIN_SAMPLES as f64)).max(1e-10).sqrt();
            window_weights.push(rms.max(1e-5) as f32);
        }

        Ok(VoxGlueWindowBatch {
            window_count,
            window_frames: WIN_FRAMES,
            feature_dim: VOXGLUE_V4_FEATURE_DIM,
            features_flat,
            window_weights,
        })
    }

    fn render_v4_vocal_and_curves(
        &self,
        vocal_mono: &[f32],
        window_weights: &[f32],
        predictions: &VoxGlueCurvePredictions,
        controls: &VoxGlueRenderControls,
        sample_rate_hz: u32,
    ) -> Result<VoxGlueConsoleOutput, MixError> {
        if sample_rate_hz != VOXGLUE_V4_SAMPLE_RATE_HZ {
            return Err(MixError::InvalidSampleRate);
        }
        let n_total = vocal_mono.len();
        if n_total == 0 {
            return Ok(VoxGlueConsoleOutput {
                vocal_wet_stereo: Vec::new(),
                locked_vocal_gain_db: 0.0,
                locked_bgm_gain_db: 0.0,
                continuous_bgm_mid_cut_db: Vec::new(),
            });
        }

        let (starts, n_pad) = compute_window_starts(n_total);
        let w_count = starts.len();
        let global_param_count =
            if predictions.global_params_flat.len() == w_count * VOXGLUE_V5_GLOBAL_PARAMS {
                VOXGLUE_V5_GLOBAL_PARAMS
            } else if predictions.global_params_flat.len() == w_count * VOXGLUE_V4_GLOBAL_PARAMS {
                VOXGLUE_V4_GLOBAL_PARAMS
            } else {
                return Err(MixError::EngineUnavailable);
            };
        if predictions.window_count != w_count
            || predictions.rider_db_flat.len() != w_count * WIN_FRAMES
            || predictions.vocal_eq_db_flat.len()
                != w_count * VOXGLUE_V4_VOCAL_EQ_FRAMES * VOXGLUE_V4_VOCAL_EQ_BANDS
            || predictions.bgm_mid_cut_db_flat.len()
                != w_count * WIN_FRAMES * VOXGLUE_V4_BGM_CUT_BANDS
        {
            return Err(MixError::EngineUnavailable);
        }

        let ctrl = controls.clamped();
        let t = tables();

        // Activity-weighted track-locked global_params across all windows (Issue #5; v4=10, v5=13)
        let mut g_locked = [0.0_f64; VOXGLUE_V5_GLOBAL_PARAMS];
        let mut w_sum = 0.0_f64;
        for w_idx in 0..w_count {
            let wt = window_weights
                .get(w_idx)
                .copied()
                .filter(|v| v.is_finite() && *v > 0.0)
                .map_or(1.0, f64::from);
            w_sum += wt;
            let base = w_idx * global_param_count;
            for p in 0..global_param_count {
                let val = predictions.global_params_flat[base + p];
                let clean = if val.is_finite() { f64::from(val) } else { 0.5 };
                g_locked[p] += wt * clean;
            }
        }
        let inv_w = 1.0 / w_sum.max(EPS);
        for slot in &mut g_locked[..global_param_count] {
            *slot *= inv_w;
        }
        let params = decode_global_params(&g_locked[..global_param_count]);

        // Responsive user slider modulation layered smoothly over VoxGlue v4/v5 neural curves
        let glue_scale = f64::from((ctrl.mix_glue / 0.65).clamp(0.0, 1.25));
        let bgm_cut_scale = f64::from((ctrl.mix_glue / 0.70).clamp(0.0, 1.20));
        let clarity_delta_db = (f64::from(ctrl.clarity) - 0.60) * 3.5;
        let reverb_scale = f64::from((ctrl.reverb / 0.36).clamp(0.0, 2.2));
        let eff_er_send = (params.er_send * reverb_scale).clamp(0.0, 0.65);
        let eff_reverb_send = (params.reverb_send * reverb_scale).clamp(0.0, 0.85);
        let eff_exciter_drive = (params.exciter_drive * glue_scale).clamp(0.0, 0.75);
        let eff_transient_punch = (params.transient_punch * glue_scale).clamp(-0.60, 0.80);

        let space_ir = prepare_space_ir(
            t,
            eff_er_send,
            eff_reverb_send,
            params.reverb_rt60_s,
            params.reverb_damp_ratio,
        );

        let mut v_pad = vec![0.0_f64; n_pad];
        for i in 0..n_total {
            v_pad[i] = sanitize_sample(vocal_mono[i]);
        }

        // Cosine crossfade ramps for sample-domain vocal OLA and 50 Hz BGM cut OLA
        let sample_ramp: Vec<f64> = if w_count > 1 && OV_SAMPLES > 1 {
            (0..OV_SAMPLES)
                .map(|i| 0.5 * (1.0 - (PI * (i as f64) / ((OV_SAMPLES - 1) as f64)).cos()))
                .collect()
        } else {
            Vec::new()
        };
        let frame_ramp: Vec<f64> = if w_count > 1 && OV_FRAMES > 1 {
            (0..OV_FRAMES)
                .map(|i| 0.5 * (1.0 - (PI * (i as f64) / ((OV_FRAMES - 1) as f64)).cos()))
                .collect()
        } else {
            Vec::new()
        };

        let mut voc_l_acc = vec![0.0_f64; n_pad];
        let mut voc_r_acc = vec![0.0_f64; n_pad];
        let mut w_sample_acc = vec![0.0_f64; n_pad];

        let total_pad_frames = n_pad / HOP_LENGTH;
        let mut cut_acc = vec![[0.0_f64; VOXGLUE_V4_BGM_CUT_BANDS]; total_pad_frames];
        let mut cut_w_acc = vec![0.0_f64; total_pad_frames];

        let clarity_weights: [f64; VOXGLUE_V4_VOCAL_EQ_BANDS] = [
            0.0, 0.0, -0.15, -0.10, 0.0, 0.0, 0.15, 0.45, 0.75, 0.95, 1.0, 0.85,
        ];

        for (idx, &st) in starts.iter().enumerate() {
            let vw = &v_pad[st..st + WIN_SAMPLES];

            // 1. 12-band dynamic minimum-phase vocal EQ
            let eq_base = idx * VOXGLUE_V4_VOCAL_EQ_FRAMES * VOXGLUE_V4_VOCAL_EQ_BANDS;
            let mut eq_frames = [[0.0_f64; VOXGLUE_V4_VOCAL_EQ_BANDS]; VOXGLUE_V4_VOCAL_EQ_FRAMES];
            for (f, eq_row) in eq_frames.iter_mut().enumerate() {
                let row_off = eq_base + f * VOXGLUE_V4_VOCAL_EQ_BANDS;
                for b in 0..VOXGLUE_V4_VOCAL_EQ_BANDS {
                    let raw = predictions.vocal_eq_db_flat[row_off + b];
                    let clean = if raw.is_finite() {
                        f64::from(raw).clamp(-8.0, 8.0)
                    } else {
                        0.0
                    };
                    eq_row[b] = (clean * glue_scale + clarity_delta_db * clarity_weights[b])
                        .clamp(-10.0, 10.0);
                }
            }
            let vocal_eq = apply_min_phase_band_eq(
                t,
                vw,
                &eq_frames,
                &t.vocal_eq_real_basis,
                &t.vocal_eq_imag_basis,
                BGM_CARVE_HOP,
            );

            // 2. Relative-threshold split-band De-Esser (Console v4.3 / v5 neural-steered)
            let vocal_deessed = apply_deesser_v5(
                &vocal_eq,
                params.deess_strength,
                if params.is_v5 { 8.0 } else { 6.5 },
            );

            // 3. 50 Hz vocal rider + dual-ballistic soft-knee optical compressor
            let rider_base = idx * WIN_FRAMES;
            let mut rider_db = Vec::with_capacity(WIN_FRAMES);
            for f in 0..WIN_FRAMES {
                let raw = predictions.rider_db_flat[rider_base + f];
                let clean = if raw.is_finite() {
                    f64::from(raw).clamp(-6.0, 6.0)
                } else {
                    0.0
                };
                rider_db.push(clean * glue_scale);
            }
            let rider_audio = interp_linear_align_corners(&rider_db, WIN_SAMPLES);
            let mut vocal_ridden = vec![0.0_f64; WIN_SAMPLES];
            for i in 0..WIN_SAMPLES {
                vocal_ridden[i] = vocal_deessed[i] * 10.0_f64.powf(rider_audio[i] / 20.0);
            }

            let (vocal_comp, activity) = apply_compressor_v4(
                &vocal_ridden,
                params.comp_thresh_db,
                params.comp_ratio,
                params.comp_attack_ms,
                params.comp_release_ms,
            );

            // 3b. Console v5 nonlinear physical modules (scale-invariant transient designer + clean gated harmonic air exciter)
            let vocal_comp = if params.is_v5 {
                let vocal_tr = apply_transient_shaper_v5(&vocal_comp, eff_transient_punch);
                apply_harmonic_exciter_v5_clean(&vocal_tr, eff_exciter_drive)
            } else {
                vocal_comp
            };

            // 4. Abbey Road stereo ER + vocal-ducked damped reverb
            let (wet_l, wet_r) = apply_space_and_duck_v4(t, &vocal_comp, &activity, &space_ir);

            // Cosine OLA accumulate vocal window
            for i in 0..WIN_SAMPLES {
                let mut w = 1.0_f64;
                if !sample_ramp.is_empty() {
                    if idx > 0 && i < OV_SAMPLES {
                        w = sample_ramp[i];
                    }
                    if idx + 1 < w_count && i >= WIN_SAMPLES - OV_SAMPLES {
                        let tail_i = i - (WIN_SAMPLES - OV_SAMPLES);
                        w *= 1.0 - sample_ramp[tail_i];
                    }
                }
                voc_l_acc[st + i] += wet_l[i] * w;
                voc_r_acc[st + i] += wet_r[i] * w;
                w_sample_acc[st + i] += w;
            }

            // Cosine OLA accumulate 50 Hz BGM Mid-channel cut curve
            let frame_start = st / HOP_LENGTH;
            let cut_base = idx * WIN_FRAMES * VOXGLUE_V4_BGM_CUT_BANDS;
            for f in 0..WIN_FRAMES {
                let mut w = 1.0_f64;
                if !frame_ramp.is_empty() {
                    if idx > 0 && f < OV_FRAMES {
                        w = frame_ramp[f];
                    }
                    if idx + 1 < w_count && f >= WIN_FRAMES - OV_FRAMES {
                        let tail_f = f - (WIN_FRAMES - OV_FRAMES);
                        w *= 1.0 - frame_ramp[tail_f];
                    }
                }
                let row_off = cut_base + f * VOXGLUE_V4_BGM_CUT_BANDS;
                let dst_f = frame_start + f;
                for b in 0..VOXGLUE_V4_BGM_CUT_BANDS {
                    let raw = predictions.bgm_mid_cut_db_flat[row_off + b];
                    let clean = if raw.is_finite() {
                        f64::from(raw).clamp(0.0, 4.5)
                    } else {
                        0.0
                    };
                    cut_acc[dst_f][b] += (clean * bgm_cut_scale).clamp(0.0, 4.5) * w;
                }
                cut_w_acc[dst_f] += w;
            }
        }

        let mut vocal_wet_stereo = Vec::with_capacity(n_total * 2);
        for i in 0..n_total {
            let inv = 1.0 / w_sample_acc[i].max(1e-6);
            let l = differentiable_soft_limit(voc_l_acc[i] * inv);
            let r = differentiable_soft_limit(voc_r_acc[i] * inv);
            vocal_wet_stereo.push(l as f32);
            vocal_wet_stereo.push(r as f32);
        }

        let vocal_frames_out = n_total.div_ceil(HOP_LENGTH);
        let mut continuous_bgm_mid_cut_db = Vec::with_capacity(vocal_frames_out);
        for f in 0..vocal_frames_out {
            let src_f = f.min(total_pad_frames.saturating_sub(1));
            let inv = 1.0 / cut_w_acc[src_f].max(1e-6);
            let mut row = [0.0_f32; VOXGLUE_V4_BGM_CUT_BANDS];
            for b in 0..VOXGLUE_V4_BGM_CUT_BANDS {
                row[b] = (cut_acc[src_f][b] * inv).clamp(0.0, 4.5) as f32;
            }
            continuous_bgm_mid_cut_db.push(row);
        }

        Ok(VoxGlueConsoleOutput {
            vocal_wet_stereo,
            locked_vocal_gain_db: params.vocal_gain_db as f32,
            locked_bgm_gain_db: params.bgm_gain_db as f32,
            continuous_bgm_mid_cut_db,
        })
    }

    fn carve_v4_bgm_pocket_stereo(
        &self,
        bgm_interleaved_stereo: &[f32],
        continuous_bgm_mid_cut_db: &[[f32; VOXGLUE_V4_BGM_CUT_BANDS]],
        vocal_sample_count: usize,
        alignment_offset_frames: i64,
        sample_rate_hz: u32,
    ) -> Result<Vec<f32>, MixError> {
        if sample_rate_hz != VOXGLUE_V4_SAMPLE_RATE_HZ {
            return Err(MixError::InvalidSampleRate);
        }
        if !bgm_interleaved_stereo.len().is_multiple_of(2) {
            return Err(MixError::InvalidSampleRate);
        }
        let bgm_frames = bgm_interleaved_stereo.len() / 2;
        if bgm_frames == 0 || vocal_sample_count == 0 || continuous_bgm_mid_cut_db.is_empty() {
            return Ok(bgm_interleaved_stereo.to_vec());
        }

        let has_nonzero_cut = continuous_bgm_mid_cut_db
            .iter()
            .any(|row| row.iter().any(|&v| v.is_finite() && v > 1e-4));
        if !has_nonzero_cut {
            return Ok(bgm_interleaved_stereo.to_vec());
        }

        // Overlapping span in BGM sample coordinates: vocal[m] aligns with bgm[m + offset_frames].
        let ov_start_i = alignment_offset_frames.max(0);
        let ov_end_i =
            (alignment_offset_frames + (vocal_sample_count as i64)).min(bgm_frames as i64);
        if ov_start_i >= ov_end_i {
            return Ok(bgm_interleaved_stereo.to_vec());
        }

        // Add a small margin so STFT overlap boundaries crossfade cleanly to 0 dB unity.
        let margin = N_FFT;
        let span_start = (ov_start_i as usize).saturating_sub(margin);
        let span_end = ((ov_end_i as usize) + margin).min(bgm_frames);
        let span_len = span_end - span_start;

        let mut mid_span = vec![0.0_f64; span_len];
        let mut side_span = vec![0.0_f64; span_len];
        for i in 0..span_len {
            let b_idx = span_start + i;
            let l = sanitize_sample(bgm_interleaved_stereo[2 * b_idx]);
            let r = sanitize_sample(bgm_interleaved_stereo[2 * b_idx + 1]);
            mid_span[i] = 0.5 * (l + r);
            side_span[i] = 0.5 * (l - r);
        }

        // Resample the 50 Hz vocal-coordinate cut curve onto the BGM span at 50 Hz resolution.
        let span_eq_frames = (span_len.div_ceil(HOP_LENGTH)).max(1);
        let max_v_frame = continuous_bgm_mid_cut_db.len() - 1;
        let mut neg_cuts = vec![[0.0_f64; VOXGLUE_V4_BGM_CUT_BANDS]; span_eq_frames];
        for (sf, row) in neg_cuts.iter_mut().enumerate() {
            let b_sample = (span_start + sf * HOP_LENGTH + HOP_LENGTH / 2) as i64;
            let v_sample = b_sample - alignment_offset_frames;
            if v_sample < 0 || v_sample >= (vocal_sample_count as i64) {
                continue;
            }
            let v_f_pos = (v_sample as f64) / (HOP_LENGTH as f64);
            let lo = (v_f_pos.floor() as usize).min(max_v_frame);
            let hi = (lo + 1).min(max_v_frame);
            let frac = v_f_pos - (lo as f64);
            for b in 0..VOXGLUE_V4_BGM_CUT_BANDS {
                let c0 = f64::from(continuous_bgm_mid_cut_db[lo][b]).clamp(0.0, 4.5);
                let c1 = f64::from(continuous_bgm_mid_cut_db[hi][b]).clamp(0.0, 4.5);
                row[b] = -(c0 * (1.0 - frac) + c1 * frac);
            }
        }

        let t = tables();
        let mid_carved = apply_min_phase_band_eq(
            t,
            &mid_span,
            &neg_cuts,
            &t.bgm_cut_real_basis,
            &t.bgm_cut_imag_basis,
            BGM_CARVE_HOP,
        );

        let mut out = bgm_interleaved_stereo.to_vec();
        for i in 0..span_len {
            let b_idx = span_start + i;
            let l = mid_carved[i] + side_span[i];
            let r = mid_carved[i] - side_span[i];
            out[2 * b_idx] = l as f32;
            out[2 * b_idx + 1] = r as f32;
        }
        Ok(out)
    }
}

/// Default VoxGlue v4.1/v4.2 blind K-weighted vocal-to-BGM active-RMS pre-anchor target (dB).
pub const VOXGLUE_V4_PRE_ANCHOR_TARGET_DB: f64 = -1.5;

/// Zero-heap causal ITU-R BS.1770-4 48 kHz K-weighting biquad cascade matching
/// `voxglue/benchmark.py:k_weight_48k`.
#[derive(Clone, Copy, Default)]
struct StreamingKWeight48k {
    z1_a: f64,
    z2_a: f64,
    z1_b: f64,
    z2_b: f64,
}

impl StreamingKWeight48k {
    #[inline]
    fn process(&mut self, x: f64) -> f64 {
        const B1: [f64; 3] = [1.53512485958697, -2.69169618940638, 1.19839281085285];
        const A1: [f64; 3] = [1.0, -1.69065929318241, 0.73248077421585];
        const B2: [f64; 3] = [1.0, -2.0, 1.0];
        const A2: [f64; 3] = [1.0, -1.99004745483398, 0.99007225036621];

        let y1 = B1[0] * x + self.z1_a;
        self.z1_a = B1[1] * x - A1[1] * y1 + self.z2_a;
        self.z2_a = B1[2] * x - A1[2] * y1;

        let y2 = B2[0] * y1 + self.z1_b;
        self.z1_b = B2[1] * y1 - A2[1] * y2 + self.z2_b;
        self.z2_b = B2[2] * y1 - A2[2] * y2;
        y2
    }
}

/// Computes the strictly blind K-weighted active-RMS vocal pre-anchor scalar gain matching
/// `voxglue/benchmark.py:apply_vocal_pre_anchor`. Purely relative frame quantiles make the
/// anchored output invariant across `±30 dB` input mic-gain differences.
pub fn compute_vocal_pre_anchor_gain_48k(
    vocal_mono: &[f32],
    aligned_bgm_stereo: &[f32],
    sample_rate_hz: u32,
    target_db: f64,
) -> f32 {
    if sample_rate_hz != VOXGLUE_V4_SAMPLE_RATE_HZ
        || vocal_mono.is_empty()
        || aligned_bgm_stereo.len() != vocal_mono.len() * 2
    {
        return 1.0;
    }

    let n = vocal_mono.len();
    let frame_len = (0.020 * f64::from(sample_rate_hz)).round().max(1.0) as usize;
    let n_frames = n / frame_len;
    let mut v_frm = Vec::with_capacity(n_frames.max(1));
    let mut b_frm = Vec::with_capacity(n_frames.max(1));

    let mut kw_v = StreamingKWeight48k::default();
    let mut kw_bl = StreamingKWeight48k::default();
    let mut kw_br = StreamingKWeight48k::default();

    if n_frames >= 1 {
        for f in 0..n_frames {
            let start = f * frame_len;
            let mut v_sq = 0.0_f64;
            let mut b_sq = 0.0_f64;
            for i in 0..frame_len {
                let idx = start + i;
                let vk = kw_v.process(sanitize_sample(vocal_mono[idx]));
                let blk = kw_bl.process(sanitize_sample(aligned_bgm_stereo[2 * idx]));
                let brk = kw_br.process(sanitize_sample(aligned_bgm_stereo[2 * idx + 1]));
                v_sq += vk * vk;
                b_sq += blk * blk + brk * brk;
            }
            v_frm.push((v_sq / frame_len as f64).max(0.0).sqrt());
            b_frm.push((b_sq / (2 * frame_len) as f64).max(0.0).sqrt());
        }
    } else {
        let mut v_sq = 0.0_f64;
        let mut b_sq = 0.0_f64;
        for i in 0..n {
            let vk = kw_v.process(sanitize_sample(vocal_mono[i]));
            let blk = kw_bl.process(sanitize_sample(aligned_bgm_stereo[2 * i]));
            let brk = kw_br.process(sanitize_sample(aligned_bgm_stereo[2 * i + 1]));
            v_sq += vk * vk;
            b_sq += blk * blk + brk * brk;
        }
        v_frm.push((v_sq / n as f64).max(0.0).sqrt());
        b_frm.push((b_sq / (2 * n) as f64).max(0.0).sqrt());
    }

    let v_q90 = quantile_linear(&v_frm, 0.90);
    let b_q75 = quantile_linear(&b_frm, 0.75);
    let v_thr = 0.18 * v_q90;
    let b_thr = 0.18 * b_q75;

    let mut v_act_sq = 0.0_f64;
    let mut v_act_n = 0usize;
    for &r in &v_frm {
        if r >= v_thr {
            v_act_sq += r * r;
            v_act_n += 1;
        }
    }
    let mut b_act_sq = 0.0_f64;
    let mut b_act_n = 0usize;
    for &r in &b_frm {
        if r >= b_thr {
            b_act_sq += r * r;
            b_act_n += 1;
        }
    }

    let rms_v_act = (v_act_sq / v_act_n.max(1) as f64).sqrt();
    let rms_b_act = (b_act_sq / b_act_n.max(1) as f64).sqrt();
    if v_q90 <= 1e-8 || rms_v_act <= 1e-12 || rms_b_act <= 1e-12 {
        return 1.0;
    }

    let target_ratio = 10.0_f64.powf(target_db / 20.0);
    let min_gain = 10.0_f64.powf(-40.0 / 20.0);
    let max_gain = 10.0_f64.powf(40.0 / 20.0);
    ((rms_b_act * target_ratio) / rms_v_act).clamp(min_gain, max_gain) as f32
}

/// Applies blind K-weighted vocal pre-anchoring and returns `(anchored_vocal, applied_gain)`.
pub fn apply_vocal_pre_anchor_48k(
    vocal_mono: &[f32],
    aligned_bgm_stereo: &[f32],
    sample_rate_hz: u32,
    target_db: f64,
) -> (Vec<f32>, f32) {
    let gain = compute_vocal_pre_anchor_gain_48k(
        vocal_mono,
        aligned_bgm_stereo,
        sample_rate_hz,
        target_db,
    );
    let anchored = vocal_mono.iter().map(|&s| s * gain).collect();
    (anchored, gain)
}
