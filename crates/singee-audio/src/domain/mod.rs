//! Pure domain types and invariants for audio platform capabilities and accompaniment routing.

use std::fmt;

/// Target operating system queried for authoritative capability flags.
#[allow(clippy::upper_case_acronyms)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TargetPlatform {
    MacOS,
    IOS,
    Android,
}

/// Accompaniment capture and monitoring routing mode for a recording session.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AccompanimentMode {
    FilePlayback,
    SystemPassthrough,
    SystemManagedMix,
    ExternalMixVocalOnly,
    ReplaykitBroadcast,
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
    pub live_vocal_monitoring: bool,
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
                live_vocal_monitoring: true,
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
                replaykit_broadcast: true,
                live_vocal_monitoring: false,
                core_ai: true,
                music_understanding: true,
                bnns_graph: true,
                background_assets: true,
                speech_analyzer: true,
                foundation_models: true,
            },
            TargetPlatform::Android => Self {
                file_playback: true,
                system_passthrough: true,
                system_managed_mix: false,
                external_mix_vocal_only: true,
                replaykit_broadcast: false,
                live_vocal_monitoring: false,
                core_ai: false,
                music_understanding: false,
                bnns_graph: false,
                background_assets: false,
                speech_analyzer: false,
                foundation_models: false,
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
            AccompanimentMode::ReplaykitBroadcast => self.replaykit_broadcast,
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

const MIN_ALIGNMENT_OFFSET_MS: f64 = -10_000.0;
const MAX_ALIGNMENT_OFFSET_MS: f64 = 10_000.0;

/// Latency and stream-start measurements used to estimate vocal-to-BGM alignment.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct AlignmentInputs {
    pub mode: AccompanimentMode,
    pub input_latency_ms: f64,
    pub output_latency_ms: f64,
    pub tap_to_mix_latency_ms: f64,
    pub stream_start_delta_ms: f64,
}

#[inline]
fn sanitize_finite(value: f64) -> f64 {
    if value.is_finite() { value } else { 0.0 }
}

#[inline]
fn sanitize_latency(value: f64) -> f64 {
    sanitize_finite(value).max(0.0)
}

