// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import AudioToolbox
import AVFAudio
import AVFoundation
import CoreMedia
import Darwin
import Dispatch
import Foundation
import SingeeAssets
import SingeeRT

/// Anchors a captured stream to recording-start `mach_absolute_time` and computes
/// leading silence padding for late starts or mid-stream stalls.
internal struct IOSHostTimeTimelineAligner: Sendable {
    static let defaultSampleRateHz: Double = Double(SINGEE_RT_SAMPLE_RATE)
    static let defaultJitterToleranceFrames: Int64 = 1_200 // 25 ms @ 48 kHz
    static let maxGapFrames: Int64 = Int64(SINGEE_RT_SAMPLE_RATE) * 600 // 10 min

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

    static func signedDeltaMs(
        from start: UInt64,
        to end: UInt64,
        numer: UInt32,
        denom: UInt32
    ) -> Double {
        let n = Double(numer == 0 ? 1 : numer)
        let d = Double(max(denom, 1))
        let deltaNs: Double = if end >= start {
            (Double(end - start) * n) / d
        } else {
            -(Double(start - end) * n) / d
        }
        return deltaNs / 1_000_000.0
    }

    mutating func leadingSilenceFrames(hostTime: UInt64, frames: Int) -> Int {
        guard frames > 0 else { return 0 }

        if hostTime == 0 {
            emittedFrames += UInt64(frames)
            hasEmittedAny = true
            return 0
        }

        let deltaMs = Self.signedDeltaMs(
            from: anchorHostTime,
            to: hostTime,
            numer: timebaseNumer,
            denom: timebaseDenom
        )
        let rawDeltaFrames = (deltaMs / 1_000.0) * sampleRateHz
        let deltaFrames = clampedFrameOffset(rawDeltaFrames.rounded())

        var silenceFrames: Int64 = 0
        if !hasEmittedAny {
            hasTimestampedChunk = true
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

    private static let frameOffsetLimit: Int64 = 100_000_000_000_000

    private func clampedFrameOffset(_ value: Double) -> Int64 {
        guard value.isFinite else { return 0 }
        let limit = Double(Self.frameOffsetLimit)
        if value >= limit { return Self.frameOffsetLimit }
        if value <= -limit { return -Self.frameOffsetLimit }
        return Int64(value)
    }
}

private final class IOSFileConverterReader: @unchecked Sendable {
    let file: AVAudioFile
    let buffer: AVAudioPCMBuffer
    var eof = false
    var readError: Error?

    init(file: AVAudioFile, frameCapacity: AVAudioFrameCount) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCapacity) else {
            throw IOSAudioEngineError.fileLoadFailed
        }
        self.file = file
        self.buffer = buffer
    }
}

private final class IOSAsyncResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?

    func set(_ value: Result<T, Error>) {
        lock.withLock { result = value }
    }

    func get() -> Result<T, Error>? {
        lock.withLock { result }
    }
}

/// Real-time iOS 27 RemoteIO audio engine for low-latency monitoring, local audio/video
/// accompaniment playback, and split-track dry vocal capture.
///
/// All RT callbacks execute purely in C11 (`SingeeRT`) with pre-allocated lock-free SPSC rings.
public final class IOSAudioEngine: @unchecked Sendable {
    private static let vocalCaptureCapacity: UInt32 = 1 << 17 // 131,072 mono samples (~2.73 s)
    private static let bgmCaptureCapacity: UInt32 = 1 << 18   // 262,144 stereo floats (~2.73 s)
    private static let bgmMonitorCapacity: UInt32 = 1 << 14   // 16,384 stereo floats (~170 ms)
    private static let micToOutCapacity: UInt32 = 1 << 13     // 8,192 mono samples (~170 ms)
    private static let metaRingCapacity: UInt32 = 1 << 13     // 8,192 chunk metadata entries
    private static let maxFramesPerSlice: UInt32 = UInt32(SINGEE_RT_MAX_FRAMES)
    private static let drainIntervalMs: Int = 15
    private static let drainChunkFrames: Int = Int(SINGEE_RT_MAX_FRAMES)

    private let stateLock = NSLock()
    private let tapIngestLock = NSLock()
    private let systemCapturer = IOSSystemAudioCapturer()
    private var systemAudioAccepting = false
    private let rtCtxRaw: UnsafeMutableRawPointer
    private let rtCtx: UnsafeMutablePointer<SingeeRTContext>
    private let vocalCaptureStorage: UnsafeMutablePointer<Float>
    private let bgmCaptureStorage: UnsafeMutablePointer<Float>
    private let bgmMonitorStorage: UnsafeMutablePointer<Float>
    private let micToOutStorage: UnsafeMutablePointer<Float>
    private let vocalMetaStorage: UnsafeMutablePointer<SingeeRTChunkMeta>
    private let bgmMetaStorage: UnsafeMutablePointer<SingeeRTChunkMeta>

    private let drainQueue = DispatchQueue(label: "dev.singee.ios.pcm-drain", qos: .userInteractive)
    private var drainTimer: DispatchSourceTimer?
    private var activeSink: (any IOSPcmCaptureSink)?
    private var drainCaptureBgm = false
    private var drainVocalAligner = IOSHostTimeTimelineAligner(anchorHostTime: 0, timebaseNumer: 1, timebaseDenom: 1)
    private var drainBgmAligner = IOSHostTimeTimelineAligner(anchorHostTime: 0, timebaseNumer: 1, timebaseDenom: 1)
    private var drainHasAnyBgmChunk = false
    private var drainVocalScratch: [Float]
    private var drainBgmScratch: [Float]
    private let drainVocalSilence: [Float]
    private let drainBgmSilence: [Float]

    private var fileBgmBuffer: UnsafeMutableBufferPointer<Float>?
    private var fileBgmFrameCount: UInt64 = 0
    private var fileStartFrame: UInt64 = 0

    private var remoteIOUnit: AudioUnit?
    private var activeMode: IOSAccompanimentMode = .replaykitBroadcast
    private var isMonitoring = false
    private var isRecording = false
    private var monitorEnabledRequested = false
    private var wasMonitoringBeforeInterruption = false
    private let recoveryQueue = DispatchQueue(label: "dev.singee.ios.session-recovery", qos: .userInitiated)
    private var interruptionRecoveryGeneration: UInt64 = 0
    private var cachedInputLatencyMs: Double = 0.0
    private var cachedOutputLatencyMs: Double = 0.0
    private var cachedIoBufferDurationMs: Double = 0.0

