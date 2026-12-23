// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import CoreAudio
import CoreMedia
import Darwin
import Dispatch
import Foundation
import SingeeRT

#if canImport(ScreenCaptureKit)
import ScreenCaptureKit

/// In-process iOS 27 `ScreenCaptureKit` system audio capturer (`SCContentSharingPicker` +
/// `SCStream` `.audio` output) delivering 48 kHz interleaved stereo Float32 accompaniment frames
/// with host-time timestamps to `IOSAudioEngine`.
///
/// Replaces legacy deprecated `RPBroadcastSampleHandler` / `RPSystemBroadcastPickerView` on iOS 27,
/// avoiding App Group setup and the 50 MB broadcast extension memory ceiling.
internal final class IOSSystemAudioCapturer: NSObject,
    SCContentSharingPickerObserver,
    SCStreamOutput,
    SCStreamDelegate,
    @unchecked Sendable
{
    private let lock = NSLock()
    private let sampleQueue = DispatchQueue(label: "dev.singee.ios.sck-audio", qos: .userInteractive)
    private let screenDrainQueue = DispatchQueue(label: "dev.singee.ios.sck-screen-noop", qos: .utility)
    private var stream: SCStream?
    private var streamGeneration: UInt64 = 0
    private var observerRegistered = false
    private var capturing = false

    private var onAudioSamples: (@Sendable ([Float], Int, UInt64) -> Void)?
    private var onStateChange: (@Sendable (Bool, String?) -> Void)?

    var isCapturing: Bool {
        lock.withLock { capturing }
    }

    func setCallbacks(
        onAudioSamples: (@Sendable ([Float], Int, UInt64) -> Void)?,
        onStateChange: (@Sendable (Bool, String?) -> Void)?
    ) {
        lock.withLock {
            self.onAudioSamples = onAudioSamples
            self.onStateChange = onStateChange
        }
    }

    /// Presents the iOS 27 `SCContentSharingPicker` to authorize internal system audio capture.
    func presentPicker() throws(IOSAudioEngineError) {
        let picker = SCContentSharingPicker.shared
        guard picker.isAvailable else {
            throw .systemAudioCaptureFailed("当前设备或系统策略不支持系统内录捕获。")
        }

        let shouldRegister = lock.withLock { () -> Bool in
            if observerRegistered { return false }
            observerRegistered = true
            return true
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let sharedPicker = SCContentSharingPicker.shared
            var config = SCContentSharingPickerConfiguration()
            config.showsMicrophoneControl = false
            config.showsCameraControl = false
            sharedPicker.defaultConfiguration = config
            sharedPicker.isActive = true
            if shouldRegister {
                sharedPicker.add(self)
            }
            sharedPicker.present()
        }
    }

    /// Stops any active `SCStream` and deactivates the sharing picker.
    func stopCapture(notify: Bool = true) {
        let (previousStream, wasCapturing, stateCallback): (
            SCStream?,
            Bool,
            (@Sendable (Bool, String?) -> Void)?
        ) = lock.withLock {
            let s = stream
            stream = nil
            let was = capturing
            capturing = false
            return (s, was, onStateChange)
        }

        if let previousStream {
            try? previousStream.removeStreamOutput(self, type: .audio)
            try? previousStream.removeStreamOutput(self, type: .screen)
            previousStream.stopCapture { _ in }
        }

        DispatchQueue.main.async {
            SCContentSharingPicker.shared.isActive = false
        }

        if notify && wasCapturing {
            stateCallback?(false, nil)
        }
    }

    deinit {
        let currentStream = lock.withLock { () -> SCStream? in
            let s = stream
            stream = nil
            capturing = false
            return s
        }
        if let currentStream {
            currentStream.stopCapture { _ in }
        }
    }

    // MARK: - SCContentSharingPickerObserver

    func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        startStream(with: filter)
    }

    func contentSharingPicker(
        _ picker: SCContentSharingPicker,
        didCancelFor stream: SCStream?
    ) {
        let (active, callback) = lock.withLock { (capturing, onStateChange) }
        callback?(active, nil)
    }

    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        let callback = lock.withLock { () -> (@Sendable (Bool, String?) -> Void)? in
            capturing = false
            return onStateChange
        }
        callback?(false, error.localizedDescription)
    }

    // MARK: - SCStream Lifecycle

    private func startStream(with filter: SCContentFilter) {
        let previous = lock.withLock { () -> SCStream? in
            let old = stream
            stream = nil
            capturing = false
            return old
        }
        if let previous {
            try? previous.removeStreamOutput(self, type: .audio)
            try? previous.removeStreamOutput(self, type: .screen)
            previous.stopCapture { _ in }
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.sampleRate = Int(SINGEE_RT_SAMPLE_RATE)
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        config.width = 64
        config.height = 64

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
            // Register a lightweight no-op screen handler on a separate low-priority queue so
            // iOS 27 display streams stay healthy without contending with audio sample delivery.
            try? newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: screenDrainQueue)
        } catch {
            let callback = lock.withLock { onStateChange }
            callback?(false, error.localizedDescription)
            return
        }

        let gen: UInt64 = lock.withLock {
            streamGeneration &+= 1
            stream = newStream
            return streamGeneration
        }

        newStream.startCapture { [weak self] error in
            guard let self else { return }
            if let error {
                let callback = self.lock.withLock { () -> (@Sendable (Bool, String?) -> Void)? in
                    if self.streamGeneration == gen {
                        self.stream = nil
                        self.capturing = false
                    }
                    return self.onStateChange
                }
                callback?(false, error.localizedDescription)
                return
            }
            let callback = self.lock.withLock { () -> (@Sendable (Bool, String?) -> Void)? in
                guard self.streamGeneration == gen, self.stream != nil else { return nil }
                self.capturing = true
                return self.onStateChange
            }
            callback?(true, nil)
        }
    }

    // MARK: - SCStreamOutput & SCStreamDelegate

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio else { return }
        guard let extracted = Self.extractInterleavedStereo48k(
            from: sampleBuffer,
            streamClock: stream.synchronizationClock
        ) else {
            return
        }
        let callback = lock.withLock { onAudioSamples }
        callback?(extracted.samples, extracted.frames, extracted.hostTime)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let callback = lock.withLock { () -> (@Sendable (Bool, String?) -> Void)? in
            guard self.stream === stream else { return nil }
            self.stream = nil
            self.capturing = false
            return self.onStateChange
        }
        let nsError = error as NSError
        let isUserStopped = nsError.domain == SCStreamErrorDomain
            && nsError.code == SCStreamError.userStopped.rawValue
        callback?(false, isUserStopped ? nil : error.localizedDescription)
    }
}
#else
/// Simulator fallback when `ScreenCaptureKit` is not present in `iPhoneSimulator.sdk`.
internal final class IOSSystemAudioCapturer: @unchecked Sendable {
    var isCapturing: Bool { false }

