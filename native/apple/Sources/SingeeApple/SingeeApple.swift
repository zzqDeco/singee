// SPDX-License-Identifier: Apache-2.0

@_exported import SingeeAppleML
@_exported import SingeeAssets
@_exported import SingeeAudioShared

#if os(macOS)
@_exported import SingeeAudioMac
#elseif os(iOS)
@_exported import SingeeAudioIOS
#endif

/// Metadata for the Apple 27 native adapter umbrella module.
public enum SingeeAppleAdapterInfo: Sendable {
    public static let version = "0.5.1"
}
