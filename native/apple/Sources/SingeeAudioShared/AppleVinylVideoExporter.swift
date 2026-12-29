// SPDX-License-Identifier: Apache-2.0

@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import CoreVideo
import Darwin
import Foundation
import ImageIO

/// Hardware-accelerated spinning vinyl turntable MP4 video exporter shared across macOS 27 and iOS 27.
///
/// Pre-composites 3 static artwork layers (blurred studio backdrop, high-res vinyl LP disc with
/// circular user album cover art, and stationary diagonal specular light sheen + tonearm), then
/// hardware-encodes `1080×1080` H.264 @ 30 fps paired with 48 kHz stereo AAC audio from the
/// exported mix WAV. Writes atomically via `.tmp.mp4` + `fsync` + replace.
public enum AppleVinylVideoExporter: Sendable {
    public struct Options: Sendable {
        public var width: Int
        public var height: Int
        public var fps: Int
        public var rpm: Double
        public var videoBitRate: Int
        public var audioBitRate: Int
        public var title: String?

        public init(
            width: Int = 1080,
            height: Int = 1080,
            fps: Int = 30,
            rpm: Double = 33.3333333,
            videoBitRate: Int = 6_000_000,
            audioBitRate: Int = 256_000,
            title: String? = nil
        ) {
            self.width = max(320, width)
            self.height = max(320, height)
            self.fps = max(15, min(60, fps))
            self.rpm = max(5.0, min(78.0, rpm))
            self.videoBitRate = max(1_000_000, videoBitRate)
            self.audioBitRate = max(96_000, min(320_000, audioBitRate))
            self.title = title
        }
    }

    public enum ExportError: Error, Sendable, Equatable {
        case invalidAudioSource
        case writerInitializationFailed
        case pixelBufferAllocationFailed
        case renderFailed
        case cancelled
        case encodingFailed(String)
    }

    /// Renders a square spinning-vinyl MP4 video paired with `audioWavURL`.
    public static func exportVinylVideo(
        audioWavURL: URL,
        coverImageData: Data?,
        outputMP4URL: URL,
        options: Options = Options(),
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let tempM4AURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "singee-vinyl-audio-\(UUID().uuidString).m4a"
        )
        defer { try? FileManager.default.removeItem(at: tempM4AURL) }
        do {
            try AppleAudioExporter.transcodeWavToM4A(
                wavURL: audioWavURL,
                outputURL: tempM4AURL,
                sampleRateHz: 48_000,
                bitRate: options.audioBitRate
            )
        } catch {
            throw ExportError.invalidAudioSource
        }

        let asset = AVURLAsset(
            url: tempM4AURL,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let audioDuration = try await asset.load(.duration)
        let durationSec = CMTimeGetSeconds(audioDuration)
        guard durationSec.isFinite, durationSec > 0.05 else {
            throw ExportError.invalidAudioSource
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let sourceAudioTrack = audioTracks.first else {
            throw ExportError.invalidAudioSource
        }

        try Task.checkCancellation()
        onProgress?(0.02)

        // Pre-composite the 3 static layers once off the main thread.
        let coverImage = coverImageData.flatMap(decodeSquareCoverImage(from:))
        guard let layers = buildTurntableLayers(
            width: options.width,
            height: options.height,
            coverImage: coverImage,
            title: options.title
        ) else {
            throw ExportError.renderFailed
        }

        let destinationDir = outputMP4URL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let tmpURL = destinationDir.appendingPathComponent(
            ".\(outputMP4URL.lastPathComponent).\(UUID().uuidString).tmp.mp4"
        )
        var committed = false
        defer {
            if !committed {
                try? FileManager.default.removeItem(at: tmpURL)
            }
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: tmpURL, fileType: .mp4)
        } catch {
            throw ExportError.writerInitializationFailed
        }
        writer.shouldOptimizeForNetworkUse = true

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: options.width,
            AVVideoHeightKey: options.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: options.videoBitRate,
                AVVideoExpectedSourceFrameRateKey: options.fps,
                AVVideoMaxKeyFrameIntervalKey: options.fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false

        let pixelBufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: options.width,
            kCVPixelBufferHeightKey as String: options.height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: pixelBufferAttrs
        )

