// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AudioToolbox
import CoreAudio
import SingeeRT

/// Accompaniment capture modes supported on macOS 27.
public enum MacAccompanimentMode: String, CaseIterable, Sendable, Equatable, Codable {
    /// Taps system/app audio with `.unmuted` so playback continues directly to output.
    case systemPassthrough = "system_passthrough"
    /// Taps system/app audio with `.mutedWhenTapped` so Singee sums the live monitor mix.
    case systemManagedMix = "system_managed_mix"
    /// Plays an imported local accompaniment file inside Singee (no process tap).
    case filePlayback = "file_playback"

    /// Expected `CATapMuteBehavior` for modes that open a Core Audio process tap.
    public var expectedMuteBehavior: CATapMuteBehavior? {
        switch self {
        case .systemPassthrough:
            .unmuted
        case .systemManagedMix:
            .mutedWhenTapped
        case .filePlayback:
            nil
        }
    }

    /// Default monitor safety limiter ceiling shared with the C99 RT helpers.
    public static var monitorLimiterCeiling: Float {
        SINGEE_APPLE_RT_LIMITER_CEILING
    }
}

/// Safety errors returned before enabling or relying on a Core Audio process tap.
public enum MacTapSafetyError: Error, Sendable, Equatable {
    /// Singee's own `AudioObjectID` could not be resolved (e.g. `kAudioObjectUnknown`).
    case selfProcessObjectUnavailable
    /// The caller's target process list included Singee's own `AudioObjectID`.
    case selfProcessInTargetList
    /// System audio capture permission was denied or the tap delivered only silence.
    case permissionDeniedOrSilent
}

/// Validates a Core Audio process-tap target list against Singee's own process object ID.
///
/// Refuses to proceed if `selfObjectID` is unknown or appears inside `targets`, enforcing
/// three-layer self-exclusion before entering `system_managed_mix`.
@discardableResult
public func validateTapTargetList(
    targets: [AudioObjectID],
    selfObjectID: AudioObjectID
) throws(MacTapSafetyError) -> [AudioObjectID] {
    guard selfObjectID != AudioObjectID(kAudioObjectUnknown) else {
        throw .selfProcessObjectUnavailable
    }
    guard !targets.contains(selfObjectID) else {
        throw .selfProcessInTargetList
    }
    return targets
}

/// Returns the expected `CATapMuteBehavior` for the given macOS accompaniment mode.
public func expectedMuteBehavior(for mode: MacAccompanimentMode) -> CATapMuteBehavior? {
    mode.expectedMuteBehavior
}
#endif
