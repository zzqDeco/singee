//! Shared numeric bounds and pure scalar audio helpers for Singee crates.

pub const INTERNAL_SAMPLE_RATE_HZ: u32 = 48_000;
pub const PROJECT_SCHEMA_VERSION: u32 = 1;
pub const MIN_ALIGNMENT_OFFSET_MS: f64 = -10_000.0;
pub const MAX_ALIGNMENT_OFFSET_MS: f64 = 10_000.0;
pub const DEFAULT_MONITOR_LIMITER_LINEAR: f32 = 0.94406086; // -0.5 dBFS
pub const EXPORT_LIMITER_LINEAR: f32 = 0.8912509; // -1.0 dBTP
pub const MIN_GAIN_DB: f64 = -60.0;
pub const MAX_GAIN_DB: f64 = 24.0;
pub const MIN_ORIGINAL_VOCAL_MIX: f64 = 0.0;
pub const MAX_ORIGINAL_VOCAL_MIX: f64 = 1.0;
pub const MAX_DISPLAY_NAME_CHARS: usize = 120;

/// Converts gain in decibels to a linear scalar multiplier.
///
/// Returns `0.0` at or below [`MIN_GAIN_DB`] or for non-finite inputs, and clamps
/// finite values above [`MAX_GAIN_DB`] to [`MAX_GAIN_DB`].
#[inline]
pub fn db_to_linear(db: f64) -> f32 {
    if !db.is_finite() || db <= MIN_GAIN_DB {
        return 0.0;
    }
    10.0_f64.powf(db.clamp(MIN_GAIN_DB, MAX_GAIN_DB) / 20.0) as f32
}

/// Maps non-finite PCM samples to `0.0` and applies a C1-continuous soft-knee
/// limiter clamped strictly to `[-EXPORT_LIMITER_LINEAR, EXPORT_LIMITER_LINEAR]`.
#[inline]
pub fn soft_limit_export(sample: f32) -> f32 {
    if !sample.is_finite() {
        return 0.0;
    }
    let limit = EXPORT_LIMITER_LINEAR;
    let knee = limit * 0.75;
    let abs = sample.abs();
    if abs <= knee {
        return sample;
    }
    let headroom = limit - knee;
    let shaped = knee + headroom * ((abs - knee) / headroom).tanh();
    shaped.copysign(sample).clamp(-limit, limit)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn db_to_linear_handles_bounds_and_non_finite() {
        assert_eq!(db_to_linear(f64::NAN), 0.0);
        assert_eq!(db_to_linear(f64::NEG_INFINITY), 0.0);
        assert_eq!(db_to_linear(f64::INFINITY), 0.0);
        assert_eq!(db_to_linear(MIN_GAIN_DB), 0.0);
        assert_eq!(db_to_linear(-90.0), 0.0);
        assert!((db_to_linear(0.0) - 1.0).abs() < 1e-6);
        assert!((db_to_linear(6.0) - 1.995_262_4).abs() < 1e-5);
        assert!((db_to_linear(MAX_GAIN_DB) - db_to_linear(100.0)).abs() < 1e-6);
    }

    #[test]
    fn soft_limit_export_is_linear_below_knee_and_strictly_bounded() {
        assert_eq!(soft_limit_export(f32::NAN).to_bits(), 0.0_f32.to_bits());
        assert_eq!(
            soft_limit_export(f32::INFINITY).to_bits(),
            0.0_f32.to_bits()
        );
        assert_eq!(
            soft_limit_export(f32::NEG_INFINITY).to_bits(),
            0.0_f32.to_bits()
        );
        assert_eq!(soft_limit_export(0.5).to_bits(), 0.5_f32.to_bits());
        assert_eq!(soft_limit_export(-0.5).to_bits(), (-0.5_f32).to_bits());

        for value in [0.7_f32, 0.9, 1.0, 2.5, 100.0, f32::MAX] {
            let pos = soft_limit_export(value);
            let neg = soft_limit_export(-value);
            assert!(pos.is_finite() && (0.0 < pos && pos <= EXPORT_LIMITER_LINEAR));
            assert!(neg.is_finite() && (-EXPORT_LIMITER_LINEAR..0.0).contains(&neg));
            assert!((pos + neg).abs() < 1e-7);
        }
    }
}