    func setCallbacks(
        onAudioSamples: (@Sendable ([Float], Int, UInt64) -> Void)?,
        onStateChange: (@Sendable (Bool, String?) -> Void)?
    ) {
        _ = onAudioSamples
        _ = onStateChange
    }

    func presentPicker() throws(IOSAudioEngineError) {
        throw .systemAudioCaptureFailed("iOS 模拟器不支持系统内录捕获，请在真机上使用。")
    }

    func stopCapture(notify: Bool = true) {
        _ = notify
    }
}
#endif

extension IOSSystemAudioCapturer {
    private static let pcmTargetSampleRateHz: Double = Double(SINGEE_RT_SAMPLE_RATE)

    // MARK: - CMSampleBuffer Audio Extraction (48 kHz Interleaved Stereo Float32)

    internal static func extractInterleavedStereo48k(
        from sampleBuffer: CMSampleBuffer,
        streamClock: CMClock?
    ) -> (samples: [Float], frames: Int, hostTime: UInt64)? {
        guard CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer)
        else {
            return nil
        }

        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0 else { return nil }

        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)
        else {
            return nil
        }
        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mChannelsPerFrame > 0,
              asbd.mSampleRate > 0
        else {
            return nil
        }

        var bufferListSizeNeeded = 0
        let probeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard (probeStatus == noErr || probeStatus == kCMSampleBufferError_BufferHasNoSampleSizes),
              bufferListSizeNeeded >= MemoryLayout<AudioBufferList>.size
        else {
            return nil
        }

        let rawStorage = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawStorage.deallocate() }
        let ablPtr = rawStorage.assumingMemoryBound(to: AudioBufferList.self)
        var retainedBlock: CMBlockBuffer?

        let copyStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &retainedBlock
        )
        guard copyStatus == noErr else { return nil }

        let extractedStereo: [Float] = withExtendedLifetime(retainedBlock) {
            let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
            return decodeAudioBuffersToInterleavedStereo(
                buffers: buffers,
                asbd: asbd,
                frameCount: numSamples
            )
        }
        let sourceFrames = extractedStereo.count / 2
        guard sourceFrames > 0 else { return nil }

        let finalStereo: [Float]
        if abs(asbd.mSampleRate - pcmTargetSampleRateHz) > 1.0 {
            finalStereo = resampleInterleavedStereo(
                extractedStereo,
                fromRate: asbd.mSampleRate,
                toRate: pcmTargetSampleRateHz
            )
        } else {
            finalStereo = extractedStereo
        }
        let finalFrames = finalStereo.count / 2
        guard finalFrames > 0 else { return nil }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let hostTime = hostTicks(from: pts, streamClock: streamClock)
        return (finalStereo, finalFrames, hostTime)
    }

    private static func hostTicks(from pts: CMTime, streamClock: CMClock?) -> UInt64 {
        let nowTicks = mach_absolute_time()
        guard pts.isValid, pts.isNumeric else { return nowTicks }

        let hostClock = CMClockGetHostTimeClock()
        let nowClock = CMClockGetTime(hostClock)
        let hostPts: CMTime = if let streamClock {
            CMSyncConvertTime(pts, from: streamClock, to: hostClock)
        } else {
            pts
        }
        let deltaSec = CMTimeGetSeconds(CMTimeSubtract(hostPts, nowClock))
        guard deltaSec.isFinite, abs(deltaSec) < 30.0 else {
            return nowTicks
        }

        let tb = IOSHostTimeTimelineAligner.currentTimebase()
        let deltaTicksDouble = (deltaSec * 1_000_000_000.0 * Double(tb.denom)) / Double(tb.numer)
        guard deltaTicksDouble.isFinite else { return nowTicks }
        let deltaTicks = Int64(deltaTicksDouble.rounded())
        if deltaTicks >= 0 {
            return nowTicks &+ UInt64(deltaTicks)
        }
        let absDelta = UInt64(deltaTicks == Int64.min ? Int64.max : -deltaTicks)
        return nowTicks > absDelta ? (nowTicks - absDelta) : 1
    }

    private static func decodeAudioBuffersToInterleavedStereo(
        buffers: UnsafeMutableAudioBufferListPointer,
        asbd: AudioStreamBasicDescription,
        frameCount: Int
    ) -> [Float] {
        guard frameCount > 0, !buffers.isEmpty else { return [] }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let isBigEndian = (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0
        let bits = asbd.mBitsPerChannel
        let channels = Int(asbd.mChannelsPerFrame)

        if isFloat && bits == 32 {
            var out = [Float](repeating: 0, count: frameCount * 2)
            if isNonInterleaved {
                guard let leftData = buffers[0].mData else { return [] }
                let leftAvail = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                let rightData = buffers.count > 1 ? buffers[1].mData : leftData
                let rightAvail = buffers.count > 1
                    ? Int(buffers[1].mDataByteSize) / MemoryLayout<Float>.size
                    : leftAvail
                let n = min(frameCount, min(leftAvail, rightAvail))
                guard n > 0, let rightPtrRaw = rightData else { return [] }
                let lPtr = leftData.assumingMemoryBound(to: Float.self)
                let rPtr = rightPtrRaw.assumingMemoryBound(to: Float.self)
                for i in 0..<n {
                    let l = isBigEndian ? Float(bitPattern: lPtr[i].bitPattern.byteSwapped) : lPtr[i]
                    let r = isBigEndian ? Float(bitPattern: rPtr[i].bitPattern.byteSwapped) : rPtr[i]
                    out[i * 2] = l.isFinite ? l : 0
                    out[i * 2 + 1] = r.isFinite ? r : 0
                }
                return n == frameCount ? out : Array(out.prefix(n * 2))
            } else {
                guard let data = buffers[0].mData else { return [] }
                let totalFloats = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                let n = min(frameCount, totalFloats / max(channels, 1))
                guard n > 0 else { return [] }
                let ptr = data.assumingMemoryBound(to: Float.self)
                if channels == 1 {
                    for i in 0..<n {
                        let v = isBigEndian ? Float(bitPattern: ptr[i].bitPattern.byteSwapped) : ptr[i]
                        let safe = v.isFinite ? v : 0
                        out[i * 2] = safe
                        out[i * 2 + 1] = safe
                    }
                } else {
                    for i in 0..<n {
                        let base = i * channels
                        let l = isBigEndian ? Float(bitPattern: ptr[base].bitPattern.byteSwapped) : ptr[base]
                        let r = isBigEndian ? Float(bitPattern: ptr[base + 1].bitPattern.byteSwapped) : ptr[base + 1]
                        out[i * 2] = l.isFinite ? l : 0
                        out[i * 2 + 1] = r.isFinite ? r : 0
                    }
                }
                return n == frameCount ? out : Array(out.prefix(n * 2))
            }
        }

        if !isFloat && bits == 16 {
            let scale: Float = 1.0 / 32_768.0
            var out = [Float](repeating: 0, count: frameCount * 2)
            if isNonInterleaved {
                guard let leftData = buffers[0].mData else { return [] }
                let leftAvail = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
                let rightData = buffers.count > 1 ? buffers[1].mData : leftData
                let rightAvail = buffers.count > 1
                    ? Int(buffers[1].mDataByteSize) / MemoryLayout<Int16>.size
                    : leftAvail
                let n = min(frameCount, min(leftAvail, rightAvail))
                guard n > 0, let rightPtrRaw = rightData else { return [] }
                let lPtr = leftData.assumingMemoryBound(to: Int16.self)
                let rPtr = rightPtrRaw.assumingMemoryBound(to: Int16.self)
                for i in 0..<n {
                    let l = isBigEndian ? Int16(bigEndian: lPtr[i]) : Int16(littleEndian: lPtr[i])
                    let r = isBigEndian ? Int16(bigEndian: rPtr[i]) : Int16(littleEndian: rPtr[i])
                    out[i * 2] = Float(l) * scale
                    out[i * 2 + 1] = Float(r) * scale
                }
                return n == frameCount ? out : Array(out.prefix(n * 2))
            } else {
                guard let data = buffers[0].mData else { return [] }
                let totalSamples = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
                let n = min(frameCount, totalSamples / max(channels, 1))
                guard n > 0 else { return [] }
                let ptr = data.assumingMemoryBound(to: Int16.self)
                if channels == 1 {
                    for i in 0..<n {
                        let s = isBigEndian ? Int16(bigEndian: ptr[i]) : Int16(littleEndian: ptr[i])
                        let v = Float(s) * scale
                        out[i * 2] = v
                        out[i * 2 + 1] = v
                    }
                } else {
                    for i in 0..<n {
                        let base = i * channels
                        let l = isBigEndian ? Int16(bigEndian: ptr[base]) : Int16(littleEndian: ptr[base])
                        let r = isBigEndian ? Int16(bigEndian: ptr[base + 1]) : Int16(littleEndian: ptr[base + 1])
                        out[i * 2] = Float(l) * scale
                        out[i * 2 + 1] = Float(r) * scale
                    }
                }
                return n == frameCount ? out : Array(out.prefix(n * 2))
            }
        }

        return []
    }

    private static func resampleInterleavedStereo(
        _ input: [Float],
        fromRate: Double,
        toRate: Double
    ) -> [Float] {
        let inFrames = input.count / 2
        guard inFrames > 1, fromRate > 0, toRate > 0 else { return input }
        let ratio = toRate / fromRate
        let outFrames = max(1, Int((Double(inFrames) * ratio).rounded()))
        var out = [Float](repeating: 0, count: outFrames * 2)
        let step = fromRate / toRate
        for i in 0..<outFrames {
            let pos = Double(i) * step
            let idx = min(Int(pos), inFrames - 1)
            let nextIdx = min(idx + 1, inFrames - 1)
            let frac = Float(pos - Double(idx))
            let l0 = input[idx * 2]
            let r0 = input[idx * 2 + 1]
            let l1 = input[nextIdx * 2]
            let r1 = input[nextIdx * 2 + 1]
            out[i * 2] = l0 + (l1 - l0) * frac
            out[i * 2 + 1] = r0 + (r1 - r0) * frac
        }
        return out
    }
}
#endif
