// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AudioToolbox
import AVFAudio
import AVFoundation
import CoreAudio
import Darwin
import Foundation
import SingeeAssets
import SingeeRT

private let singeeRegisterTapExitCleanup: Void = {
    atexit {
        var tapID: UInt32 = 0
        var aggID: UInt32 = 0
        singee_rt_take_active_tap(&tapID, &aggID)
        if aggID != 0 {
            _ = AudioHardwareDestroyAggregateDevice(AudioObjectID(aggID))
        }
        if tapID != 0 {
            _ = AudioHardwareDestroyProcessTap(AudioObjectID(tapID))
        }
    }
}()

/// Anchors a single captured audio stream to a shared recording-start `mach_absolute_time`,
/// padding silence on initial late starts or burst dropouts and smoothly compensating
/// continuous independent-clock rate drift (SG-016) via slew-limited ±1-frame micro-interpolation.
internal struct HostTimeTimelineAligner: Sendable {
    internal enum TimelineDiscontinuityKind: Equatable, Sendable {
        case nominal
        case initialLateStart
        case burstDropout
        case clockDriftInsert
        case clockDriftDrop
    }

    static let defaultSampleRateHz: Double = Double(SINGEE_RT_SAMPLE_RATE)
    static let defaultJitterToleranceFrames: Int64 = 1_200 // 25 ms @ 48 kHz
    static let maxGapFrames: Int64 = Int64(SINGEE_RT_SAMPLE_RATE) * 600 // 10 min
    static let maxDriftSlewPerFrame: Double = 0.001 // 1,000 ppm max continuous crystal drift slew
    static let driftCorrectionQuantumFrames: Double = 16.0 // 0.33 ms @ 48 kHz

    let anchorHostTime: UInt64
    let timebaseNumer: UInt32
    let timebaseDenom: UInt32
    let sampleRateHz: Double
    let jitterToleranceFrames: Int64

    private(set) var emittedFrames: UInt64 = 0
    private(set) var hasEmittedAny: Bool = false
    private(set) var hasTimestampedChunk: Bool = false
    private(set) var initialPreAnchorFrames: Int64 = 0
    private(set) var firstResidualMs: Double = 0.0
    private(set) var slewFilteredGapFrames: Double = 0.0
    private(set) var estimatedDriftPpm: Double = 0.0
    private(set) var totalDriftInsertedFrames: UInt64 = 0
    private(set) var totalDriftDroppedFrames: UInt64 = 0
    private var lastObservedHostOffsetFrames: Double = 0.0
    private var hasPreviousChunk: Bool = false
    private var previousChunkFrames: Int = 0

    init(
        anchorHostTime: UInt64,
        timebaseNumer: UInt32,
        timebaseDenom: UInt32,
        sampleRateHz: Double = Self.defaultSampleRateHz,
        jitterToleranceFrames: Int64 = Self.defaultJitterToleranceFrames
    ) {
        self.anchorHostTime = anchorHostTime
        self.timebaseNumer = timebaseNumer == 0 ? 1 : timebaseNumer
        self.timebaseDenom = max(timebaseDenom, 1)
        self.sampleRateHz = sampleRateHz > 0 ? sampleRateHz : Self.defaultSampleRateHz
        self.jitterToleranceFrames = max(jitterToleranceFrames, 0)
    }

    static func currentTimebase() -> (numer: UInt32, denom: UInt32) {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (info.numer == 0 ? 1 : info.numer, max(info.denom, 1))
    }

    mutating func leadingSilenceFrames(hostTime: UInt64, frames: Int) -> Int {
        guard frames > 0 else { return 0 }

        if hostTime == 0 {
            emittedFrames += UInt64(frames)
            hasEmittedAny = true
            hasPreviousChunk = false
            return 0
        }

        let deltaNs = signedDeltaNanoseconds(from: anchorHostTime, to: hostTime)
        let rawDeltaFrames = (deltaNs * sampleRateHz) / 1_000_000_000.0
        let deltaFrames = clampedFrameOffset(rawDeltaFrames.rounded())

        var silenceFrames: Int64 = 0
        if !hasEmittedAny {
            hasTimestampedChunk = true
            let deltaMs = deltaNs / 1_000_000.0
            if deltaFrames > 0 {
                silenceFrames = min(deltaFrames, Self.maxGapFrames)
                initialPreAnchorFrames = deltaFrames - silenceFrames
                let paddedMs = (Double(silenceFrames) / sampleRateHz) * 1_000.0
                firstResidualMs = deltaMs - paddedMs
            } else {
                initialPreAnchorFrames = deltaFrames
                firstResidualMs = deltaMs
            }
        } else {
            let actualOffset = deltaFrames - initialPreAnchorFrames
            let expectedOffset = Int64(min(emittedFrames, UInt64(Self.frameOffsetLimit)))
            let gap = actualOffset - expectedOffset
            if gap > jitterToleranceFrames {
                silenceFrames = min(gap, Self.maxGapFrames)
            }
        }

        if silenceFrames > 0 {
            emittedFrames += UInt64(silenceFrames)
        }
        emittedFrames += UInt64(frames)
        hasEmittedAny = true
        return Int(silenceFrames)
    }

    /// Classifies each chunk into nominal, initial late start, burst dropout, or continuous
    /// clock-rate drift adjustment (`±1` frame micro-interpolation) so long dual-clock recordings
    /// stay tightly aligned without mistaking OS scheduler jitter for clock drift.
    mutating func planChunkAlignment(
        hostTime: UInt64,
        frames: Int
    ) -> (leadingSilenceFrames: Int, driftAdjustmentFrames: Int, kind: TimelineDiscontinuityKind) {
        guard frames > 0 else { return (0, 0, .nominal) }

        if hostTime == 0 {
            emittedFrames += UInt64(frames)
            hasEmittedAny = true
            hasPreviousChunk = false
            return (0, 0, .nominal)
        }

        let deltaNs = signedDeltaNanoseconds(from: anchorHostTime, to: hostTime)
        let rawDeltaFrames = (deltaNs * sampleRateHz) / 1_000_000_000.0
        let deltaFrames = clampedFrameOffset(rawDeltaFrames.rounded())

        if !hasEmittedAny {
            hasTimestampedChunk = true
            let deltaMs = deltaNs / 1_000_000.0
            let silenceFrames: Int64
            if deltaFrames > 0 {
                silenceFrames = min(deltaFrames, Self.maxGapFrames)
                initialPreAnchorFrames = deltaFrames - silenceFrames
                let paddedMs = (Double(silenceFrames) / sampleRateHz) * 1_000.0
                firstResidualMs = deltaMs - paddedMs
            } else {
                silenceFrames = 0
                initialPreAnchorFrames = deltaFrames
                firstResidualMs = deltaMs
            }
            slewFilteredGapFrames = 0.0
            lastObservedHostOffsetFrames = rawDeltaFrames - Double(initialPreAnchorFrames)
            hasPreviousChunk = true
            previousChunkFrames = frames
            if silenceFrames > 0 {
                emittedFrames += UInt64(silenceFrames)
            }
            emittedFrames += UInt64(frames)
            hasEmittedAny = true
            return (Int(silenceFrames), 0, silenceFrames > 0 ? .initialLateStart : .nominal)
        }

        let rawActualOffset = rawDeltaFrames - Double(initialPreAnchorFrames)
        let expectedOffset = Double(min(emittedFrames, UInt64(Self.frameOffsetLimit)))
        let rawGap = rawActualOffset - expectedOffset
        let roundedGap = clampedFrameOffset(rawGap.rounded())

        if roundedGap > jitterToleranceFrames {
            let silenceFrames = min(roundedGap, Self.maxGapFrames)
            slewFilteredGapFrames = 0.0
            lastObservedHostOffsetFrames = rawActualOffset
            hasPreviousChunk = true
            previousChunkFrames = frames
            emittedFrames += UInt64(silenceFrames) + UInt64(frames)
            return (Int(silenceFrames), 0, .burstDropout)
        }

        if hasPreviousChunk && previousChunkFrames > 0 {
            let hostStep = rawActualOffset - lastObservedHostOffsetFrames
            let stepErr = hostStep - Double(previousChunkFrames)
            let maxCleanStepErr = Double(previousChunkFrames) * Self.maxDriftSlewPerFrame * 2.0 + 0.5
            if abs(stepErr) <= maxCleanStepErr {
                // Positive ppm means device clock runs faster than host nominal rate (produces more frames/sec).
                let instantPpm = (-stepErr / Double(previousChunkFrames)) * 1_000_000.0
                estimatedDriftPpm = 0.98 * estimatedDriftPpm + 0.02 * instantPpm
            }
        }
        lastObservedHostOffsetFrames = rawActualOffset
        hasPreviousChunk = true
        previousChunkFrames = frames

        let maxSlew = Double(frames) * Self.maxDriftSlewPerFrame
        let delta = rawGap - slewFilteredGapFrames
        slewFilteredGapFrames += min(max(delta, -maxSlew), maxSlew)

        if slewFilteredGapFrames >= Self.driftCorrectionQuantumFrames {
            slewFilteredGapFrames -= 1.0
            totalDriftInsertedFrames += 1
            emittedFrames += UInt64(frames + 1)
            return (0, 1, .clockDriftInsert)
        }
        if slewFilteredGapFrames <= -Self.driftCorrectionQuantumFrames && frames >= 2 {
            slewFilteredGapFrames += 1.0
            totalDriftDroppedFrames += 1
            emittedFrames += UInt64(frames - 1)
            return (0, -1, .clockDriftDrop)
        }

        emittedFrames += UInt64(frames)
        return (0, 0, .nominal)
    }

