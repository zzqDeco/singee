//! Wait-free, bounded-time C ABI entry points for the real-time audio data plane.

use singee_core_shared::limits::{DEFAULT_MONITOR_LIMITER_LINEAR, soft_limit_export};

const RT_ABI_VERSION: u32 = 1;

/// Returns the real-time C ABI contract version.
#[unsafe(no_mangle)]
pub extern "C" fn singee_rt_abi_version() -> u32 {
    RT_ABI_VERSION
}

/// Maps non-finite PCM samples to `0.0` and clamps finite samples to the
/// default monitor safety limiter bounds (`[-0.94406086, 0.94406086]`).
#[unsafe(no_mangle)]
pub extern "C" fn singee_rt_clamp_sample(sample: f32) -> f32 {
    if !sample.is_finite() {
        return 0.0;
    }
    let limit = DEFAULT_MONITOR_LIMITER_LINEAR;
    sample.clamp(-limit, limit)
}

/// Maps non-finite PCM samples to `0.0` and soft-limits finite samples strictly
/// within the export safety limiter ceiling (`[-0.8912509, 0.8912509]`, `-1.0 dBTP`).
#[unsafe(no_mangle)]
pub extern "C" fn singee_rt_soft_limit_export(sample: f32) -> f32 {
    soft_limit_export(sample)
}

#[cfg(test)]
mod tests {
    use super::*;
    use singee_core_shared::limits::EXPORT_LIMITER_LINEAR;

    #[test]
    fn abi_version_is_one() {
        assert_eq!(singee_rt_abi_version(), 1);
    }

    #[test]
    fn clamp_sample_sanitizes_and_bounds() {
        let limit = DEFAULT_MONITOR_LIMITER_LINEAR;
        assert_eq!(
            singee_rt_clamp_sample(f32::NAN).to_bits(),
            0.0_f32.to_bits()
        );
        assert_eq!(
            singee_rt_clamp_sample(f32::INFINITY).to_bits(),
            0.0_f32.to_bits()
        );
        assert_eq!(
            singee_rt_clamp_sample(f32::NEG_INFINITY).to_bits(),
            0.0_f32.to_bits()
        );
        assert_eq!(singee_rt_clamp_sample(1.5).to_bits(), limit.to_bits());
        assert_eq!(singee_rt_clamp_sample(-1.5).to_bits(), (-limit).to_bits());
        assert_eq!(singee_rt_clamp_sample(0.25).to_bits(), 0.25_f32.to_bits());
        assert_eq!(
            singee_rt_clamp_sample(-0.25).to_bits(),
            (-0.25_f32).to_bits()
        );
    }

    #[test]
    fn soft_limit_export_sanitizes_and_bounds() {
        assert_eq!(
            singee_rt_soft_limit_export(f32::NAN).to_bits(),
            0.0_f32.to_bits()
        );
        assert_eq!(
            singee_rt_soft_limit_export(f32::INFINITY).to_bits(),
            0.0_f32.to_bits()
        );
        assert_eq!(
            singee_rt_soft_limit_export(f32::NEG_INFINITY).to_bits(),
            0.0_f32.to_bits()
        );
        assert_eq!(
            singee_rt_soft_limit_export(0.25).to_bits(),
            0.25_f32.to_bits()
        );
        for value in [0.9_f32, 1.5, 10.0, f32::MAX] {
            assert!(singee_rt_soft_limit_export(value) <= EXPORT_LIMITER_LINEAR);
            assert!(singee_rt_soft_limit_export(-value) >= -EXPORT_LIMITER_LINEAR);
        }
    }
}
