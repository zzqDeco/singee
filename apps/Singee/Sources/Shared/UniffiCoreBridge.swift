// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeCore

/// Live `UniFFI` bridge backed by `crates/singee-bridge` (`SingeeCoreFFI.xcframework`).
struct UniffiCoreBridge: UniffiBridge {
    func coreVersion() -> String {
        SingeeCore.coreVersion()
    }

    func platformCapabilities(for platform: TargetPlatform) -> PlatformCapabilities {
        let ffiPlatform: SingeeCore.TargetPlatform = switch platform {
        case .macOS:
            .macOs
        case .iOS:
            .ios
        }
        let raw = SingeeCore.platformCapabilities(platform: ffiPlatform)

        var modes: [AccompanimentMode] = []
        if raw.systemPassthrough { modes.append(.systemPassthrough) }
        if raw.systemManagedMix { modes.append(.systemManagedMix) }
        if raw.replaykitBroadcast { modes.append(.replaykitBroadcast) }
        if raw.filePlayback { modes.append(.filePlayback) }
        if raw.externalMixVocalOnly { modes.append(.externalMixVocalOnly) }

        return PlatformCapabilities(
            platform: platform,
            supportedAccompanimentModes: modes,
            supportsProcessTap: raw.systemPassthrough,
            supportsManagedSystemMix: raw.systemManagedMix,
            supportsLiveMonitoring: raw.liveVocalMonitoring,
            supportsCoreRecordingWithoutModelPacks: true,
            internalSampleRateHz: 48_000,
            bridgeBacking: .uniffi
        )
    }
}
