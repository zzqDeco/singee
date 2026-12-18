// SPDX-License-Identifier: Apache-2.0

import Accelerate
import AVFAudio
import Foundation

#if canImport(CoreAI)
import CoreAI
#endif

/// Target stem predicted directly by an MDX-Net model's output tensor.
public enum PrimaryStemKind: String, Codable, Sendable, Equatable {
    case instrumental = "Instrumental"
    case vocals = "Vocals"
}

/// Model-specific STFT and tensor contract parameters for offline MDX-Net separation.
public struct StemModelConfig: Codable, Sendable, Equatable {
    public let nFft: Int
    public let hopLength: Int
    public let dimF: Int
    public let dimT: Int
    public let sampleRateHz: Int
    public let compensate: Float
    public let primaryStem: PrimaryStemKind
    public let inputName: String
    public let outputName: String
    public let functionName: String

    public init(
        nFft: Int,
        hopLength: Int,
        dimF: Int,
        dimT: Int,
        sampleRateHz: Int,
        compensate: Float,
        primaryStem: PrimaryStemKind,
        inputName: String,
        outputName: String,
        functionName: String
    ) {
        self.nFft = nFft
        self.hopLength = hopLength
        self.dimF = dimF
        self.dimT = dimT
        self.sampleRateHz = sampleRateHz
        self.compensate = compensate
        self.primaryStem = primaryStem
        self.inputName = inputName
        self.outputName = outputName
        self.functionName = functionName
    }

    public static let uvrMdxNetInstHQ3 = StemModelConfig(
        nFft: 6144,
        hopLength: 1024,
        dimF: 3072,
        dimT: 256,
        sampleRateHz: 44_100,
        compensate: 1.022,
        primaryStem: .instrumental,
        inputName: "spectrogram",
        outputName: "instrumental",
        functionName: "main"
    )

    public static func load(from url: URL) throws -> StemModelConfig {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw StemSeparationError.ioFailure("Failed to read stem model config.")
        }
        do {
            return try JSONDecoder().decode(StemModelConfig.self, from: data)
        } catch {
            throw StemSeparationError.invalidConfig("Failed to decode stem model config.")
        }
    }
}

/// Errors returned by `CoreAIStemSeparator`.
public enum StemSeparationError: Error, Sendable, Equatable {
    case unsupportedOnSimulator
    case modelLoadFailed(String)
    case invalidAudio(String)
    case invalidConfig(String)
    case inferenceFailed(String)
    case ioFailure(String)
}

/// Summary metrics for a completed offline stem-separation job.
public struct StemSeparationResult: Sendable, Equatable {
    public let outputURL: URL
    public let sampleRateHz: Int
    public let frameCount: Int
    public let chunkCount: Int
    public let elapsedSeconds: Double

