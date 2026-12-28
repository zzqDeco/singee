// SPDX-License-Identifier: Apache-2.0

import Accelerate
import AVFAudio
import Foundation

#if canImport(CoreAI)
import CoreAI
#endif

/// Model-specific STFT, ERB filterbank, Deep Filtering, and CoreAI tensor contract
/// parameters for offline 48 kHz DeepFilterNet3 vocal denoising.
public struct DFNet3ModelConfig: Codable, Sendable, Equatable {
    public let sampleRateHz: Int
    public let fftSize: Int
    public let hopSize: Int
    public let nbErb: Int
    public let nbDf: Int
    public let dfOrder: Int
    public let dfLookahead: Int
    public let convLookahead: Int
    public let chunkFrames: Int
    public let normTau: Float
    public let normAlpha: Float
    public let erbWidths: [Int]
    public let featErbInputName: String
    public let featSpecInputName: String
    public let hiddenInputName: String
    public let erbMaskOutputName: String
    public let dfCoefsOutputName: String
    public let hiddenOutputName: String
    public let functionName: String

    public init(
        sampleRateHz: Int,
        fftSize: Int,
        hopSize: Int,
        nbErb: Int,
        nbDf: Int,
        dfOrder: Int,
        dfLookahead: Int,
        convLookahead: Int,
        chunkFrames: Int,
        normTau: Float,
        normAlpha: Float,
        erbWidths: [Int],
        featErbInputName: String,
        featSpecInputName: String,
        hiddenInputName: String,
        erbMaskOutputName: String,
        dfCoefsOutputName: String,
        hiddenOutputName: String,
        functionName: String
    ) {
        self.sampleRateHz = sampleRateHz
        self.fftSize = fftSize
        self.hopSize = hopSize
        self.nbErb = nbErb
        self.nbDf = nbDf
        self.dfOrder = dfOrder
        self.dfLookahead = dfLookahead
        self.convLookahead = convLookahead
        self.chunkFrames = chunkFrames
        self.normTau = normTau
        self.normAlpha = normAlpha
        self.erbWidths = erbWidths
        self.featErbInputName = featErbInputName
        self.featSpecInputName = featSpecInputName
        self.hiddenInputName = hiddenInputName
        self.erbMaskOutputName = erbMaskOutputName
        self.dfCoefsOutputName = dfCoefsOutputName
        self.hiddenOutputName = hiddenOutputName
        self.functionName = functionName
    }

    public static let default48k = DFNet3ModelConfig(
        sampleRateHz: 48_000,
        fftSize: 960,
        hopSize: 480,
        nbErb: 32,
        nbDf: 96,
        dfOrder: 5,
        dfLookahead: 2,
        convLookahead: 2,
        chunkFrames: 50,
        normTau: 1.0,
        normAlpha: 0.99,
        erbWidths: [
            2, 2, 2, 2, 2, 2, 2, 2,
            2, 2, 2, 2, 2, 5, 5, 7,
            7, 8, 10, 12, 13, 15, 18, 20,
            24, 28, 31, 37, 42, 50, 56, 67,
        ],
        featErbInputName: "feat_erb_pad",
        featSpecInputName: "feat_spec_pad",
        hiddenInputName: "h_in",
        erbMaskOutputName: "erb_mask",
        dfCoefsOutputName: "df_coefs",
        hiddenOutputName: "h_out",
        functionName: "main"
    )

    public static func load(from url: URL) throws -> DFNet3ModelConfig {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VocalDenoiseError.ioFailure("Failed to read DeepFilterNet3 model config.")
        }
        do {
            return try JSONDecoder().decode(DFNet3ModelConfig.self, from: data)
        } catch {
            throw VocalDenoiseError.invalidConfig("Failed to decode DeepFilterNet3 model config.")
        }
    }
}

/// Errors returned by `CoreAIDeepFilterNet3Enhancer`.
public enum VocalDenoiseError: Error, Sendable, Equatable {
    case unsupportedOnSimulator
    case modelLoadFailed(String)
    case invalidAudio(String)
    case invalidConfig(String)
    case inferenceFailed(String)
    case ioFailure(String)
}

/// Summary metrics for a completed offline DeepFilterNet3 vocal enhancement job.
public struct VocalDenoiseResult: Sendable, Equatable {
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

/// Exact `libDF`-compatible 48 kHz Vorbis-window STFT/iSTFT, causal ERB/complex feature
/// normalization, and 5-tap complex multi-frame Deep Filtering processor using `Accelerate`
/// `vDSP_DFT_zrop` (`960 = 15 * 2^6` supported natively without zero-padding).
internal final class DFNet3DSPProcessor {
    internal static let meanNormInitMin: Float = -60.0
    internal static let meanNormInitMax: Float = -90.0
    internal static let unitNormInitMin: Float = 0.001
    internal static let unitNormInitMax: Float = 0.0001

    internal let config: DFNet3ModelConfig
    internal let fftSize: Int
    internal let hopSize: Int
    internal let halfN: Int
    internal let freqBins: Int
    internal let wnorm: Float
    internal let window: [Float]
    internal let bandOfBin: [Int]

    private let fwdSetup: vDSP_DFT_Setup
    private let invSetup: vDSP_DFT_Setup
    private var frameBuf: [Float]
    private var inReal: [Float]
    private var inImag: [Float]
    private var outReal: [Float]
    private var outImag: [Float]