    mutating func alignMonoChunk(
        _ samples: ArraySlice<Float>,
        hostTime: UInt64
    ) -> (leadingSilenceFrames: Int, alignedSamples: [Float], kind: TimelineDiscontinuityKind) {
        let frames = samples.count
        guard frames > 0 else { return (0, [], .nominal) }
        let plan = planChunkAlignment(hostTime: hostTime, frames: frames)
        if plan.driftAdjustmentFrames == 0 {
            return (plan.leadingSilenceFrames, Array(samples), plan.kind)
        }
        let base = samples.startIndex
        if plan.driftAdjustmentFrames > 0 {
            let mid = frames / 2
            let leftIdx = max(mid - 1, 0)
            let rightIdx = min(mid, frames - 1)
            let interp = 0.5 * (samples[base + leftIdx] + samples[base + rightIdx])
            var out = [Float]()
            out.reserveCapacity(frames + 1)
            out.append(contentsOf: samples[base..<(base + mid)])
            out.append(interp)
            out.append(contentsOf: samples[(base + mid)..<(base + frames)])
            return (plan.leadingSilenceFrames, out, plan.kind)
        } else {
            let mid = max(frames / 2, 1)
            let merged = 0.5 * (samples[base + mid - 1] + samples[base + mid])
            var out = [Float]()
            out.reserveCapacity(frames - 1)
            if mid > 1 {
                out.append(contentsOf: samples[base..<(base + mid - 1)])
            }
            out.append(merged)
            if mid + 1 < frames {
                out.append(contentsOf: samples[(base + mid + 1)..<(base + frames)])
            }
            return (plan.leadingSilenceFrames, out, plan.kind)
        }
    }

    mutating func alignStereoChunk(
        _ interleavedSamples: ArraySlice<Float>,
        hostTime: UInt64
    ) -> (leadingSilenceFrames: Int, alignedSamples: [Float], kind: TimelineDiscontinuityKind) {
        let frames = interleavedSamples.count / 2
        guard frames > 0 else { return (0, [], .nominal) }
        let plan = planChunkAlignment(hostTime: hostTime, frames: frames)
        if plan.driftAdjustmentFrames == 0 {
            return (plan.leadingSilenceFrames, Array(interleavedSamples), plan.kind)
        }
        let base = interleavedSamples.startIndex
        if plan.driftAdjustmentFrames > 0 {
            let mid = frames / 2
            let leftFrame = max(mid - 1, 0)
            let rightFrame = min(mid, frames - 1)
            let interpL = 0.5 * (interleavedSamples[base + leftFrame * 2] + interleavedSamples[base + rightFrame * 2])
            let interpR = 0.5 * (interleavedSamples[base + leftFrame * 2 + 1] + interleavedSamples[base + rightFrame * 2 + 1])
            var out = [Float]()
            out.reserveCapacity((frames + 1) * 2)
            out.append(contentsOf: interleavedSamples[base..<(base + mid * 2)])
            out.append(interpL)
            out.append(interpR)
            out.append(contentsOf: interleavedSamples[(base + mid * 2)..<(base + frames * 2)])
            return (plan.leadingSilenceFrames, out, plan.kind)
        } else {
            let mid = max(frames / 2, 1)
            let mergedL = 0.5 * (interleavedSamples[base + (mid - 1) * 2] + interleavedSamples[base + mid * 2])
            let mergedR = 0.5 * (interleavedSamples[base + (mid - 1) * 2 + 1] + interleavedSamples[base + mid * 2 + 1])
            var out = [Float]()
            out.reserveCapacity((frames - 1) * 2)
            if mid > 1 {
                out.append(contentsOf: interleavedSamples[base..<(base + (mid - 1) * 2)])
            }
            out.append(mergedL)
            out.append(mergedR)
            if mid + 1 < frames {
                out.append(contentsOf: interleavedSamples[(base + (mid + 1) * 2)..<(base + frames * 2)])
            }
            return (plan.leadingSilenceFrames, out, plan.kind)
        }
    }

    private static let frameOffsetLimit: Int64 = 100_000_000_000_000 // ~66 years @ 48 kHz

    private func signedDeltaNanoseconds(from start: UInt64, to end: UInt64) -> Double {
        let numer = Double(timebaseNumer)
        let denom = Double(timebaseDenom)
        if end >= start {
            return (Double(end - start) * numer) / denom
        } else {
            return -(Double(start - end) * numer) / denom
        }
    }

    private func clampedFrameOffset(_ value: Double) -> Int64 {
        guard value.isFinite else { return 0 }
        let limit = Double(Self.frameOffsetLimit)
        if value >= limit { return Self.frameOffsetLimit }
        if value <= -limit { return -Self.frameOffsetLimit }
        return Int64(value)
    }
}

private final class PCMDrainCoordinator: @unchecked Sendable {
    struct DrainRecordingSummary: Sendable {
        let vocalResidualMs: Double
        let bgmResidualMs: Double
        let hasAnyBgmChunk: Bool
        let hasTimestampedVocal: Bool
        let hasTimestampedBgm: Bool

        static let empty = DrainRecordingSummary(
            vocalResidualMs: 0.0,
            bgmResidualMs: 0.0,
            hasAnyBgmChunk: false,
            hasTimestampedVocal: false,
            hasTimestampedBgm: false
        )
    }

    private let rtCtx: UnsafeMutablePointer<SingeeRTContext>
    private let condition = NSCondition()
    private var shouldExit = false
    private var isRecording = false
    private var flushRequested = false
    private var flushCompleted = true
    private var sink: (any MacAudioPcmSink)?
    private var thread: Thread?

    private var vocalAligner = HostTimeTimelineAligner(anchorHostTime: 0, timebaseNumer: 1, timebaseDenom: 1)
    private var bgmAligner = HostTimeTimelineAligner(anchorHostTime: 0, timebaseNumer: 1, timebaseDenom: 1)
    private var hasAnyBgmChunk = false

    private static let chunkFrames = Int(SINGEE_RT_MAX_FRAMES)
    private static let maxBatchesPerWake = 64

    init(rtCtx: UnsafeMutablePointer<SingeeRTContext>) {
        self.rtCtx = rtCtx
    }

    func start() {
        condition.lock()
        defer { condition.unlock() }
        guard thread == nil else { return }
        shouldExit = false
        let worker = Thread { [weak self] in
            self?.runLoop()
        }
        worker.name = "com.singee.audio.pcm-drain"
        worker.qualityOfService = .userInteractive
        thread = worker
        worker.start()
    }

    func beginRecording(
        sink: any MacAudioPcmSink,
        anchorHostTime: UInt64,
        timebaseNumer: UInt32,
        timebaseDenom: UInt32
    ) {
        condition.lock()
        self.sink = sink
        self.vocalAligner = HostTimeTimelineAligner(
            anchorHostTime: anchorHostTime,
            timebaseNumer: timebaseNumer,
            timebaseDenom: timebaseDenom
        )
        self.bgmAligner = HostTimeTimelineAligner(
            anchorHostTime: anchorHostTime,
            timebaseNumer: timebaseNumer,
            timebaseDenom: timebaseDenom
        )
        self.hasAnyBgmChunk = false
        self.isRecording = true
        self.flushRequested = false
        self.flushCompleted = false
        condition.broadcast()
        condition.unlock()
    }

