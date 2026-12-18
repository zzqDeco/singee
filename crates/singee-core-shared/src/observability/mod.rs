//! Control-plane structured JSON logging helpers (never invoke from RT audio threads).

use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Copy)]
pub enum LogLevel {
    Info,
    Warn,
    Error,
}

impl LogLevel {
    fn as_str(self) -> &'static str {
        match self {
            Self::Info => "info",
            Self::Warn => "warn",
            Self::Error => "error",
        }
    }
}

/// Emits a single-line redacted JSON event to stderr.
pub fn log_event(level: LogLevel, component: &'static str, action: &'static str, outcome: &'static str, duration_ns: u64) {
    let ts_ns = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    eprintln!(
        "{{\"timestamp_ns\":{ts_ns},\"level\":\"{}\",\"component\":\"{component}\",\"event_action\":\"{action}\",\"event_outcome\":\"{outcome}\",\"duration_ns\":{duration_ns}}}",
        level.as_str()
    );
}