    internal init(config: DFNet3ModelConfig = .default48k) throws {
        try Self.validate(config: config)
        guard let fwd = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(config.fftSize), .FORWARD),
              let inv = vDSP_DFT_zrop_CreateSetup(fwd, vDSP_Length(config.fftSize), .INVERSE) else {
            throw VocalDenoiseError.invalidConfig("Unsupported vDSP_DFT_zrop length \(config.fftSize).")
        }
        self.config = config
        self.fftSize = config.fftSize
        self.hopSize = config.hopSize
        self.halfN = config.fftSize / 2
        self.freqBins = config.fftSize / 2 + 1
        self.wnorm = 1.0 / Float((config.fftSize * config.fftSize) / (2 * config.hopSize))
        self.fwdSetup = fwd
        self.invSetup = inv

        // Exact `libDF` Vorbis window: sin(pi/2 * sin^2(pi/2 * (i + 0.5) / (N/2)))
        var win = [Float](repeating: 0.0, count: config.fftSize)
        let halfD = Double(config.fftSize / 2)
        let halfPi = 0.5 * Double.pi
        for i in 0..<config.fftSize {
            let s = sin(halfPi * (Double(i) + 0.5) / halfD)
            win[i] = Float(sin(halfPi * s * s))
        }
        self.window = win

        var map = [Int](repeating: 0, count: config.fftSize / 2 + 1)
        var binCursor = 0
        for (bandIdx, width) in config.erbWidths.enumerated() {
            for _ in 0..<width {
                if binCursor < map.count {
                    map[binCursor] = bandIdx
                }
                binCursor += 1
            }
        }
        self.bandOfBin = map

        self.frameBuf = [Float](repeating: 0.0, count: config.fftSize)
        self.inReal = [Float](repeating: 0.0, count: config.fftSize / 2)
        self.inImag = [Float](repeating: 0.0, count: config.fftSize / 2)
        self.outReal = [Float](repeating: 0.0, count: config.fftSize / 2)
        self.outImag = [Float](repeating: 0.0, count: config.fftSize / 2)
    }

    deinit {
        vDSP_DFT_DestroySetup(invSetup)
        vDSP_DFT_DestroySetup(fwdSetup)
    }

    internal static func validate(config: DFNet3ModelConfig) throws {
        guard config.sampleRateHz > 0 else {
            throw VocalDenoiseError.invalidConfig("sampleRateHz must be positive.")
        }
        guard config.fftSize >= 8, config.fftSize % 2 == 0 else {
            throw VocalDenoiseError.invalidConfig("fftSize must be an even integer >= 8.")
        }
        guard config.hopSize > 0, config.hopSize * 2 <= config.fftSize, config.fftSize % config.hopSize == 0 else {
            throw VocalDenoiseError.invalidConfig("hopSize must divide fftSize with at least 50% overlap.")
        }
        let expectedFreqBins = config.fftSize / 2 + 1
        guard config.nbErb > 0, config.erbWidths.count == config.nbErb else {
            throw VocalDenoiseError.invalidConfig("erbWidths count must equal nbErb.")
        }
        guard config.erbWidths.allSatisfy({ $0 > 0 }), config.erbWidths.reduce(0, +) == expectedFreqBins else {
            throw VocalDenoiseError.invalidConfig("erbWidths must be positive and sum to fftSize / 2 + 1.")
        }
        guard config.nbDf > 0, config.nbDf <= expectedFreqBins else {
            throw VocalDenoiseError.invalidConfig("nbDf must be in 1...(fftSize / 2 + 1).")
        }
        guard config.dfOrder >= 1, config.dfLookahead >= 0, config.dfLookahead < config.dfOrder else {
            throw VocalDenoiseError.invalidConfig("dfOrder and dfLookahead are invalid.")
        }
        guard config.convLookahead >= 0, config.chunkFrames >= 1 else {
            throw VocalDenoiseError.invalidConfig("convLookahead must be >= 0 and chunkFrames >= 1.")
        }
        guard config.normAlpha.isFinite, config.normAlpha > 0.0, config.normAlpha < 1.0 else {
            throw VocalDenoiseError.invalidConfig("normAlpha must be in (0, 1).")
        }
        guard !config.featErbInputName.isEmpty,
              !config.featSpecInputName.isEmpty,
              !config.hiddenInputName.isEmpty,
              !config.erbMaskOutputName.isEmpty,
              !config.dfCoefsOutputName.isEmpty,
              !config.hiddenOutputName.isEmpty,
              !config.functionName.isEmpty else {
            throw VocalDenoiseError.invalidConfig("Tensor and function names must be non-empty.")
        }
    }

