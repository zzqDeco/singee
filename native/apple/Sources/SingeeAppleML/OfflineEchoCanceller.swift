// SPDX-License-Identifier: Apache-2.0

import Accelerate
import AVFAudio
import Foundation

/// Tuning parameters for offline stereo-reference speaker bleed cancellation.
public struct EchoCancellationOptions: Sendable, Equatable {
    /// Optional delay hint in milliseconds (positive means `vocal` lags `bgm`).
    public var hintDelayMs: Double?
    /// Minimum GCC-PHAT peak z-score required to treat a window as containing acoustic bleed.
    public var minPeakZScore: Double
    /// Number of 256-sample PBFDAF partitions at 48 kHz (40 partitions ≈ 213 ms tail).
    public var tailPartitions: Int

    public init(
        hintDelayMs: Double? = nil,
        minPeakZScore: Double = 8.0,
        tailPartitions: Int = 40
    ) {
        self.hintDelayMs = hintDelayMs
        self.minPeakZScore = minPeakZScore
        self.tailPartitions = tailPartitions
    }
}

/// Summary and diagnostics produced by `OfflineEchoCanceller`.
public struct EchoCancellationResult: Sendable, Equatable {
    public let detectedBleed: Bool
    /// Estimated acoustic delay in milliseconds (positive when `vocal` lags `bgm`).
    public let estimatedDelayMs: Double
    /// Estimated acoustic delay in samples at 48 kHz.
    public let estimatedDelaySamples: Int
    public let peakZScore: Double
    public let erleDb: Double
    public let outputFrameCount: Int
    /// Written mono 48 kHz float32 WAV URL, or `nil` when `detectedBleed == false`.
    public let outputURL: URL?

    public init(
        detectedBleed: Bool,
        estimatedDelayMs: Double,
        estimatedDelaySamples: Int,
        peakZScore: Double,
        erleDb: Double,
        outputFrameCount: Int,
        outputURL: URL?
    ) {
        self.detectedBleed = detectedBleed
        self.estimatedDelayMs = estimatedDelayMs
        self.estimatedDelaySamples = estimatedDelaySamples
        self.peakZScore = peakZScore
        self.erleDb = erleDb
        self.outputFrameCount = outputFrameCount
        self.outputURL = outputURL
    }
}

/// Errors thrown by `OfflineEchoCanceller`.
public enum EchoCancellationError: Error, Sendable, Equatable {
    case invalidAudio(String)
    case ioFailure(String)
}

/// Offline stereo-reference speaker-bleed canceller combining multi-window GCC-PHAT
/// delay estimation with a multi-pass, double-talk-protected, gradient-constrained
/// stereo PBFDAF in `Accelerate` `vDSP`. Requires zero ML model packs.
public final class OfflineEchoCanceller: Sendable {
    private static let sampleRateHz: Int = 48_000
    private static let downsampleFactor: Int = 3 // 48 kHz -> 16 kHz
    private static let sampleRateLowHz: Double = 16_000.0
    private static let minFrames: Int = 2_048
    private static let hop: Int = 256
    private static let fftSize: Int = 512
    private static let halfFft: Int = 256
    private static let quarterFft: Int = 128
    private static let fftLog2N: vDSP_Length = 9

    public init() {}