    func flushAndEndRecording() -> DrainRecordingSummary {
        condition.lock()
        isRecording = false
        if thread != nil {
            flushRequested = true
            flushCompleted = false
            condition.broadcast()
            while !flushCompleted && !shouldExit {
                condition.wait()
            }
        }
        let summary: DrainRecordingSummary
        if flushCompleted {
            summary = DrainRecordingSummary(
                vocalResidualMs: vocalAligner.firstResidualMs,
                bgmResidualMs: bgmAligner.firstResidualMs,
                hasAnyBgmChunk: hasAnyBgmChunk,
                hasTimestampedVocal: vocalAligner.hasTimestampedChunk,
                hasTimestampedBgm: bgmAligner.hasTimestampedChunk
            )
        } else {
            summary = .empty
        }
        sink = nil
        condition.unlock()
        return summary
    }

    func stop() {
        condition.lock()
        shouldExit = true
        isRecording = false
        flushRequested = false
        flushCompleted = true
        sink = nil
        let worker = thread
        thread = nil
        condition.broadcast()
        condition.unlock()

        if let worker {
            let deadline = Date().addingTimeInterval(1.0)
            while !worker.isFinished && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
    }

    private func runLoop() {
        var vocalScratch = Array(repeating: Float(0), count: Self.chunkFrames)
        var bgmScratch = Array(repeating: Float(0), count: Self.chunkFrames * 2)
        let vocalSilence = Array(repeating: Float(0), count: Self.chunkFrames)
        let bgmSilence = Array(repeating: Float(0), count: Self.chunkFrames * 2)

        while true {
            condition.lock()
            while !shouldExit && !isRecording && !flushRequested {
                condition.wait()
            }
            if shouldExit {
                condition.unlock()
                return
            }
            let currentSink = sink
            let flushing = flushRequested
            let recording = isRecording
            condition.unlock()

            let hitBatchLimit = drainAvailable(
                sink: currentSink,
                vocalScratch: &vocalScratch,
                bgmScratch: &bgmScratch,
                vocalSilence: vocalSilence,
                bgmSilence: bgmSilence,
                untilEmpty: flushing
            )

            if flushing {
                condition.lock()
                flushRequested = false
                flushCompleted = true
                condition.broadcast()
                condition.unlock()
            } else if recording && !hitBatchLimit {
                condition.lock()
                if !shouldExit && isRecording && !flushRequested {
                    _ = condition.wait(until: Date().addingTimeInterval(0.005))
                }
                condition.unlock()
            }
        }
    }

    private func drainAvailable(
        sink: (any MacAudioPcmSink)?,
        vocalScratch: inout [Float],
        bgmScratch: inout [Float],
        vocalSilence: [Float],
        bgmSilence: [Float],
        untilEmpty: Bool
    ) -> Bool {
        var batches = 0
        while true {
            var vocalHostTime: UInt64 = 0
            let vocalFrames = Int(
                vocalScratch.withUnsafeMutableBufferPointer { buf in
                    singee_rt_ctx_pop_vocal_chunk(
                        rtCtx,
                        buf.baseAddress,
                        UInt32(Self.chunkFrames),
                        &vocalHostTime
                    )
                }
            )
            var bgmHostTime: UInt64 = 0
            let bgmFrames = Int(
                bgmScratch.withUnsafeMutableBufferPointer { buf in
                    singee_rt_ctx_pop_bgm_chunk(
                        rtCtx,
                        buf.baseAddress,
                        UInt32(Self.chunkFrames),
                        &bgmHostTime
                    )
                }
            )

            if vocalFrames > 0 {
                let aligned = vocalAligner.alignMonoChunk(
                    vocalScratch[0..<vocalFrames],
                    hostTime: vocalHostTime
                )
                if let sink {
                    emitVocalSilence(frames: aligned.leadingSilenceFrames, buffer: vocalSilence, sink: sink)
                    sink.onVocalPcm(aligned.alignedSamples)
                }
            }
            if bgmFrames > 0 {
                hasAnyBgmChunk = true
                let aligned = bgmAligner.alignStereoChunk(
                    bgmScratch[0..<(bgmFrames * 2)],
                    hostTime: bgmHostTime
                )
                if let sink {
                    emitBgmSilence(frames: aligned.leadingSilenceFrames, buffer: bgmSilence, sink: sink)
                    sink.onBgmPcm(aligned.alignedSamples)
                }
            }
            if vocalFrames == 0 && bgmFrames == 0 {
                return false
            }
            batches += 1
            if !untilEmpty && batches >= Self.maxBatchesPerWake {
                return true
            }
        }
    }

    private func emitVocalSilence(frames: Int, buffer: [Float], sink: any MacAudioPcmSink) {
        var remaining = frames
        while remaining >= buffer.count {
            sink.onVocalPcm(buffer)
            remaining -= buffer.count
        }
        if remaining > 0 {
            sink.onVocalPcm(Array(buffer.prefix(remaining)))
        }
    }

    private func emitBgmSilence(frames: Int, buffer: [Float], sink: any MacAudioPcmSink) {
        let blockFrames = buffer.count / 2
        var remaining = frames
        while remaining >= blockFrames {
            sink.onBgmPcm(buffer)
            remaining -= blockFrames
        }
        if remaining > 0 {
            sink.onBgmPcm(Array(buffer.prefix(remaining * 2)))
        }
    }
}

private final class FileConverterReader {
    let file: AVAudioFile
    let buffer: AVAudioPCMBuffer
    var eof = false
    var readError: Error?

    init(file: AVAudioFile, frameCapacity: AVAudioFrameCount) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCapacity) else {
            throw MacAudioEngineError.fileLoadFailed
        }
        self.file = file
        self.buffer = buffer
    }
}

/// Phase 1 macOS 27 real-time audio engine driving AUHAL input/output and dual-mode
/// Core Audio Process Taps (`system_passthrough` and `system_managed_mix`).
///
/// All RT callbacks run purely in C11 (`SingeeRT`) with pre-allocated lock-free SPSC rings.
public final class MacAudioEngine: @unchecked Sendable {
    private static let vocalCaptureCapacity: UInt32 = 1 << 17 // 131,072 mono samples (~2.73 s)
    private static let bgmCaptureCapacity: UInt32 = 1 << 18   // 262,144 stereo floats (~2.73 s)
    private static let bgmMonitorCapacity: UInt32 = 1 << 14   // 16,384 stereo floats (~170 ms)
    private static let micToOutCapacity: UInt32 = 1 << 13     // 8,192 mono samples (~170 ms)
    private static let metaRingCapacity: UInt32 = 1 << 13     // 8,192 chunk metadata entries

    private let stateLock = NSLock()
    private let rtCtxRaw: UnsafeMutableRawPointer
    private let rtCtx: UnsafeMutablePointer<SingeeRTContext>
    private let vocalCaptureStorage: UnsafeMutablePointer<Float>
    private let bgmCaptureStorage: UnsafeMutablePointer<Float>
    private let bgmMonitorStorage: UnsafeMutablePointer<Float>
    private let micToOutStorage: UnsafeMutablePointer<Float>
    private let vocalMetaStorage: UnsafeMutablePointer<SingeeRTChunkMeta>
    private let bgmMetaStorage: UnsafeMutablePointer<SingeeRTChunkMeta>
    private let drainCoordinator: PCMDrainCoordinator

    private var fileBgmBuffer: UnsafeMutableBufferPointer<Float>?
    private var fileBgmFrameCount: UInt64 = 0
    private var retiredFileBgmBuffers: [UnsafeMutableBufferPointer<Float>] = []
    internal var outputCallbackInFlightOverrideForTesting: (() -> Bool)? = nil

    private var selectedInputID: AudioObjectID?
    private var selectedOutputID: AudioObjectID?
    private var activeInputID: AudioObjectID?
    private var activeOutputID: AudioObjectID?
    private var savedOutputBufferFrames: (deviceID: AudioObjectID, frames: UInt32)?
    private var savedInputBufferFrames: (deviceID: AudioObjectID, frames: UInt32)?

