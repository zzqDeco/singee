// SPDX-License-Identifier: Apache-2.0

import AVFAudio
import Darwin
import Dispatch
import Foundation

internal enum OfflineAudioIOError: Error, Sendable, Equatable {
    case invalidAudio(String)
    case ioFailure(String)
}

internal struct LoadedStereoAudio: Sendable {
    internal let left: [Float]
    internal let right: [Float]
    internal let sourceSampleRateHz: Double
    internal let sourceFrameCount: Int
}

internal struct LoadedMonoAudio: Sendable {
    internal let samples: [Float]
    internal let sourceSampleRateHz: Double
    internal let sourceFrameCount: Int
}

/// Shared deterministic IEEE-754 float32 WAV writer (standard 44-byte header, format tag 3,
/// matching `singee-project::WavFloatReader`) with sibling `.tmp` + `fsync` + atomic replace.
internal enum WavFloat32Writer: Sendable {
    private static let waveFormatIEEEFloat: UInt16 = 3
    private static let bitsPerSample: UInt16 = 32
    private static let bytesPerSample: UInt64 = 4
    private static let riffHeaderOverhead: UInt64 = 36
    private static let maxDataBytes: UInt64 = UInt64(UInt32.max) - riffHeaderOverhead
    private static let chunkFrames: Int = 65_536

    internal static func writeMono(
        _ samples: [Float],
        sampleRateHz: Int,
        to outputURL: URL
    ) throws {
        try write(
            channels: 1,
            frameCount: samples.count,
            sampleRateHz: sampleRateHz,
            to: outputURL
        ) { startFrame, count, dest in
            samples.withUnsafeBufferPointer { src in
                guard let srcBase = src.baseAddress else { return }
                for i in 0..<count {
                    let s = srcBase[startFrame + i]
                    let clean: Float = s.isFinite ? s : 0.0
                    let bits = clean.bitPattern.littleEndian
                    let off = i * 4
                    dest[off] = UInt8(truncatingIfNeeded: bits)
                    dest[off + 1] = UInt8(truncatingIfNeeded: bits >> 8)
                    dest[off + 2] = UInt8(truncatingIfNeeded: bits >> 16)
                    dest[off + 3] = UInt8(truncatingIfNeeded: bits >> 24)
                }
            }
        }
    }

    internal static func writeStereo(
        left: [Float],
        right: [Float],
        sampleRateHz: Int,
        to outputURL: URL
    ) throws {
        guard left.count == right.count else {
            throw OfflineAudioIOError.invalidAudio("Stereo channel lengths do not match.")
        }
        try write(
            channels: 2,
            frameCount: left.count,
            sampleRateHz: sampleRateHz,
            to: outputURL
        ) { startFrame, count, dest in
            left.withUnsafeBufferPointer { lBuf in
                right.withUnsafeBufferPointer { rBuf in
                    guard let lBase = lBuf.baseAddress, let rBase = rBuf.baseAddress else { return }
                    for i in 0..<count {
                        let l = lBase[startFrame + i]
                        let r = rBase[startFrame + i]
                        let lBits = (l.isFinite ? l : Float(0.0)).bitPattern.littleEndian
                        let rBits = (r.isFinite ? r : Float(0.0)).bitPattern.littleEndian
                        let off = i * 8
                        dest[off] = UInt8(truncatingIfNeeded: lBits)
                        dest[off + 1] = UInt8(truncatingIfNeeded: lBits >> 8)
                        dest[off + 2] = UInt8(truncatingIfNeeded: lBits >> 16)
                        dest[off + 3] = UInt8(truncatingIfNeeded: lBits >> 24)
                        dest[off + 4] = UInt8(truncatingIfNeeded: rBits)
                        dest[off + 5] = UInt8(truncatingIfNeeded: rBits >> 8)
                        dest[off + 6] = UInt8(truncatingIfNeeded: rBits >> 16)
                        dest[off + 7] = UInt8(truncatingIfNeeded: rBits >> 24)
                    }
                }
            }
        }
    }

