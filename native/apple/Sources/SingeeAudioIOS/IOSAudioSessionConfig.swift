// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import AudioToolbox
import AVFAudio
import Foundation
import SingeeRT

/// Accompaniment modes supported on iOS 27 within sandbox boundaries.
public enum IOSAccompanimentMode: String, CaseIterable, Sendable, Equatable, Codable {
    /// Primary mode: plays imported local audio or extracted video audio through RemoteIO.
    case filePlayback = "file_playback"
    /// Mixes with another app for sing-along ear monitoring while recording `vocal_raw.wav` only.
    case externalMixVocalOnly = "external_mix_vocal_only"
}

/// Default `AVAudioSession` parameters for low-latency iOS RemoteIO monitoring.
public enum IOSAudioSessionDefaults: Sendable {
    public static let preferredBufferDuration: TimeInterval = 0.004
    public static let sampleRateHz: Double = 48_000
    public static let category: AVAudioSession.Category = .playAndRecord
    public static let mode: AVAudioSession.Mode = .measurement
    public static let monitorLimiterCeiling: Float = SINGEE_APPLE_RT_LIMITER_CEILING
}
#endif