    private var inputUnit: AudioUnit?
    private var outputUnit: AudioUnit?
    private var tapUnit: AudioUnit?
    private var activeTapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var activeAggregateID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)

    private var activeMode: MacAccompanimentMode = .systemPassthrough
    private var tapTarget: TapTargetSelection = .allSystemExcludingSelf
    private var isMonitoring = false
    private var isRecording = false
    private var monitorEnabledRequested = false
    private var feedbackFallbackScheduled = false

    private struct ObservedDeviceListener: Equatable {
        let deviceID: AudioObjectID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
    }

    private let deviceListenerQueue = DispatchQueue(label: "dev.singee.mac.audio.device-listener", qos: .utility)
    private var deviceListChangeHandler: (@Sendable () -> Void)?
    private var halListenerBlock: AudioObjectPropertyListenerBlock?
    private var halDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var halListenersRegistered = false
    private var registeredDeviceListeners: [ObservedDeviceListener] = []
    private var pendingNotifyWorkItem: DispatchWorkItem?
    private var pendingSettleWorkItem: DispatchWorkItem?

    public init() {
        _ = singeeRegisterTapExitCleanup
        let ctxSize = max(singee_rt_context_size(), MemoryLayout<SingeeRTContext>.size)
        let ctxAlign = max(
            MemoryLayout<UnsafeRawPointer>.alignment,
            max(singee_rt_context_alignment(), MemoryLayout<SingeeRTContext>.alignment)
        )
        let rawCtx = UnsafeMutableRawPointer.allocate(byteCount: ctxSize, alignment: ctxAlign)
        rawCtx.initializeMemory(as: UInt8.self, repeating: 0, count: ctxSize)
        self.rtCtxRaw = rawCtx
        self.rtCtx = rawCtx.assumingMemoryBound(to: SingeeRTContext.self)
        vocalCaptureStorage = UnsafeMutablePointer<Float>.allocate(capacity: Int(Self.vocalCaptureCapacity))
        bgmCaptureStorage = UnsafeMutablePointer<Float>.allocate(capacity: Int(Self.bgmCaptureCapacity))
        bgmMonitorStorage = UnsafeMutablePointer<Float>.allocate(capacity: Int(Self.bgmMonitorCapacity))
        micToOutStorage = UnsafeMutablePointer<Float>.allocate(capacity: Int(Self.micToOutCapacity))
        vocalMetaStorage = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: Int(Self.metaRingCapacity))
        bgmMetaStorage = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: Int(Self.metaRingCapacity))

        let initialized = singee_rt_ctx_init(
            rtCtx,
            Float(SINGEE_RT_SAMPLE_RATE),
            vocalCaptureStorage,
            Self.vocalCaptureCapacity,
            bgmCaptureStorage,
            Self.bgmCaptureCapacity,
            bgmMonitorStorage,
            Self.bgmMonitorCapacity,
            micToOutStorage,
            Self.micToOutCapacity
        )
        precondition(initialized, "Failed to initialize SingeeRTContext with power-of-two rings")
        let metaAttached = singee_rt_ctx_attach_meta_rings(
            rtCtx,
            vocalMetaStorage,
            bgmMetaStorage,
            Self.metaRingCapacity
        )
        precondition(metaAttached, "Failed to attach SingeeRT chunk metadata rings")
        drainCoordinator = PCMDrainCoordinator(rtCtx: rtCtx)
    }

    deinit {
        setDeviceListChangeHandler(nil)
        stateLock.lock()
        outputCallbackInFlightOverrideForTesting = nil
        stateLock.unlock()
        stopMonitoring()
        if let buffer = fileBgmBuffer {
            buffer.deallocate()
            fileBgmBuffer = nil
        }
        for retired in retiredFileBgmBuffers {
            retired.deallocate()
        }
        retiredFileBgmBuffers.removeAll()
        bgmMetaStorage.deallocate()
        vocalMetaStorage.deallocate()
        micToOutStorage.deallocate()
        bgmMonitorStorage.deallocate()
        bgmCaptureStorage.deallocate()
        vocalCaptureStorage.deallocate()
        rtCtxRaw.deallocate()
    }

    public func listInputDevices() -> [AudioDeviceInfo] {
        MacAudioHardware.listDevices(scope: kAudioObjectPropertyScopeInput)
    }

    public func listOutputDevices() -> [AudioDeviceInfo] {
        MacAudioHardware.listDevices(scope: kAudioObjectPropertyScopeOutput)
    }

    public func defaultInputDeviceID() -> AudioObjectID? {
        MacAudioHardware.defaultInputDeviceID()
    }

    public func defaultOutputDeviceID() -> AudioObjectID? {
        MacAudioHardware.defaultOutputDeviceID()
    }

    public func listRunningAudioApps() -> [RunningAudioAppInfo] {
        MacAudioHardware.listRunningAudioApps()
    }

    /// Registers a callback invoked on a background queue when macOS audio devices,
    /// default input/output routes, headphone jack data sources, sample rates, or
    /// running audio apps change.
    public func setDeviceListChangeHandler(_ handler: (@Sendable () -> Void)?) {
        stateLock.lock()
        deviceListChangeHandler = handler
        let shouldRegister = handler != nil && !halListenersRegistered
        let shouldUnregister = handler == nil && halListenersRegistered
        let existingSystemBlock = halListenerBlock
        let existingDeviceBlock = halDeviceListenerBlock
        let existingDeviceListeners: [ObservedDeviceListener] = shouldUnregister ? registeredDeviceListeners : []

        if shouldRegister {
            let systemBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.handleCoreAudioRouteNotification(refreshPerDeviceListeners: true)
            }
            let perDeviceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.handleCoreAudioRouteNotification(refreshPerDeviceListeners: false)
            }
            halListenerBlock = systemBlock
            halDeviceListenerBlock = perDeviceBlock
            halListenersRegistered = true
            stateLock.unlock()

            for selector in Self.halDeviceChangeSelectors {
                var address = AudioObjectPropertyAddress(
                    mSelector: selector,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                _ = AudioObjectAddPropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &address,
                    deviceListenerQueue,
                    systemBlock
                )
            }
            deviceListenerQueue.async { [weak self] in
                self?.syncObservedDeviceListeners()
            }
            return
        }

        if shouldUnregister {
            halListenerBlock = nil
            halDeviceListenerBlock = nil
            halListenersRegistered = false
            registeredDeviceListeners.removeAll()
            let notifyItem = pendingNotifyWorkItem
            let settleItem = pendingSettleWorkItem
            pendingNotifyWorkItem = nil
            pendingSettleWorkItem = nil
            stateLock.unlock()

            notifyItem?.cancel()
            settleItem?.cancel()
            if let existingSystemBlock {
                for selector in Self.halDeviceChangeSelectors {
                    var address = AudioObjectPropertyAddress(
                        mSelector: selector,
                        mScope: kAudioObjectPropertyScopeGlobal,
                        mElement: kAudioObjectPropertyElementMain
                    )
                    _ = AudioObjectRemovePropertyListenerBlock(
                        AudioObjectID(kAudioObjectSystemObject),
                        &address,
                        deviceListenerQueue,
                        existingSystemBlock
                    )
                }
            }
            if let existingDeviceBlock {
                for entry in existingDeviceListeners {
                    var address = AudioObjectPropertyAddress(
                        mSelector: entry.selector,
                        mScope: entry.scope,
                        mElement: kAudioObjectPropertyElementMain
                    )
                    _ = AudioObjectRemovePropertyListenerBlock(
                        entry.deviceID,
                        &address,
                        deviceListenerQueue,
                        existingDeviceBlock
                    )
                }
            }
            return
        }

        stateLock.unlock()
    }

    private func handleCoreAudioRouteNotification(refreshPerDeviceListeners: Bool) {
        if refreshPerDeviceListeners {
            syncObservedDeviceListeners()
        }

        let primary = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let cb = self.deviceListChangeHandler
            self.stateLock.unlock()
            cb?()
        }
        let settle = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.syncObservedDeviceListeners()
            self.stateLock.lock()
            let cb = self.deviceListChangeHandler
            self.stateLock.unlock()
            cb?()
        }

        stateLock.lock()
        guard halListenersRegistered, deviceListChangeHandler != nil else {
            stateLock.unlock()
            return
        }
        let oldPrimary = pendingNotifyWorkItem
        let oldSettle = pendingSettleWorkItem
        pendingNotifyWorkItem = primary
        pendingSettleWorkItem = settle
        stateLock.unlock()

        oldPrimary?.cancel()
        oldSettle?.cancel()
        deviceListenerQueue.asyncAfter(deadline: .now() + .milliseconds(40), execute: primary)
        deviceListenerQueue.asyncAfter(deadline: .now() + .milliseconds(220), execute: settle)
    }

    private func syncObservedDeviceListeners() {
        stateLock.lock()
        guard halListenersRegistered, let deviceBlock = halDeviceListenerBlock else {
            stateLock.unlock()
            return
        }
        let targetIDs = Set([
            selectedInputID,
            selectedOutputID,
            activeInputID,
            activeOutputID,
            MacAudioHardware.defaultInputDeviceID(),
            MacAudioHardware.defaultOutputDeviceID(),
        ].compactMap { $0 }.filter { $0 != AudioObjectID(kAudioObjectUnknown) })
        let previous = registeredDeviceListeners
        stateLock.unlock()

        var desired: [ObservedDeviceListener] = []
        for deviceID in targetIDs.sorted() {
            for spec in Self.halPerDevicePropertySpecs {
                var address = AudioObjectPropertyAddress(
                    mSelector: spec.selector,
                    mScope: spec.scope,
                    mElement: kAudioObjectPropertyElementMain
                )
                if AudioObjectHasProperty(deviceID, &address) {
                    desired.append(
                        ObservedDeviceListener(
                            deviceID: deviceID,
                            selector: spec.selector,
                            scope: spec.scope
                        )
                    )
                }
            }
        }

        let toRemove = previous.filter { !desired.contains($0) }
        let toAdd = desired.filter { !previous.contains($0) }

        for entry in toRemove {
            var address = AudioObjectPropertyAddress(
                mSelector: entry.selector,
                mScope: entry.scope,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectRemovePropertyListenerBlock(
                entry.deviceID,
                &address,
                deviceListenerQueue,
                deviceBlock
            )
        }

        var actuallyAdded: [ObservedDeviceListener] = []
        for entry in toAdd {
            var address = AudioObjectPropertyAddress(
                mSelector: entry.selector,
                mScope: entry.scope,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectAddPropertyListenerBlock(
                entry.deviceID,
                &address,
                deviceListenerQueue,
                deviceBlock
            )
            if status == noErr {
                actuallyAdded.append(entry)
            }
        }

        stateLock.lock()
        if halListenersRegistered, halDeviceListenerBlock != nil {
            let kept = previous.filter { desired.contains($0) }
            registeredDeviceListeners = kept + actuallyAdded
        } else {
            stateLock.unlock()
            // Handler was cleared while we were adding listeners; unregister newly added blocks immediately.
            for entry in actuallyAdded {
                var address = AudioObjectPropertyAddress(
                    mSelector: entry.selector,
                    mScope: entry.scope,
                    mElement: kAudioObjectPropertyElementMain
                )
                _ = AudioObjectRemovePropertyListenerBlock(
                    entry.deviceID,
                    &address,
                    deviceListenerQueue,
                    deviceBlock
                )
            }
            return
        }
        stateLock.unlock()
    }

    private static let halDeviceChangeSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultInputDevice,
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyProcessObjectList,
    ]

    private static let halPerDevicePropertySpecs: [(selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope)] = [
        (kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput),
        (kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeInput),
        (kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal),
        (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
        (kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeOutput),
        (kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeInput),
        (kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
    ]

    public func healthSnapshot() -> HardwareHealthSnapshot {
        stateLock.lock()
        let mode = activeMode
        let inID = selectedInputID
        let outID = selectedOutputID
        stateLock.unlock()
        return buildHealthSnapshot(selectedInputID: inID, selectedOutputID: outID, mode: mode)
    }

    public func requestMicrophoneAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func selectDevices(
        inputID: AudioObjectID?,
        outputID: AudioObjectID?
    ) throws(MacAudioEngineError) {
        stateLock.lock()
        guard !isRecording else {
            stateLock.unlock()
            throw .modeLockedWhileRecording
        }
        selectedInputID = inputID
        selectedOutputID = outputID

        do {
            if isMonitoring {
                stopMonitoringLocked()
                try startMonitoringLocked()
            } else {
                applyMonitorEnableGuardLocked()
            }
        } catch {
            stateLock.unlock()
            throw error
        }
        let shouldSyncListeners = halListenersRegistered
        stateLock.unlock()

        if shouldSyncListeners {
            deviceListenerQueue.async { [weak self] in
                self?.syncObservedDeviceListeners()
            }
        }
    }

    public func setMode(
        _ mode: MacAccompanimentMode,
        target: TapTargetSelection = .allSystemExcludingSelf
    ) throws(MacAudioEngineError) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRecording else {
            throw .modeLockedWhileRecording
        }

        if !isMonitoring {
            if mode == .systemManagedMix {
                try validateSelfExclusionLocked(target: target)
            }
            activeMode = mode
            tapTarget = target
            singee_rt_ctx_set_managed_mix_active(rtCtx, false)
            return
        }

        if mode == activeMode && target == tapTarget {
            return
        }

        // 20 ms smooth fade-out before rebuilding the tap, then fade back in.
        singee_rt_ctx_set_fade_gain_target(rtCtx, 0.0)
        Thread.sleep(forTimeInterval: 0.022)
        defer { singee_rt_ctx_set_fade_gain_target(rtCtx, 1.0) }

        let previousMode = activeMode
        let previousTarget = tapTarget

        teardownTapLocked()
        singee_rt_ctx_set_managed_mix_active(rtCtx, false)
        singee_rt_ctx_reset_tap_state(rtCtx)

        do {
            if mode == .systemPassthrough || mode == .systemManagedMix {
                try setupAndStartTapLocked(mode: mode, target: target)
            }
            activeMode = mode
            tapTarget = target
            singee_rt_ctx_set_managed_mix_active(rtCtx, mode == .systemManagedMix)
        } catch {
            // Restore safe fallback without ever creating an unfiltered global tap.
            if previousMode == .systemPassthrough {
                try? setupAndStartTapLocked(mode: .systemPassthrough, target: previousTarget)
                activeMode = .systemPassthrough
                tapTarget = previousTarget
            } else {
                activeMode = .filePlayback
                tapTarget = .allSystemExcludingSelf
            }
            singee_rt_ctx_set_managed_mix_active(rtCtx, false)
            throw error
        }
    }

    public func loadAccompanimentFile(url: URL) throws(MacAudioEngineError) -> Double {
        let decoded: [Float]
        do {
            decoded = try decodeAudioFileToInterleavedStereo48k(url: url)
        } catch {
            throw .fileLoadFailed
        }
        let totalFrames = UInt64(decoded.count / 2)
        guard totalFrames > 0 else {
            throw .fileLoadFailed
        }

        let pinned = UnsafeMutableBufferPointer<Float>.allocate(capacity: decoded.count)
        _ = pinned.initialize(from: decoded)

        stateLock.lock()
        defer { stateLock.unlock() }
        if isRecording {
            pinned.deallocate()
            throw .modeLockedWhileRecording
        }

        singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
        singee_rt_ctx_set_file_bgm(rtCtx, nil, 0)
        let quiescent = waitForOutputCallbackQuiescence()

        if let previous = fileBgmBuffer {
            if quiescent {
                previous.deallocate()
            } else {
                // SG-020: Retain previous buffer until output callback quiescence is confirmed.
                retiredFileBgmBuffers.append(previous)
            }
            fileBgmBuffer = nil
            fileBgmFrameCount = 0
        }
        if quiescent {
            drainRetiredFileBgmBuffersIfQuiescentLocked()
        }

        singee_rt_ctx_set_file_bgm(rtCtx, pinned.baseAddress, totalFrames)
        fileBgmBuffer = pinned
        fileBgmFrameCount = totalFrames
        return Double(totalFrames) / Double(SINGEE_RT_SAMPLE_RATE)
    }

    public func unloadAccompanimentFile() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRecording else { return }

        singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
        singee_rt_ctx_set_file_bgm(rtCtx, nil, 0)
        let quiescent = waitForOutputCallbackQuiescence()

        if let previous = fileBgmBuffer {
            if quiescent {
                previous.deallocate()
            } else {
                retiredFileBgmBuffers.append(previous)
            }
            fileBgmBuffer = nil
            fileBgmFrameCount = 0
        }
        if quiescent {
            drainRetiredFileBgmBuffersIfQuiescentLocked()
        }
    }

    public var hasLoadedAccompanimentFile: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return fileBgmBuffer != nil && fileBgmFrameCount > 0
    }

    public func loadedFileBgmPreviewSampleForTesting(frame: Int = 0, channel: Int = 0) -> Float? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let buffer = fileBgmBuffer,
              frame >= 0,
              (channel == 0 || channel == 1)
        else { return nil }
        let idx = frame * 2 + channel
        guard idx < buffer.count else { return nil }
        return buffer[idx]
    }

    internal var retiredFileBgmBufferCountForTesting: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return retiredFileBgmBuffers.count
    }

    public func setMonitorEnabled(_ enabled: Bool) {
        stateLock.lock()
        defer { stateLock.unlock() }
        monitorEnabledRequested = enabled
        applyMonitorEnableGuardLocked()
    }

    public func setReverbEnabled(_ enabled: Bool) {
        singee_rt_ctx_set_reverb_enabled(rtCtx, enabled)
    }

    public func setReverbWet(_ wet: Float) {
        singee_rt_ctx_set_reverb_wet(rtCtx, wet)
    }

    public func setVocalMonitorGain(_ gain: Float) {
        singee_rt_ctx_set_vocal_monitor_gain(rtCtx, gain)
    }

    public func setBgmMonitorGain(_ gain: Float) {
        singee_rt_ctx_set_bgm_monitor_gain(rtCtx, gain)
    }

    public func clearEmergencyMute() {
        stateLock.lock()
        defer { stateLock.unlock() }
        singee_rt_ctx_set_emergency_muted(rtCtx, false)
        applyMonitorEnableGuardLocked()
    }

    public func startMonitoring() throws(MacAudioEngineError) {
        stateLock.lock()
        defer { stateLock.unlock() }
        try startMonitoringLocked()
    }

    public func stopMonitoring() {
        stateLock.lock()
        defer { stateLock.unlock() }
        stopMonitoringLocked()
    }

    public func startRecording(sink: any MacAudioPcmSink) throws(MacAudioEngineError) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRecording else {
            throw .invalidState
        }
        if !isMonitoring {
            try startMonitoringLocked()
        }
        if inputUnit == nil {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .denied ||
                AVCaptureDevice.authorizationStatus(for: .audio) == .restricted {
                throw .microphonePermissionDenied
            }
            throw .noInputDevice
        }

        singee_rt_ctx_end_recording(rtCtx, true)
        waitForAllCaptureCallbacksQuiescence()
        singee_rt_ctx_reset_recording_state(rtCtx)

        let timebase = HostTimeTimelineAligner.currentTimebase()
        drainCoordinator.start()
        let startHostTime = mach_absolute_time()
        drainCoordinator.beginRecording(
            sink: sink,
            anchorHostTime: startHostTime,
            timebaseNumer: timebase.numer,
            timebaseDenom: timebase.denom
        )

        singee_rt_ctx_begin_recording(rtCtx, activeMode == .filePlayback && fileBgmFrameCount > 0, 0)
        isRecording = true
    }

    public func stopRecording() -> CapturedStreamTiming {
        stateLock.lock()
        let wasRecording = isRecording
        let mode = activeMode
        let inID = activeInputID ?? selectedInputID
        let outID = activeOutputID ?? selectedOutputID
        isRecording = false
        singee_rt_ctx_end_recording(rtCtx, true)
        stateLock.unlock()

        let drainSummary: PCMDrainCoordinator.DrainRecordingSummary
        if wasRecording {
            waitForAllCaptureCallbacksQuiescence()
            drainSummary = drainCoordinator.flushAndEndRecording()
        } else {
            drainSummary = .empty
        }

        let recordedBgm = singee_rt_ctx_recorded_bgm_frames(rtCtx)
        let hasBgm = drainSummary.hasAnyBgmChunk || recordedBgm > 0

        let streamStartDeltaMs: Double
        if drainSummary.hasTimestampedVocal && drainSummary.hasTimestampedBgm {
            streamStartDeltaMs = drainSummary.vocalResidualMs - drainSummary.bgmResidualMs
        } else {
            streamStartDeltaMs = 0.0
        }

        let latencies = computeLatencies(selectedInputID: inID, selectedOutputID: outID, mode: mode)
        return CapturedStreamTiming(
            mode: mode,
            inputLatencyMs: latencies.inputMs,
            outputLatencyMs: latencies.outputMs,
            tapToMixLatencyMs: latencies.tapToMixMs,
            streamStartDeltaMs: streamStartDeltaMs,
            hasBgm: hasBgm
        )
    }

    public func telemetry() -> LiveTelemetrySnapshot {
        var meters = SingeeRTMeterSnapshot()
        singee_rt_ctx_read_and_reset_meters(rtCtx, &meters)

        stateLock.lock()
        let mode = activeMode
        let monitoring = isMonitoring
        let recording = isRecording
        let emergencyMuted = meters.emergency_muted != 0
        let shouldFallback =
            emergencyMuted &&
            mode == .systemManagedMix &&
            monitoring &&
            !recording &&
            !feedbackFallbackScheduled
        if shouldFallback {
            feedbackFallbackScheduled = true
            singee_rt_ctx_set_managed_mix_active(rtCtx, false)
        }
        stateLock.unlock()

        if shouldFallback {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.performFeedbackFallbackToPassthrough()
            }
        }

        let tapModeActive = mode == .systemPassthrough || mode == .systemManagedMix
        let tapSilentWarning =
            tapModeActive &&
            monitoring &&
            meters.bgm_silent_frames_consecutive >= UInt64(SINGEE_RT_SILENT_WARNING_FRAMES)

        return LiveTelemetrySnapshot(
            vocalPeak: meters.vocal_peak,
            vocalRms: meters.vocal_rms,
            bgmPeak: meters.bgm_peak,
            bgmRms: meters.bgm_rms,
            vocalClipped: meters.vocal_clipped != 0,
            tapSilentWarning: tapSilentWarning,
            feedbackTripped: emergencyMuted,
            vocalDroppedSamples: meters.vocal_dropped_samples,
            bgmDroppedSamples: meters.bgm_dropped_samples,
            recordedVocalFrames: meters.recorded_vocal_frames,
            recordedBgmFrames: meters.recorded_bgm_frames,
            isRecording: recording,
            isMonitoring: monitoring,
            activeMode: mode
        )
    }

    // MARK: - Internal lifecycle (caller holds stateLock)

    private func startMonitoringLocked() throws(MacAudioEngineError) {
        if isMonitoring {
            return
        }

        guard let outID = selectedOutputID ?? MacAudioHardware.defaultOutputDeviceID(),
              let outInfo = MacAudioHardware.deviceInfo(for: outID, scope: kAudioObjectPropertyScopeOutput) else {
            throw .noOutputDevice
        }
        let inIDCandidate = selectedInputID ?? MacAudioHardware.defaultInputDeviceID()
        let inInfo = inIDCandidate.flatMap {
            MacAudioHardware.deviceInfo(for: $0, scope: kAudioObjectPropertyScopeInput)
        }
        let inID = inInfo?.id

        singee_rt_ctx_reset_dsp(rtCtx)
        singee_rt_ctx_reset_monitor_rings(rtCtx)
        singee_rt_ctx_set_fade_gain_target(rtCtx, 1.0)
        singee_rt_ctx_set_managed_mix_active(rtCtx, false)
        singee_rt_ctx_set_recording_active(rtCtx, false)
        singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)

        do {
            // 1. Start output AUHAL FIRST so Core Audio registers our process object for tap exclusion.
            // Never force a 128-frame HAL buffer on Bluetooth devices (causes packet underruns/crackling).
            let configureOutBuf = !outInfo.isBluetooth
            if configureOutBuf {
                let prevOutFrames = MacAudioHardware.bufferFrameSize(
                    deviceID: outID,
                    scope: kAudioObjectPropertyScopeOutput
                )
                if prevOutFrames != MacAudioHardware.preferredBufferFrames {
                    savedOutputBufferFrames = (outID, prevOutFrames)
                }
            }
            let preStartOutRate = outInfo.nominalSampleRate
            let outUnit = try MacAudioHardware.makeOutputAUHAL(
                deviceID: outID,
                configureBufferSize: configureOutBuf,
                context: rtCtx,
                callback: singee_rt_macos_output_cb
            )
            singee_rt_macos_set_output_unit(rtCtx, outUnit)
            outputUnit = outUnit
            activeOutputID = outID
            try MacAudioHardware.checkStatus(AudioOutputUnitStart(outUnit))

            // 2. Start input AUHAL if a microphone is available.
            if let inID, let inInfo {
                let auth = AVCaptureDevice.authorizationStatus(for: .audio)
                if auth != .denied && auth != .restricted {
                    let configureInBuf = !inInfo.isBluetooth
                    if configureInBuf {
                        let prevInFrames = MacAudioHardware.bufferFrameSize(
                            deviceID: inID,
                            scope: kAudioObjectPropertyScopeInput
                        )
                        if prevInFrames != MacAudioHardware.preferredBufferFrames {
                            savedInputBufferFrames = (inID, prevInFrames)
                        }
                    }
                    let inUnit = try MacAudioHardware.makeInputAUHAL(
                        deviceID: inID,
                        channels: 1,
                        preferLastChannels: false,
                        configureBufferSize: configureInBuf,
                        context: rtCtx,
                        callback: singee_rt_macos_input_cb
                    )
                    singee_rt_macos_set_input_unit(rtCtx, inUnit)
                    inputUnit = inUnit
                    activeInputID = inID
                    try MacAudioHardware.checkStatus(AudioOutputUnitStart(inUnit))

                    // If Bluetooth or shared-codec headset input triggered an on-the-fly hardware
                    // sample-rate transition (e.g. A2DP 48 kHz -> HFP 16/24 kHz), rebuild outUnit
                    // against the settled hardware format so its AudioConverter stays clock-synced.
                    if inInfo.isBluetooth || inInfo.uid == outInfo.uid {
                        var settledOutRate = MacAudioHardware.deviceInfo(
                            for: outID,
                            scope: kAudioObjectPropertyScopeOutput
                        )?.nominalSampleRate ?? preStartOutRate
                        if inInfo.isBluetooth && outInfo.isBluetooth {
                            for _ in 0..<8 {
                                if abs(settledOutRate - preStartOutRate) > 1.0 {
                                    break
                                }
                                usleep(15_000)
                                settledOutRate = MacAudioHardware.deviceInfo(
                                    for: outID,
                                    scope: kAudioObjectPropertyScopeOutput
                                )?.nominalSampleRate ?? preStartOutRate
                            }
                        }
                        if abs(settledOutRate - preStartOutRate) > 1.0, let staleOut = outputUnit {
                            _ = AudioOutputUnitStop(staleOut)
                            singee_rt_macos_set_output_unit(rtCtx, nil)
                            waitForOutputCallbackQuiescence()
                            MacAudioHardware.disposeUnit(staleOut)
                            outputUnit = nil

                            let rebuiltOut = try MacAudioHardware.makeOutputAUHAL(
                                deviceID: outID,
                                configureBufferSize: configureOutBuf,
                                context: rtCtx,
                                callback: singee_rt_macos_output_cb
                            )
                            singee_rt_macos_set_output_unit(rtCtx, rebuiltOut)
                            outputUnit = rebuiltOut
                            try MacAudioHardware.checkStatus(AudioOutputUnitStart(rebuiltOut))
                        }
                    }
                }
            }

            // 3. Enforce speaker/Bluetooth monitoring safety guards.
            applyMonitorEnableGuardLocked()

            // 4. Start process tap AUHAL when in a system capture mode.
            if activeMode == .systemPassthrough || activeMode == .systemManagedMix {
                try setupAndStartTapLocked(mode: activeMode, target: tapTarget)
                singee_rt_ctx_set_managed_mix_active(rtCtx, activeMode == .systemManagedMix)
            }

            drainCoordinator.start()
            isMonitoring = true
        } catch {
            stopMonitoringLocked()
            throw error
        }
    }

    private func stopMonitoringLocked() {
        if isRecording {
            isRecording = false
            singee_rt_ctx_set_recording_active(rtCtx, false)
            singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
            waitForAllCaptureCallbacksQuiescence()
            _ = drainCoordinator.flushAndEndRecording()
        } else {
            singee_rt_ctx_set_recording_active(rtCtx, false)
            singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
        }

        singee_rt_ctx_set_managed_mix_active(rtCtx, false)
        singee_rt_ctx_set_monitor_enabled(rtCtx, false)

        teardownTapLocked()

        if let inUnit = inputUnit {
            _ = AudioOutputUnitStop(inUnit)
        }
        if let outUnit = outputUnit {
            _ = AudioOutputUnitStop(outUnit)
        }
        singee_rt_macos_set_input_unit(rtCtx, nil)
        singee_rt_macos_set_output_unit(rtCtx, nil)
        if inputUnit != nil || outputUnit != nil {
            waitForAllCaptureCallbacksQuiescence()
            waitForOutputCallbackQuiescence()
        }
        if let inUnit = inputUnit {
            MacAudioHardware.disposeUnit(inUnit)
            inputUnit = nil
        }
        if let outUnit = outputUnit {
            MacAudioHardware.disposeUnit(outUnit)
            outputUnit = nil
        }

        if let savedIn = savedInputBufferFrames {
            MacAudioHardware.setPreferredBufferFrameSize(
                deviceID: savedIn.deviceID,
                scope: kAudioObjectPropertyScopeInput,
                frames: savedIn.frames
            )
            savedInputBufferFrames = nil
        }
        if let savedOut = savedOutputBufferFrames {
            MacAudioHardware.setPreferredBufferFrameSize(
                deviceID: savedOut.deviceID,
                scope: kAudioObjectPropertyScopeOutput,
                frames: savedOut.frames
            )
            savedOutputBufferFrames = nil
        }

        activeInputID = nil
        activeOutputID = nil
        isMonitoring = false
        drainRetiredFileBgmBuffersIfQuiescentLocked()
        drainCoordinator.stop()
    }

    private func validateSelfExclusionLocked(target: TapTargetSelection) throws(MacAudioEngineError) {
        let selfID = MacAudioHardware.resolveSelfProcessObjectID()
        do {
            switch target {
            case .allSystemExcludingSelf:
                try validateTapTargetList(targets: [], selfObjectID: selfID)
            case .specificApp(let appID):
                try validateTapTargetList(targets: [appID], selfObjectID: selfID)
            }
        } catch {
            throw .tapSafety(error)
        }
    }

    private func resolveSelfObjectIDWithRetry() -> AudioObjectID {
        for attempt in 0..<10 {
            let selfID = MacAudioHardware.resolveSelfProcessObjectID()
            if selfID != AudioObjectID(kAudioObjectUnknown) {
                return selfID
            }
            if attempt < 9 {
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        return AudioObjectID(kAudioObjectUnknown)
    }

    private func setupAndStartTapLocked(
        mode: MacAccompanimentMode,
        target: TapTargetSelection
    ) throws(MacAudioEngineError) {
        let selfID = resolveSelfObjectIDWithRetry()
        let outInfo = activeOutputID.flatMap {
            MacAudioHardware.deviceInfo(for: $0, scope: kAudioObjectPropertyScopeOutput)
        }
        let outUID = outInfo?.uid
        let avoidSlavingToOutputClock =
            (outInfo?.isBluetooth == true) || ((outInfo?.nominalSampleRate ?? 48_000) < 44_100)
        let created: MacAudioHardware.CreatedTap
        if avoidSlavingToOutputClock {
            do {
                created = try MacAudioHardware.createProcessTapAggregate(
                    mode: mode,
                    target: target,
                    selfObjectID: selfID,
                    outputUID: nil
                )
            } catch {
                created = try MacAudioHardware.createProcessTapAggregate(
                    mode: mode,
                    target: target,
                    selfObjectID: selfID,
                    outputUID: outUID
                )
            }
        } else {
            created = try MacAudioHardware.createProcessTapAggregate(
                mode: mode,
                target: target,
                selfObjectID: selfID,
                outputUID: outUID
            )
        }
        activeTapID = created.tapID
        activeAggregateID = created.aggregateDeviceID
        singee_rt_register_active_tap(UInt32(created.tapID), UInt32(created.aggregateDeviceID))

        do {
            let unit = try MacAudioHardware.makeInputAUHAL(
                deviceID: created.aggregateDeviceID,
                channels: 2,
                preferLastChannels: created.includedOutputSubDevice,
                configureBufferSize: false,
                context: rtCtx,
                callback: singee_rt_macos_tap_cb
            )
            singee_rt_macos_set_tap_unit(rtCtx, unit)
            tapUnit = unit
            try MacAudioHardware.checkStatus(AudioOutputUnitStart(unit))
        } catch {
            teardownTapLocked()
            throw error
        }
    }

    private func teardownTapLocked() {
        if let unit = tapUnit {
            _ = AudioOutputUnitStop(unit)
            singee_rt_macos_set_tap_unit(rtCtx, nil)
            waitForAllCaptureCallbacksQuiescence()
            MacAudioHardware.disposeUnit(unit)
            tapUnit = nil
        }
        var registeredTap: UInt32 = 0
        var registeredAgg: UInt32 = 0
        singee_rt_take_active_tap(&registeredTap, &registeredAgg)

        if activeAggregateID != AudioObjectID(kAudioObjectUnknown) {
            _ = AudioHardwareDestroyAggregateDevice(activeAggregateID)
            activeAggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if activeTapID != AudioObjectID(kAudioObjectUnknown) {
            _ = AudioHardwareDestroyProcessTap(activeTapID)
            activeTapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func performFeedbackFallbackToPassthrough() {
        stateLock.lock()
        defer {
            feedbackFallbackScheduled = false
            stateLock.unlock()
        }
        guard isMonitoring,
              !isRecording,
              activeMode == .systemManagedMix,
              singee_rt_ctx_is_emergency_muted(rtCtx) else {
            return
        }
        teardownTapLocked()
        singee_rt_ctx_set_managed_mix_active(rtCtx, false)
        singee_rt_ctx_reset_tap_state(rtCtx)
        if (try? setupAndStartTapLocked(mode: .systemPassthrough, target: tapTarget)) != nil {
            activeMode = .systemPassthrough
        } else {
            activeMode = .filePlayback
        }
    }

    private func applyMonitorEnableGuardLocked() {
        let outID = activeOutputID ?? selectedOutputID ?? MacAudioHardware.defaultOutputDeviceID()
        let isBuiltInSpeaker = outID.flatMap {
            MacAudioHardware.deviceInfo(for: $0, scope: kAudioObjectPropertyScopeOutput)?.isBuiltInSpeaker
        } ?? false
        let effectiveEnabled = monitorEnabledRequested && !isBuiltInSpeaker
        singee_rt_ctx_set_monitor_enabled(rtCtx, effectiveEnabled)
    }

    private func isOutputCallbackInFlightLocked() -> Bool {
        singee_rt_ctx_output_cb_in_flight(rtCtx) || (outputCallbackInFlightOverrideForTesting?() ?? false)
    }

    private func drainRetiredFileBgmBuffersIfQuiescentLocked() {
        guard !retiredFileBgmBuffers.isEmpty, !isOutputCallbackInFlightLocked() else { return }
        for retired in retiredFileBgmBuffers {
            retired.deallocate()
        }
        retiredFileBgmBuffers.removeAll()
    }

    @discardableResult
    private func waitForOutputCallbackQuiescence() -> Bool {
        for _ in 0..<500 {
            if !isOutputCallbackInFlightLocked() {
                return true
            }
            usleep(100)
        }
        return !isOutputCallbackInFlightLocked()
    }

    private func waitForAllCaptureCallbacksQuiescence() {
        for _ in 0..<500 {
            if !singee_rt_ctx_any_capture_cb_in_flight(rtCtx) {
                return
            }
            usleep(100)
        }
    }

    private struct LatencyEstimate {
        let inputMs: Double
        let outputMs: Double
        let tapToMixMs: Double
    }

    private func computeLatencies(
        selectedInputID: AudioObjectID?,
        selectedOutputID: AudioObjectID?,
        mode: MacAccompanimentMode
    ) -> LatencyEstimate {
        let inID = selectedInputID ?? MacAudioHardware.defaultInputDeviceID()
        let outID = selectedOutputID ?? MacAudioHardware.defaultOutputDeviceID()
        let input = inID.flatMap { MacAudioHardware.deviceInfo(for: $0, scope: kAudioObjectPropertyScopeInput) }
        let output = outID.flatMap { MacAudioHardware.deviceInfo(for: $0, scope: kAudioObjectPropertyScopeOutput) }

        let inBuf = input.map { MacAudioHardware.bufferFrameSize(deviceID: $0.id, scope: kAudioObjectPropertyScopeInput) }
            ?? MacAudioHardware.preferredBufferFrames
        let outBuf = output.map { MacAudioHardware.bufferFrameSize(deviceID: $0.id, scope: kAudioObjectPropertyScopeOutput) }
            ?? MacAudioHardware.preferredBufferFrames

        let inSr = (input?.nominalSampleRate ?? MacAudioHardware.internalSampleRate)
        let outSr = (output?.nominalSampleRate ?? MacAudioHardware.internalSampleRate)
        let safeInSr = inSr > 0 ? inSr : MacAudioHardware.internalSampleRate
        let safeOutSr = outSr > 0 ? outSr : MacAudioHardware.internalSampleRate

        let inMs = input.map {
            let totalFrames =
                UInt64($0.latencyFrames) +
                UInt64($0.streamLatencyFrames) +
                UInt64($0.safetyOffsetFrames) +
                UInt64(inBuf)
            return Double(totalFrames) / safeInSr * 1000.0
        } ?? 0.0
        let outMs = output.map {
            let totalFrames =
                UInt64($0.latencyFrames) +
                UInt64($0.streamLatencyFrames) +
                UInt64($0.safetyOffsetFrames) +
                UInt64(outBuf)
            return Double(totalFrames) / safeOutSr * 1000.0
        } ?? 0.0
        let tapToMixMs = mode == .systemManagedMix ? (Double(2 * outBuf) / 48.0) : 0.0
        return LatencyEstimate(inputMs: inMs, outputMs: outMs, tapToMixMs: tapToMixMs)
    }

    private func buildHealthSnapshot(
        selectedInputID: AudioObjectID?,
        selectedOutputID: AudioObjectID?,
        mode: MacAccompanimentMode
    ) -> HardwareHealthSnapshot {
        let inID = selectedInputID ?? MacAudioHardware.defaultInputDeviceID()
        let outID = selectedOutputID ?? MacAudioHardware.defaultOutputDeviceID()
        let input = inID.flatMap { MacAudioHardware.deviceInfo(for: $0, scope: kAudioObjectPropertyScopeInput) }
        let output = outID.flatMap { MacAudioHardware.deviceInfo(for: $0, scope: kAudioObjectPropertyScopeOutput) }

        let isBluetoothOutput = output?.isBluetooth ?? false
        let isBuiltInSpeakerOutput = output?.isBuiltInSpeaker ?? false
        let isBluetoothInput = input?.isBluetooth ?? false
        let monitoringLockedOff = isBuiltInSpeakerOutput
        let latencies = computeLatencies(
            selectedInputID: input?.id,
            selectedOutputID: output?.id,
            mode: mode
        )
        let rtl = (input != nil && output != nil) ? (latencies.inputMs + latencies.outputMs) : 0.0

        var warnings: [String] = []
        if isBuiltInSpeakerOutput {
            warnings.append(L10n.tr("audio.mac.warning.built_in_speaker_monitor_locked"))
        }
        if isBluetoothOutput {
            warnings.append(L10n.tr("audio.mac.warning.bluetooth_output"))
        }
        if isBluetoothInput {
            warnings.append(L10n.tr("audio.mac.warning.bluetooth_input"))
        }
        if input == nil {
            warnings.append(L10n.tr("audio.mac.warning.no_input_device"))
        }
        if output == nil {
            warnings.append(L10n.tr("audio.mac.warning.no_output_device"))
        }

        return HardwareHealthSnapshot(
            inputDevice: input,
            outputDevice: output,
            isBluetoothOutput: isBluetoothOutput,
            isBuiltInSpeakerOutput: isBuiltInSpeakerOutput,
            isBluetoothInput: isBluetoothInput,
            monitoringLockedOff: monitoringLockedOff,
            estimatedRoundTripMs: rtl,
            tapToMixMs: latencies.tapToMixMs,
            warnings: warnings
        )
    }

    private func decodeAudioFileToInterleavedStereo48k(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0 else {
            throw MacAudioEngineError.fileLoadFailed
        }
        let inputFormat = file.processingFormat
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: MacAudioHardware.internalSampleRate,
            channels: 2,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw MacAudioEngineError.fileLoadFailed
        }

        if inputFormat.channelCount == 1 {
            converter.channelMap = [0, 0]
        }

        let chunkFrames: AVAudioFrameCount = 4096
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: chunkFrames) else {
            throw MacAudioEngineError.fileLoadFailed
        }
        let reader = try FileConverterReader(file: file, frameCapacity: chunkFrames)

        let estimatedFrames = Int(
            (Double(file.length) * (MacAudioHardware.internalSampleRate / max(inputFormat.sampleRate, 1.0))).rounded(.up)
        )
        var result: [Float] = []
        result.reserveCapacity(max(estimatedFrames, 0) * 2)

        while true {
            outputBuffer.frameLength = outputBuffer.frameCapacity
            var convertError: NSError?
            let status = converter.convert(to: outputBuffer, error: &convertError) { inNumPackets, outStatus in
                if reader.eof {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let remaining = reader.file.length - reader.file.framePosition
                if remaining <= 0 {
                    reader.eof = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let toRead = AVAudioFrameCount(
                    min(Int64(min(inNumPackets, reader.buffer.frameCapacity)), remaining)
                )
                do {
                    try reader.file.read(into: reader.buffer, frameCount: toRead)
                    if reader.buffer.frameLength == 0 {
                        reader.eof = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return reader.buffer
                } catch {
                    if reader.file.framePosition >= reader.file.length {
                        reader.eof = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    reader.readError = error
                    reader.eof = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }

            if let convertError {
                throw convertError
            }
            if let readError = reader.readError {
                throw readError
            }

            let framesProduced = Int(outputBuffer.frameLength)
            if framesProduced > 0 {
                let abl = UnsafeMutableAudioBufferListPointer(outputBuffer.mutableAudioBufferList)
                if let mData = abl.first?.mData {
                    let sampleCount = framesProduced * 2
                    let ptr = mData.assumingMemoryBound(to: Float.self)
                    result.append(contentsOf: UnsafeBufferPointer(start: ptr, count: sampleCount))
                }
            }

            if status == .endOfStream {
                break
            }
            if status == .error {
                throw MacAudioEngineError.fileLoadFailed
            }
        }
        return result
    }
}
#endif