/// Computes the initial vocal alignment offset in milliseconds, clamped to `[-10000.0, 10000.0]`.
pub fn compute_alignment_offset_ms(inputs: AlignmentInputs) -> f64 {
    let d_in = sanitize_latency(inputs.input_latency_ms);
    let d_out = sanitize_latency(inputs.output_latency_ms);
    let d_tap_to_mix = sanitize_latency(inputs.tap_to_mix_latency_ms);
    let stream_start_delta = sanitize_finite(inputs.stream_start_delta_ms);

    let raw = match inputs.mode {
        AccompanimentMode::ExternalMixVocalOnly => 0.0,
        AccompanimentMode::FilePlayback => -(d_in + d_out),
        AccompanimentMode::SystemPassthrough | AccompanimentMode::ReplaykitBroadcast => {
            stream_start_delta - (d_in + d_out)
        }
        AccompanimentMode::SystemManagedMix => stream_start_delta - (d_in + d_tap_to_mix + d_out),
    };
    if raw.is_nan() {
        return 0.0;
    }
    let clamped = raw.clamp(MIN_ALIGNMENT_OFFSET_MS, MAX_ALIGNMENT_OFFSET_MS);
    if clamped == 0.0 { 0.0 } else { clamped }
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
        assert!(caps.live_vocal_monitoring);
        assert!(caps.core_ai);
        assert!(caps.music_understanding);
        assert!(caps.bnns_graph);
        assert!(caps.background_assets);
        assert!(caps.speech_analyzer);
        assert!(caps.foundation_models);
    }

    #[test]
    fn ios_capabilities_enable_broadcast_and_disable_vocal_ear_return() {
        let caps = PlatformCapabilities::for_platform(TargetPlatform::IOS);
        assert!(caps.file_playback);
        assert!(!caps.system_passthrough);
        assert!(!caps.system_managed_mix);
        assert!(caps.external_mix_vocal_only);
        assert!(caps.replaykit_broadcast);
        assert!(!caps.live_vocal_monitoring);
        assert!(caps.core_ai);
        assert!(caps.music_understanding);
        assert!(caps.bnns_graph);
        assert!(caps.background_assets);
        assert!(caps.speech_analyzer);
        assert!(caps.foundation_models);
    }

    #[test]
    fn android_capabilities_enable_playback_capture_and_disable_ear_return() {
        let caps = PlatformCapabilities::for_platform(TargetPlatform::Android);
        assert!(caps.file_playback);
        assert!(caps.system_passthrough);
        assert!(!caps.system_managed_mix);
        assert!(caps.external_mix_vocal_only);
        assert!(!caps.replaykit_broadcast);
        assert!(!caps.live_vocal_monitoring);
        assert!(!caps.core_ai);
        assert!(!caps.music_understanding);
        assert!(!caps.bnns_graph);
        assert!(!caps.background_assets);
        assert!(!caps.speech_analyzer);
        assert!(!caps.foundation_models);

        let mut state = SessionModeState::new(TargetPlatform::Android);
        assert!(
            state
                .switch_mode(AccompanimentMode::SystemPassthrough, true)
                .is_ok()
        );
        assert_eq!(state.mode, AccompanimentMode::SystemPassthrough);
        assert_eq!(
            state.switch_mode(AccompanimentMode::SystemManagedMix, true),
            Err(MonitorModeError::UnsupportedOnPlatform)
        );
        assert!(
            state
                .switch_mode(AccompanimentMode::ExternalMixVocalOnly, false)
                .is_ok()
        );
        assert_eq!(state.mode, AccompanimentMode::ExternalMixVocalOnly);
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
                .switch_mode(AccompanimentMode::ReplaykitBroadcast, false)
                .is_ok()
        );
        assert_eq!(state.mode, AccompanimentMode::ReplaykitBroadcast);

        assert!(
            state
                .switch_mode(AccompanimentMode::ExternalMixVocalOnly, false)
                .is_ok()
        );
        assert_eq!(state.mode, AccompanimentMode::ExternalMixVocalOnly);
    }

    #[test]
    fn macos_rejects_replaykit_broadcast_mode() {
        let mut state = SessionModeState::new(TargetPlatform::MacOS);
        assert_eq!(
            state.switch_mode(AccompanimentMode::ReplaykitBroadcast, true),
            Err(MonitorModeError::UnsupportedOnPlatform)
        );
        assert_eq!(state.mode, AccompanimentMode::FilePlayback);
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

    #[test]
    fn alignment_offset_matches_all_four_modes() {
        let base = AlignmentInputs {
            mode: AccompanimentMode::ExternalMixVocalOnly,
            input_latency_ms: 4.5,
            output_latency_ms: 5.5,
            tap_to_mix_latency_ms: 2.0,
            stream_start_delta_ms: 3.0,
        };
        assert_eq!(compute_alignment_offset_ms(base), 0.0);

        let file = AlignmentInputs {
            mode: AccompanimentMode::FilePlayback,
            ..base
        };
        assert!((compute_alignment_offset_ms(file) - (-10.0)).abs() < 1e-9);

        let passthrough = AlignmentInputs {
            mode: AccompanimentMode::SystemPassthrough,
            ..base
        };
        assert!((compute_alignment_offset_ms(passthrough) - (-7.0)).abs() < 1e-9);

        let managed = AlignmentInputs {
            mode: AccompanimentMode::SystemManagedMix,
            ..base
        };
        assert!((compute_alignment_offset_ms(managed) - (-9.0)).abs() < 1e-9);

        let broadcast = AlignmentInputs {
            mode: AccompanimentMode::ReplaykitBroadcast,
            ..base
        };
        assert!((compute_alignment_offset_ms(broadcast) - (-7.0)).abs() < 1e-9);
    }

    #[test]
    fn alignment_offset_sanitizes_negative_latencies_non_finite_and_clamps() {
        let neg_lat = AlignmentInputs {
            mode: AccompanimentMode::SystemManagedMix,
            input_latency_ms: -12.0,
            output_latency_ms: -5.0,
            tap_to_mix_latency_ms: -1.0,
            stream_start_delta_ms: 15.0,
        };
        assert!((compute_alignment_offset_ms(neg_lat) - 15.0).abs() < 1e-9);

        let non_finite = AlignmentInputs {
            mode: AccompanimentMode::SystemManagedMix,
            input_latency_ms: f64::NAN,
            output_latency_ms: f64::INFINITY,
            tap_to_mix_latency_ms: f64::NEG_INFINITY,
            stream_start_delta_ms: f64::NAN,
        };
        assert_eq!(
            compute_alignment_offset_ms(non_finite).to_bits(),
            0.0_f64.to_bits()
        );

        let late_tap = AlignmentInputs {
            mode: AccompanimentMode::SystemPassthrough,
            input_latency_ms: 10.0,
            output_latency_ms: 170.0,
            tap_to_mix_latency_ms: 0.0,
            stream_start_delta_ms: -4570.0,
        };
        assert!((compute_alignment_offset_ms(late_tap) - (-4750.0)).abs() < 1e-9);

        let clamp_low = AlignmentInputs {
            mode: AccompanimentMode::FilePlayback,
            input_latency_ms: 9000.0,
            output_latency_ms: 8000.0,
            tap_to_mix_latency_ms: 0.0,
            stream_start_delta_ms: 0.0,
        };
        assert_eq!(compute_alignment_offset_ms(clamp_low), -10_000.0);

        let clamp_high = AlignmentInputs {
            mode: AccompanimentMode::SystemPassthrough,
            input_latency_ms: 5.0,
            output_latency_ms: 5.0,
            tap_to_mix_latency_ms: 0.0,
            stream_start_delta_ms: 25_000.0,
        };
        assert_eq!(compute_alignment_offset_ms(clamp_high), 10_000.0);

        let overflow_inf = AlignmentInputs {
            mode: AccompanimentMode::FilePlayback,
            input_latency_ms: f64::MAX,
            output_latency_ms: f64::MAX,
            tap_to_mix_latency_ms: 0.0,
            stream_start_delta_ms: 0.0,
        };
        assert_eq!(compute_alignment_offset_ms(overflow_inf), -10_000.0);
    }
}
