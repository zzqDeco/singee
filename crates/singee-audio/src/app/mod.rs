//! Use-case orchestration for audio capabilities, accompaniment mode transitions, and alignment.

use crate::domain::{
    AccompanimentMode, AlignmentInputs, MonitorModeError, PlatformCapabilities, RecordingState,
    SessionModeState, TargetPlatform,
};
use singee_core_shared::errors::{ErrorCode, SafeError};

/// Returns the authoritative platform capabilities for `platform`.
pub const fn get_capabilities(platform: TargetPlatform) -> PlatformCapabilities {
    PlatformCapabilities::for_platform(platform)
}

/// Computes the clamped initial vocal alignment offset in milliseconds.
pub fn compute_alignment_offset_ms(inputs: AlignmentInputs) -> f64 {
    crate::domain::compute_alignment_offset_ms(inputs)
}

/// Validates a stateless accompaniment mode transition and returns `next` when allowed.
pub fn validate_mode_switch(
    platform: TargetPlatform,
    current: AccompanimentMode,
    recording_state: RecordingState,
    next: AccompanimentMode,
    self_process_excluded: bool,
) -> Result<AccompanimentMode, MonitorModeError> {
    let mut state = SessionModeState {
        platform,
        mode: current,
        recording_state,
    };
    state.switch_mode(next, self_process_excluded)?;
    Ok(state.mode)
}

/// Attempts to switch the session's accompaniment mode, returning a redacted error on rejection.
pub fn request_mode_switch(
    state: &mut SessionModeState,
    next: AccompanimentMode,
    self_process_excluded: bool,
) -> Result<(), SafeError> {
    state
        .switch_mode(next, self_process_excluded)
        .map_err(map_mode_error)
}

const fn map_mode_error(err: MonitorModeError) -> SafeError {
    match err {
        MonitorModeError::LockedWhileRecording => SafeError::new(
            ErrorCode::InvalidState,
            "accompaniment mode is locked while recording",
        ),
        MonitorModeError::UnsupportedOnPlatform => SafeError::new(
            ErrorCode::UnsupportedCapability,
            "accompaniment mode is unsupported on this platform",
        ),
        MonitorModeError::SelfExclusionRequired => SafeError::new(
            ErrorCode::SelfExclusionRequired,
            "self-process exclusion is required for system managed mix",
        ),
    }
}
