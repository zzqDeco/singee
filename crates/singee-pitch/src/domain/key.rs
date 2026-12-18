//! Krumhansl-Kessler tonal profile correlation and F0-based key estimation.

use super::{KeyEstimate, hz_to_midi};

const KK_MAJOR: [f64; 12] = [
    6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88,
];

const KK_MINOR: [f64; 12] = [
    6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17,
];

const F0_HISTOGRAM_SIGMA_ST: f64 = 0.25;

/// Estimates the musical key by Pearson-correlating a 12-bin chroma vector against all 24
/// Krumhansl-Kessler major and minor key profiles.
pub fn correlate_krumhansl_kessler(chroma: &[f64; 12]) -> KeyEstimate {
    let mut x = [0.0_f64; 12];
    let mut mean_x = 0.0_f64;
    for (dst, &src) in x.iter_mut().zip(chroma.iter()) {
        let v = if src.is_finite() { src } else { 0.0 };
        *dst = v;
        mean_x += v;
    }
    mean_x /= 12.0;

    let mut dx = [0.0_f64; 12];
    let mut var_x = 0.0_f64;
    for i in 0..12 {
        let d = x[i] - mean_x;
        dx[i] = d;
        var_x += d * d;
    }

    if var_x <= 1e-18 || !var_x.is_finite() {
        return KeyEstimate {
            root_midi: 0,
            is_minor: false,
            confidence: 0.0,
        };
    }

    let mut best_root = 0_u8;
    let mut best_minor = false;
    let mut best_r = f64::NEG_INFINITY;

    for (is_minor, profile) in [(false, &KK_MAJOR), (true, &KK_MINOR)] {
        let mean_y = profile.iter().sum::<f64>() / 12.0;
        let mut dy = [0.0_f64; 12];
        let mut var_y = 0.0_f64;
        for i in 0..12 {
            let d = profile[i] - mean_y;
            dy[i] = d;
            var_y += d * d;
        }
        let denom = (var_x * var_y).sqrt();
        if denom <= 1e-18 {
            continue;
        }

        for root in 0..12_usize {
            let mut cov = 0.0_f64;
            for i in 0..12_usize {
                cov += dx[(root + i) % 12] * dy[i];
            }
            let r = cov / denom;
            if r.is_finite() && r > best_r {
                best_r = r;
                best_root = root as u8;
                best_minor = is_minor;
            }
        }
    }

    let confidence = if best_r.is_finite() {
        (best_r as f32).clamp(0.0, 1.0)
    } else {
        0.0
    };

    KeyEstimate {
        root_midi: best_root,
        is_minor: best_minor,
        confidence,
    }
}

/// Estimates the musical key from an F0 contour and per-frame confidence weights using a
/// Gaussian-smoothed (`sigma = 0.25` st) pitch-class histogram.
pub fn estimate_key_from_f0(f0_hz: &[f32], confidence: &[f32]) -> KeyEstimate {
    let n = f0_hz.len().min(confidence.len());
    let mut chroma = [0.0_f64; 12];
    let inv_two_sigma_sq = 0.5 / (F0_HISTOGRAM_SIGMA_ST * F0_HISTOGRAM_SIGMA_ST);
    let mut total_weight = 0.0_f64;

    for i in 0..n {
        let hz = f0_hz[i];
        let conf = confidence[i];
        if !hz.is_finite() || hz <= 0.0 || !conf.is_finite() || conf <= 0.0 {
            continue;
        }
        let w = f64::from(conf.clamp(0.0, 1.0));
        let midi = f64::from(hz_to_midi(hz));
        if !midi.is_finite() {
            continue;
        }
        let pc = midi.rem_euclid(12.0);
        let mut kernel = [0.0_f64; 12];
        let mut k_sum = 0.0_f64;
        for (bin, slot) in kernel.iter_mut().enumerate() {
            let mut dist = (pc - bin as f64).rem_euclid(12.0);
            if dist > 6.0 {
                dist = 12.0 - dist;
            }
            let g = (-dist * dist * inv_two_sigma_sq).exp();
            *slot = g;
            k_sum += g;
        }
        if k_sum > 0.0 {
            let scale = w / k_sum;
            for bin in 0..12 {
                chroma[bin] += kernel[bin] * scale;
            }
            total_weight += w;
        }
    }

    if total_weight <= 0.0 {
        return KeyEstimate {
            root_midi: 0,
            is_minor: false,
            confidence: 0.0,
        };
    }

    correlate_krumhansl_kessler(&chroma)
}
