//! Use-case orchestration for audio capabilities and accompaniment mode transitions.

use crate::domain::{
    AccompanimentMode, MonitorModeError, PlatformCapabilities, SessionModeState, TargetPlatform,
};
use singee_core_shared::errors::{ErrorCode, SafeError};

/// Returns the authoritative platform capabilities for `platform`.
pub const fn get_capabilities(platform: TargetPlatform) -> PlatformCapabilities {
    PlatformCapabilities::for_platform(platform)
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
