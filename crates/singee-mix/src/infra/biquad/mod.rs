//! RBJ Audio EQ Cookbook second-order IIR biquad filters in `f64` transposed direct form II.

use std::f64::consts::TAU;

const MAX_NYQUIST_RATIO: f64 = 0.45;
const MIN_Q: f64 = 1e-4;
const MAX_GAIN_DB: f64 = 60.0;

/// Second-order IIR biquad filter storing normalized coefficients and TDF-II state.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Biquad {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1: f64,
    z2: f64,
}

impl Default for Biquad {
    fn default() -> Self {
        Self::identity()
    }
}

impl Biquad {
    /// Returns a unity-gain pass-through filter.
    pub const fn identity() -> Self {
        Self {
            b0: 1.0,
            b1: 0.0,
            b2: 0.0,
            a1: 0.0,
            a2: 0.0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    /// Creates a 2nd-order high-pass filter using the RBJ cookbook coefficients.
    pub fn hpf(sample_rate_hz: f64, freq_hz: f64, q: f64) -> Self {
        let Some((cos_w0, alpha)) = prepare_trig(sample_rate_hz, freq_hz, q) else {
            return Self::identity();
        };
        let one_plus_cos = 1.0 + cos_w0;
        let b0 = one_plus_cos * 0.5;
        let b1 = -one_plus_cos;
        let b2 = one_plus_cos * 0.5;
        let a0 = 1.0 + alpha;
        let a1 = -2.0 * cos_w0;
        let a2 = 1.0 - alpha;
        Self::from_raw(b0, b1, b2, a0, a1, a2)
    }

    /// Creates a 2nd-order low-pass filter using the RBJ cookbook coefficients.
    pub fn lpf(sample_rate_hz: f64, freq_hz: f64, q: f64) -> Self {
        let Some((cos_w0, alpha)) = prepare_trig(sample_rate_hz, freq_hz, q) else {
            return Self::identity();
        };
        let one_minus_cos = 1.0 - cos_w0;
        let b0 = one_minus_cos * 0.5;
        let b1 = one_minus_cos;
        let b2 = one_minus_cos * 0.5;
        let a0 = 1.0 + alpha;
        let a1 = -2.0 * cos_w0;
        let a2 = 1.0 - alpha;
        Self::from_raw(b0, b1, b2, a0, a1, a2)
    }

    /// Creates a peaking EQ filter using the RBJ cookbook coefficients.
    pub fn peaking(sample_rate_hz: f64, freq_hz: f64, q: f64, gain_db: f64) -> Self {
        if !gain_db.is_finite() || gain_db.abs() < 1e-9 {
            return Self::identity();
        }
        let Some((cos_w0, alpha)) = prepare_trig(sample_rate_hz, freq_hz, q) else {
            return Self::identity();
        };
        let a = 10.0_f64.powf(gain_db.clamp(-MAX_GAIN_DB, MAX_GAIN_DB) / 40.0);
        let b0 = 1.0 + alpha * a;
        let b1 = -2.0 * cos_w0;
        let b2 = 1.0 - alpha * a;
        let a0 = 1.0 + alpha / a;
        let a1 = -2.0 * cos_w0;
        let a2 = 1.0 - alpha / a;
        Self::from_raw(b0, b1, b2, a0, a1, a2)
    }

    /// Creates a high-shelf EQ filter parameterized by `q` using the RBJ cookbook coefficients.
    pub fn high_shelf(sample_rate_hz: f64, freq_hz: f64, q: f64, gain_db: f64) -> Self {
        if !gain_db.is_finite() || gain_db.abs() < 1e-9 {
            return Self::identity();
        }
        let Some((cos_w0, alpha)) = prepare_trig(sample_rate_hz, freq_hz, q) else {
            return Self::identity();
        };
        let a = 10.0_f64.powf(gain_db.clamp(-MAX_GAIN_DB, MAX_GAIN_DB) / 40.0);
        let a_plus_1 = a + 1.0;
        let a_minus_1 = a - 1.0;
        let two_sqrt_a_alpha = 2.0 * a.sqrt() * alpha;

        let b0 = a * (a_plus_1 + a_minus_1 * cos_w0 + two_sqrt_a_alpha);
        let b1 = -2.0 * a * (a_minus_1 + a_plus_1 * cos_w0);
        let b2 = a * (a_plus_1 + a_minus_1 * cos_w0 - two_sqrt_a_alpha);
        let a0 = a_plus_1 - a_minus_1 * cos_w0 + two_sqrt_a_alpha;
        let a1 = 2.0 * (a_minus_1 - a_plus_1 * cos_w0);
        let a2 = a_plus_1 - a_minus_1 * cos_w0 - two_sqrt_a_alpha;
        Self::from_raw(b0, b1, b2, a0, a1, a2)
    }

    /// Creates a constant-0 dB-peak-gain bandpass filter using the RBJ cookbook coefficients.
    pub fn bandpass(sample_rate_hz: f64, freq_hz: f64, q: f64) -> Self {
        let Some((cos_w0, alpha)) = prepare_trig(sample_rate_hz, freq_hz, q) else {
            return Self::identity();
        };
        let b0 = alpha;
        let b1 = 0.0;
        let b2 = -alpha;
        let a0 = 1.0 + alpha;
        let a1 = -2.0 * cos_w0;
        let a2 = 1.0 - alpha;
        Self::from_raw(b0, b1, b2, a0, a1, a2)
    }

    /// Processes a single sample using transposed direct form II, sanitizing non-finite inputs.
    #[inline]
    pub fn process(&mut self, input: f64) -> f64 {
        let x = if input.is_finite() { input } else { 0.0 };
        let y = self.b0 * x + self.z1;
        self.z1 = self.b1 * x - self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        if y.is_finite() && self.z1.is_finite() && self.z2.is_finite() {
            y
        } else {
            self.reset();
            0.0
        }
    }

    /// Clears the internal filter delay state.
    #[inline]
    pub fn reset(&mut self) {
        self.z1 = 0.0;
        self.z2 = 0.0;
    }

    fn from_raw(b0: f64, b1: f64, b2: f64, a0: f64, a1: f64, a2: f64) -> Self {
        if !a0.is_finite() || a0.abs() < 1e-18 {
            return Self::identity();
        }
        let inv_a0 = 1.0 / a0;
        let nb0 = b0 * inv_a0;
        let nb1 = b1 * inv_a0;
        let nb2 = b2 * inv_a0;
        let na1 = a1 * inv_a0;
        let na2 = a2 * inv_a0;
        if [nb0, nb1, nb2, na1, na2].iter().all(|c| c.is_finite()) {
            Self {
                b0: nb0,
                b1: nb1,
                b2: nb2,
                a1: na1,
                a2: na2,
                z1: 0.0,
                z2: 0.0,
            }
        } else {
            Self::identity()
        }
    }
}

fn prepare_trig(sample_rate_hz: f64, freq_hz: f64, q: f64) -> Option<(f64, f64)> {
    if !sample_rate_hz.is_finite()
        || sample_rate_hz < 1.0
        || !freq_hz.is_finite()
        || !q.is_finite()
        || q <= 0.0
    {
        return None;
    }
    let max_freq = (MAX_NYQUIST_RATIO * sample_rate_hz).max(1e-3);
    let min_freq = 1.0_f64.min(max_freq);
    let clamped_freq = freq_hz.clamp(min_freq, max_freq);
    let clamped_q = q.max(MIN_Q);
    let w0 = TAU * clamped_freq / sample_rate_hz;
    let (sin_w0, cos_w0) = w0.sin_cos();
    let alpha = sin_w0 / (2.0 * clamped_q);
    Some((cos_w0, alpha))
}
