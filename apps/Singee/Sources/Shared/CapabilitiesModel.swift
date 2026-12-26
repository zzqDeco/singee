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

/// Indicates whether `PlatformCapabilities` came from the generated UniFFI core or the Phase 0 stub.
enum CoreBridgeBacking: Sendable, Equatable {
    case phase0Stub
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

/// Control-plane bridge hook matching the Phase 0 surface in `docs/contracts/bridge-v1.md`.
///
/// Replace `Phase0CoreBridgeStub` with the generated UniFFI implementation once `make gen`
/// writes `contracts/gen/swift/` and `ops/build-xcframework.sh` produces
/// `.runtime/build/SingeeCoreFFI.xcframework`.
protocol UniffiBridge: Sendable {
    func coreVersion() -> String
    func platformCapabilities(for platform: TargetPlatform) -> PlatformCapabilities
}

/// Phase 0 placeholder bridge used while `SingeeCoreFFI.xcframework` is not yet built.
struct Phase0CoreBridgeStub: UniffiBridge {
    func coreVersion() -> String {
        "0.1.0-phase0-stub"
    }

    func platformCapabilities(for platform: TargetPlatform) -> PlatformCapabilities {
        switch platform {
        case .macOS:
            PlatformCapabilities(
                platform: .macOS,
                supportedAccompanimentModes: [
                    .systemPassthrough,
                    .systemManagedMix,
                    .filePlayback,
                    .externalMixVocalOnly,
                ],
                supportsProcessTap: true,
                supportsManagedSystemMix: true,
                supportsLiveMonitoring: true,
                supportsCoreRecordingWithoutModelPacks: true,
                internalSampleRateHz: 48_000,
                bridgeBacking: .phase0Stub
            )
        case .iOS:
            PlatformCapabilities(
                platform: .iOS,
                supportedAccompanimentModes: [
                    .replaykitBroadcast,
                    .filePlayback,
                    .externalMixVocalOnly,
                ],
                supportsProcessTap: false,
                supportsManagedSystemMix: false,
                supportsLiveMonitoring: false,
                supportsCoreRecordingWithoutModelPacks: true,
                internalSampleRateHz: 48_000,
                bridgeBacking: .phase0Stub
            )
        }
    }
}
