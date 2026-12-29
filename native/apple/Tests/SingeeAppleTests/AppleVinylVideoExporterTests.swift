// SPDX-License-Identifier: Apache-2.0

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import SingeeAudioShared
import UniformTypeIdentifiers
import XCTest

final class AppleVinylVideoExporterTests: XCTestCase {
    func testExportSpinningVinylMP4ProducesPlayableVideoAndAudioTracks() async throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent(
            "singee-vinyl-test-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        // 1. Write and flush a 1.2-second 48 kHz stereo float32 WAV file (matching Rust export_mix_wav).
        let wavURL = tmpDir.appendingPathComponent("mix.wav")
        do {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
            let wavSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let file = try AVAudioFile(forWriting: wavURL, settings: wavSettings)
            let frameCount: AVAudioFrameCount = 57_600 // 1.2 s
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
            buffer.frameLength = frameCount
            let ch0 = try XCTUnwrap(buffer.floatChannelData?[0])
            let ch1 = try XCTUnwrap(buffer.floatChannelData?[1])
            for i in 0..<Int(frameCount) {
                let t = Float(i) / 48_000.0
                let s = 0.25 * sinf(2.0 * .pi * 440.0 * t)
                ch0[i] = s
                ch1[i] = s * 0.8
            }
            try file.write(from: buffer)
        }

        // 2. Synthesize a small square PNG album cover photo.
        let coverData = try XCTUnwrap(Self.makeSyntheticPNGData(width: 256, height: 192))

        // 3. Export spinning vinyl MP4 (540x540 for ultra-fast unit test).
        let mp4URL = tmpDir.appendingPathComponent("vinyl_share.mp4")
        let progressBox = ProgressRecorder()
        try await AppleVinylVideoExporter.exportVinylVideo(
            audioWavURL: wavURL,
            coverImageData: coverData,
            outputMP4URL: mp4URL,
            options: .init(width: 540, height: 540, fps: 30, title: "Singee Test Song"),
            onProgress: { p in progressBox.record(p) }
        )

        XCTAssertTrue(fm.fileExists(atPath: mp4URL.path))
        let attrs = try fm.attributesOfItem(atPath: mp4URL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(fileSize, 10_000)
        XCTAssertEqual(progressBox.lastValue, 1.0, accuracy: 1e-6)

        // 4. Inspect produced MP4 tracks and dimensions with AVURLAsset.
        let asset = AVURLAsset(url: mp4URL)
        let durationSec = CMTimeGetSeconds(try await asset.load(.duration))
        XCTAssertEqual(durationSec, 1.2, accuracy: 0.15)

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(videoTracks.count, 1)
        let naturalSize = try await videoTracks[0].load(.naturalSize)
        XCTAssertEqual(Int(naturalSize.width), 540)
        XCTAssertEqual(Int(naturalSize.height), 540)

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 1)
    }

    private static func makeSyntheticPNGData(width: Int, height: Int) -> Data? {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(CGColor(red: 0.85, green: 0.30, blue: 0.28, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.96, green: 0.82, blue: 0.36, alpha: 1.0))
        ctx.fillEllipse(in: CGRect(x: 32, y: 24, width: 120, height: 120))
        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _last: Double = 0

    func record(_ value: Double) {
        lock.lock()
        _last = value
        lock.unlock()
    }

    var lastValue: Double {
        lock.lock()
        defer { lock.unlock() }
        return _last
    }
}