    private static func write(
        channels: UInt16,
        frameCount: Int,
        sampleRateHz: Int,
        to outputURL: URL,
        encodeChunk: (Int, Int, UnsafeMutablePointer<UInt8>) -> Void
    ) throws {
        guard (channels == 1 || channels == 2), sampleRateHz > 0, sampleRateHz <= Int(UInt32.max), frameCount >= 0 else {
            throw OfflineAudioIOError.invalidAudio("Unsupported WAV parameters.")
        }
        let blockAlign = channels * UInt16(bytesPerSample)
        let sr = UInt32(sampleRateHz)
        let (byteRate, rateOverflow) = sr.multipliedReportingOverflow(by: UInt32(blockAlign))
        guard !rateOverflow else {
            throw OfflineAudioIOError.invalidAudio("WAV byte rate overflow.")
        }
        let (dataBytesU64, dataOverflow) = UInt64(frameCount).multipliedReportingOverflow(by: UInt64(blockAlign))
        guard !dataOverflow, dataBytesU64 <= maxDataBytes else {
            throw OfflineAudioIOError.ioFailure("WAV exceeds 32-bit RIFF size limit.")
        }
        let dataBytes = UInt32(dataBytesU64)
        let riffSize = dataBytes + UInt32(riffHeaderOverhead)

        var header = [UInt8](repeating: 0, count: 44)
        func putASCII(_ offset: Int, _ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) {
            header[offset] = a
            header[offset + 1] = b
            header[offset + 2] = c
            header[offset + 3] = d
        }
        func putU16(_ offset: Int, _ value: UInt16) {
            let le = value.littleEndian
            header[offset] = UInt8(truncatingIfNeeded: le)
            header[offset + 1] = UInt8(truncatingIfNeeded: le >> 8)
        }
        func putU32(_ offset: Int, _ value: UInt32) {
            let le = value.littleEndian
            header[offset] = UInt8(truncatingIfNeeded: le)
            header[offset + 1] = UInt8(truncatingIfNeeded: le >> 8)
            header[offset + 2] = UInt8(truncatingIfNeeded: le >> 16)
            header[offset + 3] = UInt8(truncatingIfNeeded: le >> 24)
        }

        putASCII(0, 0x52, 0x49, 0x46, 0x46) // "RIFF"
        putU32(4, riffSize)
        putASCII(8, 0x57, 0x41, 0x56, 0x45) // "WAVE"
        putASCII(12, 0x66, 0x6D, 0x74, 0x20) // "fmt "
        putU32(16, 16)
        putU16(20, waveFormatIEEEFloat)
        putU16(22, channels)
        putU32(24, sr)
        putU32(28, byteRate)
        putU16(32, blockAlign)
        putU16(34, bitsPerSample)
        putASCII(36, 0x64, 0x61, 0x74, 0x61) // "data"
        putU32(40, dataBytes)

        let fm = FileManager.default
        let destDir = outputURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        } catch {
            throw OfflineAudioIOError.ioFailure("Failed to create output directory.")
        }

        let tmpURL = destDir.appendingPathComponent(
            ".\(outputURL.lastPathComponent).\(UUID().uuidString).tmp"
        )
        var committed = false
        defer {
            if !committed {
                try? fm.removeItem(at: tmpURL)
            }
        }

        let fd = Darwin.open(tmpURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else {
            throw OfflineAudioIOError.ioFailure("Failed to create temporary WAV file.")
        }

        var fdClosed = false
        defer {
            if !fdClosed {
                _ = Darwin.close(fd)
            }
        }

        try header.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            try writeAll(fd: fd, pointer: base, count: raw.count)
        }

        let maxBytes = min(frameCount, chunkFrames) * Int(blockAlign)
        var scratch = [UInt8](repeating: 0, count: max(1, maxBytes))
        var offset = 0
        while offset < frameCount {
            let count = min(chunkFrames, frameCount - offset)
            let byteCount = count * Int(blockAlign)
            try scratch.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                encodeChunk(offset, count, base)
                try writeAll(fd: fd, pointer: base, count: byteCount)
            }
            offset += count
        }

        guard Darwin.fsync(fd) == 0 else {
            throw OfflineAudioIOError.ioFailure("Failed to fsync temporary WAV file.")
        }
        let closeResult = Darwin.close(fd)
        fdClosed = true
        guard closeResult == 0 else {
            throw OfflineAudioIOError.ioFailure("Failed to close temporary WAV file.")
        }

        do {
            if fm.fileExists(atPath: outputURL.path) {
                _ = try fm.replaceItemAt(outputURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: outputURL)
            }
            committed = true
        } catch {
            throw OfflineAudioIOError.ioFailure("Failed to commit WAV file.")
        }
    }

    private static func writeAll(fd: Int32, pointer: UnsafeRawPointer, count: Int) throws {
        var written = 0
        while written < count {
            let n = Darwin.write(fd, pointer.advanced(by: written), count - written)
            if n < 0 {
                if errno == EINTR { continue }
                throw OfflineAudioIOError.ioFailure("Failed to write WAV data.")
            }
            written += n
        }
    }
}

