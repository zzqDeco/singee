// SPDX-License-Identifier: Apache-2.0

import AudioToolbox
import Darwin
import Foundation

/// Shared audio file export helpers for macOS 27 and iOS 27.
public enum AppleAudioExporter: Sendable {
    public enum ExportError: Error, Sendable, Equatable {
        case extAudioFileFailure(OSStatus)
    }

    /// Transcodes a WAV file to a 48 kHz stereo AAC `.m4a` file using `ExtAudioFile`,
    /// writing to a short fixed-length unique sibling temp file, calling `fsync`, and
    /// atomically replacing `outputURL` via POSIX `rename(2)` so any existing file stays
    /// intact on failure and near-`NAME_MAX` output names succeed cleanly.
    public static func transcodeWavToM4A(
        wavURL: URL,
        outputURL: URL,
        sampleRateHz: Double = 48_000,
        bitRate: Int = 256_000
    ) throws {
        if isInsideSingeeBundle(outputURL) {
            throw ExportError.extAudioFileFailure(OSStatus(EINVAL))
        }

        var inFile: ExtAudioFileRef?
        let openStatus = ExtAudioFileOpenURL(wavURL as CFURL, &inFile)
        guard openStatus == noErr, let sourceFile = inFile else {
            throw ExportError.extAudioFileFailure(openStatus)
        }
        defer { _ = ExtAudioFileDispose(sourceFile) }

        var srcFormat = AudioStreamBasicDescription()
        var srcFormatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let getSrcStatus = ExtAudioFileGetProperty(
            sourceFile,
            kExtAudioFileProperty_FileDataFormat,
            &srcFormatSize,
            &srcFormat
        )
        guard getSrcStatus == noErr else {
            throw ExportError.extAudioFileFailure(getSrcStatus)
        }

        var clientFormat = interleavedStereoFloatASBD(sampleRateHz: sampleRateHz)
        let clientFormatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let setInClientStatus = ExtAudioFileSetProperty(
            sourceFile,
            kExtAudioFileProperty_ClientDataFormat,
            clientFormatSize,
            &clientFormat
        )
        guard setInClientStatus == noErr else {
            throw ExportError.extAudioFileFailure(setInClientStatus)
        }

        if srcFormat.mChannelsPerFrame == 1 {
            var readConverter: AudioConverterRef?
            var convSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
            if ExtAudioFileGetProperty(
                sourceFile,
                kExtAudioFileProperty_AudioConverter,
                &convSize,
                &readConverter
            ) == noErr, let readConverter {
                var channelMap: [Int32] = [0, 0]
                _ = AudioConverterSetProperty(
                    readConverter,
                    kAudioConverterChannelMap,
                    UInt32(channelMap.count * MemoryLayout<Int32>.size),
                    &channelMap
                )
            }
        }

        let destinationDir = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        // Compact 50-byte unique temp filename avoids exceeding 255-byte NAME_MAX when outputURL is long.
        let tmpURL = destinationDir.appendingPathComponent(
            ".singee-m4a-\(UUID().uuidString).m4a"
        )
        var outFile: ExtAudioFileRef?
        var committed = false
        defer {
            if let file = outFile {
                _ = ExtAudioFileDispose(file)
            }
            if !committed {
                try? FileManager.default.removeItem(at: tmpURL)
            }
        }

        var dstFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRateHz,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        let createStatus = ExtAudioFileCreateWithURL(
            tmpURL as CFURL,
            kAudioFileM4AType,
            &dstFormat,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &outFile
        )
        guard createStatus == noErr, let destFile = outFile else {
            throw ExportError.extAudioFileFailure(createStatus)
        }

        let setOutClientStatus = ExtAudioFileSetProperty(
            destFile,
            kExtAudioFileProperty_ClientDataFormat,
            clientFormatSize,
            &clientFormat
        )
        guard setOutClientStatus == noErr else {
            throw ExportError.extAudioFileFailure(setOutClientStatus)
        }

        var writeConverter: AudioConverterRef?
        var writeConvSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
        if ExtAudioFileGetProperty(
            destFile,
            kExtAudioFileProperty_AudioConverter,
            &writeConvSize,
            &writeConverter
        ) == noErr, let writeConverter {
            var clampedBitRate = UInt32(max(64_000, min(bitRate, 512_000)))
            _ = AudioConverterSetProperty(
                writeConverter,
                kAudioConverterEncodeBitRate,
                UInt32(MemoryLayout<UInt32>.size),
                &clampedBitRate
            )
            // Notify ExtAudioFile of updated converter config so container metadata stays aligned.
            var config: Unmanaged<CFArray>?
            var configSize = UInt32(MemoryLayout<Unmanaged<CFArray>?>.size)
            if ExtAudioFileGetProperty(
                destFile,
                kExtAudioFileProperty_ConverterConfig,
                &configSize,
                &config
            ) == noErr, let retainedConfig = config {
                let cfConfig = retainedConfig.takeRetainedValue()
                var rawPtr = Unmanaged.passUnretained(cfConfig).toOpaque()
                withExtendedLifetime(cfConfig) {
                    _ = ExtAudioFileSetProperty(
                        destFile,
                        kExtAudioFileProperty_ConverterConfig,
                        UInt32(MemoryLayout<UnsafeMutableRawPointer>.size),
                        &rawPtr
                    )
                }
            }
        }

        let chunkFrames: UInt32 = 4096
        let bufferCapacity = Int(chunkFrames) * 2
        let pcmBuffer = UnsafeMutablePointer<Float>.allocate(capacity: bufferCapacity)
        defer { pcmBuffer.deallocate() }

        while true {
            var framesToRead = chunkFrames
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(bufferCapacity * MemoryLayout<Float>.size),
                    mData: pcmBuffer
                )
            )
            let readStatus = ExtAudioFileRead(sourceFile, &framesToRead, &abl)
            guard readStatus == noErr else {
                throw ExportError.extAudioFileFailure(readStatus)
            }
            if framesToRead == 0 {
                break
            }
            abl.mBuffers.mDataByteSize = framesToRead * 2 * UInt32(MemoryLayout<Float>.size)
            let writeStatus = ExtAudioFileWrite(destFile, framesToRead, &abl)
            guard writeStatus == noErr else {
                throw ExportError.extAudioFileFailure(writeStatus)
            }
        }

        // Flush container metadata before fsync and atomic replacement.
        let disposeStatus = ExtAudioFileDispose(destFile)
        outFile = nil
        guard disposeStatus == noErr else {
            throw ExportError.extAudioFileFailure(disposeStatus)
        }

        let fd = Darwin.open(tmpURL.path, O_RDONLY)
        if fd >= 0 {
            _ = Darwin.fsync(fd)
            _ = Darwin.close(fd)
        }

        if Darwin.rename(tmpURL.path, outputURL.path) != 0 {
            throw ExportError.extAudioFileFailure(OSStatus(Darwin.errno))
        }
        let dirFD = Darwin.open(destinationDir.path, O_RDONLY)
        if dirFD >= 0 {
            _ = Darwin.fsync(dirFD)
            _ = Darwin.close(dirFD)
        }
        committed = true
    }

    /// Returns `true` if any component of `url` (or its deepest existing canonicalized ancestor)
    /// lies inside a `.singee` project bundle directory (ASCII case-insensitive).
    public static func isInsideSingeeBundle(_ url: URL) -> Bool {
        func hasSingeeComponent(_ target: URL) -> Bool {
            target.pathComponents.contains { comp in
                (comp as NSString).pathExtension.caseInsensitiveCompare("singee") == .orderedSame
            }
        }
        if hasSingeeComponent(url) {
            return true
        }
        let fm = FileManager.default
        var cursor = url
        while true {
            let p = cursor.path(percentEncoded: false)
            if fm.fileExists(atPath: p) {
                let resolved = cursor.resolvingSymlinksInPath()
                if hasSingeeComponent(resolved) {
                    return true
                }
                break
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path {
                break
            }
            cursor = parent
        }
        return false
    }

    private static func interleavedStereoFloatASBD(sampleRateHz: Double) -> AudioStreamBasicDescription {
        let bytesPerSample = UInt32(MemoryLayout<Float>.size)
        let bytesPerFrame = bytesPerSample * 2
        return AudioStreamBasicDescription(
            mSampleRate: sampleRateHz,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: 2,
            mBitsPerChannel: bytesPerSample * 8,
            mReserved: 0
        )
    }
}
