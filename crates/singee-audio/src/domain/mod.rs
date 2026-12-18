//! Pure domain types and invariants for audio platform capabilities and accompaniment routing.

use std::fmt;

/// Target operating system queried for authoritative capability flags.
#[allow(clippy::upper_case_acronyms)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TargetPlatform {
    MacOS,
    IOS,
}

/// Accompaniment capture and monitoring routing mode for a recording session.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AccompanimentMode {
    FilePlayback,
    SystemPassthrough,
    SystemManagedMix,
    ExternalMixVocalOnly,
}

/// Active transport state of a recording session.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecordingState {
    Idle,
    Monitoring,
    Recording,
}

/// Domain error returned when an accompaniment mode transition violates an invariant.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MonitorModeError {
    LockedWhileRecording,
    UnsupportedOnPlatform,
    SelfExclusionRequired,
}

impl fmt::Display for MonitorModeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::LockedWhileRecording => {
                f.write_str("accompaniment mode is locked while recording")
            }
            Self::UnsupportedOnPlatform => {
                f.write_str("accompaniment mode is unsupported on this platform")
            }
            Self::SelfExclusionRequired => {
                f.write_str("self-process exclusion is required for system managed mix")
            }
        }
    }
}

impl std::error::Error for MonitorModeError {}

/// Authoritative audio routing and native framework capabilities for a platform.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PlatformCapabilities {
    pub file_playback: bool,
    pub system_passthrough: bool,
    pub system_managed_mix: bool,
    pub external_mix_vocal_only: bool,
    pub replaykit_broadcast: bool,
    pub core_ai: bool,
    pub music_understanding: bool,
    pub bnns_graph: bool,
    pub background_assets: bool,
    pub speech_analyzer: bool,
    pub foundation_models: bool,
}

impl PlatformCapabilities {
    /// Returns the authoritative capability set for the given target platform.
    pub const fn for_platform(platform: TargetPlatform) -> Self {
        match platform {
            TargetPlatform::MacOS => Self {
                file_playback: true,
                system_passthrough: true,
                system_managed_mix: true,
                external_mix_vocal_only: true,
                replaykit_broadcast: false,
                core_ai: true,
                music_understanding: true,
                bnns_graph: true,
                background_assets: true,
                speech_analyzer: true,
                foundation_models: true,
            },
            TargetPlatform::IOS => Self {
                file_playback: true,
                system_passthrough: false,
                system_managed_mix: false,
                external_mix_vocal_only: true,
                replaykit_broadcast: false,
                core_ai: true,
                music_understanding: true,
                bnns_graph: true,
                background_assets: true,
                speech_analyzer: true,
                foundation_models: true,
            },
        }
    }

    /// Returns whether the given accompaniment mode is supported by these capabilities.
    pub const fn supports_mode(&self, mode: AccompanimentMode) -> bool {
        match mode {
            AccompanimentMode::FilePlayback => self.file_playback,
            AccompanimentMode::SystemPassthrough => self.system_passthrough,
            AccompanimentMode::SystemManagedMix => self.system_managed_mix,
            AccompanimentMode::ExternalMixVocalOnly => self.external_mix_vocal_only,
        }
    }
}

/// Mutable routing state for a single audio session.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SessionModeState {
    pub platform: TargetPlatform,
    pub mode: AccompanimentMode,
    pub recording_state: RecordingState,
}

impl SessionModeState {
    /// Creates an idle session initialized to `FilePlayback` for the given platform.
    pub const fn new(platform: TargetPlatform) -> Self {
        Self {
            platform,
            mode: AccompanimentMode::FilePlayback,
            recording_state: RecordingState::Idle,
        }
    }

