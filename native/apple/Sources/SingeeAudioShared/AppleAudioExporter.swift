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
    /// writing to a sibling `.tmp` file, calling `fsync`, and atomically replacing `outputURL`.
    public static func transcodeWavToM4A(
        wavURL: URL,
        outputURL: URL,
        sampleRateHz: Double = 48_000,
        bitRate: Int = 256_000
    ) throws {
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
        let tmpURL = destinationDir.appendingPathComponent(
            ".\(outputURL.lastPathComponent).\(UUID().uuidString).tmp"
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

        if FileManager.default.fileExists(atPath: outputURL.path) {
            _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: tmpURL)
        } else {
            try FileManager.default.moveItem(at: tmpURL, to: outputURL)
        }
        committed = true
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