        let audioFormatDescriptions = try await sourceAudioTrack.load(.formatDescriptions)
        let audioInput = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: nil,
            sourceFormatHint: audioFormatDescriptions.first
        )
        audioInput.expectsMediaDataInRealTime = false

        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
            throw ExportError.writerInitializationFailed
        }
        writer.add(videoInput)
        writer.add(audioInput)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw ExportError.invalidAudioSource
        }
        let readerAudioOutput = AVAssetReaderTrackOutput(
            track: sourceAudioTrack,
            outputSettings: nil
        )
        readerAudioOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerAudioOutput) else {
            throw ExportError.invalidAudioSource
        }
        reader.add(readerAudioOutput)

        guard writer.startWriting() else {
            throw ExportError.encodingFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else {
            writer.cancelWriting()
            throw ExportError.encodingFailed(reader.error?.localizedDescription ?? "startReading failed")
        }

        let totalVideoFrames = max(1, Int(ceil(durationSec * Double(options.fps))))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        // Run video and audio writer loops concurrently on dedicated queues while honoring Task cancellation.
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await encodeVideoFrames(
                    writer: writer,
                    videoInput: videoInput,
                    adaptor: adaptor,
                    layers: layers,
                    options: options,
                    totalFrames: totalVideoFrames,
                    colorSpace: colorSpace,
                    bitmapInfo: bitmapInfo,
                    onProgress: onProgress
                )
            }
            group.addTask {
                try await encodeAudioSamples(
                    writer: writer,
                    reader: reader,
                    readerOutput: readerAudioOutput,
                    audioInput: audioInput
                )
            }
            do {
                try await group.waitForAll()
            } catch {
                reader.cancelReading()
                writer.cancelWriting()
                group.cancelAll()
                throw error
            }
        }

        if Task.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            throw ExportError.cancelled
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ExportError.encodingFailed(writer.error?.localizedDescription ?? "finishWriting failed")
        }

        let fd = Darwin.open(tmpURL.path, O_RDONLY)
        if fd >= 0 {
            _ = Darwin.fsync(fd)
            _ = Darwin.close(fd)
        }

        if FileManager.default.fileExists(atPath: outputMP4URL.path) {
            _ = try FileManager.default.replaceItemAt(outputMP4URL, withItemAt: tmpURL)
        } else {
            try FileManager.default.moveItem(at: tmpURL, to: outputMP4URL)
        }
        committed = true
        onProgress?(1.0)
    }

    // MARK: - Concurrent Track Pumping

    private static func encodeVideoFrames(
        writer: AVAssetWriter,
        videoInput: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        layers: TurntableLayers,
        options: Options,
        totalFrames: Int,
        colorSpace: CGColorSpace,
        bitmapInfo: UInt32,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws {
        let queue = DispatchQueue(label: "dev.singee.vinyl.video-encode", qos: .userInitiated)
        let width = options.width
        let height = options.height
        let fps = options.fps
        let radPerSec = (options.rpm / 60.0) * 2.0 * Double.pi
        let discCenterX = CGFloat(width) * 0.5
        let discCenterY = CGFloat(height) * (options.title?.isEmpty == false ? 0.53 : 0.5)
        let discSize = CGFloat(layers.discImage.width)
        let discHalf = discSize * 0.5

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var frameIndex = 0
            var finished = false
            var lastReportedPct = -1

            videoInput.requestMediaDataWhenReady(on: queue) {
                if finished { return }
                while videoInput.isReadyForMoreMediaData {
                    if Task.isCancelled {
                        finished = true
                        videoInput.markAsFinished()
                        continuation.resume(throwing: ExportError.cancelled)
                        return
                    }
                    if writer.status == .failed || writer.status == .cancelled {
                        finished = true
                        videoInput.markAsFinished()
                        continuation.resume(
                            throwing: ExportError.encodingFailed(
                                writer.error?.localizedDescription ?? "video writer aborted"
                            )
                        )
                        return
                    }
                    if frameIndex >= totalFrames {
                        finished = true
                        videoInput.markAsFinished()
                        continuation.resume()
                        return
                    }

                    guard let pool = adaptor.pixelBufferPool else {
                        finished = true
                        videoInput.markAsFinished()
                        continuation.resume(throwing: ExportError.pixelBufferAllocationFailed)
                        return
                    }
                    var pixelBufferOut: CVPixelBuffer?
                    let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut)
                    guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else {
                        finished = true
                        videoInput.markAsFinished()
                        continuation.resume(throwing: ExportError.pixelBufferAllocationFailed)
                        return
                    }

                    CVPixelBufferLockBaseAddress(pixelBuffer, [])
                    let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer)
                    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                    let drawOk: Bool
                    if let baseAddress,
                       let ctx = CGContext(
                           data: baseAddress,
                           width: width,
                           height: height,
                           bitsPerComponent: 8,
                           bytesPerRow: bytesPerRow,
                           space: colorSpace,
                           bitmapInfo: bitmapInfo
                       )
                    {
                        ctx.interpolationQuality = .high
                        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
                        ctx.draw(layers.backgroundImage, in: fullRect)

                        // Rotate clockwise in UI coordinates (negative radians in CoreGraphics Y-up space).
                        let timeSec = Double(frameIndex) / Double(fps)
                        let angle = -CGFloat(radPerSec * timeSec)
                        ctx.saveGState()
                        ctx.translateBy(x: discCenterX, y: discCenterY)
                        ctx.rotate(by: angle)
                        ctx.draw(
                            layers.discImage,
                            in: CGRect(x: -discHalf, y: -discHalf, width: discSize, height: discSize)
                        )
                        ctx.restoreGState()

                        ctx.draw(layers.overlayImage, in: fullRect)
                        drawOk = true
                    } else {
                        drawOk = false
                    }
                    CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

                    guard drawOk else {
                        finished = true
                        videoInput.markAsFinished()
                        continuation.resume(throwing: ExportError.renderFailed)
                        return
                    }

                    let pts = CMTime(value: CMTimeValue(frameIndex), timescale: CMTimeScale(fps))
                    if !adaptor.append(pixelBuffer, withPresentationTime: pts) {
                        finished = true
                        videoInput.markAsFinished()
                        continuation.resume(
                            throwing: ExportError.encodingFailed(
                                writer.error?.localizedDescription ?? "append pixel buffer failed"
                            )
                        )
                        return
                    }

                    frameIndex += 1
                    let pct = min(98, max(3, Int((Double(frameIndex) / Double(totalFrames)) * 96.0) + 2))
                    if pct != lastReportedPct {
                        lastReportedPct = pct
                        onProgress?(Double(pct) / 100.0)
                    }
                }
            }
        }
    }

    private static func encodeAudioSamples(
        writer: AVAssetWriter,
        reader: AVAssetReader,
        readerOutput: AVAssetReaderTrackOutput,
        audioInput: AVAssetWriterInput
    ) async throws {
        let queue = DispatchQueue(label: "dev.singee.vinyl.audio-encode", qos: .userInitiated)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var finished = false
            audioInput.requestMediaDataWhenReady(on: queue) {
                if finished { return }
                while audioInput.isReadyForMoreMediaData {
                    if Task.isCancelled {
                        finished = true
                        audioInput.markAsFinished()
                        continuation.resume(throwing: ExportError.cancelled)
                        return
                    }
                    if writer.status == .failed || writer.status == .cancelled {
                        finished = true
                        audioInput.markAsFinished()
                        continuation.resume(
                            throwing: ExportError.encodingFailed(
                                writer.error?.localizedDescription ?? "audio writer aborted"
                            )
                        )
                        return
                    }
                    if let sampleBuffer = readerOutput.copyNextSampleBuffer() {
                        if !audioInput.append(sampleBuffer) {
                            finished = true
                            audioInput.markAsFinished()
                            continuation.resume(
                                throwing: ExportError.encodingFailed(
                                    writer.error?.localizedDescription ?? "append audio buffer failed"
                                )
                            )
                            return
                        }
                    } else {
                        finished = true
                        audioInput.markAsFinished()
                        if reader.status == .failed {
                            continuation.resume(
                                throwing: ExportError.encodingFailed(
                                    reader.error?.localizedDescription ?? "audio reader failed"
                                )
                            )
                        } else {
                            continuation.resume()
                        }
                        return
                    }
                }
            }
        }
    }

    // MARK: - 3-Layer Pre-Composited Vinyl Turntable Artwork

    private struct TurntableLayers: @unchecked Sendable {
        let backgroundImage: CGImage
        let discImage: CGImage
        let overlayImage: CGImage
    }

    private static func decodeSquareCoverImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1080,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            return nil
        }
        let w = decoded.width
        let h = decoded.height
        let side = min(w, h)
        guard side > 0 else { return nil }
        let cropRect = CGRect(
            x: (w - side) / 2,
            y: (h - side) / 2,
            width: side,
            height: side
        )
        return decoded.cropping(to: cropRect) ?? decoded
    }

    private static func makeBitmapContext(width: Int, height: Int) -> CGContext? {
        let cs = CGColorSpaceCreateDeviceRGB()
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func buildTurntableLayers(
        width: Int,
        height: Int,
        coverImage: CGImage?,
        title: String?
    ) -> TurntableLayers? {
        let minDim = CGFloat(min(width, height))
        let hasTitle = title.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let discCenter = CGPoint(
            x: CGFloat(width) * 0.5,
            y: CGFloat(height) * (hasTitle ? 0.53 : 0.5)
        )
        let discDiameter = Int((minDim * 0.69).rounded())
        let discRadius = CGFloat(discDiameter) * 0.5

        guard let bg = renderBackgroundLayer(
            width: width,
            height: height,
            discCenter: discCenter,
            discRadius: discRadius,
            coverImage: coverImage,
            title: hasTitle ? title?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        ),
        let disc = renderVinylDiscLayer(
            diameter: discDiameter,
            coverImage: coverImage
        ),
        let overlay = renderSpecularAndTonearmOverlay(
            width: width,
            height: height,
            discCenter: discCenter,
            discRadius: discRadius
        ) else {
            return nil
        }
        return TurntableLayers(backgroundImage: bg, discImage: disc, overlayImage: overlay)
    }

    private static func renderBackgroundLayer(
        width: Int,
        height: Int,
        discCenter: CGPoint,
        discRadius: CGFloat,
        coverImage: CGImage?,
        title: String?
    ) -> CGImage? {
        guard let ctx = makeBitmapContext(width: width, height: height) else { return nil }
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        let cs = CGColorSpaceCreateDeviceRGB()

        // Base studio obsidian gradient
        if let grad = CGGradient(
            colorsSpace: cs,
            colors: [
                CGColor(red: 0.12, green: 0.11, blue: 0.14, alpha: 1.0),
                CGColor(red: 0.05, green: 0.05, blue: 0.07, alpha: 1.0),
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawRadialGradient(
                grad,
                startCenter: discCenter,
                startRadius: 20,
                endCenter: discCenter,
                endRadius: CGFloat(max(width, height)) * 0.78,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Soft ambient blurred cover photo behind the turntable
        if let coverImage {
            let ciInput = CIImage(cgImage: coverImage)
            let clamped = ciInput.clampedToExtent()
            if let blur = CIFilter(name: "CIGaussianBlur") {
                blur.setValue(clamped, forKey: kCIInputImageKey)
                blur.setValue(36.0, forKey: kCIInputRadiusKey)
                if let blurredOut = blur.outputImage?.cropped(to: ciInput.extent) {
                    let ciContext = CIContext(options: [.useSoftwareRenderer: false])
                    if let blurredCG = ciContext.createCGImage(blurredOut, from: ciInput.extent) {
                        ctx.saveGState()
                        ctx.setAlpha(0.46)
                        ctx.draw(blurredCG, in: fullRect)
                        ctx.restoreGState()
                    }
                }
            }
            // Dark studio radial vignette over blurred photo for visual calm and contrast
            if let vignette = CGGradient(
                colorsSpace: cs,
                colors: [
                    CGColor(red: 0.04, green: 0.04, blue: 0.06, alpha: 0.35),
                    CGColor(red: 0.03, green: 0.03, blue: 0.05, alpha: 0.82),
                ] as CFArray,
                locations: [0.15, 1.0]
            ) {
                ctx.drawRadialGradient(
                    vignette,
                    startCenter: discCenter,
                    startRadius: discRadius * 0.4,
                    endCenter: discCenter,
                    endRadius: CGFloat(max(width, height)) * 0.75,
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
        }

        // Platter recessed rim & soft drop shadow
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -14),
            blur: 44,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.72)
        )
        let platterR = discRadius + 10
        ctx.setFillColor(CGColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 0.92))
        ctx.fillEllipse(in: CGRect(
            x: discCenter.x - platterR,
            y: discCenter.y - platterR,
            width: platterR * 2,
            height: platterR * 2
        ))
        ctx.restoreGState()

        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.12))
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: CGRect(
            x: discCenter.x - platterR,
            y: discCenter.y - platterR,
            width: platterR * 2,
            height: platterR * 2
        ))

        // Optional clean song title at the bottom + subtle "Singee" wordmark
        if let title, !title.isEmpty {
            drawCenteredText(
                in: ctx,
                text: title,
                fontSize: CGFloat(width) * 0.034,
                weight: .semibold,
                color: CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 0.94),
                centerX: CGFloat(width) * 0.5,
                baselineY: CGFloat(height) * 0.088,
                maxWidth: CGFloat(width) * 0.80
            )
            drawCenteredText(
                in: ctx,
                text: "SINGEE STUDIO",
                fontSize: CGFloat(width) * 0.016,
                weight: .medium,
                color: CGColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 0.42),
                centerX: CGFloat(width) * 0.5,
                baselineY: CGFloat(height) * 0.048,
                maxWidth: CGFloat(width) * 0.50
            )
        }

        return ctx.makeImage()
    }

    private static func renderVinylDiscLayer(diameter: Int, coverImage: CGImage?) -> CGImage? {
        guard let ctx = makeBitmapContext(width: diameter, height: diameter) else { return nil }
        let cx = CGFloat(diameter) * 0.5
        let cy = CGFloat(diameter) * 0.5
        let radius = CGFloat(diameter) * 0.49
        let cs = CGColorSpaceCreateDeviceRGB()

        // Main dark obsidian LP body
        let discRect = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
        ctx.saveGState()
        ctx.addEllipse(in: discRect)
        ctx.clip()
        if let bodyGrad = CGGradient(
            colorsSpace: cs,
            colors: [
                CGColor(red: 0.14, green: 0.14, blue: 0.16, alpha: 1.0),
                CGColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1.0),
                CGColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1.0),
                CGColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1.0),
            ] as CFArray,
            locations: [0.0, 0.45, 0.78, 1.0]
        ) {
            ctx.drawRadialGradient(
                bodyGrad,
                startCenter: CGPoint(x: cx, y: cy),
                startRadius: radius * 0.25,
                endCenter: CGPoint(x: cx, y: cy),
                endRadius: radius,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Fine concentric vinyl micro-grooves
        let labelRadius = radius * 0.435
        let grooveStart = labelRadius + 16
        let grooveEnd = radius - 10
        let grooveCount = 46
        for i in 0..<grooveCount {
            let t = CGFloat(i) / CGFloat(max(1, grooveCount - 1))
            let r = grooveStart + t * (grooveEnd - grooveStart)
            let isTrackGap = (i == 14 || i == 31)
            let alpha: CGFloat = isTrackGap ? 0.19 : ((i % 2 == 0) ? 0.085 : 0.04)
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: alpha))
            ctx.setLineWidth(isTrackGap ? 1.8 : 0.85)
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        }

        // Subtle rotating index micro-glints on the groove bed so rotation reads smoothly
        for idx in 0..<6 {
            let angle = CGFloat(idx) * (CGFloat.pi / 3.0)
            ctx.saveGState()
            ctx.translateBy(x: cx, y: cy)
            ctx.rotate(by: angle)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: idx % 2 == 0 ? 0.032 : 0.018))
            ctx.fill(CGRect(x: labelRadius + 14, y: -3, width: grooveEnd - labelRadius - 18, height: 6))
            ctx.restoreGState()
        }
        ctx.restoreGState()

        // Outer LP bevel ring
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: discRect.insetBy(dx: 1, dy: 1))

        // Center circular album cover artwork (rotates with the disc!)
        let labelRect = CGRect(
            x: cx - labelRadius,
            y: cy - labelRadius,
            width: labelRadius * 2,
            height: labelRadius * 2
        )
        ctx.saveGState()
        ctx.addEllipse(in: labelRect)
        ctx.clip()
        if let coverImage {
            ctx.interpolationQuality = .high
            ctx.draw(coverImage, in: labelRect)
        } else if let defaultLabelGrad = CGGradient(
            colorsSpace: cs,
            colors: [
                CGColor(red: 0.90, green: 0.25, blue: 0.34, alpha: 1.0),
                CGColor(red: 0.52, green: 0.12, blue: 0.26, alpha: 1.0),
                CGColor(red: 0.18, green: 0.08, blue: 0.16, alpha: 1.0),
            ] as CFArray,
            locations: [0.0, 0.58, 1.0]
        ) {
            ctx.drawLinearGradient(
                defaultLabelGrad,
                start: CGPoint(x: labelRect.minX, y: labelRect.maxY),
                end: CGPoint(x: labelRect.maxX, y: labelRect.minY),
                options: []
            )
            // Minimalist off-center studio arc mark so rotation is clearly visible even without cover art
            ctx.setStrokeColor(CGColor(red: 1, green: 0.92, blue: 0.85, alpha: 0.45))
            ctx.setLineWidth(4.0)
            ctx.addArc(
                center: CGPoint(x: cx, y: cy),
                radius: labelRadius * 0.66,
                startAngle: 0.2,
                endAngle: 1.65,
                clockwise: false
            )
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Warm metallic label border ring
        ctx.setStrokeColor(CGColor(red: 0.96, green: 0.86, blue: 0.72, alpha: 0.55))
        ctx.setLineWidth(3.0)
        ctx.strokeEllipse(in: labelRect)

        // Center metal spindle collar & hole
        let collarR = radius * 0.056
        ctx.setFillColor(CGColor(red: 0.86, green: 0.86, blue: 0.89, alpha: 0.95))
        ctx.fillEllipse(in: CGRect(x: cx - collarR, y: cy - collarR, width: collarR * 2, height: collarR * 2))
        let holeR = radius * 0.028
        ctx.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1.0))
        ctx.fillEllipse(in: CGRect(x: cx - holeR, y: cy - holeR, width: holeR * 2, height: holeR * 2))

        return ctx.makeImage()
    }

    private static func renderSpecularAndTonearmOverlay(
        width: Int,
        height: Int,
        discCenter: CGPoint,
        discRadius: CGFloat
    ) -> CGImage? {
        guard let ctx = makeBitmapContext(width: width, height: height) else { return nil }
        let cs = CGColorSpaceCreateDeviceRGB()

        // 1. Stationary anisotropic diagonal vinyl sheen (clipped to groove annulus)
        let labelR = discRadius * 0.44
        ctx.saveGState()
        let annulus = CGMutablePath()
        annulus.addEllipse(in: CGRect(
            x: discCenter.x - discRadius,
            y: discCenter.y - discRadius,
            width: discRadius * 2,
            height: discRadius * 2
        ))
        annulus.addEllipse(in: CGRect(
            x: discCenter.x - labelR,
            y: discCenter.y - labelR,
            width: labelR * 2,
            height: labelR * 2
        ))
        ctx.addPath(annulus)
        ctx.clip(using: .evenOdd)

        for angleDeg in [36.0, 216.0] {
            ctx.saveGState()
            ctx.translateBy(x: discCenter.x, y: discCenter.y)
            ctx.rotate(by: CGFloat(angleDeg * Double.pi / 180.0))
            let wedge = CGMutablePath()
            wedge.move(to: .zero)
            wedge.addArc(center: .zero, radius: discRadius * 1.05, startAngle: -0.26, endAngle: 0.26, clockwise: false)
            wedge.closeSubpath()
            ctx.addPath(wedge)
            ctx.clip()
            if let sheenGrad = CGGradient(
                colorsSpace: cs,
                colors: [
                    CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
                    CGColor(red: 1, green: 0.98, blue: 0.95, alpha: 0.16),
                    CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
                ] as CFArray,
                locations: [0.0, 0.5, 1.0]
            ) {
                ctx.drawLinearGradient(
                    sheenGrad,
                    start: CGPoint(x: 0, y: -discRadius * 0.30),
                    end: CGPoint(x: 0, y: discRadius * 0.30),
                    options: []
                )
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()

        // 2. Minimalist metallic turntable tonearm resting from upper-right onto outer groove
        let pivot = CGPoint(
            x: discCenter.x + discRadius * 0.96,
            y: discCenter.y + discRadius * 0.78
        )
        let elbow = CGPoint(
            x: discCenter.x + discRadius * 0.88,
            y: discCenter.y + discRadius * 0.10
        )
        let stylus = CGPoint(
            x: discCenter.x + discRadius * 0.69,
            y: discCenter.y - discRadius * 0.18
        )

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: -4, height: -8),
            blur: 16,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55)
        )
        // Pivot base
        let baseR = discRadius * 0.115
        ctx.setFillColor(CGColor(red: 0.22, green: 0.23, blue: 0.26, alpha: 0.98))
        ctx.fillEllipse(in: CGRect(x: pivot.x - baseR, y: pivot.y - baseR, width: baseR * 2, height: baseR * 2))
        ctx.setStrokeColor(CGColor(red: 0.85, green: 0.86, blue: 0.90, alpha: 0.45))
        ctx.setLineWidth(2.5)
        ctx.strokeEllipse(in: CGRect(x: pivot.x - baseR, y: pivot.y - baseR, width: baseR * 2, height: baseR * 2))

        // Metallic arm tube
        ctx.setStrokeColor(CGColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 0.95))
        ctx.setLineWidth(11.0)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        ctx.move(to: pivot)
        ctx.addLine(to: elbow)
        ctx.addLine(to: stylus)
        ctx.strokePath()

        // Inner highlight on arm tube
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.45))
        ctx.setLineWidth(3.0)
        ctx.beginPath()
        ctx.move(to: pivot)
        ctx.addLine(to: elbow)
        ctx.addLine(to: stylus)
        ctx.strokePath()

        // Headshell cartridge
        let headAngle = atan2(stylus.y - elbow.y, stylus.x - elbow.x)
        ctx.saveGState()
        ctx.translateBy(x: stylus.x, y: stylus.y)
        ctx.rotate(by: headAngle)
        let shellRect = CGRect(x: -14, y: -11, width: 42, height: 22)
        let shellPath = CGPath(roundedRect: shellRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.setFillColor(CGColor(red: 0.16, green: 0.17, blue: 0.20, alpha: 1.0))
        ctx.addPath(shellPath)
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 0.92, green: 0.80, blue: 0.62, alpha: 0.72))
        ctx.setLineWidth(2.0)
        ctx.addPath(shellPath)
        ctx.strokePath()
        ctx.restoreGState()

        // Pivot cap
        let capR = baseR * 0.48
        ctx.setFillColor(CGColor(red: 0.78, green: 0.79, blue: 0.82, alpha: 1.0))
        ctx.fillEllipse(in: CGRect(x: pivot.x - capR, y: pivot.y - capR, width: capR * 2, height: capR * 2))
        ctx.restoreGState()

        return ctx.makeImage()
    }

    private enum TextWeight {
        case medium
        case semibold
    }

    private static func drawCenteredText(
        in ctx: CGContext,
        text: String,
        fontSize: CGFloat,
        weight: TextWeight,
        color: CGColor,
        centerX: CGFloat,
        baselineY: CGFloat,
        maxWidth: CGFloat
    ) {
        let fontName: CFString = (weight == .semibold ? "HelveticaNeue-Medium" : "HelveticaNeue") as CFString
        var currentSize = fontSize
        var line: CTLine
        var width: CGFloat
        repeat {
            let font = CTFontCreateWithName(fontName, currentSize, nil)
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: color,
            ]
            let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
            line = CTLineCreateWithAttributedString(attrStr)
            width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            if width <= maxWidth || currentSize <= 14 {
                break
            }
            currentSize -= 2
        } while true

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: centerX - width * 0.5, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
