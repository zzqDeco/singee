// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple

/// Target Apple platform mirroring `docs/contracts/bridge-v1.md`.
enum TargetPlatform: String, Sendable, Equatable, Codable {
    case macOS = "macos"
    case iOS = "ios"

    static var current: TargetPlatform {
        #if os(macOS)
        .macOS
        #elseif os(iOS)
        .iOS
        #endif
    }

    var displayName: String {
        switch self {
        case .macOS:
            "macOS 27"
        case .iOS:
            "iOS 27"
        }
    }
}

/// Accompaniment modes mirroring the Rust control-plane contract (`docs/contracts/bridge-v1.md`).
enum AccompanimentMode: String, Sendable, Equatable, Codable, Identifiable {
    case systemPassthrough = "system_passthrough"
    case systemManagedMix = "system_managed_mix"
    case filePlayback = "file_playback"
    case replaykitBroadcast = "replaykit_broadcast"
    case externalMixVocalOnly = "external_mix_vocal_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .systemPassthrough:
            L10n.tr("shared.accompaniment.system_passthrough.title")
        case .systemManagedMix:
            L10n.tr("shared.accompaniment.system_managed_mix.title")
        case .filePlayback:
            L10n.tr("shared.accompaniment.file_playback.title")
        case .replaykitBroadcast:
            L10n.tr("shared.accompaniment.replaykit_broadcast.title")
        case .externalMixVocalOnly:
            L10n.tr("shared.accompaniment.external_mix_vocal_only.title")
        }
    }

    var subtitle: String {
        switch self {
        case .systemPassthrough:
            L10n.tr("shared.accompaniment.system_passthrough.subtitle")
        case .systemManagedMix:
            L10n.tr("shared.accompaniment.system_managed_mix.subtitle")
        case .filePlayback:
            L10n.tr("shared.accompaniment.file_playback.subtitle")
        case .replaykitBroadcast:
            L10n.tr("shared.accompaniment.replaykit_broadcast.subtitle")
        case .externalMixVocalOnly:
            L10n.tr("shared.accompaniment.external_mix_vocal_only.subtitle")
        }
    }

    var technicalTag: String? {
        #if os(macOS)
        switch self {
        case .systemPassthrough:
            let behavior = MacAccompanimentMode.systemPassthrough.expectedMuteBehavior
            return behavior == .unmuted ? "CATapMuteBehavior.unmuted" : nil
        case .systemManagedMix:
            let behavior = MacAccompanimentMode.systemManagedMix.expectedMuteBehavior
            return behavior == .mutedWhenTapped ? "CATapMuteBehavior.mutedWhenTapped" : nil
        case .filePlayback, .replaykitBroadcast, .externalMixVocalOnly:
            return nil
        }
        #else
        return nil
        #endif
    }
}

/// Indicates the bridge backing providing `PlatformCapabilities`.
enum CoreBridgeBacking: Sendable, Equatable {
    case uniffi
}

/// Authoritative platform capability record mirroring `docs/contracts/bridge-v1.md`.
///
/// UI views must render exclusively from `supportedAccompanimentModes` and capability flags
/// without displaying disabled placeholders for unsupported platform features.
struct PlatformCapabilities: Sendable, Equatable {
    let platform: TargetPlatform
    let supportedAccompanimentModes: [AccompanimentMode]
    let supportsProcessTap: Bool
    let supportsManagedSystemMix: Bool
    let supportsLiveMonitoring: Bool
    let supportsCoreRecordingWithoutModelPacks: Bool
    let internalSampleRateHz: UInt32
    let bridgeBacking: CoreBridgeBacking
}

/// Control-plane bridge hook matching `docs/contracts/bridge-v1.md`.
protocol UniffiBridge: Sendable {
    func coreVersion() -> String
    func platformCapabilities(for platform: TargetPlatform) -> PlatformCapabilities
}
