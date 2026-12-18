//! Composition root and UniFFI control-plane bridge for Singee.

use singee_audio::adapter as audio_adapter;

pub use singee_audio::infra::rt::{singee_rt_abi_version, singee_rt_clamp_sample};

uniffi::setup_scaffolding!();

/// Target operating system queried for authoritative runtime capabilities.
#[allow(clippy::upper_case_acronyms)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TargetPlatform {
    MacOS,
    IOS,
}

/// Authoritative feature and framework capabilities reported by the Rust core.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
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

impl From<TargetPlatform> for audio_adapter::TargetPlatform {
    fn from(platform: TargetPlatform) -> Self {
        match platform {
            TargetPlatform::MacOS => Self::MacOS,
            TargetPlatform::IOS => Self::IOS,
        }
    }
}

impl From<audio_adapter::PlatformCapabilities> for PlatformCapabilities {
    fn from(caps: audio_adapter::PlatformCapabilities) -> Self {
        Self {
            file_playback: caps.file_playback,
            system_passthrough: caps.system_passthrough,
            system_managed_mix: caps.system_managed_mix,
            external_mix_vocal_only: caps.external_mix_vocal_only,
            replaykit_broadcast: caps.replaykit_broadcast,
            core_ai: caps.core_ai,
            music_understanding: caps.music_understanding,
            bnns_graph: caps.bnns_graph,
            background_assets: caps.background_assets,
            speech_analyzer: caps.speech_analyzer,
            foundation_models: caps.foundation_models,
        }
    }
}

/// Returns the semantic version of the Singee core package.
#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

/// Returns the authoritative platform capabilities for the requested target platform.
#[uniffi::export]
pub fn platform_capabilities(platform: TargetPlatform) -> PlatformCapabilities {
    audio_adapter::platform_capabilities(platform.into()).into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn core_version_matches_workspace() {
        assert_eq!(core_version(), "0.1.0");
    }

    #[test]
    fn bridge_capabilities_delegate_to_audio_core() {
        let mac = platform_capabilities(TargetPlatform::MacOS);
        let ios = platform_capabilities(TargetPlatform::IOS);
        assert!(mac.system_passthrough);
        assert!(mac.system_managed_mix);
        assert!(!mac.replaykit_broadcast);
        assert!(!ios.system_passthrough);
        assert!(!ios.system_managed_mix);
        assert!(!ios.replaykit_broadcast);
        assert!(ios.file_playback);
        assert!(ios.external_mix_vocal_only);
    }

    #[test]
    fn rt_abi_symbol_reexport_works() {
        assert_eq!(singee_rt_abi_version(), 1);
    }
}
