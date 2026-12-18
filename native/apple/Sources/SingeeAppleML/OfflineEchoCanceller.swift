// SPDX-License-Identifier: Apache-2.0

import Accelerate
import AVFAudio
import Dispatch
import Foundation

/// Tuning parameters for offline stereo-reference speaker bleed cancellation.
public struct EchoCancellationOptions: Sendable, Equatable {
    /// Optional delay hint in milliseconds (positive means `vocal` lags `bgm`).
    public var hintDelayMs: Double?
    /// Minimum GCC-PHAT peak z-score required to treat a window as containing acoustic bleed.
    public var minPeakZScore: Double
    /// Legacy tuning parameter retained for API compatibility; the offline STFT IRLS solver
    /// uses a 7-tap Mid/Side convolutional window (-10.7 ms .. +75 ms) paired with a late-reverb
    /// envelope in the residual echo post-filter.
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
/// delay estimation with a parallel multi-frame Mid/Side STFT Cauchy-IRLS linear filter
/// and a peak-preserving decision-directed Wiener residual echo post-filter in `Accelerate`.
/// Requires zero ML model packs.
public final class OfflineEchoCanceller: Sendable {
    private static let sampleRateHz: Int = 48_000
    private static let downsampleFactor: Int = 3 // 48 kHz -> 16 kHz
    private static let sampleRateLowHz: Double = 16_000.0
    private static let minFrames: Int = 2_048
    private static let stftN: Int = 2_048
    private static let stftHop: Int = 512
    private static let stftHalf: Int = 1_024
    private static let stftBins: Int = 1_025
    private static let stftLog2N: vDSP_Length = 11
    private static let stftPad: Int = 1_536 // stftN - stftHop
    private static let irlsTaps: [Int] = [-1, 0, 1, 2, 3, 4, 5] // -10.7 ms .. +75 ms
    private static let irlsHalfK: Int = 7
    private static let irlsK: Int = 14
    private static let irlsIterations: Int = 4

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
        _ = options.tailPartitions
        let (cleaned, erleDb) = try Self.runStereoSTFTIRLSCanceller(
            vocal: vocal,
            bgmL: bgmL,
            bgmR: bgmR,
            exactLagSamples: delay.lagSamples48,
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

    // MARK: - Stage 2: Offline Mid/Side STFT Cauchy-IRLS + Wiener RES

    private struct UncheckedReadPtr<T>: @unchecked Sendable {
        let base: UnsafePointer<T>
    }

    private struct UncheckedWritePtr<T>: @unchecked Sendable {
        let base: UnsafeMutablePointer<T>
    }

    private static func runStereoSTFTIRLSCanceller(
        vocal: [Float],
        bgmL: [Float],
        bgmR: [Float],
        exactLagSamples: Int,
        onProgress: (@Sendable (Double, String) -> Void)?
    ) throws -> (output: [Float], erleDb: Double) {
        let vocalCount = vocal.count
        let bgmCount = bgmL.count
        guard vocalCount >= minFrames else {
            return (vocal, 0.0)
        }

        try Task.checkCancellation()
        onProgress?(0.12, "Aligning reference")

        // 1. Align stereo reference to `vocal` and convert to Mid/Side to decouple L≈R collinearity.
        var xM = [Float](repeating: 0, count: vocalCount)
        var xS = [Float](repeating: 0, count: vocalCount)
        for n in 0..<vocalCount {
            let srcIdx = n - exactLagSamples
            if srcIdx >= 0 && srcIdx < bgmCount {
                let l = bgmL[srcIdx]
                let r = bgmR[srcIdx]
                xM[n] = 0.5 * (l + r)
                xS[n] = 0.5 * (l - r)
            }
        }

        var vocalPeak: Float = 0.0
        vDSP_maxmgv(vocal, 1, &vocalPeak, vDSP_Length(vocalCount))
        let safeSampleClamp = max(1.0, min(4.0, 1.5 * vocalPeak))

        // 2. Centered 2048-pt / 512-hop Hann STFT stored bin-major: [bin * numFrames + frame].
        let nFft = stftN
        let hop = stftHop
        let half = stftHalf
        let numBins = stftBins
        let pad = stftPad
        let numFrames = (pad + vocalCount - 1) / hop + 1
        let totalTF = numBins * numFrames

        var win = [Float](repeating: 0, count: nFft)
        var winSq = [Float](repeating: 0, count: nFft)
        var winL1: Double = 0.0
        let twoPiOverN = 2.0 * Double.pi / Double(nFft)
        for i in 0..<nFft {
            let w = Float(0.5 * (1.0 - cos(twoPiOverN * Double(i))))
            win[i] = w
            winSq[i] = w * w
            winL1 += Double(w)
        }
        // Match `scipy.signal.stft` amplitude scaling (`0.5 / sum(win)`) so STFT magnitudes and
        // regularization floors stay well-conditioned across single-precision dot products.
        let fwdScale = Float(0.5 / winL1)
        let invScale = Float(winL1 / Double(nFft))

        guard let setup = vDSP_create_fftsetup(stftLog2N, FFTRadix(kFFTRadix2)) else {
            throw EchoCancellationError.ioFailure("Failed to create 2048-point FFT setup for echo cancellation.")
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var yRe = [Float](repeating: 0, count: totalTF)
        var yIm = [Float](repeating: 0, count: totalTF)
        var xmRe = [Float](repeating: 0, count: totalTF)
        var xmIm = [Float](repeating: 0, count: totalTF)
        var xsRe = [Float](repeating: 0, count: totalTF)
        var xsIm = [Float](repeating: 0, count: totalTF)

        onProgress?(0.15, "Computing STFT (1/3)")
        forwardSTFTBinMajor(
            signal: vocal,
            window: win,
            setup: setup,
            numFrames: numFrames,
            fwdScale: fwdScale,
            outRe: &yRe,
            outIm: &yIm
        )
        try Task.checkCancellation()
        onProgress?(0.19, "Computing STFT (2/3)")
        forwardSTFTBinMajor(
            signal: xM,
            window: win,
            setup: setup,
            numFrames: numFrames,
            fwdScale: fwdScale,
            outRe: &xmRe,
            outIm: &xmIm
        )
        try Task.checkCancellation()
        onProgress?(0.23, "Computing STFT (3/3)")
        forwardSTFTBinMajor(
            signal: xS,
            window: win,
            setup: setup,
            numFrames: numFrames,
            fwdScale: fwdScale,
            outRe: &xsRe,
            outIm: &xsIm
        )

        // 3. Per-frame broadband energies and active / non-singing frame masks.
        var eMicFrame = [Double](repeating: 0.0, count: numFrames)
        var eRefFrame = [Double](repeating: 0.0, count: numFrames)
        yRe.withUnsafeBufferPointer { yrB in
            yIm.withUnsafeBufferPointer { yiB in
                xmRe.withUnsafeBufferPointer { mrB in
                    xmIm.withUnsafeBufferPointer { miB in
                        xsRe.withUnsafeBufferPointer { srB in
                            xsIm.withUnsafeBufferPointer { siB in
                                guard let yr = yrB.baseAddress, let yi = yiB.baseAddress,
                                      let mr = mrB.baseAddress, let mi = miB.baseAddress,
                                      let sr = srB.baseAddress, let si = siB.baseAddress else { return }
                                for f in 0..<numBins {
                                    let scale: Double = (f == 0 || f == numBins - 1) ? 1.0 : 2.0
                                    let base = f * numFrames
                                    for t in 0..<numFrames {
                                        let idx = base + t
                                        let a = Double(yr[idx]), b = Double(yi[idx])
                                        let c = Double(mr[idx]), d = Double(mi[idx])
                                        let g = Double(sr[idx]), h = Double(si[idx])
                                        eMicFrame[t] += scale * (a * a + b * b)
                                        eRefFrame[t] += scale * (c * c + d * d + g * g + h * h)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        let positiveRefs = eRefFrame.filter { $0 > 1e-12 }.sorted()
        guard !positiveRefs.isEmpty else {
            return (vocal, 0.0)
        }
        let medRef = positiveRefs[positiveRefs.count / 2]
        let activeThreshold = max(1e-10, 0.02 * medRef)

        var activeIndices: [Int] = []
        activeIndices.reserveCapacity(numFrames)
        var activeMask = [Bool](repeating: false, count: numFrames)
        for t in 0..<numFrames where eRefFrame[t] > activeThreshold {
            activeMask[t] = true
            activeIndices.append(t)
        }
        guard activeIndices.count >= 8 else {
            return (vocal, 0.0)
        }

        var ratios: [Double] = []
        ratios.reserveCapacity(activeIndices.count)
        for t in activeIndices {
            ratios.append(eMicFrame[t] / (eRefFrame[t] + 1e-12))
        }
        ratios.sort()
        let p20 = percentileSorted(ratios, 0.20)
        let p25 = percentileSorted(ratios, 0.25)
        let p30 = percentileSorted(ratios, 0.30)

        var swInit = [Float](repeating: 0.0, count: numFrames)
        for t in activeIndices {
            let r = eMicFrame[t] / (p25 * eRefFrame[t] + 1e-12)
            let w = 1.0 / (1.0 + r * r)
            swInit[t] = Float(sqrt(w))
        }

        var lowVocalIndices: [Int] = []
        lowVocalIndices.reserveCapacity(activeIndices.count)
        let lowThresh = 1.35 * p20
        for t in activeIndices where eMicFrame[t] <= lowThresh * eRefFrame[t] {
            lowVocalIndices.append(t)
        }
        if lowVocalIndices.count < 6 {
            lowVocalIndices.removeAll(keepingCapacity: true)
            for t in activeIndices where eMicFrame[t] <= p30 * eRefFrame[t] {
                lowVocalIndices.append(t)
            }
        }
        if lowVocalIndices.isEmpty {
            lowVocalIndices = activeIndices
        }

        // 4. Parallel per-bin 14-tap Cauchy-IRLS Hermitian Cholesky solver.
        try Task.checkCancellation()
        onProgress?(0.26, "Solving room echo filter")

        var eRe = [Float](repeating: 0, count: totalTF)
        var eIm = [Float](repeating: 0, count: totalTF)
        var pYhat = [Float](repeating: 0, count: totalTF)
        var pErr = [Float](repeating: 0, count: totalTF)
        var alphaRaw = [Double](repeating: 0.25, count: numBins)

        let chunkCount = 32
        let taps = irlsTaps
        let halfK = irlsHalfK
        let kTotal = irlsK
        let iterations = irlsIterations
        let activeSnapshot = activeIndices
        let lowVocalSnapshot = lowVocalIndices
        let swInitSnapshot = swInit

        yRe.withUnsafeBufferPointer { yrB in
            yIm.withUnsafeBufferPointer { yiB in
                xmRe.withUnsafeBufferPointer { mrB in
                    xmIm.withUnsafeBufferPointer { miB in
                        xsRe.withUnsafeBufferPointer { srB in
                            xsIm.withUnsafeBufferPointer { siB in
                                eRe.withUnsafeMutableBufferPointer { erB in
                                    eIm.withUnsafeMutableBufferPointer { eiB in
                                        pYhat.withUnsafeMutableBufferPointer { pyB in
                                            pErr.withUnsafeMutableBufferPointer { peB in
                                                alphaRaw.withUnsafeMutableBufferPointer { alB in
                                                    let yrP = UncheckedReadPtr(base: yrB.baseAddress!)
                                                    let yiP = UncheckedReadPtr(base: yiB.baseAddress!)
                                                    let mrP = UncheckedReadPtr(base: mrB.baseAddress!)
                                                    let miP = UncheckedReadPtr(base: miB.baseAddress!)
                                                    let srP = UncheckedReadPtr(base: srB.baseAddress!)
                                                    let siP = UncheckedReadPtr(base: siB.baseAddress!)
                                                    let erP = UncheckedWritePtr(base: erB.baseAddress!)
                                                    let eiP = UncheckedWritePtr(base: eiB.baseAddress!)
                                                    let pyP = UncheckedWritePtr(base: pyB.baseAddress!)
                                                    let peP = UncheckedWritePtr(base: peB.baseAddress!)
                                                    let alP = UncheckedWritePtr(base: alB.baseAddress!)

                                                    DispatchQueue.concurrentPerform(iterations: chunkCount) { chunk in
                                                        let fStart = (chunk * numBins) / chunkCount
                                                        let fEnd = ((chunk + 1) * numBins) / chunkCount
                                                        if fStart >= fEnd { return }

                                                        let vLen = vDSP_Length(numFrames)
                                                        var sw = [Float](repeating: 0, count: numFrames)
                                                        var aRe = [Float](repeating: 0, count: kTotal * numFrames)
                                                        var aIm = [Float](repeating: 0, count: kTotal * numFrames)
                                                        var ywRe = [Float](repeating: 0, count: numFrames)
                                                        var ywIm = [Float](repeating: 0, count: numFrames)
                                                        var yhRe = [Float](repeating: 0, count: numFrames)
                                                        var yhIm = [Float](repeating: 0, count: numFrames)
                                                        var errSqActive = [Double](repeating: 0, count: activeSnapshot.count)
                                                        var ratioScratch = [Double](repeating: 0, count: lowVocalSnapshot.count)

                                                        var rRe = [Double](repeating: 0, count: kTotal * kTotal)
                                                        var rIm = [Double](repeating: 0, count: kTotal * kTotal)
                                                        var pRe = [Double](repeating: 0, count: kTotal)
                                                        var pIm = [Double](repeating: 0, count: kTotal)
                                                        var lRe = [Double](repeating: 0, count: kTotal * kTotal)
                                                        var lIm = [Double](repeating: 0, count: kTotal * kTotal)
                                                        var zRe = [Double](repeating: 0, count: kTotal)
                                                        var zIm = [Double](repeating: 0, count: kTotal)
                                                        var hRe = [Double](repeating: 0, count: kTotal)
                                                        var hIm = [Double](repeating: 0, count: kTotal)

                                                        sw.withUnsafeMutableBufferPointer { swBuf in
                                                            aRe.withUnsafeMutableBufferPointer { aReBuf in
                                                                aIm.withUnsafeMutableBufferPointer { aImBuf in
                                                                    ywRe.withUnsafeMutableBufferPointer { ywReBuf in
                                                                        ywIm.withUnsafeMutableBufferPointer { ywImBuf in
                                                                            yhRe.withUnsafeMutableBufferPointer { yhReBuf in
                                                                                yhIm.withUnsafeMutableBufferPointer { yhImBuf in
                                                                                    let swPtr = swBuf.baseAddress!
                                                                                    let aRePtr = aReBuf.baseAddress!
                                                                                    let aImPtr = aImBuf.baseAddress!
                                                                                    let ywRePtr = ywReBuf.baseAddress!
                                                                                    let ywImPtr = ywImBuf.baseAddress!
                                                                                    let yhRePtr = yhReBuf.baseAddress!
                                                                                    let yhImPtr = yhImBuf.baseAddress!

                                                                                    for f in fStart..<fEnd {
                                                                                        if Task.isCancelled { return }
                                                                                        let off = f * numFrames
                                                                                        let yBinRe = yrP.base.advanced(by: off)
                                                                                        let yBinIm = yiP.base.advanced(by: off)
                                                                                        let mBinRe = mrP.base.advanced(by: off)
                                                                                        let mBinIm = miP.base.advanced(by: off)
                                                                                        let sBinRe = srP.base.advanced(by: off)
                                                                                        let sBinIm = siP.base.advanced(by: off)
                                                                                        let isRealOnlyBin = (f == 0 || f == numBins - 1)

                                                                                        swInitSnapshot.withUnsafeBufferPointer { initB in
                                                                                            swPtr.update(from: initB.baseAddress!, count: numFrames)
                                                                                        }

                                                                                        for iter in 0..<iterations {
                                                                                            // Build weighted regressor rows A[j, t] = sw[t] * Phi[j, t].
                                                                                            for j in 0..<halfK {
                                                                                                let m = taps[j]
                                                                                                let dstMRe = aRePtr.advanced(by: j * numFrames)
                                                                                                let dstMIm = aImPtr.advanced(by: j * numFrames)
                                                                                                let dstSRe = aRePtr.advanced(by: (halfK + j) * numFrames)
                                                                                                let dstSIm = aImPtr.advanced(by: (halfK + j) * numFrames)
                                                                                                multiplyShifted(src: mBinRe, weight: swPtr, dst: dstMRe, shift: m, count: numFrames)
                                                                                                multiplyShifted(src: sBinRe, weight: swPtr, dst: dstSRe, shift: m, count: numFrames)
                                                                                                if isRealOnlyBin {
                                                                                                    vDSP_vclr(dstMIm, 1, vLen)
                                                                                                    vDSP_vclr(dstSIm, 1, vLen)
                                                                                                } else {
                                                                                                    multiplyShifted(src: mBinIm, weight: swPtr, dst: dstMIm, shift: m, count: numFrames)
                                                                                                    multiplyShifted(src: sBinIm, weight: swPtr, dst: dstSIm, shift: m, count: numFrames)
                                                                                                }
                                                                                            }
                                                                                            vDSP_vmul(yBinRe, 1, swPtr, 1, ywRePtr, 1, vLen)
                                                                                            if isRealOnlyBin {
                                                                                                vDSP_vclr(ywImPtr, 1, vLen)
                                                                                            } else {
                                                                                                vDSP_vmul(yBinIm, 1, swPtr, 1, ywImPtr, 1, vLen)
                                                                                            }

                                                                                            // Assemble Hermitian R = A * A^H (conj on row j) and RHS p = conj(A) * yw.
                                                                                            var traceSum: Double = 0.0
                                                                                            for j in 0..<kTotal {
                                                                                                let ajr = aRePtr.advanced(by: j * numFrames)
                                                                                                let aji = aImPtr.advanced(by: j * numFrames)
                                                                                                var pr1: Float = 0, pr2: Float = 0
                                                                                                vDSP_dotpr(ajr, 1, ywRePtr, 1, &pr1, vLen)
                                                                                                if isRealOnlyBin {
                                                                                                    pRe[j] = Double(pr1)
                                                                                                    pIm[j] = 0.0
                                                                                                } else {
                                                                                                    var pi1: Float = 0, pi2: Float = 0
                                                                                                    vDSP_dotpr(aji, 1, ywImPtr, 1, &pr2, vLen)
                                                                                                    vDSP_dotpr(ajr, 1, ywImPtr, 1, &pi1, vLen)
                                                                                                    vDSP_dotpr(aji, 1, ywRePtr, 1, &pi2, vLen)
                                                                                                    pRe[j] = Double(pr1) + Double(pr2)
                                                                                                    pIm[j] = Double(pi1) - Double(pi2)
                                                                                                }

                                                                                                for k in j..<kTotal {
                                                                                                    let akr = aRePtr.advanced(by: k * numFrames)
                                                                                                    let aki = aImPtr.advanced(by: k * numFrames)
                                                                                                    var rr1: Float = 0, rr2: Float = 0
                                                                                                    vDSP_dotpr(ajr, 1, akr, 1, &rr1, vLen)
                                                                                                    if j == k {
                                                                                                        if !isRealOnlyBin {
                                                                                                            vDSP_dotpr(aji, 1, aki, 1, &rr2, vLen)
                                                                                                        }
                                                                                                        let diag = Double(rr1) + Double(rr2)
                                                                                                        rRe[j * kTotal + j] = diag
                                                                                                        rIm[j * kTotal + j] = 0.0
                                                                                                        traceSum += diag
                                                                                                    } else if isRealOnlyBin {
                                                                                                        let val = Double(rr1)
                                                                                                        rRe[j * kTotal + k] = val
                                                                                                        rIm[j * kTotal + k] = 0.0
                                                                                                        rRe[k * kTotal + j] = val
                                                                                                        rIm[k * kTotal + j] = 0.0
                                                                                                    } else {
                                                                                                        var ri1: Float = 0, ri2: Float = 0
                                                                                                        vDSP_dotpr(aji, 1, aki, 1, &rr2, vLen)
                                                                                                        vDSP_dotpr(ajr, 1, aki, 1, &ri1, vLen)
                                                                                                        vDSP_dotpr(aji, 1, akr, 1, &ri2, vLen)
                                                                                                        let valRe = Double(rr1) + Double(rr2)
                                                                                                        let valIm = Double(ri1) - Double(ri2)
                                                                                                        rRe[j * kTotal + k] = valRe
                                                                                                        rIm[j * kTotal + k] = valIm
                                                                                                        rRe[k * kTotal + j] = valRe
                                                                                                        rIm[k * kTotal + j] = -valIm
                                                                                                    }
                                                                                                }
                                                                                            }

                                                                                            // Tikhonov ridge anchored to mean total trace prevents collinear L≈R blowup.
                                                                                            let tr = max(1e-12, traceSum / Double(kTotal))
                                                                                            for j in 0..<halfK {
                                                                                                rRe[j * kTotal + j] += 1e-3 * tr
                                                                                                let sj = halfK + j
                                                                                                rRe[sj * kTotal + sj] += 5e-3 * tr
                                                                                            }

                                                                                            let solved = solveHermitianCholesky(
                                                                                                dim: kTotal,
                                                                                                rRe: rRe,
                                                                                                rIm: rIm,
                                                                                                pRe: pRe,
                                                                                                pIm: pIm,
                                                                                                lRe: &lRe,
                                                                                                lIm: &lIm,
                                                                                                zRe: &zRe,
                                                                                                zIm: &zIm,
                                                                                                hRe: &hRe,
                                                                                                hIm: &hIm
                                                                                            )
                                                                                            if !solved {
                                                                                                for j in 0..<kTotal { hRe[j] = 0; hIm[j] = 0 }
                                                                                            } else {
                                                                                                var normSq = 0.0
                                                                                                for j in 0..<kTotal {
                                                                                                    if !hRe[j].isFinite || !hIm[j].isFinite {
                                                                                                        normSq = .infinity
                                                                                                        break
                                                                                                    }
                                                                                                    normSq += hRe[j] * hRe[j] + hIm[j] * hIm[j]
                                                                                                }
                                                                                                if !normSq.isFinite {
                                                                                                    for j in 0..<kTotal { hRe[j] = 0; hIm[j] = 0 }
                                                                                                } else if normSq > 400.0 {
                                                                                                    let scale = sqrt(400.0 / normSq)
                                                                                                    for j in 0..<kTotal { hRe[j] *= scale; hIm[j] *= scale }
                                                                                                }
                                                                                            }

                                                                                            // Predict linear echo Y_hat[f, t] = sum_j h[j] * Phi[j, t].
                                                                                            vDSP_vclr(yhRePtr, 1, vLen)
                                                                                            vDSP_vclr(yhImPtr, 1, vLen)
                                                                                            for j in 0..<halfK {
                                                                                                let m = taps[j]
                                                                                                accumulateComplexTap(
                                                                                                    srcRe: mBinRe, srcIm: mBinIm,
                                                                                                    hRe: Float(hRe[j]), hIm: isRealOnlyBin ? 0 : Float(hIm[j]),
                                                                                                    dstRe: yhRePtr, dstIm: yhImPtr,
                                                                                                    shift: m, count: numFrames, realOnly: isRealOnlyBin
                                                                                                )
                                                                                                let sj = halfK + j
                                                                                                accumulateComplexTap(
                                                                                                    srcRe: sBinRe, srcIm: sBinIm,
                                                                                                    hRe: Float(hRe[sj]), hIm: isRealOnlyBin ? 0 : Float(hIm[sj]),
                                                                                                    dstRe: yhRePtr, dstIm: yhImPtr,
                                                                                                    shift: m, count: numFrames, realOnly: isRealOnlyBin
                                                                                                )
                                                                                            }

                                                                                            if iter + 1 < iterations {
                                                                                                for (ai, t) in activeSnapshot.enumerated() {
                                                                                                    let dr = Double(yBinRe[t] - yhRePtr[t])
                                                                                                    let di = isRealOnlyBin ? 0.0 : Double(yBinIm[t] - yhImPtr[t])
                                                                                                    errSqActive[ai] = dr * dr + di * di
                                                                                                }
                                                                                                errSqActive.sort()
                                                                                                let resScale = max(1e-15, percentileSorted(errSqActive, 0.25))
                                                                                                let invDenom = 1.0 / (1.2 * resScale)
                                                                                                vDSP_vclr(swPtr, 1, vLen)
                                                                                                for t in activeSnapshot {
                                                                                                    let dr = Double(yBinRe[t] - yhRePtr[t])
                                                                                                    let di = isRealOnlyBin ? 0.0 : Double(yBinIm[t] - yhImPtr[t])
                                                                                                    let u = (dr * dr + di * di) * invDenom
                                                                                                    let w = 1.0 / (1.0 + u * sqrt(u))
                                                                                                    swPtr[t] = Float(sqrt(w))
                                                                                                }
                                                                                            }
                                                                                        }

                                                                                        // Write linear residual and powers, and estimate per-bin residual coupling alpha(f).
                                                                                        let dstERe = erP.base.advanced(by: off)
                                                                                        let dstEIm = eiP.base.advanced(by: off)
                                                                                        let dstPY = pyP.base.advanced(by: off)
                                                                                        let dstPE = peP.base.advanced(by: off)
                                                                                        var pRev: Double = 0.0
                                                                                        var lowPtr = 0
                                                                                        let lowCount = lowVocalSnapshot.count
                                                                                        var nextLow = lowCount > 0 ? lowVocalSnapshot[0] : -1
                                                                                        for t in 0..<numFrames {
                                                                                            let yr = yBinRe[t]
                                                                                            let yi = isRealOnlyBin ? 0.0 : yBinIm[t]
                                                                                            let phr = yhRePtr[t]
                                                                                            let phi = isRealOnlyBin ? 0.0 : yhImPtr[t]
                                                                                            let dr = yr - phr
                                                                                            let di = yi - phi
                                                                                            dstERe[t] = dr
                                                                                            dstEIm[t] = di
                                                                                            let py = Double(phr) * Double(phr) + Double(phi) * Double(phi)
                                                                                            let pe = Double(dr) * Double(dr) + Double(di) * Double(di)
                                                                                            dstPY[t] = Float(py)
                                                                                            dstPE[t] = Float(pe)
                                                                                            if t == nextLow {
                                                                                                ratioScratch[lowPtr] = pe / (py + 0.3 * pRev + 1e-15)
                                                                                                lowPtr += 1
                                                                                                nextLow = lowPtr < lowCount ? lowVocalSnapshot[lowPtr] : -1
                                                                                            }
                                                                                            pRev = 0.85 * pRev + 0.15 * py
                                                                                        }
                                                                                        ratioScratch.sort()
                                                                                        let rawAlpha = percentileSorted(ratioScratch, 0.65)
                                                                                        alP.base[f] = min(0.90, max(0.005, rawAlpha.isFinite ? rawAlpha : 0.25))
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
                        }
                    }
                }
            }
        }

        try Task.checkCancellation()
        onProgress?(0.74, "Suppressing residual echo")

        // 5. 15-bin median-smoothed decision-directed Wiener RES with peak-preserving dilation.
        var alphaSmooth = [Double](repeating: 0.25, count: numBins)
        var medWin = [Double](repeating: 0.0, count: 15)
        for f in 0..<numBins {
            let lo = max(0, f - 7)
            let hi = min(numBins - 1, f + 7)
            let cnt = hi - lo + 1
            for i in 0..<cnt {
                medWin[i] = alphaRaw[lo + i]
            }
            medWin[0..<cnt].sort()
            alphaSmooth[f] = medWin[cnt / 2]
        }

        var pRevFrame = [Double](repeating: 0.0, count: numBins)
        var xiPrev = [Double](repeating: 0.0, count: numBins)
        var gRaw = [Double](repeating: 1.0, count: numBins)
        var ratioBuf = [Double](repeating: 0.0, count: numBins)
        var eFinalFrame = [Double](repeating: 0.0, count: numFrames)

        let gFloor = 0.03
        pYhat.withUnsafeBufferPointer { pyB in
            pErr.withUnsafeBufferPointer { peB in
                eRe.withUnsafeMutableBufferPointer { erB in
                    eIm.withUnsafeMutableBufferPointer { eiB in
                        guard let pyP = pyB.baseAddress, let peP = peB.baseAddress,
                              let erP = erB.baseAddress, let eiP = eiB.baseAddress else { return }
                        for t in 0..<numFrames {
                            for f in 0..<numBins {
                                let idx = f * numFrames + t
                                let py = Double(pyP[idx])
                                let pe = Double(peP[idx])
                                let pRes = 1.7 * alphaSmooth[f] * (py + 0.3 * pRevFrame[f])
                                let ratio = pe / (pRes + 1e-15)
                                let postSNR = max(ratio - 1.0, 0.0)
                                let xi = 0.80 * xiPrev[f] + 0.20 * postSNR
                                gRaw[f] = xi / (1.0 + xi)
                                ratioBuf[f] = ratio
                                pRevFrame[f] = 0.85 * pRevFrame[f] + 0.15 * py
                            }
                            var frameE = 0.0
                            for f in 0..<numBins {
                                let leftNb = f > 0 ? gRaw[f - 1] : 0.0
                                let rightNb = (f + 1) < numBins ? gRaw[f + 1] : 0.0
                                // Preserve narrowband singing harmonic peaks and Hann mainlobe skirts.
                                let dilated = max(gRaw[f], 0.65 * max(leftNb, rightNb))
                                let g = min(1.0, max(gFloor, dilated))
                                xiPrev[f] = (g * g) * ratioBuf[f]
                                let gf = Float(g)
                                let idx = f * numFrames + t
                                let nr = erP[idx] * gf
                                let ni = eiP[idx] * gf
                                erP[idx] = nr
                                eiP[idx] = ni
                                let scale: Double = (f == 0 || f == numBins - 1) ? 1.0 : 2.0
                                frameE += scale * (Double(nr) * Double(nr) + Double(ni) * Double(ni))
                            }
                            eFinalFrame[t] = frameE
                        }
                    }
                }
            }
        }

        var erleSumMic = 0.0
        var erleSumFinal = 0.0
        for t in lowVocalIndices {
            erleSumMic += eMicFrame[t]
            erleSumFinal += eFinalFrame[t]
        }
        let erleDb: Double
        if erleSumMic > 1e-15 {
            let raw = 10.0 * log10((erleSumMic + 1e-15) / (erleSumFinal + 1e-15))
            erleDb = raw.isFinite ? max(-30.0, raw) : 0.0
        } else {
            erleDb = 0.0
        }

        // 6. Inverse STFT overlap-add with synthesis Hann window normalization and safety clamp.
        try Task.checkCancellation()
        onProgress?(0.90, "Reconstructing cleaned vocal")

        let paddedOutLen = max(pad + vocalCount, (numFrames - 1) * hop + nFft)
        var outAccum = [Float](repeating: 0, count: paddedOutLen)
        var winSum = [Float](repeating: 0, count: paddedOutLen)
        var splitRe = [Float](repeating: 0, count: half)
        var splitIm = [Float](repeating: 0, count: half)

        eRe.withUnsafeBufferPointer { erB in
            eIm.withUnsafeBufferPointer { eiB in
                win.withUnsafeBufferPointer { wB in
                    winSq.withUnsafeBufferPointer { w2B in
                        outAccum.withUnsafeMutableBufferPointer { oB in
                            winSum.withUnsafeMutableBufferPointer { wsB in
                                splitRe.withUnsafeMutableBufferPointer { srB in
                                    splitIm.withUnsafeMutableBufferPointer { siB in
                                        guard let erP = erB.baseAddress, let eiP = eiB.baseAddress,
                                              let wP = wB.baseAddress, let w2P = w2B.baseAddress,
                                              let oP = oB.baseAddress, let wsP = wsB.baseAddress,
                                              let srP = srB.baseAddress, let siP = siB.baseAddress else { return }
                                        var split = DSPSplitComplex(realp: srP, imagp: siP)
                                        let nLen = vDSP_Length(nFft)
                                        for t in 0..<numFrames {
                                            srP[0] = erP[t]
                                            siP[0] = erP[(numBins - 1) * numFrames + t]
                                            for k in 1..<half {
                                                let idx = k * numFrames + t
                                                srP[k] = erP[idx]
                                                siP[k] = eiP[idx]
                                            }
                                            vDSP_fft_zrip(setup, &split, 1, stftLog2N, FFTDirection(kFFTDirection_Inverse))
                                            let start = t * hop
                                            for i in 0..<half {
                                                let i0 = i * 2
                                                let i1 = i0 + 1
                                                oP[start + i0] += srP[i] * invScale * wP[i0]
                                                oP[start + i1] += siP[i] * invScale * wP[i1]
                                            }
                                            vDSP_vadd(wsP.advanced(by: start), 1, w2P, 1, wsP.advanced(by: start), 1, nLen)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        var output = [Float](repeating: 0, count: vocalCount)
        for n in 0..<vocalCount {
            let denom = winSum[pad + n]
            let raw = denom > 1e-8 ? (outAccum[pad + n] / denom) : 0.0
            let finite = raw.isFinite ? raw : 0.0
            output[n] = max(-safeSampleClamp, min(safeSampleClamp, finite))
        }
        return (output, erleDb)
    }

    private static func forwardSTFTBinMajor(
        signal: [Float],
        window: [Float],
        setup: FFTSetup,
        numFrames: Int,
        fwdScale: Float,
        outRe: inout [Float],
        outIm: inout [Float]
    ) {
        let half = stftHalf
        let hop = stftHop
        let pad = stftPad
        let sigCount = signal.count
        var scale = fwdScale
        var splitRe = [Float](repeating: 0, count: half)
        var splitIm = [Float](repeating: 0, count: half)

        signal.withUnsafeBufferPointer { sB in
            window.withUnsafeBufferPointer { wB in
                outRe.withUnsafeMutableBufferPointer { orB in
                    outIm.withUnsafeMutableBufferPointer { oiB in
                        splitRe.withUnsafeMutableBufferPointer { srB in
                            splitIm.withUnsafeMutableBufferPointer { siB in
                                guard let sP = sB.baseAddress, let wP = wB.baseAddress,
                                      let orP = orB.baseAddress, let oiP = oiB.baseAddress,
                                      let srP = srB.baseAddress, let siP = siB.baseAddress else { return }
                                var split = DSPSplitComplex(realp: srP, imagp: siP)
                                let halfLen = vDSP_Length(half)
                                for t in 0..<numFrames {
                                    let frameStart = t * hop - pad
                                    for i in 0..<half {
                                        let i0 = i * 2
                                        let i1 = i0 + 1
                                        let s0 = frameStart + i0
                                        let s1 = frameStart + i1
                                        srP[i] = (s0 >= 0 && s0 < sigCount) ? (sP[s0] * wP[i0]) : 0.0
                                        siP[i] = (s1 >= 0 && s1 < sigCount) ? (sP[s1] * wP[i1]) : 0.0
                                    }
                                    vDSP_fft_zrip(setup, &split, 1, stftLog2N, FFTDirection(kFFTDirection_Forward))
                                    vDSP_vsmul(srP, 1, &scale, srP, 1, halfLen)
                                    vDSP_vsmul(siP, 1, &scale, siP, 1, halfLen)

                                    orP[t] = srP[0]
                                    oiP[t] = 0.0
                                    for k in 1..<half {
                                        let idx = k * numFrames + t
                                        orP[idx] = srP[k]
                                        oiP[idx] = siP[k]
                                    }
                                    let nyqIdx = half * numFrames + t
                                    orP[nyqIdx] = siP[0]
                                    oiP[nyqIdx] = 0.0
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @inline(__always)
    private static func multiplyShifted(
        src: UnsafePointer<Float>,
        weight: UnsafePointer<Float>,
        dst: UnsafeMutablePointer<Float>,
        shift m: Int,
        count n: Int
    ) {
        if m == 0 {
            vDSP_vmul(src, 1, weight, 1, dst, 1, vDSP_Length(n))
        } else if m > 0 {
            if m >= n {
                vDSP_vclr(dst, 1, vDSP_Length(n))
            } else {
                vDSP_vclr(dst, 1, vDSP_Length(m))
                vDSP_vmul(src, 1, weight.advanced(by: m), 1, dst.advanced(by: m), 1, vDSP_Length(n - m))
            }
        } else {
            let s = -m
            if s >= n {
                vDSP_vclr(dst, 1, vDSP_Length(n))
            } else {
                let len = n - s
                vDSP_vmul(src.advanced(by: s), 1, weight, 1, dst, 1, vDSP_Length(len))
                vDSP_vclr(dst.advanced(by: len), 1, vDSP_Length(s))
            }
        }
    }

    @inline(__always)
    private static func accumulateComplexTap(
        srcRe: UnsafePointer<Float>,
        srcIm: UnsafePointer<Float>,
        hRe: Float,
        hIm: Float,
        dstRe: UnsafeMutablePointer<Float>,
        dstIm: UnsafeMutablePointer<Float>,
        shift m: Int,
        count n: Int,
        realOnly: Bool
    ) {
        let absM = abs(m)
        guard absM < n else { return }
        let len = vDSP_Length(n - absM)
        let sOff = m < 0 ? -m : 0
        let dOff = m > 0 ? m : 0
        let sr = srcRe.advanced(by: sOff)
        let dr = dstRe.advanced(by: dOff)
        var hr = hRe
        vDSP_vsma(sr, 1, &hr, dr, 1, dr, 1, len)
        if !realOnly {
            let si = srcIm.advanced(by: sOff)
            let di = dstIm.advanced(by: dOff)
            var negHi = -hIm
            var hi = hIm
            vDSP_vsma(si, 1, &negHi, dr, 1, dr, 1, len)
            vDSP_vsma(sr, 1, &hi, di, 1, di, 1, len)
            vDSP_vsma(si, 1, &hr, di, 1, di, 1, len)
        }
    }

    private static func solveHermitianCholesky(
        dim k: Int,
        rRe: [Double],
        rIm: [Double],
        pRe: [Double],
        pIm: [Double],
        lRe: inout [Double],
        lIm: inout [Double],
        zRe: inout [Double],
        zIm: inout [Double],
        hRe: inout [Double],
        hIm: inout [Double]
    ) -> Bool {
        for i in 0..<k {
            for j in 0..<i {
                var sumRe = rRe[i * k + j]
                var sumIm = rIm[i * k + j]
                for m in 0..<j {
                    let air = lRe[i * k + m], aii = lIm[i * k + m]
                    let bjr = lRe[j * k + m], bji = lIm[j * k + m]
                    sumRe -= (air * bjr + aii * bji)
                    sumIm -= (aii * bjr - air * bji)
                }
                let invDiag = 1.0 / lRe[j * k + j]
                lRe[i * k + j] = sumRe * invDiag
                lIm[i * k + j] = sumIm * invDiag
            }
            var diag = rRe[i * k + i]
            for m in 0..<i {
                let air = lRe[i * k + m], aii = lIm[i * k + m]
                diag -= (air * air + aii * aii)
            }
            if !diag.isFinite || diag <= 1e-18 {
                return false
            }
            lRe[i * k + i] = sqrt(diag)
            lIm[i * k + i] = 0.0
        }

        // Forward substitution: L * z = p
        for i in 0..<k {
            var sumRe = pRe[i]
            var sumIm = pIm[i]
            for j in 0..<i {
                let lir = lRe[i * k + j], lii = lIm[i * k + j]
                sumRe -= (lir * zRe[j] - lii * zIm[j])
                sumIm -= (lir * zIm[j] + lii * zRe[j])
            }
            let invDiag = 1.0 / lRe[i * k + i]
            zRe[i] = sumRe * invDiag
            zIm[i] = sumIm * invDiag
        }

        // Backward substitution: L^H * h = z
        for i in stride(from: k - 1, through: 0, by: -1) {
            var sumRe = zRe[i]
            var sumIm = zIm[i]
            for j in (i + 1)..<k {
                let ljir = lRe[j * k + i], ljii = lIm[j * k + i]
                sumRe -= (ljir * hRe[j] + ljii * hIm[j])
                sumIm -= (ljir * hIm[j] - ljii * hRe[j])
            }
            let invDiag = 1.0 / lRe[i * k + i]
            hRe[i] = sumRe * invDiag
            hIm[i] = sumIm * invDiag
        }
        return true
    }

    @inline(__always)
    private static func percentileSorted(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        let clamped = min(1.0, max(0.0, q))
        let pos = clamped * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down))
        let hi = min(sorted.count - 1, lo + 1)
        let frac = pos - Double(lo)
        return sorted[lo] + frac * (sorted[hi] - sorted[lo])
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