    /// Runs `libDF`-exact streaming Vorbis analysis across `samples` after appending `fftSize`
    /// trailing zero samples (plus hop-alignment padding), returning frame-major complex spectra
    /// `[frame * freqBins + bin]`.
    internal func analyzeWithLatencyPad(_ samples: [Float]) -> (specRe: [Float], specIm: [Float], numFrames: Int) {
        let origLen = samples.count
        let paddedLen = ((origLen + fftSize + hopSize - 1) / hopSize) * hopSize
        let numFrames = paddedLen / hopSize
        var padded = [Float](repeating: 0.0, count: paddedLen)
        if origLen > 0 {
            padded.replaceSubrange(0..<origLen, with: samples)
        }

        let totalTF = numFrames * freqBins
        var specRe = [Float](repeating: 0.0, count: totalTF)
        var specIm = [Float](repeating: 0.0, count: totalTF)

        let memLen = fftSize - hopSize
        var analysisMem = [Float](repeating: 0.0, count: memLen)
        let fwdScale: Float = 0.5 * wnorm
        let localHalfN = halfN
        let localHop = hopSize
        let localFreqBins = freqBins

        padded.withUnsafeBufferPointer { padB in
            window.withUnsafeBufferPointer { winB in
                frameBuf.withUnsafeMutableBufferPointer { fB in
                    inReal.withUnsafeMutableBufferPointer { irB in
                        inImag.withUnsafeMutableBufferPointer { iiB in
                            outReal.withUnsafeMutableBufferPointer { orB in
                                outImag.withUnsafeMutableBufferPointer { oiB in
                                    specRe.withUnsafeMutableBufferPointer { srB in
                                        specIm.withUnsafeMutableBufferPointer { siB in
                                            guard let padP = padB.baseAddress,
                                                  let winP = winB.baseAddress,
                                                  let fP = fB.baseAddress,
                                                  let irP = irB.baseAddress,
                                                  let iiP = iiB.baseAddress,
                                                  let orP = orB.baseAddress,
                                                  let oiP = oiB.baseAddress,
                                                  let srP = srB.baseAddress,
                                                  let siP = siB.baseAddress else { return }

                                            for t in 0..<numFrames {
                                                let hopSrc = padP.advanced(by: t * localHop)
                                                for i in 0..<memLen {
                                                    fP[i] = analysisMem[i] * winP[i]
                                                }
                                                for i in 0..<localHop {
                                                    fP[memLen + i] = hopSrc[i] * winP[memLen + i]
                                                }

                                                let split = memLen - localHop
                                                if split > 0 {
                                                    for i in 0..<split {
                                                        analysisMem[i] = analysisMem[i + localHop]
                                                    }
                                                }
                                                for i in 0..<localHop {
                                                    analysisMem[split + i] = hopSrc[i]
                                                }

                                                for k in 0..<localHalfN {
                                                    irP[k] = fP[k * 2]
                                                    iiP[k] = fP[k * 2 + 1]
                                                }
                                                vDSP_DFT_Execute(fwdSetup, irP, iiP, orP, oiP)

                                                let base = t * localFreqBins
                                                srP[base] = orP[0] * fwdScale
                                                siP[base] = 0.0
                                                for k in 1..<localHalfN {
                                                    srP[base + k] = orP[k] * fwdScale
                                                    siP[base + k] = oiP[k] * fwdScale
                                                }
                                                srP[base + localHalfN] = oiP[0] * fwdScale
                                                siP[base + localHalfN] = 0.0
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

        return (specRe, specIm, numFrames)
    }

    /// Runs `libDF`-exact streaming Vorbis synthesis across `numFrames` frame-major complex spectra
    /// and trims the `fftSize - hopSize` STFT algorithmic latency to return `origFrameCount` samples.
    internal func synthesizeAndTrim(
        specRe: [Float],
        specIm: [Float],
        numFrames: Int,
        origFrameCount: Int
    ) -> [Float] {
        let outLen = numFrames * hopSize
        var fullOut = [Float](repeating: 0.0, count: outLen)
        let memLen = fftSize - hopSize
        var synthMem = [Float](repeating: 0.0, count: memLen)
        let localHalfN = halfN
        let localHop = hopSize
        let localFreqBins = freqBins

        specRe.withUnsafeBufferPointer { srB in
            specIm.withUnsafeBufferPointer { siB in
                window.withUnsafeBufferPointer { winB in
                    frameBuf.withUnsafeMutableBufferPointer { fB in
                        inReal.withUnsafeMutableBufferPointer { irB in
                            inImag.withUnsafeMutableBufferPointer { iiB in
                                outReal.withUnsafeMutableBufferPointer { orB in
                                    outImag.withUnsafeMutableBufferPointer { oiB in
                                        fullOut.withUnsafeMutableBufferPointer { dstB in
                                            guard let srP = srB.baseAddress,
                                                  let siP = siB.baseAddress,
                                                  let winP = winB.baseAddress,
                                                  let fP = fB.baseAddress,
                                                  let irP = irB.baseAddress,
                                                  let iiP = iiB.baseAddress,
                                                  let orP = orB.baseAddress,
                                                  let oiP = oiB.baseAddress,
                                                  let dstP = dstB.baseAddress else { return }

                                            for t in 0..<numFrames {
                                                let base = t * localFreqBins
                                                irP[0] = srP[base]
                                                iiP[0] = srP[base + localHalfN]
                                                for k in 1..<localHalfN {
                                                    irP[k] = srP[base + k]
                                                    iiP[k] = siP[base + k]
                                                }

                                                vDSP_DFT_Execute(invSetup, irP, iiP, orP, oiP)

                                                // `wnorm = 1 / fftSize` was already applied in analysis,
                                                // and `vDSP_DFT_zrop` inverse returns unnormalized sum.
                                                for k in 0..<localHalfN {
                                                    let i0 = k * 2
                                                    let i1 = i0 + 1
                                                    fP[i0] = orP[k] * winP[i0]
                                                    fP[i1] = oiP[k] * winP[i1]
                                                }

                                                let outBase = t * localHop
                                                for i in 0..<localHop {
                                                    let val = fP[i] + synthMem[i]
                                                    dstP[outBase + i] = val.isFinite ? val : 0.0
                                                }

                                                let split = memLen - localHop
                                                if split > 0 {
                                                    for i in 0..<split {
                                                        synthMem[i] = synthMem[i + localHop] + fP[localHop + i]
                                                    }
                                                }
                                                for i in 0..<localHop {
                                                    synthMem[split + i] = fP[localHop + split + i]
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

        let latencyDelay = fftSize - hopSize
        var trimmed = [Float](repeating: 0.0, count: origFrameCount)
        let copyCount = max(0, min(origFrameCount, outLen - latencyDelay))
        if copyCount > 0 {
            for i in 0..<copyCount {
                trimmed[i] = fullOut[latencyDelay + i]
            }
        }
        return trimmed
    }

    /// Computes `libDF`-exact causal exponentially-normalized ERB (`[numFrames * nbErb]`) and
    /// complex unit-norm (`[numFrames * nbDf]` Re/Im) features, then shifts left by `convLookahead`
    /// frames matching `DfNet.pad_feat = ConstantPad2d((0, 0, -conv_lookahead, conv_lookahead), 0.0)`.
    internal func extractShiftedFeatures(
        specRe: [Float],
        specIm: [Float],
        numFrames: Int
    ) -> (featErb: [Float], featSpecRe: [Float], featSpecIm: [Float]) {
        let nbErb = config.nbErb
        let nbDf = config.nbDf
        let alpha = config.normAlpha
        let oneMinusAlpha = 1.0 - alpha

        var meanState = [Float](repeating: 0.0, count: nbErb)
        if nbErb > 1 {
            let step = (Self.meanNormInitMax - Self.meanNormInitMin) / Float(nbErb - 1)
            for b in 0..<nbErb {
                meanState[b] = Self.meanNormInitMin + Float(b) * step
            }
        } else {
            meanState[0] = Self.meanNormInitMin
        }

        var unitState = [Float](repeating: 0.0, count: nbDf)
        if nbDf > 1 {
            let step = (Self.unitNormInitMax - Self.unitNormInitMin) / Float(nbDf - 1)
            for f in 0..<nbDf {
                unitState[f] = Self.unitNormInitMin + Float(f) * step
            }
        } else {
            unitState[0] = Self.unitNormInitMin
        }

        var rawErb = [Float](repeating: 0.0, count: numFrames * nbErb)
        var rawSpecRe = [Float](repeating: 0.0, count: numFrames * nbDf)
        var rawSpecIm = [Float](repeating: 0.0, count: numFrames * nbDf)
        let widths = config.erbWidths
        let localFreqBins = freqBins

        for t in 0..<numFrames {
            let specBase = t * localFreqBins
            let erbBase = t * nbErb
            var binCursor = 0
            for b in 0..<nbErb {
                let w = widths[b]
                var bandSum: Float = 0.0
                for j in 0..<w {
                    let re = specRe[specBase + binCursor + j]
                    let im = specIm[specBase + binCursor + j]
                    bandSum += re * re + im * im
                }
                binCursor += w
                let avgE = bandSum / Float(w)
                let db = log10f(avgE + 1e-10) * 10.0
                let st = db * oneMinusAlpha + meanState[b] * alpha
                meanState[b] = st
                rawErb[erbBase + b] = (db - st) / 40.0
            }

            let dfBase = t * nbDf
            for f in 0..<nbDf {
                let re = specRe[specBase + f]
                let im = specIm[specBase + f]
                let mag = hypotf(re, im)
                let st = mag * oneMinusAlpha + unitState[f] * alpha
                unitState[f] = st
                let invSqrt = 1.0 / sqrtf(max(st, 1e-20))
                rawSpecRe[dfBase + f] = re * invSqrt
                rawSpecIm[dfBase + f] = im * invSqrt
            }
        }

        let lookahead = config.convLookahead
        guard lookahead > 0 else {
            return (rawErb, rawSpecRe, rawSpecIm)
        }

        var shiftedErb = [Float](repeating: 0.0, count: numFrames * nbErb)
        var shiftedRe = [Float](repeating: 0.0, count: numFrames * nbDf)
        var shiftedIm = [Float](repeating: 0.0, count: numFrames * nbDf)
        let validFrames = max(0, numFrames - lookahead)
        for t in 0..<validFrames {
            let srcT = t + lookahead
            let dstErb = t * nbErb
            let srcErb = srcT * nbErb
            for b in 0..<nbErb {
                shiftedErb[dstErb + b] = rawErb[srcErb + b]
            }
            let dstDf = t * nbDf
            let srcDf = srcT * nbDf
            for f in 0..<nbDf {
                shiftedRe[dstDf + f] = rawSpecRe[srcDf + f]
                shiftedIm[dstDf + f] = rawSpecIm[srcDf + f]
            }
        }
        return (shiftedErb, shiftedRe, shiftedIm)
    }

    /// Applies DeepFilterNet3's dual-stage spectral enhancement:
    /// - Bins `0 ..< nbDf`: 5-tap complex multi-frame Deep Filtering (`conj = false`) on raw `spec`.
    /// - Bins `nbDf ..< freqBins`: smooth ERB band gain mask multiplication on raw `spec`.
    /// - Optional `attenuationLimitDb` wet/dry floor blend matching `enhance.py`.
    internal func applyEnhancement(
        specRe: [Float],
        specIm: [Float],
        erbMasks: [Float],
        dfCoefs: [Float],
        numFrames: Int,
        attenuationLimitDb: Float? = nil
    ) -> (outRe: [Float], outIm: [Float]) {
        let localFreqBins = freqBins
        let nbErb = config.nbErb
        let nbDf = config.nbDf
        let dfOrder = config.dfOrder
        let dfLookahead = config.dfLookahead
        let coefStrideF = dfOrder * 2
        let coefStrideT = nbDf * coefStrideF
        let totalTF = numFrames * localFreqBins

        var outRe = [Float](repeating: 0.0, count: totalTF)
        var outIm = [Float](repeating: 0.0, count: totalTF)

        let startOffset = -(dfOrder - 1 - dfLookahead) // -2 for order=5, lookahead=2

        for t in 0..<numFrames {
            let outBase = t * localFreqBins
            let maskBase = t * nbErb
            let coefBaseT = t * coefStrideT

            // 1. Low/mid bins [0 ..< nbDf]: complex multi-frame Deep Filtering.
            for f in 0..<nbDf {
                var sumRe: Float = 0.0
                var sumIm: Float = 0.0
                let cBase = coefBaseT + f * coefStrideF
                for o in 0..<dfOrder {
                    let srcT = t + startOffset + o
                    if srcT < 0 || srcT >= numFrames { continue }
                    let sIdx = srcT * localFreqBins + f
                    let sr = specRe[sIdx]
                    let si = specIm[sIdx]
                    let cr = dfCoefs[cBase + o * 2]
                    let ci = dfCoefs[cBase + o * 2 + 1]
                    sumRe += sr * cr - si * ci
                    sumIm += sr * ci + si * cr
                }
                outRe[outBase + f] = sumRe.isFinite ? sumRe : 0.0
                outIm[outBase + f] = sumIm.isFinite ? sumIm : 0.0
            }

            // 2. High bins [nbDf ..< freqBins]: smooth ERB band gain mask.
            for f in nbDf..<localFreqBins {
                let gain = erbMasks[maskBase + bandOfBin[f]]
                let safeG: Float = gain.isFinite ? min(1.0, max(0.0, gain)) : 0.0
                let nr = specRe[outBase + f] * safeG
                let ni = specIm[outBase + f] * safeG
                outRe[outBase + f] = nr.isFinite ? nr : 0.0
                outIm[outBase + f] = ni.isFinite ? ni : 0.0
            }
        }

        if let attenDb = attenuationLimitDb, attenDb.isFinite, abs(attenDb) > 0.0 {
            let lim = powf(10.0, -abs(attenDb) / 20.0)
            let oneMinusLim = 1.0 - lim
            for i in 0..<totalTF {
                outRe[i] = specRe[i] * lim + outRe[i] * oneMinusLim
                outIm[i] = specIm[i] * lim + outIm[i] * oneMinusLim
            }
        }

        return (outRe, outIm)
    }
}

/// Offline 48 kHz full-band neural vocal denoiser powered by DeepFilterNet3 on Apple 27 `CoreAI`
/// and `Accelerate`. Carries all 5 GRU hidden states across chunk boundaries for bit-exact
/// whole-recording recurrence with zero boundary resets.
public final class CoreAIDeepFilterNet3Enhancer: Sendable {
    public init() {}

    public static func purgeCompiledCache(for modelURL: URL) {
        #if canImport(CoreAI)
        try? AIModelCache.default.deleteEntries(for: modelURL)
        #else
        _ = modelURL
        #endif
    }

    public func enhanceVocal(
        inputMonoURL: URL,
        outputMonoURL: URL,
        modelURL: URL,
        config: DFNet3ModelConfig = .default48k,
        outputSampleRateHz: Int = 48_000,
        attenuationLimitDb: Float? = nil,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> VocalDenoiseResult {
        #if !canImport(CoreAI)
        _ = (inputMonoURL, outputMonoURL, modelURL, config, outputSampleRateHz, attenuationLimitDb, onProgress)
        throw VocalDenoiseError.unsupportedOnSimulator
        #else
        let startTime = ContinuousClock.now
        try DFNet3DSPProcessor.validate(config: config)
        guard outputSampleRateHz > 0 else {
            throw VocalDenoiseError.invalidConfig("outputSampleRateHz must be positive.")
        }
        try Task.checkCancellation()

        onProgress?(0.02, "Reading vocal audio")
        var monoNative: LoadedMonoAudio?
        do {
            monoNative = try OfflineAudioIO.readMonoNative(from: inputMonoURL)
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }
        guard let loadedNative = monoNative, loadedNative.sourceFrameCount > 0 else {
            throw VocalDenoiseError.invalidAudio("Input vocal audio file is empty.")
        }
        let sourceFrameCount = loadedNative.sourceFrameCount
        let sourceSampleRateHz = loadedNative.sourceSampleRateHz

        let targetFrames = OfflineAudioIO.targetFrameCount(
            sourceFrames: sourceFrameCount,
            sourceSampleRateHz: sourceSampleRateHz,
            outputSampleRateHz: outputSampleRateHz
        )

        onProgress?(0.05, "Loading DeepFilterNet3 model")
        try Task.checkCancellation()
        let (model, fn) = try await Self.loadSpecializedFunction(
            at: modelURL,
            functionName: config.functionName
        )

        onProgress?(0.10, "Analyzing 48 kHz spectrum")
        let modelFrames = OfflineAudioIO.targetFrameCount(
            sourceFrames: sourceFrameCount,
            sourceSampleRateHz: sourceSampleRateHz,
            outputSampleRateHz: config.sampleRateHz
        )
        var analysisInput: [Float]
        do {
            analysisInput = try OfflineAudioIO.resampleMono(
                loadedNative.samples,
                fromRate: sourceSampleRateHz,
                toRate: Double(config.sampleRateHz),
                targetFrames: modelFrames
            )
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }
        monoNative = nil

        // Normalize quiet built-in mic recordings into DeepFilterNet3's nominal -6 dBFS
        // training envelope (capped at +24 dB) before STFT so libDF's fixed UNIT_NORM_INIT
        // and -100 dB ERB power floor never suppress soft opening singing phrases; divide
        // back by the exact same scalar after iSTFT for strictly unity output gain.
        var peak: Float = 0.0
        if !analysisInput.isEmpty {
            vDSP_maxmgv(analysisInput, 1, &peak, vDSP_Length(analysisInput.count))
        }
        let preGain: Float = (peak.isFinite && peak >= 1e-4 && peak < 0.5)
            ? min(16.0, 0.5 / peak)
            : 1.0
        if preGain > 1.0, !analysisInput.isEmpty {
            var gain = preGain
            analysisInput.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                vDSP_vsmul(base, 1, &gain, base, 1, vDSP_Length(buf.count))
            }
        }

        let dsp = try DFNet3DSPProcessor(config: config)
        var (specRe, specIm, numFrames) = dsp.analyzeWithLatencyPad(analysisInput)
        analysisInput = []
        var (featErb, featSpecRe, featSpecIm) = dsp.extractShiftedFeatures(
            specRe: specRe,
            specIm: specIm,
            numFrames: numFrames
        )

        let chunkFrames = config.chunkFrames
        let chunkCount = max(1, (numFrames + chunkFrames - 1) / chunkFrames)
        let nbErb = config.nbErb
        let nbDf = config.nbDf
        let coefPerFrame = nbDf * config.dfOrder * 2
        let hiddenCount = 5 * 256

        var allMasks = [Float](repeating: 0.0, count: numFrames * nbErb)
        var allCoefs = [Float](repeating: 0.0, count: numFrames * coefPerFrame)

        let erbChunkFrames = chunkFrames + 2
        let specChunkFrames = chunkFrames + 6
        var erbChunkBuf = [Float](repeating: 0.0, count: erbChunkFrames * nbErb)
        var specChunkBuf = [Float](repeating: 0.0, count: 2 * specChunkFrames * nbDf)
        var hiddenState = [Float](repeating: 0.0, count: hiddenCount)
        var maskChunkOut = [Float](repeating: 0.0, count: chunkFrames * nbErb)
        var coefChunkOut = [Float](repeating: 0.0, count: chunkFrames * coefPerFrame)

        var erbND = NDArray(shape: [1, 1, erbChunkFrames, nbErb], scalarType: .float32)
        var specND = NDArray(shape: [1, 2, specChunkFrames, nbDf], scalarType: .float32)
        var hiddenND = NDArray(shape: [5, 1, 256], scalarType: .float32)

        for chunkIdx in 0..<chunkCount {
            try Task.checkCancellation()
            onProgress?(
                0.15 + 0.75 * (Double(chunkIdx) / Double(chunkCount)),
                "Denoising chunk \(chunkIdx + 1)/\(chunkCount)"
            )

            let t0 = chunkIdx * chunkFrames

            // Fill feat_erb_pad [1, 1, S + 2, 32] from shifted featErb[t0 - 2 ..< t0 + S].
            for dt in 0..<erbChunkFrames {
                let srcT = t0 - 2 + dt
                let dstBase = dt * nbErb
                if srcT >= 0 && srcT < numFrames {
                    let srcBase = srcT * nbErb
                    for b in 0..<nbErb {
                        erbChunkBuf[dstBase + b] = featErb[srcBase + b]
                    }
                } else {
                    for b in 0..<nbErb {
                        erbChunkBuf[dstBase + b] = 0.0
                    }
                }
            }

            // Fill feat_spec_pad [1, 2, S + 6, 96] from shifted featSpec[t0 - 6 ..< t0 + S].
            let chStride = specChunkFrames * nbDf
            for dt in 0..<specChunkFrames {
                let srcT = t0 - 6 + dt
                let dstBase = dt * nbDf
                if srcT >= 0 && srcT < numFrames {
                    let srcBase = srcT * nbDf
                    for f in 0..<nbDf {
                        specChunkBuf[dstBase + f] = featSpecRe[srcBase + f]
                        specChunkBuf[chStride + dstBase + f] = featSpecIm[srcBase + f]
                    }
                } else {
                    for f in 0..<nbDf {
                        specChunkBuf[dstBase + f] = 0.0
                        specChunkBuf[chStride + dstBase + f] = 0.0
                    }
                }
            }

            try Self.copyToNDArray(erbChunkBuf, expectedShape: [1, 1, erbChunkFrames, nbErb], into: &erbND)
            try Self.copyToNDArray(specChunkBuf, expectedShape: [1, 2, specChunkFrames, nbDf], into: &specND)
            try Self.copyToNDArray(hiddenState, expectedShape: [5, 1, 256], into: &hiddenND)

            var outputs: InferenceFunction.Outputs
            do {
                outputs = try await fn.run(inputs: [
                    config.featErbInputName: erbND,
                    config.featSpecInputName: specND,
                    config.hiddenInputName: hiddenND,
                ])
            } catch {
                throw VocalDenoiseError.inferenceFailed("CoreAI DeepFilterNet3 inference failed on chunk \(chunkIdx + 1).")
            }

            guard let maskVal = outputs.remove(config.erbMaskOutputName), let maskND = maskVal.ndArray else {
                throw VocalDenoiseError.inferenceFailed("Missing output tensor '\(config.erbMaskOutputName)'.")
            }
            guard let coefVal = outputs.remove(config.dfCoefsOutputName), let coefND = coefVal.ndArray else {
                throw VocalDenoiseError.inferenceFailed("Missing output tensor '\(config.dfCoefsOutputName)'.")
            }
            guard let hVal = outputs.remove(config.hiddenOutputName), let hND = hVal.ndArray else {
                throw VocalDenoiseError.inferenceFailed("Missing output tensor '\(config.hiddenOutputName)'.")
            }

            try Self.copyFromNDArray(maskND, expectedShape: [1, 1, chunkFrames, nbErb], into: &maskChunkOut)
            try Self.copyFromNDArray(coefND, expectedShape: [1, chunkFrames, nbDf, config.dfOrder * 2], into: &coefChunkOut)
            try Self.copyFromNDArray(hND, expectedShape: [5, 1, 256], into: &hiddenState)

            let validFrames = min(chunkFrames, numFrames - t0)
            if validFrames > 0 {
                let dstMaskOff = t0 * nbErb
                let maskCopyCount = validFrames * nbErb
                for i in 0..<maskCopyCount {
                    allMasks[dstMaskOff + i] = maskChunkOut[i]
                }
                let dstCoefOff = t0 * coefPerFrame
                let coefCopyCount = validFrames * coefPerFrame
                for i in 0..<coefCopyCount {
                    allCoefs[dstCoefOff + i] = coefChunkOut[i]
                }
            }
        }

        _ = model
        featErb = []
        featSpecRe = []
        featSpecIm = []

        try Task.checkCancellation()
        onProgress?(0.92, "Synthesizing 48 kHz clean vocal")
        var (enhRe, enhIm) = dsp.applyEnhancement(
            specRe: specRe,
            specIm: specIm,
            erbMasks: allMasks,
            dfCoefs: allCoefs,
            numFrames: numFrames,
            attenuationLimitDb: attenuationLimitDb
        )
        specRe = []
        specIm = []
        allMasks = []
        allCoefs = []

        var enhancedAtModelRate = dsp.synthesizeAndTrim(
            specRe: enhRe,
            specIm: enhIm,
            numFrames: numFrames,
            origFrameCount: modelFrames
        )
        enhRe = []
        enhIm = []
        if preGain > 1.0, !enhancedAtModelRate.isEmpty {
            var invGain = 1.0 / preGain
            enhancedAtModelRate.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                vDSP_vsmul(base, 1, &invGain, base, 1, vDSP_Length(buf.count))
            }
        }

        let outMono: [Float]
        do {
            outMono = try OfflineAudioIO.resampleMono(
                enhancedAtModelRate,
                fromRate: Double(config.sampleRateHz),
                toRate: Double(outputSampleRateHz),
                targetFrames: targetFrames
            )
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        onProgress?(0.97, "Saving denoised vocal")
        do {
            try WavFloat32Writer.writeMono(
                outMono,
                sampleRateHz: outputSampleRateHz,
                to: outputMonoURL
            )
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        let elapsed = Self.elapsedSeconds(since: startTime)
        onProgress?(1.0, "Done")
        return VocalDenoiseResult(
            outputURL: outputMonoURL,
            sampleRateHz: outputSampleRateHz,
            frameCount: targetFrames,
            chunkCount: chunkCount,
            elapsedSeconds: elapsed
        )
        #endif
    }

    // MARK: - CoreAI specialization & NDArray helpers

    #if canImport(CoreAI)
    private static func loadSpecializedFunction(
        at modelURL: URL,
        functionName: String
    ) async throws -> (AIModel, InferenceFunction) {
        let candidates: [SpecializationOptions] = [
            SpecializationOptions(preferredComputeUnitKind: .gpu),
            SpecializationOptions(preferredComputeUnitKind: .neuralEngine),
            .default,
        ]
        var lastError: Error?
        for options in candidates {
            try Task.checkCancellation()
            do {
                let model = try await AIModel.specialize(
                    contentsOf: modelURL,
                    options: options,
                    cache: .default,
                    cachePolicy: .persistent
                )
                guard let loaded = try model.loadFunction(named: functionName) else {
                    throw VocalDenoiseError.modelLoadFailed("Model function '\(functionName)' not found.")
                }
                return (model, loaded)
            } catch is CancellationError {
                throw CancellationError()
            } catch let err as VocalDenoiseError {
                throw err
            } catch {
                lastError = error
                continue
            }
        }
        let detail = lastError.map { " (\($0.localizedDescription))" } ?? ""
        throw VocalDenoiseError.modelLoadFailed("Failed to specialize CoreAI DeepFilterNet3 model\(detail).")
    }

    private static func expectedContiguousStrides(for shape: [Int]) -> [Int] {
        var strides = [Int](repeating: 1, count: shape.count)
        var acc = 1
        for i in stride(from: shape.count - 1, through: 0, by: -1) {
            strides[i] = acc
            acc *= max(1, shape[i])
        }
        return strides
    }

    private static func isContiguous(_ strides: Span<Int>, matching contig: [Int]) -> Bool {
        guard strides.count == contig.count else { return false }
        for i in 0..<contig.count {
            if strides[i] != contig[i] { return false }
        }
        return true
    }

    internal static func copyToNDArray(
        _ source: [Float],
        expectedShape: [Int],
        into destND: inout NDArray
    ) throws {
        guard destND.shape == expectedShape else {
            throw VocalDenoiseError.inferenceFailed("Unexpected input tensor shape \(destND.shape), expected \(expectedShape).")
        }
        guard destND.scalarType == .float32 else {
            throw VocalDenoiseError.inferenceFailed("Unexpected input tensor scalar type.")
        }
        let total = expectedShape.reduce(1, *)
        guard source.count >= total else {
            throw VocalDenoiseError.inferenceFailed("Input tensor buffer is smaller than expected.")
        }
        let contig = expectedContiguousStrides(for: expectedShape)
        let mv = destND.mutableView(as: Float.self)
        try mv.withUnsafeMutablePointer { dst, _, strides in
            guard strides.count == expectedShape.count else {
                throw VocalDenoiseError.inferenceFailed("Unexpected input tensor stride rank.")
            }
            try source.withUnsafeBufferPointer { srcB in
                guard let src = srcB.baseAddress else { return }
                if isContiguous(strides, matching: contig) {
                    dst.update(from: src, count: total)
                } else if expectedShape.count == 4 {
                    let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2], d3 = expectedShape[3]
                    let s0 = strides[0], s1 = strides[1], s2 = strides[2], s3 = strides[3]
                    var idx = 0
                    for i0 in 0..<d0 {
                        for i1 in 0..<d1 {
                            for i2 in 0..<d2 {
                                let base = i0 * s0 + i1 * s1 + i2 * s2
                                for i3 in 0..<d3 {
                                    dst[base + i3 * s3] = src[idx]
                                    idx += 1
                                }
                            }
                        }
                    }
                } else if expectedShape.count == 3 {
                    let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2]
                    let s0 = strides[0], s1 = strides[1], s2 = strides[2]
                    var idx = 0
                    for i0 in 0..<d0 {
                        for i1 in 0..<d1 {
                            let base = i0 * s0 + i1 * s1
                            for i2 in 0..<d2 {
                                dst[base + i2 * s2] = src[idx]
                                idx += 1
                            }
                        }
                    }
                } else {
                    throw VocalDenoiseError.inferenceFailed("Unsupported non-contiguous input tensor rank.")
                }
            }
        }
    }

    internal static func copyFromNDArray(
        _ outND: NDArray,
        expectedShape: [Int],
        into dest: inout [Float]
    ) throws {
        guard outND.shape == expectedShape else {
            throw VocalDenoiseError.inferenceFailed("Unexpected output tensor shape \(outND.shape), expected \(expectedShape).")
        }
        let total = expectedShape.reduce(1, *)
        if dest.count != total {
            dest = [Float](repeating: 0.0, count: total)
        }
        let contig = expectedContiguousStrides(for: expectedShape)

        switch outND.scalarType {
        case .float32:
            let view = outND.view(as: Float.self)
            try view.withUnsafePointer { ptr, _, strides in
                guard strides.count == expectedShape.count else {
                    throw VocalDenoiseError.inferenceFailed("Unexpected output tensor stride rank.")
                }
                try dest.withUnsafeMutableBufferPointer { dstB in
                    guard let dst = dstB.baseAddress else { return }
                    if isContiguous(strides, matching: contig) {
                        dst.update(from: ptr, count: total)
                    } else if expectedShape.count == 4 {
                        let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2], d3 = expectedShape[3]
                        let s0 = strides[0], s1 = strides[1], s2 = strides[2], s3 = strides[3]
                        var idx = 0
                        for i0 in 0..<d0 {
                            for i1 in 0..<d1 {
                                for i2 in 0..<d2 {
                                    let base = i0 * s0 + i1 * s1 + i2 * s2
                                    for i3 in 0..<d3 {
                                        dst[idx] = ptr[base + i3 * s3]
                                        idx += 1
                                    }
                                }
                            }
                        }
                    } else if expectedShape.count == 3 {
                        let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2]
                        let s0 = strides[0], s1 = strides[1], s2 = strides[2]
                        var idx = 0
                        for i0 in 0..<d0 {
                            for i1 in 0..<d1 {
                                let base = i0 * s0 + i1 * s1
                                for i2 in 0..<d2 {
                                    dst[idx] = ptr[base + i2 * s2]
                                    idx += 1
                                }
                            }
                        }
                    } else {
                        throw VocalDenoiseError.inferenceFailed("Unsupported non-contiguous output tensor rank.")
                    }
                }
            }
        #if arch(arm64)
        case .float16:
            let view = outND.view(as: Float16.self)
            try view.withUnsafePointer { ptr, _, strides in
                guard strides.count == expectedShape.count else {
                    throw VocalDenoiseError.inferenceFailed("Unexpected output tensor stride rank.")
                }
                try dest.withUnsafeMutableBufferPointer { dstB in
                    guard let dst = dstB.baseAddress else { return }
                    if isContiguous(strides, matching: contig) {
                        for i in 0..<total {
                            dst[i] = Float(ptr[i])
                        }
                    } else if expectedShape.count == 4 {
                        let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2], d3 = expectedShape[3]
                        let s0 = strides[0], s1 = strides[1], s2 = strides[2], s3 = strides[3]
                        var idx = 0
                        for i0 in 0..<d0 {
                            for i1 in 0..<d1 {
                                for i2 in 0..<d2 {
                                    let base = i0 * s0 + i1 * s1 + i2 * s2
                                    for i3 in 0..<d3 {
                                        dst[idx] = Float(ptr[base + i3 * s3])
                                        idx += 1
                                    }
                                }
                            }
                        }
                    } else if expectedShape.count == 3 {
                        let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2]
                        let s0 = strides[0], s1 = strides[1], s2 = strides[2]
                        var idx = 0
                        for i0 in 0..<d0 {
                            for i1 in 0..<d1 {
                                let base = i0 * s0 + i1 * s1
                                for i2 in 0..<d2 {
                                    dst[idx] = Float(ptr[base + i2 * s2])
                                    idx += 1
                                }
                            }
                        }
                    } else {
                        throw VocalDenoiseError.inferenceFailed("Unsupported non-contiguous output tensor rank.")
                    }
                }
            }
        #endif
        default:
            throw VocalDenoiseError.inferenceFailed("Unsupported output tensor scalar type.")
        }
    }
    #endif

    private static func mapIOError(_ error: OfflineAudioIOError) -> VocalDenoiseError {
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