/// Offline audio reader and zero-shift polyphase resampler built on `AVFAudio`.
internal enum OfflineAudioIO: Sendable {
    private static let readChunkFrames: AVAudioFrameCount = 65_536

    internal static func targetFrameCount(
        sourceFrames: Int,
        sourceSampleRateHz: Double,
        outputSampleRateHz: Int
    ) -> Int {
        guard sourceFrames > 0, sourceSampleRateHz > 0, outputSampleRateHz > 0 else {
            return 0
        }
        if abs(sourceSampleRateHz - Double(outputSampleRateHz)) < 1e-3 {
            return sourceFrames
        }
        return max(1, Int((Double(sourceFrames) * Double(outputSampleRateHz) / sourceSampleRateHz).rounded()))
    }

    internal static func readStereoNative(from url: URL) throws -> LoadedStereoAudio {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw OfflineAudioIOError.invalidAudio("Failed to open audio file.")
        }
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let sampleRate = format.sampleRate
        guard channels >= 1, sampleRate > 0 else {
            throw OfflineAudioIOError.invalidAudio("Audio file has invalid channel count or sample rate.")
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: readChunkFrames) else {
            throw OfflineAudioIOError.ioFailure("Failed to allocate PCM read buffer.")
        }

        let estimatedFrames = max(0, Int(file.length))
        var left: [Float] = []
        var right: [Float] = []
        left.reserveCapacity(estimatedFrames)
        right.reserveCapacity(estimatedFrames)

        let totalFrames = file.length
        while totalFrames <= 0 || file.framePosition < totalFrames {
            let toRead: AVAudioFrameCount = totalFrames > 0
                ? AVAudioFrameCount(min(Int64(readChunkFrames), totalFrames - file.framePosition))
                : readChunkFrames
            if toRead == 0 {
                break
            }
            do {
                try file.read(into: buffer, frameCount: toRead)
            } catch {
                if totalFrames == 0 {
                    break
                }
                throw OfflineAudioIOError.invalidAudio("Failed to decode audio file.")
            }
            let count = Int(buffer.frameLength)
            if count == 0 {
                break
            }
            guard let floatData = buffer.floatChannelData else {
                throw OfflineAudioIOError.invalidAudio("Audio buffer does not contain float32 PCM.")
            }
            let ch0 = floatData[0]
            if channels == 1 {
                for i in 0..<count {
                    let s = ch0[i]
                    let clean: Float = s.isFinite ? s : 0.0
                    left.append(clean)
                    right.append(clean)
                }
            } else {
                let ch1 = floatData[1]
                for i in 0..<count {
                    let l = ch0[i]
                    let r = ch1[i]
                    left.append(l.isFinite ? l : 0.0)
                    right.append(r.isFinite ? r : 0.0)
                }
            }
        }