    private var routeChangeHandler: (@Sendable (IOSRouteHealthSnapshot) -> Void)?
    private var interruptionBeganHandler: (@Sendable () -> Void)?
    private var interruptionResumedHandler: (@Sendable () -> Void)?
    private var systemBroadcastStateHandler: (@Sendable (Bool, String?) -> Void)?
    private var observerTokens: [NSObjectProtocol] = []

    public init() {
        let ctxSize = max(singee_rt_context_size(), MemoryLayout<SingeeRTContext>.size)
        let ctxAlign = max(64, max(singee_rt_context_alignment(), MemoryLayout<SingeeRTContext>.alignment))
        let rawCtx = UnsafeMutableRawPointer.allocate(byteCount: ctxSize, alignment: ctxAlign)
        rawCtx.initializeMemory(as: UInt8.self, repeating: 0, count: ctxSize)
        self.rtCtxRaw = rawCtx
        self.rtCtx = rawCtx.assumingMemoryBound(to: SingeeRTContext.self)

        self.vocalCaptureStorage = UnsafeMutablePointer<Float>.allocate(capacity: Int(Self.vocalCaptureCapacity))
        self.bgmCaptureStorage = UnsafeMutablePointer<Float>.allocate(capacity: Int(Self.bgmCaptureCapacity))
        self.bgmMonitorStorage = UnsafeMutablePointer<Float>.allocate(capacity: Int(Self.bgmMonitorCapacity))
        self.micToOutStorage = UnsafeMutablePointer<Float>.allocate(capacity: Int(Self.micToOutCapacity))
        self.vocalMetaStorage = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: Int(Self.metaRingCapacity))
        self.bgmMetaStorage = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: Int(Self.metaRingCapacity))

        self.drainVocalScratch = Array(repeating: 0, count: Self.drainChunkFrames)
        self.drainBgmScratch = Array(repeating: 0, count: Self.drainChunkFrames * 2)
        self.drainVocalSilence = Array(repeating: 0, count: Self.drainChunkFrames)
        self.drainBgmSilence = Array(repeating: 0, count: Self.drainChunkFrames * 2)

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

        systemCapturer.setCallbacks(
            onAudioSamples: { [weak self] samples, frames, hostTime in
                self?.ingestSystemAudioSamples(samples, frames: frames, hostTime: hostTime)
            },
            onStateChange: { [weak self] active, errorMessage in
                self?.handleSystemBroadcastStateChange(active: active, errorMessage: errorMessage)
            }
        )

        installSessionObservers()
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
        systemCapturer.stopCapture(notify: false)
        stopMonitoring()
        if let buffer = fileBgmBuffer {
            buffer.deallocate()
            fileBgmBuffer = nil
        }
        bgmMetaStorage.deallocate()
        vocalMetaStorage.deallocate()
        micToOutStorage.deallocate()
        bgmMonitorStorage.deallocate()
        bgmCaptureStorage.deallocate()
        vocalCaptureStorage.deallocate()
        rtCtxRaw.deallocate()
    }

    // MARK: - Observers & Callbacks

    public func setRouteChangeHandler(_ handler: (@Sendable (IOSRouteHealthSnapshot) -> Void)?) {
        stateLock.withLock { routeChangeHandler = handler }
    }

    public func setInterruptionHandlers(
        onBegan: (@Sendable () -> Void)?,
        onResumed: (@Sendable () -> Void)?
    ) {
        stateLock.withLock {
            interruptionBeganHandler = onBegan
            interruptionResumedHandler = onResumed
        }
    }

    public func setSystemBroadcastStateHandler(
        _ handler: (@Sendable (Bool, String?) -> Void)?
    ) {
        stateLock.withLock { systemBroadcastStateHandler = handler }
    }

    public func presentSystemBroadcastPicker() throws(IOSAudioEngineError) {
        try systemCapturer.presentPicker()
    }

    public func stopSystemBroadcastCapture() {
        systemCapturer.stopCapture(notify: true)
        tapIngestLock.withLock {
            singee_rt_ctx_reset_tap_state(rtCtx)
        }
    }

    public func isSystemBroadcastActive() -> Bool {
        systemCapturer.isCapturing
    }

    // MARK: - Permission & Audio Session

    public func requestMicrophoneAccess() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    public func configureAudioSession(mode: IOSAccompanimentMode) throws(IOSAudioEngineError) {
        let session = AVAudioSession.sharedInstance()
        let sessionMode: AVAudioSession.Mode = (mode == .filePlayback) ? .measurement : .default
        var options: AVAudioSession.CategoryOptions = [
            .defaultToSpeaker,
            .allowBluetoothA2DP,
            .overrideMutedMicrophoneInterruption,
        ]
        if mode == .externalMixVocalOnly || mode == .replaykitBroadcast {
            options.insert(.mixWithOthers)
        }
        do {
            try session.setCategory(IOSAudioSessionDefaults.category, mode: sessionMode, options: options)
            try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
            try? session.setPrefersInterruptionOnRouteDisconnect(false)
            try? session.setPreferredSampleRate(IOSAudioSessionDefaults.sampleRateHz)
            try? session.setPreferredIOBufferDuration(IOSAudioSessionDefaults.preferredBufferDuration)
            try session.setActive(true)
        } catch {
            throw .audioSessionFailure(error.localizedDescription)
        }
    }

    // MARK: - Control Plane

    public func setMode(_ mode: IOSAccompanimentMode) throws(IOSAudioEngineError) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRecording else {
            throw .modeLockedWhileRecording
        }
        if mode == activeMode {
            return
        }
        interruptionRecoveryGeneration &+= 1
        let previousMode = activeMode
        let wasMonitoring = isMonitoring
        activeMode = mode
        if previousMode == .replaykitBroadcast && mode != .replaykitBroadcast {
            tapIngestLock.withLock {
                systemAudioAccepting = false
                singee_rt_ctx_reset_tap_state(rtCtx)
            }
            systemCapturer.stopCapture(notify: true)
        }
        if wasMonitoring {
            stopMonitoringLocked()
            try startMonitoringLocked()
        } else {
            updateSystemAudioAcceptingLocked()
        }
    }

    public func setMonitorEnabled(_ enabled: Bool) {
        // Vocal ear-return is authoritatively disabled on mobile platforms.
        _ = enabled
        stateLock.lock()
        monitorEnabledRequested = false
        singee_rt_ctx_set_monitor_enabled(rtCtx, false)
        stateLock.unlock()
    }

    public func isMonitorEnabled() -> Bool {
        false
    }

    public func setReverbEnabled(_ enabled: Bool) {
        _ = enabled
        singee_rt_ctx_set_reverb_enabled(rtCtx, false)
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
        monitorEnabledRequested = false
        singee_rt_ctx_set_emergency_muted(rtCtx, false)
        singee_rt_ctx_set_monitor_enabled(rtCtx, false)
        stateLock.unlock()
    }

    public func resetAccompanimentPosition(toSeconds seconds: Double) {
        stateLock.lock()
        defer { stateLock.unlock() }
        let safeSec = seconds.isFinite ? max(0.0, seconds) : 0.0
        let frame = UInt64((safeSec * Double(SINGEE_RT_SAMPLE_RATE)).rounded())
        fileStartFrame = min(frame, fileBgmFrameCount)
    }

    public func startMonitoring() throws(IOSAudioEngineError) {
        stateLock.lock()
        defer { stateLock.unlock() }
        try startMonitoringLocked()
    }

    public func stopMonitoring() {
        stateLock.lock()
        defer { stateLock.unlock() }
        stopMonitoringLocked()
    }

    // MARK: - Accompaniment Loading (Audio & Video)

    public func loadAccompanimentFile(url: URL) throws(IOSAudioEngineError) -> Double {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let decoded: [Float]
        if let audioSamples = try? Self.decodeAudioFileToInterleavedStereo48k(url: url), !audioSamples.isEmpty {
            decoded = audioSamples
        } else {
            let box = IOSAsyncResultBox<[Float]>()
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                do {
                    let videoAudio = try await Self.decodeVideoAudioTrackToInterleavedStereo48k(url: url)
                    box.set(.success(videoAudio))
                } catch {
                    box.set(.failure(error))
                }
                semaphore.signal()
            }
            semaphore.wait()
            switch box.get() {
            case let .success(samples) where !samples.isEmpty:
                decoded = samples
            default:
                throw .fileLoadFailed
            }
        }
        return try installDecodedAccompaniment(decoded)
    }

    public func loadAccompanimentAsset(url: URL) async throws(IOSAudioEngineError) -> Double {
        let decoded: [Float]
        do {
            decoded = try await Task.detached(priority: .userInitiated) {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                if let audioSamples = try? Self.decodeAudioFileToInterleavedStereo48k(url: url),
                   !audioSamples.isEmpty
                {
                    return audioSamples
                }
                return try await Self.decodeVideoAudioTrackToInterleavedStereo48k(url: url)
            }.value
        } catch {
            throw .fileLoadFailed
        }
        return try installDecodedAccompaniment(decoded)
    }

    /// Writes the currently loaded 48 kHz stereo accompaniment PCM to a standard Float32 WAV file
    /// (enabling offline AI stem separation even when the user imported an `.mp4`/`.mov` video).
    public func writeLoadedAccompanimentWav(to outputURL: URL) throws(IOSAudioEngineError) {
        let samplesCopy: [Float] = stateLock.withLock {
            guard let buffer = fileBgmBuffer, fileBgmFrameCount > 0 else { return [] }
            let count = Int(fileBgmFrameCount) * 2
            guard count <= buffer.count else { return [] }
            return Array(UnsafeBufferPointer(start: buffer.baseAddress, count: count))
        }
        let totalFrames = samplesCopy.count / 2
        guard totalFrames > 0 else {
            throw .fileLoadFailed
        }
        do {
            try Self.writeInterleavedStereoFloatWav(samplesCopy, to: outputURL)
        } catch {
            throw .fileLoadFailed
        }
    }

    private func installDecodedAccompaniment(_ decoded: [Float]) throws(IOSAudioEngineError) -> Double {
        let totalFrames = UInt64(decoded.count / 2)
        guard totalFrames > 0 else {
            throw .fileLoadFailed
        }

        let pinned = UnsafeMutableBufferPointer<Float>.allocate(capacity: Int(totalFrames) * 2)
        let copyCount = Int(totalFrames) * 2
        _ = pinned.initialize(fromContentsOf: decoded.prefix(copyCount))

        stateLock.lock()
        defer { stateLock.unlock() }
        if isRecording {
            pinned.deallocate()
            throw .modeLockedWhileRecording
        }

        singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
        waitForOutputCallbackQuiescence()
        singee_rt_ctx_set_file_bgm(rtCtx, pinned.baseAddress, totalFrames)

        if let previous = fileBgmBuffer {
            previous.deallocate()
        }
        fileBgmBuffer = pinned
        fileBgmFrameCount = totalFrames
        fileStartFrame = 0
        return Double(totalFrames) / Double(SINGEE_RT_SAMPLE_RATE)
    }

    // MARK: - Recording & Capture Drain

    public func startRecording(sink: any IOSPcmCaptureSink) throws(IOSAudioEngineError) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isRecording else {
            throw .invalidState
        }
        if AVAudioApplication.shared.recordPermission == .denied {
            throw .microphonePermissionDenied
        }
        if activeMode == .replaykitBroadcast && !systemCapturer.isCapturing {
            throw .systemAudioCaptureNotReady
        }
        if !isMonitoring || remoteIOUnit == nil {
            try startMonitoringLocked()
        }
        guard remoteIOUnit != nil else {
            throw .invalidState
        }
        refreshCachedSessionLatenciesLocked()

        tapIngestLock.withLock {
            singee_rt_ctx_set_recording_active(rtCtx, false)
            singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
            waitForAllCaptureCallbacksQuiescence()
            singee_rt_ctx_reset_recording_state(rtCtx)
        }

        let captureBgm = (activeMode == .filePlayback && fileBgmFrameCount > 0)
            || (activeMode == .replaykitBroadcast)
        let startFrame = min(fileStartFrame, fileBgmFrameCount)
        let timebase = IOSHostTimeTimelineAligner.currentTimebase()
        let startHostTime = mach_absolute_time()

        drainQueue.sync {
            self.activeSink = sink
            self.drainCaptureBgm = captureBgm
            self.drainHasAnyBgmChunk = false
            self.drainVocalAligner = IOSHostTimeTimelineAligner(
                anchorHostTime: startHostTime,
                timebaseNumer: timebase.numer,
                timebaseDenom: timebase.denom
            )
            self.drainBgmAligner = IOSHostTimeTimelineAligner(
                anchorHostTime: startHostTime,
                timebaseNumer: timebase.numer,
                timebaseDenom: timebase.denom
            )
            self.startDrainTimerOnDrainQueue()
        }

        if activeMode == .filePlayback && fileBgmFrameCount > 0 {
            singee_rt_ctx_set_file_playback_active(rtCtx, true, startFrame)
        }
        tapIngestLock.withLock {
            singee_rt_ctx_set_recording_active(rtCtx, true)
            isRecording = true
            systemAudioAccepting = (activeMode == .replaykitBroadcast)
        }
    }

    public func stopRecording() -> IOSRecordingStopMetrics {
        stateLock.lock()
        interruptionRecoveryGeneration &+= 1
        let wasRecording = isRecording
        let mode = activeMode
        let fallbackInputMs = cachedInputLatencyMs
        let fallbackOutputMs = cachedOutputLatencyMs
        let fallbackBufferMs = cachedIoBufferDurationMs
        isRecording = false
        tapIngestLock.withLock {
            singee_rt_ctx_set_recording_active(rtCtx, false)
            singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
            systemAudioAccepting = (activeMode == .replaykitBroadcast)
                && (isMonitoring || systemCapturer.isCapturing)
        }
        stateLock.unlock()

        var vocalResidualMs = 0.0
        var bgmResidualMs = 0.0
        var hasTimestampedVocal = false
        var hasTimestampedBgm = false
        var hasAnyBgmChunk = false

        if wasRecording {
            waitForAllCaptureCallbacksQuiescence()
            drainQueue.sync {
                self.stopDrainTimerOnDrainQueue()
                self.drainAvailableOnDrainQueue(untilEmpty: true)
                vocalResidualMs = self.drainVocalAligner.firstResidualMs
                bgmResidualMs = self.drainBgmAligner.firstResidualMs
                hasTimestampedVocal = self.drainVocalAligner.hasTimestampedChunk
                hasTimestampedBgm = self.drainBgmAligner.hasTimestampedChunk
                hasAnyBgmChunk = self.drainHasAnyBgmChunk
                self.activeSink = nil
            }
        }

        let recordedVocal = singee_rt_ctx_recorded_vocal_frames(rtCtx)
        let recordedBgm = singee_rt_ctx_recorded_bgm_frames(rtCtx)
        let hasBgm = (mode == .filePlayback || mode == .replaykitBroadcast)
            && (hasAnyBgmChunk || recordedBgm > 0)

        let session = AVAudioSession.sharedInstance()
        let liveInputMs = max(0.0, session.inputLatency * 1_000.0)
        let liveOutputMs = max(0.0, session.outputLatency * 1_000.0)
        let liveBufferMs = max(0.0, session.ioBufferDuration * 1_000.0)
        let useLiveLatency = (liveInputMs + liveOutputMs) > 0.0
        let inputLatencyMs = useLiveLatency ? liveInputMs : fallbackInputMs
        let outputLatencyMs = useLiveLatency ? liveOutputMs : fallbackOutputMs
        let ioBufferDurationMs = useLiveLatency ? liveBufferMs : fallbackBufferMs

        let streamStartDeltaMs: Double
        if hasBgm {
            if hasTimestampedVocal && hasTimestampedBgm {
                streamStartDeltaMs = vocalResidualMs - bgmResidualMs
            } else {
                let firstVocalHost = singee_rt_ctx_first_vocal_host_time(rtCtx)
                let firstBgmHost = singee_rt_ctx_first_bgm_host_time(rtCtx)
                if firstVocalHost > 0 && firstBgmHost > 0 {
                    let tb = IOSHostTimeTimelineAligner.currentTimebase()
                    streamStartDeltaMs = IOSHostTimeTimelineAligner.signedDeltaMs(
                        from: firstBgmHost,
                        to: firstVocalHost,
                        numer: tb.numer,
                        denom: tb.denom
                    )
                } else {
                    streamStartDeltaMs = 0.0
                }
            }
        } else {
            streamStartDeltaMs = 0.0
        }

        let alignmentOffsetMs: Double
        if mode == .filePlayback && hasBgm {
            let raw = streamStartDeltaMs - (inputLatencyMs + outputLatencyMs + ioBufferDurationMs)
            let clamped = raw.isFinite ? min(max(raw, -10_000.0), 10_000.0) : 0.0
            alignmentOffsetMs = clamped == 0.0 ? 0.0 : clamped
        } else if mode == .replaykitBroadcast && hasBgm {
            let raw = streamStartDeltaMs - (inputLatencyMs + outputLatencyMs + ioBufferDurationMs)
            let clamped = raw.isFinite ? min(max(raw, -10_000.0), 10_000.0) : 0.0
            alignmentOffsetMs = clamped == 0.0 ? 0.0 : clamped
        } else {
            alignmentOffsetMs = 0.0
        }

        return IOSRecordingStopMetrics(
            mode: mode,
            inputLatencyMs: inputLatencyMs,
            outputLatencyMs: outputLatencyMs,
            ioBufferDurationMs: ioBufferDurationMs,
            streamStartDeltaMs: streamStartDeltaMs,
            alignmentOffsetMs: alignmentOffsetMs,
            hasBgm: hasBgm,
            recordedVocalFrames: recordedVocal,
            recordedBgmFrames: recordedBgm
        )
    }

    // MARK: - Telemetry & Route Health

    public func telemetry() -> IOSAudioEngineTelemetry {
        var meters = SingeeRTMeterSnapshot()
        singee_rt_ctx_read_and_reset_meters(rtCtx, &meters)

        let (mode, monitoring, recording) = stateLock.withLock {
            (activeMode, isMonitoring, isRecording)
        }
        return IOSAudioEngineTelemetry(
            vocalPeak: meters.vocal_peak,
            vocalRms: meters.vocal_rms,
            bgmPeak: meters.bgm_peak,
            bgmRms: meters.bgm_rms,
            vocalClipped: meters.vocal_clipped != 0,
            feedbackTripped: false,
            vocalDroppedSamples: meters.vocal_dropped_samples,
            bgmDroppedSamples: meters.bgm_dropped_samples,
            recordedVocalFrames: meters.recorded_vocal_frames,
            recordedBgmFrames: meters.recorded_bgm_frames,
            isRecording: recording,
            isMonitoring: monitoring,
            isSystemBroadcastActive: systemCapturer.isCapturing,
            activeMode: mode
        )
    }

    public func healthSnapshot() -> IOSRouteHealthSnapshot {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute
        let inputPort = route.inputs.first
        let outputPort = route.outputs.first

        let inputName = inputPort?.portName ?? L10n.tr("audio.ios.device.built_in_mic")
        let outputName = outputPort?.portName ?? L10n.tr("audio.ios.device.speaker")
        let routeKind = Self.classifyRoute(outputPortType: outputPort?.portType)

        let sampleRateHz = session.sampleRate > 0 ? session.sampleRate : IOSAudioSessionDefaults.sampleRateHz
        let ioBufferDurationMs = max(0.0, session.ioBufferDuration * 1_000.0)
        let inputLatencyMs = max(0.0, session.inputLatency * 1_000.0)
        let outputLatencyMs = max(0.0, session.outputLatency * 1_000.0)
        let totalRtlMs = inputLatencyMs + outputLatencyMs + ioBufferDurationMs

        return IOSRouteHealthSnapshot(
            inputName: inputName,
            outputName: outputName,
            routeKind: routeKind,
            sampleRateHz: sampleRateHz,
            ioBufferDurationMs: ioBufferDurationMs,
            inputLatencyMs: inputLatencyMs,
            outputLatencyMs: outputLatencyMs,
            totalRoundTripLatencyMs: totalRtlMs,
            warningMessage: nil
        )
    }

    // MARK: - Internal RemoteIO Lifecycle (caller holds stateLock)

    private func startMonitoringLocked() throws(IOSAudioEngineError) {
        if isMonitoring && remoteIOUnit != nil {
            return
        }
        if AVAudioApplication.shared.recordPermission == .denied {
            throw .microphonePermissionDenied
        }

        try configureAudioSession(mode: activeMode)

        monitorEnabledRequested = false

        singee_rt_ctx_reset_dsp(rtCtx)
        singee_rt_ctx_reset_monitor_rings(rtCtx)
        singee_rt_ctx_set_fade_gain_target(rtCtx, 1.0)
        singee_rt_ctx_set_managed_mix_active(rtCtx, false)
        singee_rt_ctx_set_recording_active(rtCtx, false)
        singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
        singee_rt_ctx_set_monitor_enabled(rtCtx, false)
        singee_rt_ctx_set_reverb_enabled(rtCtx, false)

        do {
            let unit = try makeRemoteIOUnitLocked()
            remoteIOUnit = unit
            singee_rt_ios_set_remote_io_unit(rtCtx, unit)
            try Self.checkStatus(AudioUnitInitialize(unit))
            try Self.checkStatus(AudioOutputUnitStart(unit))
            isMonitoring = true
            refreshCachedSessionLatenciesLocked()
            updateSystemAudioAcceptingLocked()
        } catch {
            stopMonitoringLocked()
            throw error
        }
    }

    private func stopMonitoringLocked() {
        interruptionRecoveryGeneration &+= 1
        if isRecording {
            isRecording = false
            singee_rt_ctx_set_recording_active(rtCtx, false)
            singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
            waitForAllCaptureCallbacksQuiescence()
            drainQueue.sync {
                self.stopDrainTimerOnDrainQueue()
                self.drainAvailableOnDrainQueue(untilEmpty: true)
                self.activeSink = nil
            }
        } else {
            singee_rt_ctx_set_recording_active(rtCtx, false)
            singee_rt_ctx_set_file_playback_active(rtCtx, false, 0)
        }

        singee_rt_ctx_set_managed_mix_active(rtCtx, false)
        singee_rt_ctx_set_monitor_enabled(rtCtx, false)
        singee_rt_ctx_set_reverb_enabled(rtCtx, false)

        stopAndDisposeRemoteIOUnitOnlyLocked()

        isMonitoring = false
        updateSystemAudioAcceptingLocked()
    }

    private func stopAndDisposeRemoteIOUnitOnlyLocked() {
        if let unit = remoteIOUnit {
            _ = AudioOutputUnitStop(unit)
            waitForAllCallbacksQuiescence()
            singee_rt_ios_set_remote_io_unit(rtCtx, nil)
            _ = AudioUnitUninitialize(unit)
            _ = AudioComponentInstanceDispose(unit)
            remoteIOUnit = nil
        }
    }

    private func updateSystemAudioAcceptingLocked() {
        let shouldAccept = (activeMode == .replaykitBroadcast)
            && (isMonitoring || isRecording || systemCapturer.isCapturing)
        tapIngestLock.withLock {
            systemAudioAccepting = shouldAccept
        }
    }

    private func ingestSystemAudioSamples(
        _ interleavedStereo48k: [Float],
        frames: Int,
        hostTime: UInt64
    ) {
        guard frames > 0, interleavedStereo48k.count >= frames * 2 else { return }
        tapIngestLock.withLock {
            guard systemAudioAccepting else { return }
            interleavedStereo48k.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                singee_rt_process_tap_block(rtCtx, base, UInt32(frames), hostTime)
            }
        }
    }

    private func handleSystemBroadcastStateChange(active: Bool, errorMessage: String?) {
        let handler: (@Sendable (Bool, String?) -> Void)? = stateLock.withLock {
            updateSystemAudioAcceptingLocked()
            return systemBroadcastStateHandler
        }
        handler?(active, errorMessage)
    }

    private func makeRemoteIOUnitLocked() throws(IOSAudioEngineError) -> AudioUnit {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_RemoteIO,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw .remoteIOFailure(kAudioUnitErr_InvalidElement)
        }
        var instance: AudioUnit?
        try Self.checkStatus(AudioComponentInstanceNew(component, &instance))
        guard let unit = instance else {
            throw .remoteIOFailure(kAudioUnitErr_Uninitialized)
        }

        do {
            try Self.setUnitUInt32(
                unit,
                property: kAudioOutputUnitProperty_EnableIO,
                scope: kAudioUnitScope_Input,
                element: 1,
                value: 1
            )
            try Self.setUnitUInt32(
                unit,
                property: kAudioOutputUnitProperty_EnableIO,
                scope: kAudioUnitScope_Output,
                element: 0,
                value: 1
            )
            _ = try? Self.setUnitUInt32(
                unit,
                property: kAudioUnitProperty_MaximumFramesPerSlice,
                scope: kAudioUnitScope_Global,
                element: 0,
                value: Self.maxFramesPerSlice
            )

            var inputAsbd = Self.floatASBD(channels: 1)
            try Self.checkStatus(
                AudioUnitSetProperty(
                    unit,
                    kAudioUnitProperty_StreamFormat,
                    kAudioUnitScope_Output,
                    1,
                    &inputAsbd,
                    UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                )
            )

            var outputAsbd = Self.floatASBD(channels: 2)
            try Self.checkStatus(
                AudioUnitSetProperty(
                    unit,
                    kAudioUnitProperty_StreamFormat,
                    kAudioUnitScope_Input,
                    0,
                    &outputAsbd,
                    UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                )
            )

            var inputCb = AURenderCallbackStruct(
                inputProc: singee_rt_ios_input_cb,
                inputProcRefCon: UnsafeMutableRawPointer(rtCtx)
            )
            try Self.checkStatus(
                AudioUnitSetProperty(
                    unit,
                    kAudioOutputUnitProperty_SetInputCallback,
                    kAudioUnitScope_Global,
                    0,
                    &inputCb,
                    UInt32(MemoryLayout<AURenderCallbackStruct>.size)
                )
            )

            var outputCb = AURenderCallbackStruct(
                inputProc: singee_rt_ios_output_cb,
                inputProcRefCon: UnsafeMutableRawPointer(rtCtx)
            )
            try Self.checkStatus(
                AudioUnitSetProperty(
                    unit,
                    kAudioUnitProperty_SetRenderCallback,
                    kAudioUnitScope_Input,
                    0,
                    &outputCb,
                    UInt32(MemoryLayout<AURenderCallbackStruct>.size)
                )
            )

            return unit
        } catch {
            _ = AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    // MARK: - Drain Queue Helpers

    private func startDrainTimerOnDrainQueue() {
        stopDrainTimerOnDrainQueue()
        let timer = DispatchSource.makeTimerSource(queue: drainQueue)
        timer.schedule(
            deadline: .now() + .milliseconds(Self.drainIntervalMs),
            repeating: .milliseconds(Self.drainIntervalMs),
            leeway: .milliseconds(2)
        )
        timer.setEventHandler { [weak self] in
            self?.drainAvailableOnDrainQueue(untilEmpty: false)
        }
        drainTimer = timer
        timer.resume()
    }

    private func stopDrainTimerOnDrainQueue() {
        if let timer = drainTimer {
            timer.cancel()
            drainTimer = nil
        }
    }

    private func drainAvailableOnDrainQueue(untilEmpty: Bool) {
        let maxBatches = 64
        var batches = 0
        while true {
            var vocalHostTime: UInt64 = 0
            let vocalFrames = Int(
                drainVocalScratch.withUnsafeMutableBufferPointer { buf in
                    singee_rt_ctx_pop_vocal_chunk(
                        rtCtx,
                        buf.baseAddress,
                        UInt32(Self.drainChunkFrames),
                        &vocalHostTime
                    )
                }
            )
            var bgmHostTime: UInt64 = 0
            let bgmFrames: Int
            if drainCaptureBgm {
                bgmFrames = Int(
                    drainBgmScratch.withUnsafeMutableBufferPointer { buf in
                        singee_rt_ctx_pop_bgm_chunk(
                            rtCtx,
                            buf.baseAddress,
                            UInt32(Self.drainChunkFrames),
                            &bgmHostTime
                        )
                    }
                )
            } else {
                bgmFrames = 0
            }

            if vocalFrames > 0 {
                let silenceFrames = drainVocalAligner.leadingSilenceFrames(
                    hostTime: vocalHostTime,
                    frames: vocalFrames
                )
                if let sink = activeSink {
                    emitVocalSilence(frames: silenceFrames, sink: sink)
                    sink.onVocalPcm(Array(drainVocalScratch.prefix(vocalFrames)))
                }
            }
            if bgmFrames > 0 {
                drainHasAnyBgmChunk = true
                let silenceFrames = drainBgmAligner.leadingSilenceFrames(
                    hostTime: bgmHostTime,
                    frames: bgmFrames
                )
                if let sink = activeSink {
                    emitBgmSilence(frames: silenceFrames, sink: sink)
                    sink.onBgmPcm(Array(drainBgmScratch.prefix(bgmFrames * 2)))
                }
            }
            if vocalFrames == 0 && bgmFrames == 0 {
                break
            }
            batches += 1
            if !untilEmpty && batches >= maxBatches {
                break
            }
        }
    }

    private func emitVocalSilence(frames: Int, sink: any IOSPcmCaptureSink) {
        var remaining = frames
        while remaining >= drainVocalSilence.count {
            sink.onVocalPcm(drainVocalSilence)
            remaining -= drainVocalSilence.count
        }
        if remaining > 0 {
            sink.onVocalPcm(Array(drainVocalSilence.prefix(remaining)))
        }
    }

    private func emitBgmSilence(frames: Int, sink: any IOSPcmCaptureSink) {
        let blockFrames = drainBgmSilence.count / 2
        var remaining = frames
        while remaining >= blockFrames {
            sink.onBgmPcm(drainBgmSilence)
            remaining -= blockFrames
        }
        if remaining > 0 {
            sink.onBgmPcm(Array(drainBgmSilence.prefix(remaining * 2)))
        }
    }

    // MARK: - Session Notification Observers

    private func installSessionObservers() {
        let center = NotificationCenter.default

        let routeToken = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] _ in
            self?.handleRouteChange()
        }

        let inactiveToken = center.addObserver(
            forName: AVAudioSession.didBecomeInactiveNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
                as? AVAudioSession.DeactivationContext
            let isSystemDeactivation = (context?.source ?? .system) == .system
            if isSystemDeactivation {
                self?.handleInterruptionBegan()
            }
        }

        let resumeToken = center.addObserver(
            forName: AVAudioSession.resumptionRecommendationNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            let context = notification.userInfo?[AVAudioSession.resumptionContextKey]
                as? AVAudioSession.ResumptionContext
            if context?.recommendation == .shouldResume {
                self?.handleInterruptionResumed()
            }
        }

        let resetToken = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] _ in
            self?.handleMediaServicesReset()
        }

        observerTokens = [routeToken, inactiveToken, resumeToken, resetToken]
    }

    private func refreshCachedSessionLatenciesLocked() {
        let session = AVAudioSession.sharedInstance()
        let inputMs = max(0.0, session.inputLatency * 1_000.0)
        let outputMs = max(0.0, session.outputLatency * 1_000.0)
        let bufferMs = max(0.0, session.ioBufferDuration * 1_000.0)
        if inputMs > 0.0 || outputMs > 0.0 {
            cachedInputLatencyMs = inputMs
            cachedOutputLatencyMs = outputMs
            cachedIoBufferDurationMs = bufferMs
        }
    }

    private func handleRouteChange() {
        let snapshot = healthSnapshot()
        let handler: (@Sendable (IOSRouteHealthSnapshot) -> Void)? = stateLock.withLock {
            refreshCachedSessionLatenciesLocked()
            if snapshot.routeKind == .builtInSpeaker || snapshot.routeKind == .bluetooth {
                monitorEnabledRequested = false
                singee_rt_ctx_set_monitor_enabled(rtCtx, false)
            }
            return routeChangeHandler
        }
        handler?(snapshot)
    }

    private func handleInterruptionBegan() {
        enum InterruptionAction {
            case recover(UInt64)
            case notify((@Sendable () -> Void)?)
        }

        let action: InterruptionAction = stateLock.withLock {
            let isMixableCompanionMode = (activeMode == .replaykitBroadcast || activeMode == .externalMixVocalOnly)
            if isMixableCompanionMode && (isRecording || isMonitoring) {
                interruptionRecoveryGeneration &+= 1
                let gen = interruptionRecoveryGeneration
                stopAndDisposeRemoteIOUnitOnlyLocked()
                return .recover(gen)
            }

            wasMonitoringBeforeInterruption = isMonitoring && !isRecording
            if !isRecording {
                stopAndDisposeRemoteIOUnitOnlyLocked()
                isMonitoring = false
                updateSystemAudioAcceptingLocked()
            }
            return .notify(interruptionBeganHandler)
        }

        switch action {
        case let .recover(gen):
            recoveryQueue.async { [weak self] in
                self?.attemptMixableSessionRecovery(generation: gen)
            }
        case let .notify(handler):
            handler?()
        }
    }

    private func attemptMixableSessionRecovery(generation: UInt64) {
        let retryDelays: [TimeInterval] = [0.15, 0.35, 0.75]
        for delay in retryDelays {
            Thread.sleep(forTimeInterval: delay)

            enum StepOutcome {
                case stop
                case recovered((@Sendable () -> Void)?)
                case retry
            }

            let outcome: StepOutcome = stateLock.withLock {
                guard interruptionRecoveryGeneration == generation,
                      activeMode == .replaykitBroadcast || activeMode == .externalMixVocalOnly,
                      isRecording || isMonitoring
                else {
                    return .stop
                }
                if remoteIOUnit != nil {
                    return .stop
                }

                do {
                    try configureAudioSession(mode: activeMode)
                    let unit = try makeRemoteIOUnitLocked()
                    remoteIOUnit = unit
                    singee_rt_ios_set_remote_io_unit(rtCtx, unit)
                    try Self.checkStatus(AudioUnitInitialize(unit))
                    try Self.checkStatus(AudioOutputUnitStart(unit))
                    refreshCachedSessionLatenciesLocked()
                    updateSystemAudioAcceptingLocked()
                    return .recovered(interruptionResumedHandler)
                } catch {
                    stopAndDisposeRemoteIOUnitOnlyLocked()
                    return .retry
                }
            }

            switch outcome {
            case .stop:
                return
            case let .recovered(resumedHandler):
                resumedHandler?()
                return
            case .retry:
                continue
            }
        }

        let failedHandler: (@Sendable () -> Void)? = stateLock.withLock {
            guard interruptionRecoveryGeneration == generation, remoteIOUnit == nil else {
                return nil
            }
            wasMonitoringBeforeInterruption = isMonitoring && !isRecording
            if !isRecording {
                isMonitoring = false
            }
            updateSystemAudioAcceptingLocked()
            return interruptionBeganHandler
        }
        failedHandler?()
    }

    private func handleInterruptionResumed() {
        let shouldResume: Bool = stateLock.withLock {
            let resume = wasMonitoringBeforeInterruption && !isRecording && !isMonitoring
            wasMonitoringBeforeInterruption = false
            return resume
        }
        guard shouldResume else { return }
        if (try? startMonitoring()) != nil {
            let handler = stateLock.withLock { interruptionResumedHandler }
            handler?()
        }
    }

    private func handleMediaServicesReset() {
        stateLock.lock()
        wasMonitoringBeforeInterruption = false
        stopMonitoringLocked()
        stateLock.unlock()
        let snapshot = healthSnapshot()
        let handler = stateLock.withLock { routeChangeHandler }
        handler?(snapshot)
    }

    // MARK: - Quiescence & Helpers

    private func waitForOutputCallbackQuiescence() {
        for _ in 0..<500 {
            if !singee_rt_ctx_output_cb_in_flight(rtCtx) {
                return
            }
            usleep(100)
        }
    }

    private func waitForAllCaptureCallbacksQuiescence() {
        for _ in 0..<500 {
            if !singee_rt_ctx_any_capture_cb_in_flight(rtCtx) {
                return
            }
            usleep(100)
        }
    }

    private func waitForAllCallbacksQuiescence() {
        for _ in 0..<500 {
            if !singee_rt_ctx_any_capture_cb_in_flight(rtCtx)
                && !singee_rt_ctx_output_cb_in_flight(rtCtx)
            {
                return
            }
            usleep(100)
        }
    }

    private static func classifyRoute(outputPortType: AVAudioSession.Port?) -> IOSRouteKind {
        guard let portType = outputPortType else {
            return .builtInSpeaker
        }
        switch portType {
        case .headphones, .usbAudio, .headsetMic, .lineOut, .thunderbolt:
            return .wiredHeadphones
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .airPlay:
            return .bluetooth
        case .builtInSpeaker, .builtInReceiver:
            return .builtInSpeaker
        default:
            return .builtInSpeaker
        }
    }

    private static func floatASBD(channels: UInt32) -> AudioStreamBasicDescription {
        let bytesPerSample = UInt32(MemoryLayout<Float>.size)
        let bytesPerFrame = bytesPerSample * channels
        return AudioStreamBasicDescription(
            mSampleRate: IOSAudioSessionDefaults.sampleRateHz,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: bytesPerSample * 8,
            mReserved: 0
        )
    }

    private static func setUnitUInt32(
        _ unit: AudioUnit,
        property: AudioUnitPropertyID,
        scope: AudioUnitScope,
        element: AudioUnitElement,
        value: UInt32
    ) throws(IOSAudioEngineError) {
        var mutable = value
        try checkStatus(
            AudioUnitSetProperty(
                unit,
                property,
                scope,
                element,
                &mutable,
                UInt32(MemoryLayout<UInt32>.size)
            )
        )
    }

    private static func checkStatus(_ status: OSStatus) throws(IOSAudioEngineError) {
        if status != noErr {
            throw .remoteIOFailure(status)
        }
    }

    private static func decodeAudioFileToInterleavedStereo48k(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0 else {
            throw IOSAudioEngineError.fileLoadFailed
        }
        let inputFormat = file.processingFormat
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: IOSAudioSessionDefaults.sampleRateHz,
            channels: 2,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw IOSAudioEngineError.fileLoadFailed
        }

        if inputFormat.channelCount == 1 {
            converter.channelMap = [0, 0]
        }

        let chunkFrames: AVAudioFrameCount = 4096
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: chunkFrames) else {
            throw IOSAudioEngineError.fileLoadFailed
        }
        let reader = try IOSFileConverterReader(file: file, frameCapacity: chunkFrames)

        let estimatedFrames = Int(
            (Double(file.length) * (IOSAudioSessionDefaults.sampleRateHz / max(inputFormat.sampleRate, 1.0))).rounded(.up)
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
                throw IOSAudioEngineError.fileLoadFailed
            }
        }
        return result
    }

    private static func decodeVideoAudioTrackToInterleavedStereo48k(url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else {
            throw IOSAudioEngineError.fileLoadFailed
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: IOSAudioSessionDefaults.sampleRateHz,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        guard reader.canAdd(trackOutput) else {
            throw IOSAudioEngineError.fileLoadFailed
        }

        let provider = reader.outputProvider(for: trackOutput)
        try reader.start()

        var samples: [Float] = []
        while let readyBuffer = try await provider.next() {
            let chunk: [Float] = readyBuffer.withUnsafeSampleBuffer { sampleBuffer in
                guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                    return []
                }
                let byteCount = CMBlockBufferGetDataLength(blockBuffer)
                let floatCount = byteCount / MemoryLayout<Float>.size
                guard floatCount > 0 else { return [] }
                var out = [Float](repeating: 0, count: floatCount)
                let copyStatus: OSStatus = out.withUnsafeMutableBytes { raw in
                    guard let base = raw.baseAddress else { return -1 }
                    return CMBlockBufferCopyDataBytes(
                        blockBuffer,
                        atOffset: 0,
                        dataLength: floatCount * MemoryLayout<Float>.size,
                        destination: base
                    )
                }
                return copyStatus == kCMBlockBufferNoErr ? out : []
            }
            if !chunk.isEmpty {
                samples.append(contentsOf: chunk)
            }
        }

        if samples.count % 2 != 0 {
            samples.removeLast()
        }
        guard !samples.isEmpty else {
            throw IOSAudioEngineError.fileLoadFailed
        }
        return samples
    }

    private static func writeInterleavedStereoFloatWav(
        _ samples: [Float],
        to outputURL: URL
    ) throws {
        let totalFrames = samples.count / 2
        guard totalFrames > 0 else {
            throw IOSAudioEngineError.fileLoadFailed
        }
        let fm = FileManager.default
        let destDir = outputURL.deletingLastPathComponent()
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let tmpURL = destDir.appendingPathComponent(".\(outputURL.lastPathComponent).\(UUID().uuidString).tmp")
        var committed = false
        defer {
            if !committed {
                try? fm.removeItem(at: tmpURL)
            }
        }

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: IOSAudioSessionDefaults.sampleRateHz,
            channels: 2,
            interleaved: true
        ) else {
            throw IOSAudioEngineError.fileLoadFailed
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: IOSAudioSessionDefaults.sampleRateHz,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        do {
            let file = try AVAudioFile(
                forWriting: tmpURL,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: true
            )
            let chunkFrames = 16_384
            guard let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(chunkFrames)
            ) else {
                throw IOSAudioEngineError.fileLoadFailed
            }
            var frameOffset = 0
            while frameOffset < totalFrames {
                let count = min(chunkFrames, totalFrames - frameOffset)
                pcmBuffer.frameLength = AVAudioFrameCount(count)
                let abl = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
                guard let mData = abl.first?.mData else {
                    throw IOSAudioEngineError.fileLoadFailed
                }
                let dst = mData.assumingMemoryBound(to: Float.self)
                samples.withUnsafeBufferPointer { src in
                    guard let base = src.baseAddress else { return }
                    dst.update(from: base.advanced(by: frameOffset * 2), count: count * 2)
                }
                try file.write(from: pcmBuffer)
                frameOffset += count
            }
            file.close()
        }

        let fd = Darwin.open(tmpURL.path, O_RDONLY)
        if fd >= 0 {
            _ = Darwin.fsync(fd)
            _ = Darwin.close(fd)
        }
        if fm.fileExists(atPath: outputURL.path) {
            _ = try fm.replaceItemAt(outputURL, withItemAt: tmpURL)
        } else {
            try fm.moveItem(at: tmpURL, to: outputURL)
        }
        committed = true
    }
}
#endif