    /// Transitions to `next` if transport, capability, and self-exclusion rules hold.
    pub fn switch_mode(
        &mut self,
        next: AccompanimentMode,
        self_process_excluded: bool,
    ) -> Result<(), MonitorModeError> {
        if self.recording_state == RecordingState::Recording {
            return Err(MonitorModeError::LockedWhileRecording);
        }
        if !PlatformCapabilities::for_platform(self.platform).supports_mode(next) {
            return Err(MonitorModeError::UnsupportedOnPlatform);
        }
        if next == AccompanimentMode::SystemManagedMix && !self_process_excluded {
            return Err(MonitorModeError::SelfExclusionRequired);
        }
        self.mode = next;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn macos_capabilities_match_contract() {
        let caps = PlatformCapabilities::for_platform(TargetPlatform::MacOS);
        assert!(caps.file_playback);
        assert!(caps.system_passthrough);
        assert!(caps.system_managed_mix);
        assert!(caps.external_mix_vocal_only);
        assert!(!caps.replaykit_broadcast);
        assert!(caps.core_ai);
        assert!(caps.music_understanding);
        assert!(caps.bnns_graph);
        assert!(caps.background_assets);
        assert!(caps.speech_analyzer);
        assert!(caps.foundation_models);
    }

    #[test]
    fn ios_capabilities_disable_system_taps_and_replaykit() {
        let caps = PlatformCapabilities::for_platform(TargetPlatform::IOS);
        assert!(caps.file_playback);
        assert!(!caps.system_passthrough);
        assert!(!caps.system_managed_mix);
        assert!(caps.external_mix_vocal_only);
        assert!(!caps.replaykit_broadcast);
        assert!(caps.core_ai);
        assert!(caps.music_understanding);
        assert!(caps.bnns_graph);
        assert!(caps.background_assets);
        assert!(caps.speech_analyzer);
        assert!(caps.foundation_models);
    }

    #[test]
    fn mode_switch_is_locked_while_recording() {
        let mut state = SessionModeState {
            platform: TargetPlatform::MacOS,
            mode: AccompanimentMode::SystemPassthrough,
            recording_state: RecordingState::Recording,
        };
        assert_eq!(
            state.switch_mode(AccompanimentMode::SystemManagedMix, true),
            Err(MonitorModeError::LockedWhileRecording)
        );
        assert_eq!(state.mode, AccompanimentMode::SystemPassthrough);
    }

    #[test]
    fn ios_rejects_system_tap_modes() {
        let mut state = SessionModeState::new(TargetPlatform::IOS);
        assert_eq!(
            state.switch_mode(AccompanimentMode::SystemPassthrough, true),
            Err(MonitorModeError::UnsupportedOnPlatform)
        );
        assert_eq!(
            state.switch_mode(AccompanimentMode::SystemManagedMix, true),
            Err(MonitorModeError::UnsupportedOnPlatform)
        );
        assert_eq!(state.mode, AccompanimentMode::FilePlayback);

        assert!(
            state
                .switch_mode(AccompanimentMode::ExternalMixVocalOnly, false)
                .is_ok()
        );
        assert_eq!(state.mode, AccompanimentMode::ExternalMixVocalOnly);
    }

    #[test]
    fn macos_managed_mix_requires_self_exclusion() {
        let mut state = SessionModeState {
            platform: TargetPlatform::MacOS,
            mode: AccompanimentMode::FilePlayback,
            recording_state: RecordingState::Monitoring,
        };
        assert!(
            state
                .switch_mode(AccompanimentMode::SystemPassthrough, false)
                .is_ok()
        );
        assert_eq!(state.mode, AccompanimentMode::SystemPassthrough);

        assert_eq!(
            state.switch_mode(AccompanimentMode::SystemManagedMix, false),
            Err(MonitorModeError::SelfExclusionRequired)
        );
        assert_eq!(state.mode, AccompanimentMode::SystemPassthrough);

        assert!(
            state
                .switch_mode(AccompanimentMode::SystemManagedMix, true)
                .is_ok()
        );
        assert_eq!(state.mode, AccompanimentMode::SystemManagedMix);
    }
}
