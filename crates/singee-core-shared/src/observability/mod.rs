//! Control-plane structured JSON logging helpers (never invoke from RT audio threads).

use std::fmt::Write as _;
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

fn push_json_escaped(out: &mut String, value: &str) {
    out.push('"');
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

fn format_log_event_json(
    ts_ns: u128,
    level: LogLevel,
    component: &str,
    action: &str,
    outcome: &str,
    duration_ns: u64,
) -> String {
    let mut out = String::with_capacity(128 + component.len() + action.len() + outcome.len());
    let _ = write!(out, "{{\"timestamp_ns\":{ts_ns},\"level\":");
    push_json_escaped(&mut out, level.as_str());
    out.push_str(",\"component\":");
    push_json_escaped(&mut out, component);
    out.push_str(",\"event_action\":");
    push_json_escaped(&mut out, action);
    out.push_str(",\"event_outcome\":");
    push_json_escaped(&mut out, outcome);
    let _ = write!(out, ",\"duration_ns\":{duration_ns}}}");
    out
}

/// Emits a single-line redacted JSON event to stderr.
pub fn log_event(
    level: LogLevel,
    component: &'static str,
    action: &'static str,
    outcome: &'static str,
    duration_ns: u64,
) {
    let ts_ns = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    let line = format_log_event_json(ts_ns, level, component, action, outcome, duration_ns);
    eprintln!("{line}");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn log_event_json_escapes_quotes_backslashes_and_control_chars() {
        let line = format_log_event_json(
            42,
            LogLevel::Warn,
            "singee\"core\\test",
            "line1\nline2\r\tact",
            "bad\x07ctrl",
            99,
        );
        assert_eq!(
            line,
            r#"{"timestamp_ns":42,"level":"warn","component":"singee\"core\\test","event_action":"line1\nline2\r\tact","event_outcome":"bad\u0007ctrl","duration_ns":99}"#
        );
        assert!(!line.contains('\n'));
        assert!(!line.contains('\r'));
    }
}
