//! Inbound driving boundary for audio capability queries and mode commands.

use crate::app;
pub use crate::domain::{
    AccompanimentMode, PlatformCapabilities, RecordingState, SessionModeState, TargetPlatform,
};
use singee_core_shared::errors::SafeError;

/// Returns the authoritative capability flags for `platform`.
pub const fn platform_capabilities(platform: TargetPlatform) -> PlatformCapabilities {
    app::get_capabilities(platform)
}

/// Requests switching accompaniment routing mode for the active session state.
pub fn switch_accompaniment_mode(
    state: &mut SessionModeState,
    next: AccompanimentMode,
    self_process_excluded: bool,
) -> Result<(), SafeError> {
    app::request_mode_switch(state, next, self_process_excluded)
}
