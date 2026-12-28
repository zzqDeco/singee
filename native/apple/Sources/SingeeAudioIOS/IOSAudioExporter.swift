// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeAudioShared

/// Audio file export helpers for iOS 27 delegating to `AppleAudioExporter`.
public enum IOSAudioExporter: Sendable {
    public enum ExportError: Error, Sendable, Equatable {
        case extAudioFileFailure(OSStatus)
    }

    /// Transcodes a WAV file to a 48 kHz stereo AAC `.m4a` file atomically.
    public static func transcodeWavToM4A(
        wavURL: URL,
        outputURL: URL,
        bitRate: Int = 256_000
    ) throws {
        do {
            try AppleAudioExporter.transcodeWavToM4A(
                wavURL: wavURL,
                outputURL: outputURL,
                sampleRateHz: IOSAudioSessionDefaults.sampleRateHz,
                bitRate: bitRate
            )
        } catch let AppleAudioExporter.ExportError.extAudioFileFailure(status) {
            throw ExportError.extAudioFileFailure(status)
        }
    }
}
#endif
