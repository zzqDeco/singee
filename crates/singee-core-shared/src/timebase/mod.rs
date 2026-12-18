//! Monotonic host-time conversions shared across audio synchronization modules.

#[inline]
pub fn frames_to_ms(frames: i64, sample_rate_hz: u32) -> f64 {
    if sample_rate_hz == 0 {
        return 0.0;
    }
    (frames as f64) * 1000.0 / (sample_rate_hz as f64)
}

#[inline]
pub fn ms_to_frames(ms: f64, sample_rate_hz: u32) -> i64 {
    (ms * (sample_rate_hz as f64) / 1000.0).round() as i64
}
