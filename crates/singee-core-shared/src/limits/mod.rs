//! Shared numeric bounds for audio engine, alignment, and project metadata.

pub const INTERNAL_SAMPLE_RATE_HZ: u32 = 48_000;
pub const PROJECT_SCHEMA_VERSION: u32 = 1;
pub const MIN_ALIGNMENT_OFFSET_MS: f64 = -1000.0;
pub const MAX_ALIGNMENT_OFFSET_MS: f64 = 1000.0;
pub const DEFAULT_MONITOR_LIMITER_LINEAR: f32 = 0.94406086; // -0.5 dBFS