        return LoadedStereoAudio(
            left: left,
            right: right,
            sourceSampleRateHz: sampleRate,
            sourceFrameCount: left.count
        )
    }

    internal static func readMonoNative(from url: URL) throws -> LoadedMonoAudio {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw OfflineAudioIOError.invalidAudio("Failed to open audio file.")
        }
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let sampleRate = format.sampleRate
        guard channels >= 1, sampleRate > 0 else {
            throw OfflineAudioIOError.invalidAudio("Audio file has invalid channel count or sample rate.")
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: readChunkFrames) else {
            throw OfflineAudioIOError.ioFailure("Failed to allocate PCM read buffer.")
        }

        let estimatedFrames = max(0, Int(file.length))
        var mono: [Float] = []
        mono.reserveCapacity(estimatedFrames)
        let invChannels = 1.0 / Float(channels)

        let totalFrames = file.length
        while totalFrames <= 0 || file.framePosition < totalFrames {
            let toRead: AVAudioFrameCount = totalFrames > 0
                ? AVAudioFrameCount(min(Int64(readChunkFrames), totalFrames - file.framePosition))
                : readChunkFrames
            if toRead == 0 {
                break
            }
            do {
                try file.read(into: buffer, frameCount: toRead)
            } catch {
                if totalFrames == 0 {
                    break
                }
                throw OfflineAudioIOError.invalidAudio("Failed to decode audio file.")
            }
            let count = Int(buffer.frameLength)
            if count == 0 {
                break
            }
            guard let floatData = buffer.floatChannelData else {
                throw OfflineAudioIOError.invalidAudio("Audio buffer does not contain float32 PCM.")
            }
            if channels == 1 {
                let ch0 = floatData[0]
                for i in 0..<count {
                    let s = ch0[i]
                    mono.append(s.isFinite ? s : 0.0)
                }
            } else {
                for i in 0..<count {
                    var sum: Float = 0.0
                    for ch in 0..<channels {
                        let s = floatData[ch][i]
                        if s.isFinite {
                            sum += s
                        }
                    }
                    mono.append(sum * invChannels)
                }
            }
        }

        return LoadedMonoAudio(
            samples: mono,
            sourceSampleRateHz: sampleRate,
            sourceFrameCount: mono.count
        )
    }

    internal static func readStereo(
        from url: URL,
        targetSampleRateHz: Int
    ) throws -> LoadedStereoAudio {
        let native = try readStereoNative(from: url)
        guard abs(native.sourceSampleRateHz - Double(targetSampleRateHz)) >= 1e-3 else {
            return native
        }
        let targetFrames = targetFrameCount(
            sourceFrames: native.sourceFrameCount,
            sourceSampleRateHz: native.sourceSampleRateHz,
            outputSampleRateHz: targetSampleRateHz
        )
        let (left, right) = try resampleStereo(
            left: native.left,
            right: native.right,
            fromRate: native.sourceSampleRateHz,
            toRate: Double(targetSampleRateHz),
            targetFrames: targetFrames
        )
        return LoadedStereoAudio(
            left: left,
            right: right,
            sourceSampleRateHz: native.sourceSampleRateHz,
            sourceFrameCount: native.sourceFrameCount
        )
    }

    internal static func readMono(
        from url: URL,
        targetSampleRateHz: Int
    ) throws -> LoadedMonoAudio {
        let native = try readMonoNative(from: url)
        guard abs(native.sourceSampleRateHz - Double(targetSampleRateHz)) >= 1e-3 else {
            return native
        }
        let targetFrames = targetFrameCount(
            sourceFrames: native.sourceFrameCount,
            sourceSampleRateHz: native.sourceSampleRateHz,
            outputSampleRateHz: targetSampleRateHz
        )
        let resampled = try resampleMono(
            native.samples,
            fromRate: native.sourceSampleRateHz,
            toRate: Double(targetSampleRateHz),
            targetFrames: targetFrames
        )
        return LoadedMonoAudio(
            samples: resampled,
            sourceSampleRateHz: native.sourceSampleRateHz,
            sourceFrameCount: native.sourceFrameCount
        )
    }

    private final class ResampleSlot: @unchecked Sendable {
        var result: Result<[Float], any Error>?
    }

    internal static func resampleStereo(
        left: [Float],
        right: [Float],
        fromRate: Double,
        toRate: Double,
        targetFrames: Int? = nil
    ) throws -> (left: [Float], right: [Float]) {
        guard left.count == right.count else {
            throw OfflineAudioIOError.invalidAudio("Stereo channel lengths do not match.")
        }
        if left.count >= 48_000 && abs(fromRate - toRate) >= 1e-3 {
            let leftSlot = ResampleSlot()
            let rightSlot = ResampleSlot()
            DispatchQueue.concurrentPerform(iterations: 2) { channel in
                if channel == 0 {
                    leftSlot.result = Result {
                        try resampleMono(left, fromRate: fromRate, toRate: toRate, targetFrames: targetFrames)
                    }
                } else {
                    rightSlot.result = Result {
                        try resampleMono(right, fromRate: fromRate, toRate: toRate, targetFrames: targetFrames)
                    }
                }
            }
            guard let outL = try leftSlot.result?.get(),
                  let outR = try rightSlot.result?.get() else {
                throw OfflineAudioIOError.ioFailure("Parallel stereo resampling produced no output.")
            }
            return (outL, outR)
        }
        let outL = try resampleMono(left, fromRate: fromRate, toRate: toRate, targetFrames: targetFrames)
        let outR = try resampleMono(right, fromRate: fromRate, toRate: toRate, targetFrames: targetFrames)
        return (outL, outR)
    }

    /// Resamples a single-channel float32 signal using `AVAudioConverter`'s normal
    /// max-quality polyphase algorithm with `.normal` zero-priming so round-trip conversion
    /// (e.g. 48 kHz -> 44.1 kHz -> 48 kHz) stays time-aligned at 0 samples while running ~43x faster
    /// than the mastering preset.
    internal static func resampleMono(
        _ input: [Float],
        fromRate: Double,
        toRate: Double,
        targetFrames: Int? = nil
    ) throws -> [Float] {
        guard fromRate > 0, toRate > 0 else {
            throw OfflineAudioIOError.invalidAudio("Sample rate must be positive.")
        }
        let expectedFrames = targetFrames ?? max(0, Int((Double(input.count) * toRate / fromRate).rounded()))
        if input.isEmpty || expectedFrames == 0 {
            return []
        }
        if abs(fromRate - toRate) < 1e-3 {
            var fitted = input
            fitLengthInPlace(&fitted, to: expectedFrames)
            return fitted
        }

        guard let inFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: fromRate,
            channels: 1,
            interleaved: false
        ), let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: toRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw OfflineAudioIOError.invalidAudio("Failed to initialize audio resampler.")
        }

        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Normal
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        // `.normal` instructs Apple's normal max-quality polyphase resampler to
        // zero-prime the leading filter half internally, keeping round-trip shift at 0 samples.
        converter.primeMethod = .normal

        let blockFrames: AVAudioFrameCount = 32_768
        let inCapacity: AVAudioFrameCount = 32_768
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: inCapacity),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: blockFrames) else {
            throw OfflineAudioIOError.ioFailure("Failed to allocate resampler buffers.")
        }

        // Pad trailing zeros so the linear-phase FIR filter flushes cleanly through the last sample.
        let tailPadInput = 2_048
        let totalInputFrames = input.count + tailPadInput
        var rawOutput: [Float] = []
        rawOutput.reserveCapacity(expectedFrames + 2_048)

        final class Cursor {
            var offset: Int = 0
        }
        let cursor = Cursor()

        while true {
            outBuffer.frameLength = blockFrames
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { inNumPackets, outStatus in
                let remaining = totalInputFrames - cursor.offset
                if remaining <= 0 {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let toCopy = min(Int(inNumPackets), Int(inCapacity), remaining)
                guard let dst = inBuffer.floatChannelData?[0] else {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                let start = cursor.offset
                let realEnd = min(start + toCopy, input.count)
                let realCount = max(0, realEnd - start)
                if realCount > 0 {
                    input.withUnsafeBufferPointer { src in
                        if let srcBase = src.baseAddress {
                            dst.update(from: srcBase.advanced(by: start), count: realCount)
                        }
                    }
                }
                if realCount < toCopy {
                    dst.advanced(by: realCount).initialize(repeating: 0.0, count: toCopy - realCount)
                }
                inBuffer.frameLength = AVAudioFrameCount(toCopy)
                cursor.offset += toCopy
                outStatus.pointee = .haveData
                return inBuffer
            }

            if status == .error {
                throw OfflineAudioIOError.ioFailure("Audio resampling failed.")
            }

            let produced = Int(outBuffer.frameLength)
            if produced > 0, let outPtr = outBuffer.floatChannelData?[0] {
                rawOutput.append(contentsOf: UnsafeBufferPointer(start: outPtr, count: produced))
            }

            if status == .endOfStream || (status == .inputRanDry && produced == 0) {
                break
            }
        }

        fitLengthInPlace(&rawOutput, to: expectedFrames)
        return rawOutput
    }

    private static func fitLengthInPlace(_ samples: inout [Float], to count: Int) {
        if samples.count == count {
            return
        }
        if samples.count > count {
            samples.removeSubrange(count..<samples.count)
            return
        }
        samples.append(contentsOf: repeatElement(Float(0.0), count: count - samples.count))
    }
}