    public func cancelEcho(
        vocalURL: URL,
        bgmURL: URL,
        outputURL: URL,
        options: EchoCancellationOptions = EchoCancellationOptions(),
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> EchoCancellationResult {
        try Task.checkCancellation()
        onProgress?(0.02, "Reading audio")

        let vocal: [Float]
        let bgmL: [Float]
        let bgmR: [Float]
        do {
            let loadedVocal = try OfflineAudioIO.readMono(from: vocalURL, targetSampleRateHz: Self.sampleRateHz)
            let loadedBgm = try OfflineAudioIO.readStereo(from: bgmURL, targetSampleRateHz: Self.sampleRateHz)
            vocal = loadedVocal.samples
            bgmL = loadedBgm.left
            bgmR = loadedBgm.right
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        guard vocal.count >= Self.minFrames, bgmL.count >= Self.minFrames, bgmL.count == bgmR.count else {
            throw EchoCancellationError.invalidAudio("Audio tracks must contain at least \(Self.minFrames) frames at 48 kHz.")
        }

        try Task.checkCancellation()
        onProgress?(0.08, "Estimating acoustic delay")

        let delay = try Self.estimateDelay(
            vocal: vocal,
            bgmL: bgmL,
            bgmR: bgmR,
            options: options
        )

        if !delay.detected {
            onProgress?(1.0, "No speaker bleed detected")
            return EchoCancellationResult(
                detectedBleed: false,
                estimatedDelayMs: Double(delay.lagSamples48) * 1000.0 / Double(Self.sampleRateHz),
                estimatedDelaySamples: delay.lagSamples48,
                peakZScore: delay.peakZScore,
                erleDb: 0.0,
                outputFrameCount: 0,
                outputURL: nil
            )
        }

        try Task.checkCancellation()
        let partitions = max(1, min(options.tailPartitions, 256))
        let (cleaned, erleDb) = try Self.runStereoPBFDAF(
            vocal: vocal,
            bgmL: bgmL,
            bgmR: bgmR,
            exactLagSamples: delay.lagSamples48,
            partitions: partitions,
            onProgress: onProgress
        )

        try Task.checkCancellation()
        onProgress?(0.96, "Saving cleaned vocal")
        do {
            try WavFloat32Writer.writeMono(cleaned, sampleRateHz: Self.sampleRateHz, to: outputURL)
        } catch let err as OfflineAudioIOError {
            throw Self.mapIOError(err)
        }

        onProgress?(1.0, "Done")
        return EchoCancellationResult(
            detectedBleed: true,
            estimatedDelayMs: Double(delay.lagSamples48) * 1000.0 / Double(Self.sampleRateHz),
            estimatedDelaySamples: delay.lagSamples48,
            peakZScore: delay.peakZScore,
            erleDb: erleDb,
            outputFrameCount: vocal.count,
            outputURL: outputURL
        )
    }

    // MARK: - Stage 1: Multi-window GCC-PHAT delay estimation

    private struct DelayEstimate {
        let detected: Bool
        let lagSamples48: Int
        let peakZScore: Double
    }

    private struct WindowHit {
        let start16: Int
        let len16: Int
        let lag16: Int
        let zScore: Double
    }

    private static func estimateDelay(
        vocal: [Float],
        bgmL: [Float],
        bgmR: [Float],
        options: EchoCancellationOptions
    ) throws -> DelayEstimate {
        let vocal16 = downsampleMono3x(vocal)
        let bgm16 = downsampleStereoToMono3x(left: bgmL, right: bgmR)
        let commonLen16 = min(vocal16.count, bgm16.count)
        guard commonLen16 >= 64 else {
            return DelayEstimate(detected: false, lagSamples48: 0, peakZScore: 0.0)
        }

        var minLagSec = -2.0
        var maxLagSec = 6.0
        var absHintSec = 0.0
        if let hintMs = options.hintDelayMs, hintMs.isFinite {
            let hintSec = hintMs / 1000.0
            absHintSec = min(12.0, abs(hintSec))
            if hintSec < minLagSec || hintSec > maxLagSec {
                minLagSec = min(minLagSec, hintSec - 2.0)
                maxLagSec = max(maxLagSec, hintSec + 2.0)
            }
        }
        minLagSec = max(-12.0, minLagSec)
        maxLagSec = min(12.0, maxLagSec)

        let tenSec = 160_000
        let twelveSec = 192_000
        let desiredWin = max(tenSec, Int((absHintSec + 4.0) * sampleRateLowHz))
        let windowLen: Int
        let selectedStarts: [Int]

        if commonLen16 < max(twelveSec, desiredWin + 16_000) {
            windowLen = commonLen16
            if windowRMS(bgm16, start: 0, count: windowLen) <= 1e-4 {
                return DelayEstimate(detected: false, lagSamples48: 0, peakZScore: 0.0)
            }
            selectedStarts = [0]
        } else {
            windowLen = desiredWin
            let maxStart = commonLen16 - windowLen
            let candidateCount = 15
            var activeStarts: [Int] = []
            for i in 0..<candidateCount {
                let s = (candidateCount == 1) ? 0 : (i * maxStart) / (candidateCount - 1)
                if activeStarts.last == s { continue }
                if windowRMS(bgm16, start: s, count: windowLen) > 1e-4 {
                    activeStarts.append(s)
                }
            }
            guard !activeStarts.isEmpty else {
                return DelayEstimate(detected: false, lagSamples48: 0, peakZScore: 0.0)
            }
            if activeStarts.count <= 5 {
                selectedStarts = activeStarts
            } else {
                var picked: [Int] = []
                for i in 0..<5 {
                    let idx = (i * (activeStarts.count - 1)) / 4
                    picked.append(activeStarts[idx])
                }
                selectedStarts = picked
            }
        }

        let minLag = max(-(windowLen - 1), Int((minLagSec * sampleRateLowHz).rounded(.down)))
        let maxLag = min(windowLen - 1, Int((maxLagSec * sampleRateLowHz).rounded(.up)))
        guard minLag <= maxLag else {
            return DelayEstimate(detected: false, lagSamples48: 0, peakZScore: 0.0)
        }

        let neededFft = max(2 * windowLen, windowLen + max(abs(minLag), abs(maxLag)) + 1)
        let log2n = nextPowerOfTwoExponent(neededFft)
        let fftLen = 1 << log2n
        let halfLen = fftLen / 2

        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            throw EchoCancellationError.ioFailure("Failed to create FFT setup for delay estimation.")
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var vRe = [Float](repeating: 0, count: halfLen)
        var vIm = [Float](repeating: 0, count: halfLen)
        var bRe = [Float](repeating: 0, count: halfLen)
        var bIm = [Float](repeating: 0, count: halfLen)

        let threshold = options.minPeakZScore.isFinite ? options.minPeakZScore : 8.0
        var bestOverallZ = -1.0
        var bestOverallLag16 = 0
        var passing: [WindowHit] = []

        for start in selectedStarts {
            try Task.checkCancellation()
            let (lag16, zScore) = gccPhatWindow(
                setup: setup,
                log2n: log2n,
                fftLen: fftLen,
                vocal16: vocal16,
                bgm16: bgm16,
                start: start,
                count: windowLen,
                minLag: minLag,
                maxLag: maxLag,
                vRe: &vRe,
                vIm: &vIm,
                bRe: &bRe,
                bIm: &bIm
            )
            if zScore > bestOverallZ {
                bestOverallZ = zScore
                bestOverallLag16 = lag16
            }
            if zScore >= threshold {
                passing.append(WindowHit(start16: start, len16: windowLen, lag16: lag16, zScore: zScore))
            }
        }

        guard !passing.isEmpty else {
            return DelayEstimate(
                detected: false,
                lagSamples48: bestOverallLag16 * downsampleFactor,
                peakZScore: max(0.0, bestOverallZ)
            )
        }

        let sortedLags = passing.map(\.lag16).sorted()
        let medianLag16 = sortedLags[sortedLags.count / 2]

        // Refine on the passing window closest to the median lag (breaking ties by highest z-score).
        let refineWindow = passing.min { a, b in
            let da = abs(a.lag16 - medianLag16)
            let db = abs(b.lag16 - medianLag16)
            if da != db { return da < db }
            return a.zScore > b.zScore
        } ?? passing[0]

        let coarse48 = medianLag16 * downsampleFactor
        let refined48 = refineLag48k(
            vocal: vocal,
            bgmL: bgmL,
            bgmR: bgmR,
            coarseLag: coarse48,
            windowStart48: refineWindow.start16 * downsampleFactor,
            windowLen48: min(refineWindow.len16 * downsampleFactor, 192_000)
        )

        let maxPassingZ = passing.map(\.zScore).max() ?? bestOverallZ
        return DelayEstimate(
            detected: true,
            lagSamples48: refined48,
            peakZScore: maxPassingZ
        )
    }

    private static func gccPhatWindow(
        setup: FFTSetup,
        log2n: vDSP_Length,
        fftLen: Int,
        vocal16: [Float],
        bgm16: [Float],
        start: Int,
        count: Int,
        minLag: Int,
        maxLag: Int,
        vRe: inout [Float],
        vIm: inout [Float],
        bRe: inout [Float],
        bIm: inout [Float]
    ) -> (lag: Int, zScore: Double) {
        let halfLen = fftLen / 2

        var vMean: Double = 0
        var bMean: Double = 0
        for i in 0..<count {
            vMean += Double(vocal16[start + i])
            bMean += Double(bgm16[start + i])
        }
        vMean /= Double(count)
        bMean /= Double(count)
        let vMeanF = Float(vMean)
        let bMeanF = Float(bMean)

        vRe.withUnsafeMutableBufferPointer { vr in
            vIm.withUnsafeMutableBufferPointer { vi in
                bRe.withUnsafeMutableBufferPointer { br in
                    bIm.withUnsafeMutableBufferPointer { bi in
                        guard let vrp = vr.baseAddress, let vip = vi.baseAddress,
                              let brp = br.baseAddress, let bip = bi.baseAddress else { return }
                        vrp.initialize(repeating: 0, count: halfLen)
                        vip.initialize(repeating: 0, count: halfLen)
                        brp.initialize(repeating: 0, count: halfLen)
                        bip.initialize(repeating: 0, count: halfLen)

                        let pairs = count / 2
                        for k in 0..<pairs {
                            let i0 = start + k * 2
                            let i1 = i0 + 1
                            vrp[k] = vocal16[i0] - vMeanF
                            vip[k] = vocal16[i1] - vMeanF
                            brp[k] = bgm16[i0] - bMeanF
                            bip[k] = bgm16[i1] - bMeanF
                        }
                        if (count & 1) == 1 {
                            let last = start + count - 1
                            vrp[pairs] = vocal16[last] - vMeanF
                            brp[pairs] = bgm16[last] - bMeanF
                        }

                        var vSplit = DSPSplitComplex(realp: vrp, imagp: vip)
                        var bSplit = DSPSplitComplex(realp: brp, imagp: bip)
                        vDSP_fft_zrip(setup, &vSplit, 1, log2n, FFTDirection(kFFTDirection_Forward))
                        vDSP_fft_zrip(setup, &bSplit, 1, log2n, FFTDirection(kFFTDirection_Forward))

                        // Zero DC and Nyquist bins to prevent whitening noise floor bias.
                        vrp[0] = 0.0
                        vip[0] = 0.0

                        var maxMagSq: Float = 0.0
                        for k in 1..<halfLen {
                            let re = vrp[k] * brp[k] + vip[k] * bip[k]
                            let im = vip[k] * brp[k] - vrp[k] * bip[k]
                            let magSq = re * re + im * im
                            if magSq > maxMagSq { maxMagSq = magSq }
                            vrp[k] = re
                            vip[k] = im
                        }
                        let eps = max(Float(1e-12), 1e-6 * sqrtf(maxMagSq))
                        for k in 1..<halfLen {
                            let re = vrp[k]
                            let im = vip[k]
                            let invMag = 1.0 / (sqrtf(re * re + im * im) + eps)
                            vrp[k] = re * invMag
                            vip[k] = im * invMag
                        }

                        vDSP_fft_zrip(setup, &vSplit, 1, log2n, FFTDirection(kFFTDirection_Inverse))
                    }
                }
            }
        }

        var sum: Double = 0
        var sumSq: Double = 0
        var maxVal = -Double.infinity
        var minVal = Double.infinity
        var maxValLag = minLag
        var minValLag = minLag
        let totalLags = maxLag - minLag + 1

        vRe.withUnsafeBufferPointer { vr in
            vIm.withUnsafeBufferPointer { vi in
                guard let vrp = vr.baseAddress, let vip = vi.baseAddress else { return }
                for lag in minLag...maxLag {
                    let idx = lag >= 0 ? lag : (fftLen + lag)
                    let val = Double((idx & 1) == 0 ? vrp[idx >> 1] : vip[idx >> 1])
                    sum += val
                    sumSq += val * val
                    if val > maxVal {
                        maxVal = val
                        maxValLag = lag
                    }
                    if val < minVal {
                        minVal = val
                        minValLag = lag
                    }
                }
            }
        }

        let mean = sum / Double(totalLags)
        let variance = max(0.0, (sumSq / Double(totalLags)) - mean * mean)
        let std = sqrt(variance)
        let posDev = abs(maxVal - mean)
        let negDev = abs(minVal - mean)
        let (bestLag, peakDev) = (posDev >= negDev) ? (maxValLag, posDev) : (minValLag, negDev)
        let z = peakDev / (std + 1e-12)
        return (bestLag, z.isFinite ? z : 0.0)
    }

    private static func refineLag48k(
        vocal: [Float],
        bgmL: [Float],
        bgmR: [Float],
        coarseLag: Int,
        windowStart48: Int,
        windowLen48: Int
    ) -> Int {
        let searchRadius = 24
        let bgmCount = bgmL.count
        let bgmStart = max(0, windowStart48 - (coarseLag + searchRadius))
        let bgmEnd = min(bgmCount, windowStart48 + windowLen48 - (coarseLag - searchRadius))
        guard bgmEnd > bgmStart else { return coarseLag }

        var bgmMono = [Float](repeating: 0, count: bgmEnd - bgmStart)
        for i in 0..<bgmMono.count {
            bgmMono[i] = 0.5 * (bgmL[bgmStart + i] + bgmR[bgmStart + i])
        }

        var bestLag = coarseLag
        var bestAbsDot: Float = -1.0

        vocal.withUnsafeBufferPointer { vBuf in
            bgmMono.withUnsafeBufferPointer { bBuf in
                guard let vp = vBuf.baseAddress, let bp = bBuf.baseAddress else { return }
                for d in (coarseLag - searchRadius)...(coarseLag + searchRadius) {
                    let vStart = max(windowStart48, bgmStart + d)
                    let vEnd = min(vocal.count, windowStart48 + windowLen48, bgmEnd + d)
                    let len = vEnd - vStart
                    if len < 256 { continue }
                    let bOff = (vStart - d) - bgmStart
                    var dot: Float = 0.0
                    vDSP_dotpr(vp.advanced(by: vStart), 1, bp.advanced(by: bOff), 1, &dot, vDSP_Length(len))
                    let absDot = abs(dot)
                    if absDot > bestAbsDot {
                        bestAbsDot = absDot
                        bestLag = d
                    }
                }
            }
        }
        return bestLag
    }

    // MARK: - Stage 2: Two-channel gradient-constrained PBFDAF

    private static func runStereoPBFDAF(
        vocal: [Float],
        bgmL: [Float],
        bgmR: [Float],
        exactLagSamples: Int,
        partitions: Int,
        onProgress: (@Sendable (Double, String) -> Void)?
    ) throws -> (output: [Float], erleDb: Double) {
        let vocalCount = vocal.count
        let bgmCount = bgmL.count
        let numBlocks = (vocalCount + hop - 1) / hop
        let shift = exactLagSamples - hop // 256-sample (~5.33 ms) causal pre-cursor cushion

        // Precompute per-block microphone and aligned reference energies for offline DTD.
        var eMic = [Double](repeating: 0, count: numBlocks)
        var eRef = [Double](repeating: 0, count: numBlocks)
        for b in 0..<numBlocks {
            let nBase = b * hop
            var mSum: Double = 0
            var rSum: Double = 0
            let vEnd = min(vocalCount, nBase + hop)
            if vEnd > nBase {
                for n in nBase..<vEnd {
                    let v = Double(vocal[n])
                    mSum += v * v
                }
            }
            // Align reference block directly with `vocal[nBase ..< nBase + hop]` (lag `exactLagSamples`).
            let refStart = nBase - exactLagSamples
            for m in 0..<hop {
                let idx = refStart + m
                if idx >= 0 && idx < bgmCount {
                    let l = Double(bgmL[idx])
                    let r = Double(bgmR[idx])
                    rSum += l * l + r * r
                }
            }
            eMic[b] = mSum
            eRef[b] = rSum
        }

        let positiveRefs = eRef.filter { $0 > 1e-12 }.sorted()
        let medianActiveERef = positiveRefs.isEmpty ? 0.0 : positiveRefs[positiveRefs.count / 2]
        let activeRefThreshold = max(1e-7, 0.05 * medianActiveERef)

        var activeRatios: [Double] = []
        activeRatios.reserveCapacity(numBlocks)
        for b in 0..<numBlocks where eRef[b] > activeRefThreshold {
            activeRatios.append(eMic[b] / (eRef[b] + 1e-12))
        }
        activeRatios.sort()

        let baseRatio: Double
        if activeRatios.isEmpty {
            baseRatio = 1.0
        } else {
            let p30Idx = min(activeRatios.count - 1, max(0, Int((Double(activeRatios.count - 1) * 0.30).rounded())))
            baseRatio = max(1e-12, activeRatios[p30Idx])
        }

        var gates = [Float](repeating: 0.0, count: numBlocks)
        var isLowVocalBlock = [Bool](repeating: false, count: numBlocks)
        for b in 0..<numBlocks where eRef[b] > activeRefThreshold {
            let ratio = eMic[b] / (eRef[b] + 1e-12)
            if ratio <= 1.8 * baseRatio {
                gates[b] = 1.0
                isLowVocalBlock[b] = true
            } else if ratio <= 3.5 * baseRatio {
                gates[b] = 0.2
            } else {
                gates[b] = 0.0
            }
        }

        var vocalPeak: Float = 0.0
        if vocalCount > 0 {
            vDSP_maxmgv(vocal, 1, &vocalPeak, vDSP_Length(vocalCount))
        }
        let safeSampleClamp = max(1.0, min(4.0, 1.5 * vocalPeak))

        guard let setup = vDSP_create_fftsetup(fftLog2N, FFTRadix(kFFTRadix2)) else {
            throw EchoCancellationError.ioFailure("Failed to create 512-point FFT setup for echo cancellation.")
        }
        defer { vDSP_destroy_fftsetup(setup) }

        let totalBins = partitions * halfFft
        var wLRe = [Float](repeating: 0, count: totalBins)
        var wLIm = [Float](repeating: 0, count: totalBins)
        var wRRe = [Float](repeating: 0, count: totalBins)
        var wRIm = [Float](repeating: 0, count: totalBins)

        var xHistLRe = [Float](repeating: 0, count: totalBins)
        var xHistLIm = [Float](repeating: 0, count: totalBins)
        var xHistRRe = [Float](repeating: 0, count: totalBins)
        var xHistRIm = [Float](repeating: 0, count: totalBins)

        var yRe = [Float](repeating: 0, count: halfFft)
        var yIm = [Float](repeating: 0, count: halfFft)
        var eRe = [Float](repeating: 0, count: halfFft)
        var eIm = [Float](repeating: 0, count: halfFft)
        var gRe = [Float](repeating: 0, count: halfFft)
        var gIm = [Float](repeating: 0, count: halfFft)
        var instPower = [Float](repeating: 0, count: halfFft)
        var tmpPower = [Float](repeating: 0, count: halfFft)
        var instPowerNyq: Float = 0.0
        var smoothPower = [Float](repeating: 0, count: halfFft)
        var smoothPowerNyq: Float = 0.0
        var errBlock = [Float](repeating: 0, count: hop)
        var predBlock = [Float](repeating: 0, count: hop)

        let acCount = vDSP_Length(halfFft - 1)
        let fullHalf = vDSP_Length(halfFft)
        var minWeight: Float = -10.0
        var maxWeight: Float = 10.0

        var output = [Float](repeating: 0, count: vocalCount)
        var erleSumMic: Double = 0
        var erleSumErr: Double = 0

        let passMus: [Float] = [0.24, 0.20, 0.02]
        let passLabels = ["Adapting echo filter (pass 1/2)", "Adapting echo filter (pass 2/2)", "Rendering cleaned vocal"]
        let passProgressBase: [Double] = [0.18, 0.48, 0.78]
        let passProgressSpan: [Double] = [0.30, 0.30, 0.16]

        let fwdScale: Float = 0.5
        let invScale: Float = 1.0 / Float(fftSize)
        // Combined scaling for `vDSP_fft_zrip(Inverse)` (N=512) followed by `vDSP_fft_zrip(Forward)` (2x).
        let gradConstraintInvScale: Float = 1.0 / Float(2 * fftSize)

        let totalWorkBlocks = max(1, numBlocks)

        for pass in 0..<3 {
            let mu = passMus[pass]
            let isFinalPass = (pass == 2)
            var head = 0

            // Reset overlap-save input history for each pass while retaining converged filter weights.
            for i in 0..<totalBins {
                xHistLRe[i] = 0
                xHistLIm[i] = 0
                xHistRRe[i] = 0
                xHistRIm[i] = 0
            }
            for k in 0..<halfFft {
                smoothPower[k] = 0
            }
            smoothPowerNyq = 0

            for b in 0..<numBlocks {
                if (b & 63) == 0 {
                    try Task.checkCancellation()
                    let frac = Double(b) / Double(totalWorkBlocks)
                    onProgress?(passProgressBase[pass] + passProgressSpan[pass] * frac, passLabels[pass])
                }

                let nBase = b * hop
                let blockStart = nBase - hop - shift
                let headOff = head * halfFft

                // 1. Load 512-sample overlap-save stereo reference block directly into split-complex slot.
                xHistLRe.withUnsafeMutableBufferPointer { xlRe in
                    xHistLIm.withUnsafeMutableBufferPointer { xlIm in
                        xHistRRe.withUnsafeMutableBufferPointer { xrRe in
                            xHistRIm.withUnsafeMutableBufferPointer { xrIm in
                                guard let xlr = xlRe.baseAddress, let xli = xlIm.baseAddress,
                                      let xrr = xrRe.baseAddress, let xri = xrIm.baseAddress else { return }

                                let dstLR = xlr.advanced(by: headOff)
                                let dstLI = xli.advanced(by: headOff)
                                let dstRR = xrr.advanced(by: headOff)
                                let dstRI = xri.advanced(by: headOff)

                                for k in 0..<halfFft {
                                    let i0 = blockStart + k * 2
                                    let i1 = i0 + 1
                                    if i0 >= 0 && i0 < bgmCount {
                                        dstLR[k] = bgmL[i0]
                                        dstRR[k] = bgmR[i0]
                                    } else {
                                        dstLR[k] = 0
                                        dstRR[k] = 0
                                    }
                                    if i1 >= 0 && i1 < bgmCount {
                                        dstLI[k] = bgmL[i1]
                                        dstRI[k] = bgmR[i1]
                                    } else {
                                        dstLI[k] = 0
                                        dstRI[k] = 0
                                    }
                                }

                                var sL = DSPSplitComplex(realp: dstLR, imagp: dstLI)
                                var sR = DSPSplitComplex(realp: dstRR, imagp: dstRI)
                                vDSP_fft_zrip(setup, &sL, 1, fftLog2N, FFTDirection(kFFTDirection_Forward))
                                vDSP_fft_zrip(setup, &sR, 1, fftLog2N, FFTDirection(kFFTDirection_Forward))

                                for k in 0..<halfFft {
                                    dstLR[k] *= fwdScale
                                    dstLI[k] *= fwdScale
                                    dstRR[k] *= fwdScale
                                    dstRI[k] *= fwdScale
                                }

                                // 2. Compute predicted echo spectrum Y and instantaneous total power across partitions.
                                wLRe.withUnsafeMutableBufferPointer { wlRe in
                                    wLIm.withUnsafeMutableBufferPointer { wlIm in
                                        wRRe.withUnsafeMutableBufferPointer { wrRe in
                                            wRIm.withUnsafeMutableBufferPointer { wrIm in
                                                yRe.withUnsafeMutableBufferPointer { yr in
                                                    yIm.withUnsafeMutableBufferPointer { yi in
                                                        guard let wlr = wlRe.baseAddress, let wli = wlIm.baseAddress,
                                                              let wrr = wrRe.baseAddress, let wri = wrIm.baseAddress,
                                                              let yrp = yr.baseAddress, let yip = yi.baseAddress else { return }

                                                        yrp.initialize(repeating: 0, count: halfFft)
                                                        yip.initialize(repeating: 0, count: halfFft)
                                                        instPowerNyq = 0

                                                        instPower.withUnsafeMutableBufferPointer { ipBuf in
                                                            tmpPower.withUnsafeMutableBufferPointer { tpBuf in
                                                                guard let ipp = ipBuf.baseAddress,
                                                                      let tpp = tpBuf.baseAddress else { return }
                                                                ipp.initialize(repeating: 0, count: halfFft)
                                                                var yAC = DSPSplitComplex(realp: yrp.advanced(by: 1), imagp: yip.advanced(by: 1))

                                                                for p in 0..<partitions {
                                                                    var slot = head - p
                                                                    if slot < 0 { slot += partitions }
                                                                    let xOff = slot * halfFft
                                                                    let wOff = p * halfFft

                                                                    // Packed bin 0: DC in realp[0], Nyquist in imagp[0] (both real).
                                                                    let x0lr = xlr[xOff], x0li = xli[xOff]
                                                                    let x0rr = xrr[xOff], x0ri = xri[xOff]
                                                                    yrp[0] += wlr[wOff] * x0lr + wrr[wOff] * x0rr
                                                                    yip[0] += wli[wOff] * x0li + wri[wOff] * x0ri
                                                                    ipp[0] += x0lr * x0lr + x0rr * x0rr
                                                                    instPowerNyq += x0li * x0li + x0ri * x0ri

                                                                    var xLAC = DSPSplitComplex(realp: xlr.advanced(by: xOff + 1), imagp: xli.advanced(by: xOff + 1))
                                                                    var wLAC = DSPSplitComplex(realp: wlr.advanced(by: wOff + 1), imagp: wli.advanced(by: wOff + 1))
                                                                    vDSP_zvma(&wLAC, 1, &xLAC, 1, &yAC, 1, &yAC, 1, acCount)
                                                                    vDSP_zvmags(&xLAC, 1, tpp, 1, acCount)
                                                                    vDSP_vadd(ipp.advanced(by: 1), 1, tpp, 1, ipp.advanced(by: 1), 1, acCount)

                                                                    var xRAC = DSPSplitComplex(realp: xrr.advanced(by: xOff + 1), imagp: xri.advanced(by: xOff + 1))
                                                                    var wRAC = DSPSplitComplex(realp: wrr.advanced(by: wOff + 1), imagp: wri.advanced(by: wOff + 1))
                                                                    vDSP_zvma(&wRAC, 1, &xRAC, 1, &yAC, 1, &yAC, 1, acCount)
                                                                    vDSP_zvmags(&xRAC, 1, tpp, 1, acCount)
                                                                    vDSP_vadd(ipp.advanced(by: 1), 1, tpp, 1, ipp.advanced(by: 1), 1, acCount)
                                                                }
                                                            }
                                                        }

                                                        var ySplit = DSPSplitComplex(realp: yrp, imagp: yip)
                                                        vDSP_fft_zrip(setup, &ySplit, 1, fftLog2N, FFTDirection(kFFTDirection_Inverse))

                                                        // 3. Overlap-save error (second half of inverse FFT) with predicted-echo energy guard.
                                                        var hasNonFinite = false
                                                        var blockPredEnergy: Double = 0.0
                                                        for k in 0..<quarterFft {
                                                            let m0 = k * 2
                                                            let m1 = m0 + 1
                                                            let y0 = yrp[quarterFft + k] * invScale
                                                            let y1 = yip[quarterFft + k] * invScale
                                                            if !y0.isFinite || !y1.isFinite {
                                                                hasNonFinite = true
                                                            }
                                                            let fy0: Float = y0.isFinite ? y0 : 0.0
                                                            let fy1: Float = y1.isFinite ? y1 : 0.0
                                                            predBlock[m0] = fy0
                                                            predBlock[m1] = fy1
                                                            if nBase + m0 < vocalCount {
                                                                blockPredEnergy += Double(fy0) * Double(fy0)
                                                            }
                                                            if nBase + m1 < vocalCount {
                                                                blockPredEnergy += Double(fy1) * Double(fy1)
                                                            }
                                                        }

                                                        let micE = eMic[b]
                                                        var blockDiverged = false
                                                        let predScale: Float
                                                        if hasNonFinite || blockPredEnergy > 16.0 * micE + 1e-5 {
                                                            predScale = 0.0
                                                            blockDiverged = true
                                                        } else if isFinalPass && blockPredEnergy > 2.0 * micE + 1e-7 {
                                                            predScale = Float(sqrt((2.0 * micE) / blockPredEnergy))
                                                        } else {
                                                            predScale = 1.0
                                                        }

                                                        var maxAbsErr: Float = 0.0
                                                        var blockErrEnergy: Double = 0.0
                                                        for m in 0..<hop {
                                                            let n = nBase + m
                                                            let v: Float = n < vocalCount ? vocal[n] : 0.0
                                                            let raw = v - predScale * predBlock[m]
                                                            if !raw.isFinite {
                                                                hasNonFinite = true
                                                            }
                                                            let e: Float = raw.isFinite ? raw : 0.0
                                                            errBlock[m] = e
                                                            let ae = abs(e)
                                                            if ae > maxAbsErr { maxAbsErr = ae }
                                                            if n < vocalCount {
                                                                blockErrEnergy += Double(e) * Double(e)
                                                            }
                                                        }

                                                        if isFinalPass {
                                                            let fallbackToVocal = hasNonFinite || blockDiverged || blockErrEnergy > 1.5 * micE + 1e-7
                                                            var writtenErrEnergy: Double = 0.0
                                                            for m in 0..<hop {
                                                                let n = nBase + m
                                                                guard n < vocalCount else { break }
                                                                let chosen = fallbackToVocal ? vocal[n] : errBlock[m]
                                                                let clamped = max(-safeSampleClamp, min(safeSampleClamp, chosen))
                                                                output[n] = clamped
                                                                writtenErrEnergy += Double(clamped) * Double(clamped)
                                                            }
                                                            if isLowVocalBlock[b] {
                                                                erleSumMic += micE
                                                                erleSumErr += writtenErrEnergy
                                                            }
                                                        }

                                                        // Update smoothed bin power (guards startup against underestimate).
                                                        var powerSum: Float = 0.0
                                                        if b == 0 {
                                                            for k in 0..<halfFft {
                                                                smoothPower[k] = instPower[k]
                                                                powerSum += instPower[k]
                                                            }
                                                            smoothPowerNyq = instPowerNyq
                                                            powerSum += instPowerNyq
                                                        } else {
                                                            for k in 0..<halfFft {
                                                                let sp = 0.75 * smoothPower[k] + 0.25 * instPower[k]
                                                                smoothPower[k] = sp
                                                                powerSum += sp
                                                            }
                                                            smoothPowerNyq = 0.75 * smoothPowerNyq + 0.25 * instPowerNyq
                                                            powerSum += smoothPowerNyq
                                                        }

                                                        if hasNonFinite {
                                                            wlr.initialize(repeating: 0, count: totalBins)
                                                            wli.initialize(repeating: 0, count: totalBins)
                                                            wrr.initialize(repeating: 0, count: totalBins)
                                                            wri.initialize(repeating: 0, count: totalBins)
                                                            return
                                                        }

                                                        if blockDiverged || blockErrEnergy > max(4.0 * micE, 1e-4) || maxAbsErr > max(2.0, 2.5 * vocalPeak) {
                                                            var damp: Float = 0.5
                                                            let totalLen = vDSP_Length(totalBins)
                                                            vDSP_vsmul(wlr, 1, &damp, wlr, 1, totalLen)
                                                            vDSP_vsmul(wli, 1, &damp, wli, 1, totalLen)
                                                            vDSP_vsmul(wrr, 1, &damp, wrr, 1, totalLen)
                                                            vDSP_vsmul(wri, 1, &damp, wri, 1, totalLen)
                                                            return
                                                        }

                                                        let gate = gates[b]
                                                        guard gate > 0.0, maxAbsErr <= 10.0, eRef[b] > 1e-10 else {
                                                            return
                                                        }

                                                        let meanPower = powerSum / Float(halfFft + 1)
                                                        let reg = max(0.06 * meanPower, 1e-4)
                                                        let binFloor = 0.04 * meanPower
                                                        let muGate = mu * gate * gradConstraintInvScale
                                                        var leak: Float = 1.0 - (1.0e-3 * mu * gate)

                                                        // 4. Error FFT with zero-padded first half [0..<256].
                                                        eRe.withUnsafeMutableBufferPointer { er in
                                                            eIm.withUnsafeMutableBufferPointer { ei in
                                                                gRe.withUnsafeMutableBufferPointer { gr in
                                                                    gIm.withUnsafeMutableBufferPointer { gi in
                                                                        guard let erp = er.baseAddress, let eip = ei.baseAddress,
                                                                              let grp = gr.baseAddress, let gip = gi.baseAddress else { return }

                                                                        erp.initialize(repeating: 0, count: quarterFft)
                                                                        eip.initialize(repeating: 0, count: quarterFft)
                                                                        for k in 0..<quarterFft {
                                                                            erp[quarterFft + k] = errBlock[k * 2]
                                                                            eip[quarterFft + k] = errBlock[k * 2 + 1]
                                                                        }
                                                                        var eSplit = DSPSplitComplex(realp: erp, imagp: eip)
                                                                        vDSP_fft_zrip(setup, &eSplit, 1, fftLog2N, FFTDirection(kFFTDirection_Forward))

                                                                        // Pre-multiply E by forward 0.5 scale and normalized step size.
                                                                        let stepDC = (muGate * fwdScale) / (max(smoothPower[0], instPower[0], binFloor) + reg)
                                                                        let stepNyq = (muGate * fwdScale) / (max(smoothPowerNyq, instPowerNyq, binFloor) + reg)
                                                                        erp[0] *= stepDC
                                                                        eip[0] *= stepNyq
                                                                        for k in 1..<halfFft {
                                                                            let stepK = (muGate * fwdScale) / (max(smoothPower[k], instPower[k], binFloor) + reg)
                                                                            erp[k] *= stepK
                                                                            eip[k] *= stepK
                                                                        }

                                                                        // 5. Gradient-constrained weight update for L and R partitions.
                                                                        var gSplit = DSPSplitComplex(realp: grp, imagp: gip)
                                                                        var eAC = DSPSplitComplex(realp: erp.advanced(by: 1), imagp: eip.advanced(by: 1))
                                                                        var gAC = DSPSplitComplex(realp: grp.advanced(by: 1), imagp: gip.advanced(by: 1))
                                                                        for p in 0..<partitions {
                                                                            var slot = head - p
                                                                            if slot < 0 { slot += partitions }
                                                                            let xOff = slot * halfFft
                                                                            let wOff = p * halfFft

                                                                            // Left channel partition: G = conj(X_L) * (step * E)
                                                                            grp[0] = xlr[xOff] * erp[0]
                                                                            gip[0] = xli[xOff] * eip[0]
                                                                            var xLAC = DSPSplitComplex(realp: xlr.advanced(by: xOff + 1), imagp: xli.advanced(by: xOff + 1))
                                                                            vDSP_zvmul(&xLAC, 1, &eAC, 1, &gAC, 1, acCount, -1)
                                                                            vDSP_fft_zrip(setup, &gSplit, 1, fftLog2N, FFTDirection(kFFTDirection_Inverse))
                                                                            grp.advanced(by: quarterFft).initialize(repeating: 0, count: quarterFft)
                                                                            gip.advanced(by: quarterFft).initialize(repeating: 0, count: quarterFft)
                                                                            vDSP_fft_zrip(setup, &gSplit, 1, fftLog2N, FFTDirection(kFFTDirection_Forward))
                                                                            let dstWLRe = wlr.advanced(by: wOff)
                                                                            let dstWLIm = wli.advanced(by: wOff)
                                                                            vDSP_vsmul(dstWLRe, 1, &leak, dstWLRe, 1, fullHalf)
                                                                            vDSP_vsmul(dstWLIm, 1, &leak, dstWLIm, 1, fullHalf)
                                                                            vDSP_vadd(dstWLRe, 1, grp, 1, dstWLRe, 1, fullHalf)
                                                                            vDSP_vadd(dstWLIm, 1, gip, 1, dstWLIm, 1, fullHalf)
                                                                            vDSP_vclip(dstWLRe, 1, &minWeight, &maxWeight, dstWLRe, 1, fullHalf)
                                                                            vDSP_vclip(dstWLIm, 1, &minWeight, &maxWeight, dstWLIm, 1, fullHalf)

                                                                            // Right channel partition: G = conj(X_R) * (step * E)
                                                                            grp[0] = xrr[xOff] * erp[0]
                                                                            gip[0] = xri[xOff] * eip[0]
                                                                            var xRAC = DSPSplitComplex(realp: xrr.advanced(by: xOff + 1), imagp: xri.advanced(by: xOff + 1))
                                                                            vDSP_zvmul(&xRAC, 1, &eAC, 1, &gAC, 1, acCount, -1)
                                                                            vDSP_fft_zrip(setup, &gSplit, 1, fftLog2N, FFTDirection(kFFTDirection_Inverse))
                                                                            grp.advanced(by: quarterFft).initialize(repeating: 0, count: quarterFft)
                                                                            gip.advanced(by: quarterFft).initialize(repeating: 0, count: quarterFft)
                                                                            vDSP_fft_zrip(setup, &gSplit, 1, fftLog2N, FFTDirection(kFFTDirection_Forward))
                                                                            let dstWRRe = wrr.advanced(by: wOff)
                                                                            let dstWRIm = wri.advanced(by: wOff)
                                                                            vDSP_vsmul(dstWRRe, 1, &leak, dstWRRe, 1, fullHalf)
                                                                            vDSP_vsmul(dstWRIm, 1, &leak, dstWRIm, 1, fullHalf)
                                                                            vDSP_vadd(dstWRRe, 1, grp, 1, dstWRRe, 1, fullHalf)
                                                                            vDSP_vadd(dstWRIm, 1, gip, 1, dstWRIm, 1, fullHalf)
                                                                            vDSP_vclip(dstWRRe, 1, &minWeight, &maxWeight, dstWRRe, 1, fullHalf)
                                                                            vDSP_vclip(dstWRIm, 1, &minWeight, &maxWeight, dstWRIm, 1, fullHalf)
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
                        }
                    }
                }

                head += 1
                if head == partitions { head = 0 }
            }
        }

        let erleDb: Double
        if erleSumMic > 1e-12 {
            let raw = 10.0 * log10((erleSumMic + 1e-12) / (erleSumErr + 1e-12))
            erleDb = raw.isFinite ? max(-30.0, raw) : 0.0
        } else {
            erleDb = 0.0
        }
        return (output, erleDb)
    }

    // MARK: - Small DSP helpers

    private static func downsampleMono3x(_ input: [Float]) -> [Float] {
        let outCount = input.count / 3
        var out = [Float](repeating: 0, count: outCount)
        let inv: Float = 1.0 / 3.0
        for i in 0..<outCount {
            let base = i * 3
            out[i] = (input[base] + input[base + 1] + input[base + 2]) * inv
        }
        return out
    }

    private static func downsampleStereoToMono3x(left: [Float], right: [Float]) -> [Float] {
        let outCount = min(left.count, right.count) / 3
        var out = [Float](repeating: 0, count: outCount)
        let inv: Float = 1.0 / 6.0
        for i in 0..<outCount {
            let base = i * 3
            out[i] = (left[base] + left[base + 1] + left[base + 2]
                + right[base] + right[base + 1] + right[base + 2]) * inv
        }
        return out
    }

    private static func windowRMS(_ signal: [Float], start: Int, count: Int) -> Double {
        guard count > 0, start >= 0, start + count <= signal.count else { return 0.0 }
        var sumSq: Double = 0
        for i in start..<(start + count) {
            let s = Double(signal[i])
            sumSq += s * s
        }
        return sqrt(sumSq / Double(count))
    }

    private static func nextPowerOfTwoExponent(_ n: Int) -> vDSP_Length {
        var exp: vDSP_Length = 1
        var size = 2
        while size < n {
            size <<= 1
            exp += 1
        }
        return exp
    }

    private static func mapIOError(_ error: OfflineAudioIOError) -> EchoCancellationError {
        switch error {
        case .invalidAudio(let msg): return .invalidAudio(msg)
        case .ioFailure(let msg): return .ioFailure(msg)
        }
    }
}
