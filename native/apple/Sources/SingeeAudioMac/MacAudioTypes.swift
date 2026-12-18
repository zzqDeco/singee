// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import CoreAudio
import Foundation

/// Metadata describing an input or output Core Audio device on macOS.
public struct AudioDeviceInfo: Sendable, Equatable, Hashable, Identifiable {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let isBluetooth: Bool
    public let isBuiltInSpeaker: Bool
    public let nominalSampleRate: Double
    public let latencyFrames: UInt32
    public let safetyOffsetFrames: UInt32
    public let streamLatencyFrames: UInt32

    public init(
        id: AudioObjectID,
        uid: String,
        name: String,
        isBluetooth: Bool,
        isBuiltInSpeaker: Bool,
        nominalSampleRate: Double,
        latencyFrames: UInt32,
        safetyOffsetFrames: UInt32,
        streamLatencyFrames: UInt32 = 0
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.isBluetooth = isBluetooth
        self.isBuiltInSpeaker = isBuiltInSpeaker
        self.nominalSampleRate = nominalSampleRate
        self.latencyFrames = latencyFrames
        self.safetyOffsetFrames = safetyOffsetFrames
        self.streamLatencyFrames = streamLatencyFrames
    }
}

/// Metadata describing another running application registered with Core Audio.
/// Never log `name` or `bundleID` in diagnostics.
public struct RunningAudioAppInfo: Sendable, Equatable, Hashable, Identifiable {
    public let id: AudioObjectID
    public let pid: pid_t
    public let name: String
    public let bundleID: String?

    public init(id: AudioObjectID, pid: pid_t, name: String, bundleID: String?) {
        self.id = id
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
    }
}

/// Target selection for a macOS Core Audio process tap.
public enum TapTargetSelection: Sendable, Equatable, Hashable {
    /// Captures all system audio processes while explicitly excluding Singee itself.
    case allSystemExcludingSelf
    /// Captures a single process object (validated to never equal Singee's own ID).
    case specificApp(AudioObjectID)
}

/// Snapshot of active macOS audio hardware health, guards, and latency estimates.
public struct HardwareHealthSnapshot: Sendable, Equatable {
    public let inputDevice: AudioDeviceInfo?
    public let outputDevice: AudioDeviceInfo?
    public let isBluetoothOutput: Bool
    public let isBuiltInSpeakerOutput: Bool
    public let isBluetoothInput: Bool
    public let monitoringLockedOff: Bool
    public let estimatedRoundTripMs: Double
    public let tapToMixMs: Double
    public let warnings: [String]

    public init(
        inputDevice: AudioDeviceInfo?,
        outputDevice: AudioDeviceInfo?,
        isBluetoothOutput: Bool,
        isBuiltInSpeakerOutput: Bool,
        isBluetoothInput: Bool,
        monitoringLockedOff: Bool,
        estimatedRoundTripMs: Double,
        tapToMixMs: Double,
        warnings: [String]
    ) {
        self.inputDevice = inputDevice
        self.outputDevice = outputDevice
        self.isBluetoothOutput = isBluetoothOutput
        self.isBuiltInSpeakerOutput = isBuiltInSpeakerOutput
        self.isBluetoothInput = isBluetoothInput
        self.monitoringLockedOff = monitoringLockedOff
        self.estimatedRoundTripMs = estimatedRoundTripMs
        self.tapToMixMs = tapToMixMs
        self.warnings = warnings
    }
}

/// Downsampled telemetry polled by the UI from the real-time engine.
public struct LiveTelemetrySnapshot: Sendable, Equatable {
    public let vocalPeak: Float
    public let vocalRms: Float
    public let bgmPeak: Float
    public let bgmRms: Float
    public let vocalClipped: Bool
    public let tapSilentWarning: Bool
    public let feedbackTripped: Bool
    public let vocalDroppedSamples: UInt64
    public let bgmDroppedSamples: UInt64
    public let recordedVocalFrames: UInt64
    public let recordedBgmFrames: UInt64
    public let isRecording: Bool
    public let isMonitoring: Bool
    public let activeMode: MacAccompanimentMode

    public init(
        vocalPeak: Float,
        vocalRms: Float,
        bgmPeak: Float,
        bgmRms: Float,
        vocalClipped: Bool,
        tapSilentWarning: Bool,
        feedbackTripped: Bool,
        vocalDroppedSamples: UInt64,
        bgmDroppedSamples: UInt64,
        recordedVocalFrames: UInt64,
        recordedBgmFrames: UInt64,
        isRecording: Bool,
        isMonitoring: Bool,
        activeMode: MacAccompanimentMode
    ) {
        self.vocalPeak = vocalPeak
        self.vocalRms = vocalRms
        self.bgmPeak = bgmPeak
        self.bgmRms = bgmRms
        self.vocalClipped = vocalClipped
        self.tapSilentWarning = tapSilentWarning
        self.feedbackTripped = feedbackTripped
        self.vocalDroppedSamples = vocalDroppedSamples
        self.bgmDroppedSamples = bgmDroppedSamples
        self.recordedVocalFrames = recordedVocalFrames
        self.recordedBgmFrames = recordedBgmFrames
        self.isRecording = isRecording
        self.isMonitoring = isMonitoring
        self.activeMode = activeMode
    }
}

/// Measured timing metadata returned when a split-track recording completes.
public struct CapturedStreamTiming: Sendable, Equatable {
    public let mode: MacAccompanimentMode
    public let inputLatencyMs: Double
    public let outputLatencyMs: Double
    public let tapToMixLatencyMs: Double
    /// Residual host-time delta (`vocalResidualMs - bgmResidualMs`) in milliseconds
    /// after host-time timeline anchoring and leading silence padding.
    public let streamStartDeltaMs: Double
    public let hasBgm: Bool

    public init(
        mode: MacAccompanimentMode,
        inputLatencyMs: Double,
        outputLatencyMs: Double,
        tapToMixLatencyMs: Double,
        streamStartDeltaMs: Double,
        hasBgm: Bool
    ) {
        self.mode = mode
        self.inputLatencyMs = inputLatencyMs
        self.outputLatencyMs = outputLatencyMs
        self.tapToMixLatencyMs = tapToMixLatencyMs
        self.streamStartDeltaMs = streamStartDeltaMs
        self.hasBgm = hasBgm
    }
}

/// Errors thrown by `MacAudioEngine` control-plane operations.
public enum MacAudioEngineError: Error, Sendable, Equatable {
    case noInputDevice
    case noOutputDevice
    case modeLockedWhileRecording
    case microphonePermissionDenied
    case tapSafety(MacTapSafetyError)
    case coreAudioFailure(OSStatus)
    case invalidState
    case fileLoadFailed
}

/// Off-RT consumer receiving drained dry vocal mono and pre-fader BGM interleaved stereo PCM.
public protocol MacAudioPcmSink: AnyObject, Sendable {
    func onVocalPcm(_ samples: [Float])
    func onBgmPcm(_ interleavedStereo: [Float])
}
#endif