    public init(
        outputURL: URL,
        sampleRateHz: Int,
        frameCount: Int,
        chunkCount: Int,
        elapsedSeconds: Double
    ) {
        self.outputURL = outputURL
        self.sampleRateHz = sampleRateHz
        self.frameCount = frameCount
        self.chunkCount = chunkCount
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Exact PyTorch-compatible (`center=True`, `pad_mode="reflect"`, periodic Hann window,
/// `normalized=False`) stereo STFT/iSTFT implemented with `Accelerate` `vDSP_DFT_zrop`
/// so non-power-of-two lengths such as `nFft = 6144 = 3 * 2048` run natively without zero-padding.
internal final class MDXSTFTProcessor {
    internal let nFft: Int
    internal let hopLength: Int
    internal let dimF: Int
    private let halfN: Int
    private let fwdSetup: vDSP_DFT_Setup
    private let invSetup: vDSP_DFT_Setup
    private let window: [Float]
    private let windowSq: [Float]

    private var frameBuf: [Float]
    private var inReal: [Float]
    private var inImag: [Float]
    private var outReal: [Float]
    private var outImag: [Float]
    private var padL: [Float] = []
    private var padR: [Float] = []

    internal init(nFft: Int, hopLength: Int, dimF: Int) throws {
        guard nFft >= 8, nFft % 2 == 0, hopLength > 0, dimF > 0, dimF <= nFft / 2 + 1 else {
            throw StemSeparationError.invalidConfig("Invalid STFT dimensions.")
        }
        guard let fwd = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nFft), .FORWARD),
              let inv = vDSP_DFT_zrop_CreateSetup(fwd, vDSP_Length(nFft), .INVERSE) else {
            throw StemSeparationError.invalidConfig("Unsupported vDSP_DFT_zrop length \(nFft).")
        }
        self.nFft = nFft
        self.hopLength = hopLength
        self.dimF = dimF
        self.halfN = nFft / 2
        self.fwdSetup = fwd
        self.invSetup = inv

        var win = [Float](repeating: 0, count: nFft)
        var winSq = [Float](repeating: 0, count: nFft)
        let twoPiOverN = 2.0 * Double.pi / Double(nFft)
        for i in 0..<nFft {
            let w = Float(0.5 * (1.0 - cos(twoPiOverN * Double(i))))
            win[i] = w
            winSq[i] = w * w
        }
        self.window = win
        self.windowSq = winSq

        self.frameBuf = [Float](repeating: 0, count: nFft)
        self.inReal = [Float](repeating: 0, count: halfN)
        self.inImag = [Float](repeating: 0, count: halfN)
        self.outReal = [Float](repeating: 0, count: halfN)
        self.outImag = [Float](repeating: 0, count: halfN)
    }

    deinit {
        vDSP_DFT_DestroySetup(invSetup)
        vDSP_DFT_DestroySetup(fwdSetup)
    }

    /// Computes `[1, 4, dimF, dimT]` (channels: `L.re, L.im, R.re, R.im`) for `left`/`right`
    /// starting at `offset` with `frameCount == hopLength * (dimT - 1)`.
    internal func forward(
        left: [Float],
        right: [Float],
        offset: Int = 0,
        frameCount: Int,
        dimT: Int,
        into output: inout [Float]
    ) {
        precondition(dimT >= 1 && frameCount == hopLength * (dimT - 1))
        precondition(offset >= 0 && offset + frameCount <= left.count && offset + frameCount <= right.count)

        let requiredCount = 4 * dimF * dimT
        if output.count != requiredCount {
            output = [Float](repeating: 0, count: requiredCount)
        }

        let pad = halfN
        let paddedLen = frameCount + nFft
        if padL.count != paddedLen {
            padL = [Float](repeating: 0, count: paddedLen)
            padR = [Float](repeating: 0, count: paddedLen)
        }
        Self.reflectPad(source: left, offset: offset, count: frameCount, pad: pad, into: &padL)
        Self.reflectPad(source: right, offset: offset, count: frameCount, pad: pad, into: &padR)

        let strideC = dimF * dimT
        let includeNyquist = dimF > halfN
        let acBins = min(dimF, halfN)
        let fwdScale: Float = 0.5

        for ch in 0..<2 {
            let reBase = (ch * 2) * strideC
            let imBase = (ch * 2 + 1) * strideC
            let padded = (ch == 0) ? padL : padR

            padded.withUnsafeBufferPointer { padBuf in
                guard let padPtr = padBuf.baseAddress else { return }
                window.withUnsafeBufferPointer { winBuf in
                    guard let winPtr = winBuf.baseAddress else { return }
                    frameBuf.withUnsafeMutableBufferPointer { framePtrBuf in
                        guard let fPtr = framePtrBuf.baseAddress else { return }
                        inReal.withUnsafeMutableBufferPointer { irBuf in
                            inImag.withUnsafeMutableBufferPointer { iiBuf in
                                outReal.withUnsafeMutableBufferPointer { orBuf in
                                    outImag.withUnsafeMutableBufferPointer { oiBuf in
                                        output.withUnsafeMutableBufferPointer { outBuf in
                                            guard let ir = irBuf.baseAddress,
                                                  let ii = iiBuf.baseAddress,
                                                  let or = orBuf.baseAddress,
                                                  let oi = oiBuf.baseAddress,
                                                  let outPtr = outBuf.baseAddress else { return }

                                            for t in 0..<dimT {
                                                let src = padPtr.advanced(by: t * hopLength)
                                                vDSP_vmul(src, 1, winPtr, 1, fPtr, 1, vDSP_Length(nFft))
                                                for k in 0..<halfN {
                                                    ir[k] = fPtr[k * 2]
                                                    ii[k] = fPtr[k * 2 + 1]
                                                }
                                                vDSP_DFT_Execute(fwdSetup, ir, ii, or, oi)

                                                // vDSP_DFT_zrop forward carries a 2x scale factor and packs DC/Nyquist in bin 0.
                                                outPtr[reBase + t] = or[0] * fwdScale
                                                outPtr[imBase + t] = 0.0
                                                for k in 1..<acBins {
                                                    let row = k * dimT + t
                                                    outPtr[reBase + row] = or[k] * fwdScale
                                                    outPtr[imBase + row] = oi[k] * fwdScale
                                                }
                                                if includeNyquist {
                                                    let nyqRow = halfN * dimT + t
                                                    outPtr[reBase + nyqRow] = oi[0] * fwdScale
                                                    outPtr[imBase + nyqRow] = 0.0
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Reconstructs centered stereo time-domain audio of length `frameCount == hopLength * (dimT - 1)`
    /// from a `[1, 4, dimF, dimT]` spectrogram (channels: `L.re, L.im, R.re, R.im`).
    internal func inverse(
        spec: [Float],
        dimT: Int,
        frameCount: Int
    ) -> (left: [Float], right: [Float]) {
        precondition(dimT >= 1 && frameCount == hopLength * (dimT - 1))
        precondition(spec.count >= 4 * dimF * dimT)

        let pad = halfN
        let paddedLen = frameCount + nFft
        var outL = [Float](repeating: 0, count: paddedLen)
        var outR = [Float](repeating: 0, count: paddedLen)
        var winSum = [Float](repeating: 0, count: paddedLen)

        let strideC = dimF * dimT
        let includeNyquist = dimF > halfN
        let acBins = min(dimF, halfN)
        let invScale = 1.0 / Float(nFft)

        for t in 0..<dimT {
            let start = t * hopLength
            for i in 0..<nFft {
                winSum[start + i] += windowSq[i]
            }
        }

        for ch in 0..<2 {
            let reBase = (ch * 2) * strideC
            let imBase = (ch * 2 + 1) * strideC

            spec.withUnsafeBufferPointer { specBuf in
                guard let specPtr = specBuf.baseAddress else { return }
                window.withUnsafeBufferPointer { winBuf in
                    guard let winPtr = winBuf.baseAddress else { return }
                    inReal.withUnsafeMutableBufferPointer { irBuf in
                        inImag.withUnsafeMutableBufferPointer { iiBuf in
                            outReal.withUnsafeMutableBufferPointer { orBuf in
                                outImag.withUnsafeMutableBufferPointer { oiBuf in
                                    guard let ir = irBuf.baseAddress,
                                          let ii = iiBuf.baseAddress,
                                          let or = orBuf.baseAddress,
                                          let oi = oiBuf.baseAddress else { return }

                                    let accumulate: (inout UnsafeMutableBufferPointer<Float>) -> Void = { [self] dstBuf in
                                        guard let dstPtr = dstBuf.baseAddress else { return }
                                        for t in 0..<dimT {
                                            ir[0] = specPtr[reBase + t]
                                            ii[0] = includeNyquist ? specPtr[reBase + halfN * dimT + t] : 0.0
                                            for k in 1..<acBins {
                                                let row = k * dimT + t
                                                ir[k] = specPtr[reBase + row]
                                                ii[k] = specPtr[imBase + row]
                                            }
                                            if acBins < halfN {
                                                for k in acBins..<halfN {
                                                    ir[k] = 0.0
                                                    ii[k] = 0.0
                                                }
                                            }

                                            vDSP_DFT_Execute(invSetup, ir, ii, or, oi)

                                            let start = t * hopLength
                                            for k in 0..<halfN {
                                                let i0 = k * 2
                                                let i1 = i0 + 1
                                                dstPtr[start + i0] += or[k] * invScale * winPtr[i0]
                                                dstPtr[start + i1] += oi[k] * invScale * winPtr[i1]
                                            }
                                        }
                                    }

                                    if ch == 0 {
                                        outL.withUnsafeMutableBufferPointer(accumulate)
                                    } else {
                                        outR.withUnsafeMutableBufferPointer(accumulate)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        var resultL = [Float](repeating: 0, count: frameCount)
        var resultR = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            let denom = winSum[pad + i]
            if denom > 1e-8 {
                let inv = 1.0 / denom
                resultL[i] = outL[pad + i] * inv
                resultR[i] = outR[pad + i] * inv
            }
        }
        return (resultL, resultR)
    }

    private static func reflectPad(
        source: [Float],
        offset: Int,
        count: Int,
        pad: Int,
        into dest: inout [Float]
    ) {
        if count == 0 {
            for i in 0..<dest.count { dest[i] = 0 }
            return
        }
        source.withUnsafeBufferPointer { srcBuf in
            dest.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress?.advanced(by: offset),
                      let dst = dstBuf.baseAddress else { return }
                for i in 0..<pad {
                    dst[i] = src[reflectIndex(i - pad, count: count)]
                }
                dst.advanced(by: pad).update(from: src, count: count)
                for i in 0..<pad {
                    dst[pad + count + i] = src[reflectIndex(count + i, count: count)]
                }
            }
        }
    }

    @inline(__always)
    private static func reflectIndex(_ i: Int, count: Int) -> Int {
        if count <= 1 { return 0 }
        let period = 2 * (count - 1)
        var idx = i % period
        if idx < 0 { idx += period }
        if idx >= count { idx = period - idx }
        return idx
    }
}

/// Offline MDX-Net stem separator powered by Apple 27 `CoreAI` and `Accelerate`.
///
/// The compiled `AIModel` is specialized locally for the duration of each call and released
/// immediately before returning so idle memory stays minimal.
public final class CoreAIStemSeparator: Sendable {
    public init() {}

    public static func purgeCompiledCache(for modelURL: URL) {
        #if canImport(CoreAI)
        try? AIModelCache.default.deleteEntries(for: modelURL)
        #else
        _ = modelURL
        #endif
    }

    public func separateInstrumental(
        inputURL: URL,
        outputURL: URL,
        modelURL: URL,
        config: StemModelConfig = .uvrMdxNetInstHQ3,
        outputSampleRateHz: Int = 48_000,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> StemSeparationResult {
        let startTime = ContinuousClock.now
        let (native, instL, instR, targetFrames, chunkCount) = try await runSeparation(
            inputURL: inputURL,
            modelURL: modelURL,
            config: config,
            outputSampleRateHz: outputSampleRateHz,
            onProgress: onProgress
        )
        _ = native

        try Task.checkCancellation()
        onProgress?(0.95, "Saving audio")
        do {
            try WavFloat32Writer.writeStereo(
                left: instL,
                right: instR,
                sampleRateHz: outputSampleRateHz,
                to: outputURL
            )
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        let elapsed = Self.elapsedSeconds(since: startTime)
        onProgress?(1.0, "Done")
        return StemSeparationResult(
            outputURL: outputURL,
            sampleRateHz: outputSampleRateHz,
            frameCount: targetFrames,
            chunkCount: chunkCount,
            elapsedSeconds: elapsed
        )
    }

    public func extractVocalRemovingInstrumental(
        inputMonoOrStereoURL: URL,
        outputMonoURL: URL,
        modelURL: URL,
        config: StemModelConfig = .uvrMdxNetInstHQ3,
        outputSampleRateHz: Int = 48_000,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> StemSeparationResult {
        let startTime = ContinuousClock.now
        let (native, instL, instR, targetFrames, chunkCount) = try await runSeparation(
            inputURL: inputMonoOrStereoURL,
            modelURL: modelURL,
            config: config,
            outputSampleRateHz: outputSampleRateHz,
            onProgress: onProgress
        )

        try Task.checkCancellation()
        onProgress?(0.94, "Extracting vocal")

        let monoNative: [Float]
        do {
            let loadedMono = try OfflineAudioIO.readMonoNative(from: inputMonoOrStereoURL)
            monoNative = loadedMono.samples
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        let monoAtOutRate: [Float]
        do {
            monoAtOutRate = try OfflineAudioIO.resampleMono(
                monoNative,
                fromRate: native.sourceSampleRateHz,
                toRate: Double(outputSampleRateHz),
                targetFrames: targetFrames
            )
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        var vocal = [Float](repeating: 0, count: targetFrames)
        for i in 0..<targetFrames {
            let m = monoAtOutRate[i]
            vocal[i] = 0.5 * ((m - instL[i]) + (m - instR[i]))
        }

        onProgress?(0.97, "Saving audio")
        do {
            try WavFloat32Writer.writeMono(
                vocal,
                sampleRateHz: outputSampleRateHz,
                to: outputMonoURL
            )
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        let elapsed = Self.elapsedSeconds(since: startTime)
        onProgress?(1.0, "Done")
        return StemSeparationResult(
            outputURL: outputMonoURL,
            sampleRateHz: outputSampleRateHz,
            frameCount: targetFrames,
            chunkCount: chunkCount,
            elapsedSeconds: elapsed
        )
    }

    // MARK: - Internal / Private helpers

    private func runSeparation(
        inputURL: URL,
        modelURL: URL,
        config: StemModelConfig,
        outputSampleRateHz: Int,
        onProgress: (@Sendable (Double, String) -> Void)?
    ) async throws -> (native: LoadedStereoAudio, instL: [Float], instR: [Float], targetFrames: Int, chunkCount: Int) {
        #if !canImport(CoreAI)
        _ = (inputURL, modelURL, config, outputSampleRateHz, onProgress)
        throw StemSeparationError.unsupportedOnSimulator
        #else
        try Self.validate(config: config, outputSampleRateHz: outputSampleRateHz)
        try Task.checkCancellation()

        onProgress?(0.02, "Reading audio")
        let native: LoadedStereoAudio
        do {
            native = try OfflineAudioIO.readStereoNative(from: inputURL)
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }
        guard native.sourceFrameCount > 0 else {
            throw StemSeparationError.invalidAudio("Input audio file is empty.")
        }

        let targetFrames = OfflineAudioIO.targetFrameCount(
            sourceFrames: native.sourceFrameCount,
            sourceSampleRateHz: native.sourceSampleRateHz,
            outputSampleRateHz: outputSampleRateHz
        )

        onProgress?(0.05, "Loading model")
        try Task.checkCancellation()
        let model: AIModel
        let fn: InferenceFunction
        do {
            model = try await AIModel.specialize(
                contentsOf: modelURL,
                options: .default,
                cache: .default,
                cachePolicy: .default
            )
            guard let loaded = try model.loadFunction(named: config.functionName) else {
                throw StemSeparationError.modelLoadFailed("Model function '\(config.functionName)' not found.")
            }
            fn = loaded
        } catch let err as StemSeparationError {
            throw err
        } catch {
            throw StemSeparationError.modelLoadFailed("Failed to specialize CoreAI model.")
        }

        onProgress?(0.10, "Preparing audio")
        let modelFrames = OfflineAudioIO.targetFrameCount(
            sourceFrames: native.sourceFrameCount,
            sourceSampleRateHz: native.sourceSampleRateHz,
            outputSampleRateHz: config.sampleRateHz
        )
        let (inL, inR): ([Float], [Float])
        do {
            (inL, inR) = try OfflineAudioIO.resampleStereo(
                left: native.left,
                right: native.right,
                fromRate: native.sourceSampleRateHz,
                toRate: Double(config.sampleRateHz),
                targetFrames: modelFrames
            )
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        let stft = try MDXSTFTProcessor(nFft: config.nFft, hopLength: config.hopLength, dimF: config.dimF)
        let trim = config.nFft / 2
        let chunkSize = config.hopLength * (config.dimT - 1)
        let genSize = chunkSize - 2 * trim
        let overlapFrames = max(0, min(genSize / 4, genSize - 1))
        let step = genSize - overlapFrames

        var starts: [Int] = [0]
        if modelFrames > genSize {
            var s = step
            while s < modelFrames {
                starts.append(s)
                if s + genSize >= modelFrames {
                    break
                }
                s += step
            }
        }
        let chunkCount = starts.count
        let lastStart = starts[chunkCount - 1]
        let neededUnpadded = max(modelFrames, lastStart + genSize)
        let paddedLen = trim + neededUnpadded + trim

        var paddedL = [Float](repeating: 0, count: paddedLen)
        var paddedR = [Float](repeating: 0, count: paddedLen)
        for i in 0..<modelFrames {
            paddedL[trim + i] = inL[i]
            paddedR[trim + i] = inR[i]
        }

        var accumL = [Float](repeating: 0, count: modelFrames)
        var accumR = [Float](repeating: 0, count: modelFrames)
        var weightSum = [Float](repeating: 0, count: modelFrames)

        var fadeInRamp = [Float](repeating: 1, count: overlapFrames)
        var fadeOutRamp = [Float](repeating: 1, count: overlapFrames)
        if overlapFrames > 0 {
            let denom = Double(overlapFrames + 1)
            for i in 0..<overlapFrames {
                let w = Float(0.5 * (1.0 - cos(Double.pi * Double(i + 1) / denom)))
                fadeInRamp[i] = w
                fadeOutRamp[overlapFrames - 1 - i] = w
            }
        }

        let specCount = 4 * config.dimF * config.dimT
        var inputSpec = [Float](repeating: 0, count: specCount)
        var outputSpec = [Float](repeating: 0, count: specCount)

        for (idx, start) in starts.enumerated() {
            try Task.checkCancellation()
            onProgress?(
                0.15 + 0.77 * (Double(idx) / Double(chunkCount)),
                "Separating chunk \(idx + 1)/\(chunkCount)"
            )

            stft.forward(
                left: paddedL,
                right: paddedR,
                offset: start,
                frameCount: chunkSize,
                dimT: config.dimT,
                into: &inputSpec
            )

            let inputND = NDArray(scalars: inputSpec, shape: [1, 4, config.dimF, config.dimT])
            var outputs: InferenceFunction.Outputs
            do {
                outputs = try await fn.run(inputs: [config.inputName: inputND])
            } catch {
                throw StemSeparationError.inferenceFailed("CoreAI inference failed on chunk \(idx + 1).")
            }

            guard let outVal = outputs.remove(config.outputName), let outND = outVal.ndArray else {
                throw StemSeparationError.inferenceFailed("Missing output tensor '\(config.outputName)'.")
            }

            try Self.copySpectrogram(
                from: outND,
                dimF: config.dimF,
                dimT: config.dimT,
                into: &outputSpec
            )

            let (predL, predR) = stft.inverse(spec: outputSpec, dimT: config.dimT, frameCount: chunkSize)
            let comp = config.compensate
            let hasFadeIn = idx > 0 && overlapFrames > 0
            let hasFadeOut = (idx + 1 < chunkCount) && overlapFrames > 0
            let validCount = min(genSize, modelFrames - start)

            for i in 0..<validCount {
                var w: Float = 1.0
                if hasFadeIn && i < overlapFrames {
                    w *= fadeInRamp[i]
                }
                if hasFadeOut && i >= genSize - overlapFrames {
                    w *= fadeOutRamp[i - (genSize - overlapFrames)]
                }
                let pL = predL[trim + i] * comp
                let pR = predR[trim + i] * comp
                let dst = start + i
                let sL: Float
                let sR: Float
                switch config.primaryStem {
                case .instrumental:
                    sL = pL
                    sR = pR
                case .vocals:
                    sL = inL[dst] - pL
                    sR = inR[dst] - pR
                }
                accumL[dst] += sL * w
                accumR[dst] += sR * w
                weightSum[dst] += w
            }
        }

        // Ensure model is kept alive solely through the inference loop above.
        _ = model

        for i in 0..<modelFrames {
            let w = weightSum[i]
            if w > 1e-8 {
                let inv = 1.0 / w
                accumL[i] *= inv
                accumR[i] *= inv
            }
        }

        onProgress?(0.92, "Resampling output")
        let (outL, outR): ([Float], [Float])
        do {
            (outL, outR) = try OfflineAudioIO.resampleStereo(
                left: accumL,
                right: accumR,
                fromRate: Double(config.sampleRateHz),
                toRate: Double(outputSampleRateHz),
                targetFrames: targetFrames
            )
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        return (native, outL, outR, targetFrames, chunkCount)
        #endif
    }

    #if canImport(CoreAI)
    internal static func copySpectrogram(
        from outND: NDArray,
        dimF: Int,
        dimT: Int,
        into dest: inout [Float]
    ) throws {
        let expectedShape = [1, 4, dimF, dimT]
        let shape = outND.shape
        guard shape == expectedShape else {
            throw StemSeparationError.inferenceFailed(
                "Unexpected output tensor shape \(shape), expected \(expectedShape)."
            )
        }
        let total = 4 * dimF * dimT
        if dest.count != total {
            dest = [Float](repeating: 0, count: total)
        }

        let expectedS3 = 1
        let expectedS2 = dimT
        let expectedS1 = dimF * dimT

        switch outND.scalarType {
        case .float32:
            let view = outND.view(as: Float.self)
            try view.withUnsafePointer { ptr, _, strides in
                guard strides.count == 4 else {
                    throw StemSeparationError.inferenceFailed("Unexpected output tensor stride rank.")
                }
                let s1 = strides[1]
                let s2 = strides[2]
                let s3 = strides[3]
                dest.withUnsafeMutableBufferPointer { dstBuf in
                    guard let dst = dstBuf.baseAddress else { return }
                    if s3 == expectedS3 && s2 == expectedS2 && s1 == expectedS1 {
                        dst.update(from: ptr, count: total)
                    } else {
                        var outIdx = 0
                        for c in 0..<4 {
                            let cOff = c * s1
                            for f in 0..<dimF {
                                let cfOff = cOff + f * s2
                                for t in 0..<dimT {
                                    dst[outIdx] = ptr[cfOff + t * s3]
                                    outIdx += 1
                                }
                            }
                        }
                    }
                }
            }
        #if arch(arm64)
        case .float16:
            let view = outND.view(as: Float16.self)
            try view.withUnsafePointer { ptr, _, strides in
                guard strides.count == 4 else {
                    throw StemSeparationError.inferenceFailed("Unexpected output tensor stride rank.")
                }
                let s1 = strides[1]
                let s2 = strides[2]
                let s3 = strides[3]
                dest.withUnsafeMutableBufferPointer { dstBuf in
                    guard let dst = dstBuf.baseAddress else { return }
                    if s3 == expectedS3 && s2 == expectedS2 && s1 == expectedS1 {
                        for i in 0..<total {
                            dst[i] = Float(ptr[i])
                        }
                    } else {
                        var outIdx = 0
                        for c in 0..<4 {
                            let cOff = c * s1
                            for f in 0..<dimF {
                                let cfOff = cOff + f * s2
                                for t in 0..<dimT {
                                    dst[outIdx] = Float(ptr[cfOff + t * s3])
                                    outIdx += 1
                                }
                            }
                        }
                    }
                }
            }
        #endif
        default:
            throw StemSeparationError.inferenceFailed("Unsupported output tensor scalar type.")
        }
    }
    #endif

    private static func validate(config: StemModelConfig, outputSampleRateHz: Int) throws {
        guard config.nFft >= 8, config.nFft % 2 == 0 else {
            throw StemSeparationError.invalidConfig("nFft must be an even integer >= 8.")
        }
        guard config.hopLength > 0 else {
            throw StemSeparationError.invalidConfig("hopLength must be positive.")
        }
        guard config.dimF > 0, config.dimF <= config.nFft / 2 + 1 else {
            throw StemSeparationError.invalidConfig("dimF must be in 1...(nFft / 2 + 1).")
        }
        guard config.dimT >= 2 else {
            throw StemSeparationError.invalidConfig("dimT must be >= 2.")
        }
        guard config.sampleRateHz > 0, outputSampleRateHz > 0 else {
            throw StemSeparationError.invalidConfig("Sample rates must be positive.")
        }
        guard config.compensate.isFinite, config.compensate >= 0 else {
            throw StemSeparationError.invalidConfig("compensate must be finite and non-negative.")
        }
        let chunkSize = config.hopLength * (config.dimT - 1)
        let trim = config.nFft / 2
        guard chunkSize > 2 * trim else {
            throw StemSeparationError.invalidConfig("Chunk size must exceed nFft.")
        }
        guard !config.inputName.isEmpty, !config.outputName.isEmpty, !config.functionName.isEmpty else {
            throw StemSeparationError.invalidConfig("Model tensor and function names must be non-empty.")
        }
    }

    private static func mapIOError(_ error: OfflineAudioIOError) -> StemSeparationError {
        switch error {
        case .invalidAudio(let msg): return .invalidAudio(msg)
        case .ioFailure(let msg): return .ioFailure(msg)
        }
    }

    private static func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
    }
}
