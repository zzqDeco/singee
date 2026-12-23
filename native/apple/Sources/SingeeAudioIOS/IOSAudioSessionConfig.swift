// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import AudioToolbox
import AVFAudio
import Foundation
import SingeeRT

/// Accompaniment modes supported on iOS 27 within sandbox boundaries.
public enum IOSAccompanimentMode: String, CaseIterable, Sendable, Equatable, Hashable, Codable, Identifiable {
    /// Plays imported local audio or extracted video audio through RemoteIO.
    case filePlayback = "file_playback"
    /// Captures third-party app system audio in-process via iOS 27 `ScreenCaptureKit` while
    /// keeping Singee's own audio excluded and vocal ear-return disabled.
    case replaykitBroadcast = "replaykit_broadcast"
    /// Mixes with another app for sing-along while recording `vocal_raw.wav` only.
    case externalMixVocalOnly = "external_mix_vocal_only"

    public var id: String { rawValue }
}

/// Default `AVAudioSession` parameters for low-latency iOS RemoteIO monitoring.
public enum IOSAudioSessionDefaults: Sendable {
    public static let preferredBufferDuration: TimeInterval = 0.004
    public static let sampleRateHz: Double = 48_000
    public static let category: AVAudioSession.Category = .playAndRecord
    public static let mode: AVAudioSession.Mode = .measurement
    public static let monitorLimiterCeiling: Float = SINGEE_APPLE_RT_LIMITER_CEILING
}

/// Active iOS audio output route classification for ear-return safety and latency reporting.
public enum IOSRouteKind: String, Sendable, Equatable, Hashable, Codable {
    case wiredHeadphones = "wired_headphones"
    case bluetooth = "bluetooth"
    case builtInSpeaker = "built_in_speaker"
}

/// Snapshot of active iOS audio route, sample rate, latencies, and acoustic safety advisories.
public struct IOSRouteHealthSnapshot: Sendable, Equatable {
    public let inputName: String
    public let outputName: String
    public let routeKind: IOSRouteKind
    public let sampleRateHz: Double
    public let ioBufferDurationMs: Double
    public let inputLatencyMs: Double
    public let outputLatencyMs: Double
    public let totalRoundTripLatencyMs: Double
    public let warningMessage: String?

    public var isBuiltInSpeaker: Bool { routeKind == .builtInSpeaker }
    public var isBluetooth: Bool { routeKind == .bluetooth }
    public var isWiredHeadphones: Bool { routeKind == .wiredHeadphones }

    public init(
        inputName: String,
        outputName: String,
        routeKind: IOSRouteKind,
        sampleRateHz: Double,
        ioBufferDurationMs: Double,
        inputLatencyMs: Double,
        outputLatencyMs: Double,
        totalRoundTripLatencyMs: Double,
        warningMessage: String?
    ) {
        self.inputName = inputName
        self.outputName = outputName
        self.routeKind = routeKind
        self.sampleRateHz = sampleRateHz
        self.ioBufferDurationMs = ioBufferDurationMs
        self.inputLatencyMs = inputLatencyMs
        self.outputLatencyMs = outputLatencyMs
        self.totalRoundTripLatencyMs = totalRoundTripLatencyMs
        self.warningMessage = warningMessage
    }
}

/// Downsampled telemetry polled by the iOS UI from the real-time `SingeeRT` engine.
public struct IOSAudioEngineTelemetry: Sendable, Equatable {
    public let vocalPeak: Float
    public let vocalRms: Float
    public let bgmPeak: Float
    public let bgmRms: Float
    public let vocalClipped: Bool
    public let feedbackTripped: Bool
    public let vocalDroppedSamples: UInt64
    public let bgmDroppedSamples: UInt64
    public let recordedVocalFrames: UInt64
    public let recordedBgmFrames: UInt64
    public let isRecording: Bool
    public let isMonitoring: Bool
    public let isSystemBroadcastActive: Bool
    public let activeMode: IOSAccompanimentMode

    public init(
        vocalPeak: Float,
        vocalRms: Float,
        bgmPeak: Float,
        bgmRms: Float,
        vocalClipped: Bool,
        feedbackTripped: Bool,
        vocalDroppedSamples: UInt64,
        bgmDroppedSamples: UInt64,
        recordedVocalFrames: UInt64,
        recordedBgmFrames: UInt64,
        isRecording: Bool,
        isMonitoring: Bool,
        isSystemBroadcastActive: Bool = false,
        activeMode: IOSAccompanimentMode
    ) {
        self.vocalPeak = vocalPeak
        self.vocalRms = vocalRms
        self.bgmPeak = bgmPeak
        self.bgmRms = bgmRms
        self.vocalClipped = vocalClipped
        self.feedbackTripped = feedbackTripped
        self.vocalDroppedSamples = vocalDroppedSamples
        self.bgmDroppedSamples = bgmDroppedSamples
        self.recordedVocalFrames = recordedVocalFrames
        self.recordedBgmFrames = recordedBgmFrames
        self.isRecording = isRecording
        self.isMonitoring = isMonitoring
        self.isSystemBroadcastActive = isSystemBroadcastActive
        self.activeMode = activeMode
    }
}

/// Errors thrown by `IOSAudioEngine` control-plane operations.
public enum IOSAudioEngineError: Error, Sendable, Equatable {
    case microphonePermissionDenied
    case modeLockedWhileRecording
    case audioSessionFailure(String)
    case remoteIOFailure(OSStatus)
    case invalidState
    case fileLoadFailed
    case systemAudioCaptureNotReady
    case systemAudioCaptureFailed(String)
}

/// Off-RT consumer receiving drained dry vocal mono and pre-fader BGM interleaved stereo PCM.
public protocol IOSPcmCaptureSink: AnyObject, Sendable {
    func onVocalPcm(_ samples: [Float])
    func onBgmPcm(_ interleavedStereo: [Float])
}

/// Timing and capture metrics returned when an iOS recording finishes.
public struct IOSRecordingStopMetrics: Sendable, Equatable {
    public let mode: IOSAccompanimentMode
    public let inputLatencyMs: Double
    public let outputLatencyMs: Double
    public let ioBufferDurationMs: Double
    public let streamStartDeltaMs: Double
    /// Estimated alignment offset matching `SingeeCore` / `IOSMixPlayer` sign convention
    /// (negative skips vocal capture latency to align with accompaniment).
    public let alignmentOffsetMs: Double
    public let hasBgm: Bool
    public let recordedVocalFrames: UInt64
    public let recordedBgmFrames: UInt64

    public init(
        mode: IOSAccompanimentMode,
        inputLatencyMs: Double,
        outputLatencyMs: Double,
        ioBufferDurationMs: Double,
        streamStartDeltaMs: Double,
        alignmentOffsetMs: Double,
        hasBgm: Bool,
        recordedVocalFrames: UInt64,
        recordedBgmFrames: UInt64
    ) {
        self.mode = mode
        self.inputLatencyMs = inputLatencyMs
        self.outputLatencyMs = outputLatencyMs
        self.ioBufferDurationMs = ioBufferDurationMs
        self.streamStartDeltaMs = streamStartDeltaMs
        self.alignmentOffsetMs = alignmentOffsetMs
        self.hasBgm = hasBgm
        self.recordedVocalFrames = recordedVocalFrames
        self.recordedBgmFrames = recordedBgmFrames
    }
}
#endif
