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
    /// uses a 26-basis Hammerstein Mid/Side + nonlinear window paired with a late-reverb
    /// envelope and `TinyResidualMLP` in the residual echo post-filter.
    public var tailPartitions: Int
    /// Optional instrumental-only accompaniment stem URL used to isolate and suppress
    /// residual bleed from the original singer.
    public var bgmInstrumentalURL: URL?
    /// Optional locally calibrated `SpeakerAcousticProfile` providing a MAP filter prior,
    /// stationary mic noise floor, and `TinyResidualMLP` warm-start.
    public var acousticProfile: SpeakerAcousticProfile?
    /// When `true`, Stage 1 skips narrow-band Wiener/`TinyResidualMLP` masking during active
    /// singing so downstream neural stages (`UVR-MDX-NET` + `DeepFilterNet3`) receive a
    /// distortionless, hole-free additive residual `E = Y - H * X`.
    public var preserveNaturalResidualForNeuralStage: Bool

    public init(
        hintDelayMs: Double? = nil,
        minPeakZScore: Double = 8.0,
        tailPartitions: Int = 40,
        bgmInstrumentalURL: URL? = nil,
        acousticProfile: SpeakerAcousticProfile? = nil,
        preserveNaturalResidualForNeuralStage: Bool = false
    ) {
        self.hintDelayMs = hintDelayMs
        self.minPeakZScore = minPeakZScore
        self.tailPartitions = tailPartitions
        self.bgmInstrumentalURL = bgmInstrumentalURL
        self.acousticProfile = acousticProfile
        self.preserveNaturalResidualForNeuralStage = preserveNaturalResidualForNeuralStage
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
    /// Whether a delay-matched `SpeakerAcousticProfile` prior was applied during cancellation.
    public let usedAcousticProfile: Bool
    /// Estimated sample-clock drift in parts per million (`0.0` when below threshold).
    public let measuredDriftPpm: Double

    public init(
        detectedBleed: Bool,
        estimatedDelayMs: Double,
        estimatedDelaySamples: Int,
        peakZScore: Double,
        erleDb: Double,
        outputFrameCount: Int,
        outputURL: URL?,
        usedAcousticProfile: Bool = false,
        measuredDriftPpm: Double = 0.0
    ) {
        self.detectedBleed = detectedBleed
        self.estimatedDelayMs = estimatedDelayMs
        self.estimatedDelaySamples = estimatedDelaySamples
        self.peakZScore = peakZScore
        self.erleDb = erleDb
        self.outputFrameCount = outputFrameCount
        self.outputURL = outputURL
        self.usedAcousticProfile = usedAcousticProfile
        self.measuredDriftPpm = measuredDriftPpm
    }
}

/// Errors thrown by `OfflineEchoCanceller`.
public enum EchoCancellationError: Error, Sendable, Equatable {
    case invalidAudio(String)
    case ioFailure(String)
}

/// Offline stereo-reference speaker-bleed canceller combining multi-window GCC-PHAT
/// delay & clock-drift estimation, a parallel 26-basis Hammerstein STFT Cauchy-IRLS solver
/// with optional calibrated MAP prior, and a decision-directed Wiener + `TinyResidualMLP`
/// residual echo post-filter in `Accelerate`. Requires zero downloaded ML model packs.
public final class OfflineEchoCanceller: Sendable {
    internal static let sampleRateHz: Int = 48_000
    private static let downsampleFactor: Int = 3 // 48 kHz -> 16 kHz
    private static let sampleRateLowHz: Double = 16_000.0
    private static let minFrames: Int = 2_048
    internal static let stftN: Int = 2_048
    internal static let stftHop: Int = 512
    internal static let stftHalf: Int = 1_024
    internal static let stftBins: Int = 1_025
    internal static let stftLog2N: vDSP_Length = 11
    internal static let stftPad: Int = 1_536 // stftN - stftHop
    private static let irlsIterations: Int = 4
    private static let profileMaxDeltaLagSamples: Int = 4_800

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

        let loadedInst: LoadedStereoAudio?
        if let instURL = options.bgmInstrumentalURL {
            if let decoded = try? OfflineAudioIO.readStereo(from: instURL, targetSampleRateHz: Self.sampleRateHz),
               decoded.left.count >= Self.minFrames,
               decoded.left.count == decoded.right.count {
                loadedInst = decoded
            } else {
                loadedInst = nil
            }
        } else {
            loadedInst = nil
        }

        try Task.checkCancellation()
        onProgress?(0.08, "Estimating acoustic delay")

        let delay = try Self.estimateDelayAndDrift(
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
                outputURL: nil,
                usedAcousticProfile: false,
                measuredDriftPpm: 0.0
            )
        }

        try Task.checkCancellation()
        _ = options.tailPartitions
        let (cleaned, erleDb, usedProfile) = try Self.runStereoSTFTIRLSCanceller(
            vocal: vocal,
            bgmL: bgmL,
            bgmR: bgmR,
            instL: loadedInst?.left,
            instR: loadedInst?.right,
            delay: delay,
            acousticProfile: options.acousticProfile,
            preserveNaturalResidualForNeuralStage: options.preserveNaturalResidualForNeuralStage,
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
            outputURL: outputURL,
            usedAcousticProfile: usedProfile,
            measuredDriftPpm: delay.driftSlope * 1e6
        )
    }

    // MARK: - Stage 1: Multi-window GCC-PHAT delay & clock-drift estimation

    internal struct DelayAndDriftEstimate: Sendable {
        let detected: Bool
        let lagSamples48: Int
        let lag0Exact: Double
        let driftSlope: Double
        let peakZScore: Double
    }

    private struct WindowHit {
        let start16: Int
        let len16: Int
        let lag16: Int
        let zScore: Double
    }

    private struct RefinedWindowHit {
        let centerFrame48: Double
        let exactSubLag48: Double
        let peakZ48: Double
    }

    internal static func estimateDelayAndDrift(
        vocal: [Float],
        bgmL: [Float],
        bgmR: [Float],
        options: EchoCancellationOptions
    ) throws -> DelayAndDriftEstimate {
        let vocal16 = downsampleMono3x(vocal)
        let bgm16 = downsampleStereoToMono3x(left: bgmL, right: bgmR)
        let commonLen16 = min(vocal16.count, bgm16.count)
        guard commonLen16 >= 64 else {
            return DelayAndDriftEstimate(detected: false, lagSamples48: 0, lag0Exact: 0.0, driftSlope: 0.0, peakZScore: 0.0)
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

        let sixSec = 96_000
        let tenSec = 160_000
        let twelveSec = 192_000
        let fourteenSec = 224_000
        let windowLen: Int
        let selectedStarts: [Int]

        if commonLen16 >= fourteenSec {
            let desiredWin = max(sixSec, Int((absHintSec + 4.0) * sampleRateLowHz))
            if commonLen16 < desiredWin + 16_000 {
                windowLen = commonLen16
                if windowRMS(bgm16, start: 0, count: windowLen) <= 1e-4 {
                    return DelayAndDriftEstimate(detected: false, lagSamples48: 0, lag0Exact: 0.0, driftSlope: 0.0, peakZScore: 0.0)
                }
                selectedStarts = [0]
            } else {
                windowLen = desiredWin
                let maxStart = commonLen16 - windowLen
                let candidateCount = 25
                var activeStarts: [Int] = []
                for i in 0..<candidateCount {
                    let s = (i * maxStart) / (candidateCount - 1)
                    if activeStarts.last == s { continue }
                    if windowRMS(bgm16, start: s, count: windowLen) > 1e-4 {
                        activeStarts.append(s)
                    }
                }
                guard !activeStarts.isEmpty else {
                    return DelayAndDriftEstimate(detected: false, lagSamples48: 0, lag0Exact: 0.0, driftSlope: 0.0, peakZScore: 0.0)
                }
                let maxWindows = 9
                if activeStarts.count <= maxWindows {
                    selectedStarts = activeStarts
                } else {
                    var picked: [Int] = []
                    for i in 0..<maxWindows {
                        let idx = (i * (activeStarts.count - 1)) / (maxWindows - 1)
                        picked.append(activeStarts[idx])
                    }
                    selectedStarts = picked
                }
            }
        } else {
            let desiredWin = max(tenSec, Int((absHintSec + 4.0) * sampleRateLowHz))
            if commonLen16 < max(twelveSec, desiredWin + 16_000) {
                windowLen = commonLen16
                if windowRMS(bgm16, start: 0, count: windowLen) <= 1e-4 {
                    return DelayAndDriftEstimate(detected: false, lagSamples48: 0, lag0Exact: 0.0, driftSlope: 0.0, peakZScore: 0.0)
                }
                selectedStarts = [0]
            } else {
                windowLen = desiredWin
                let maxStart = commonLen16 - windowLen
                let candidateCount = 15
                var activeStarts: [Int] = []
                for i in 0..<candidateCount {
                    let s = (i * maxStart) / (candidateCount - 1)
                    if activeStarts.last == s { continue }
                    if windowRMS(bgm16, start: s, count: windowLen) > 1e-4 {
                        activeStarts.append(s)
                    }
                }
                guard !activeStarts.isEmpty else {
                    return DelayAndDriftEstimate(detected: false, lagSamples48: 0, lag0Exact: 0.0, driftSlope: 0.0, peakZScore: 0.0)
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
        }

        let minLag = max(-(windowLen - 1), Int((minLagSec * sampleRateLowHz).rounded(.down)))
        let maxLag = min(windowLen - 1, Int((maxLagSec * sampleRateLowHz).rounded(.up)))
        guard minLag <= maxLag else {
            return DelayAndDriftEstimate(detected: false, lagSamples48: 0, lag0Exact: 0.0, driftSlope: 0.0, peakZScore: 0.0)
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
            let coarse = bestOverallLag16 * downsampleFactor
            return DelayAndDriftEstimate(
                detected: false,
                lagSamples48: coarse,
                lag0Exact: Double(coarse),
                driftSlope: 0.0,
                peakZScore: max(0.0, bestOverallZ)
            )
        }

        let sortedLags = passing.map(\.lag16).sorted()
        let medianLag16 = sortedLags[sortedLags.count / 2]
        let medianLag48 = medianLag16 * downsampleFactor

        let inliers = passing.filter { abs($0.lag16 * downsampleFactor - medianLag48) <= 360 }

        // Use 4.0 s windows on normal songs (>= 25 s) for stronger direct-path SNR,
        // and 2.0 s windows on short clips so synthetic high-drift tests do not smear.
        let maxRefineLen48 = (commonLen16 >= 25 * 16_000) ? 192_000 : 96_000
        var refinedHits: [RefinedWindowHit] = []
        refinedHits.reserveCapacity(inliers.count)
        for hit in inliers {
            let winStart48 = hit.start16 * downsampleFactor
            let winLen48 = hit.len16 * downsampleFactor
            let refineLen48 = min(winLen48, maxRefineLen48)
            let refineStart48 = winStart48 + (winLen48 - refineLen48) / 2
            let refined = refineLag48kSubsample(
                vocal: vocal,
                bgmL: bgmL,
                bgmR: bgmR,
                coarseLag: hit.lag16 * downsampleFactor,
                windowStart48: refineStart48,
                windowLen48: refineLen48
            )
            refinedHits.append(refined)
        }

        // Baseline single-window refinement closest to the median lag (tie-break by z-score).
        let refineWindow = passing.min { a, b in
            let da = abs(a.lag16 - medianLag16)
            let db = abs(b.lag16 - medianLag16)
            if da != db { return da < db }
            return a.zScore > b.zScore
        } ?? passing[0]
        let refined48 = refineLag48kSubsample(
            vocal: vocal,
            bgmL: bgmL,
            bgmR: bgmR,
            coarseLag: medianLag48,
            windowStart48: refineWindow.start16 * downsampleFactor,
            windowLen48: min(refineWindow.len16 * downsampleFactor, 192_000)
        ).exactSubLag48.rounded()

        let strongHits = refinedHits.filter { $0.peakZ48 >= 10.0 }
        let constPool = strongHits.count >= 3 ? strongHits : refinedHits
        let constLag: Double
        if !constPool.isEmpty {
            let sortedPoolLags = constPool.map(\.exactSubLag48).sorted()
            let medConst = percentileSorted(sortedPoolLags, 0.5)
            if let bestHit = constPool.max(by: { $0.peakZ48 < $1.peakZ48 }),
               abs(bestHit.exactSubLag48 - medConst) <= 18.0
            {
                // Lock onto the highest-SNR direct arrival cluster when stereo L/R speaker
                // distances differ slightly (~8-15 samples on laptop arrays).
                let nearBest = constPool
                    .map(\.exactSubLag48)
                    .filter { abs($0 - bestHit.exactSubLag48) <= 2.5 }
                    .sorted()
                constLag = nearBest.isEmpty ? medConst : percentileSorted(nearBest, 0.5)
            } else {
                constLag = medConst
            }
        } else {
            constLag = refined48
        }

        let driftPool = strongHits.count >= 3 ? strongHits : (refinedHits.count >= 4 ? refinedHits : [])
        var driftSlope = 0.0
        var lag0 = constLag
        if driftPool.count >= 3 {
            let minT = driftPool.map(\.centerFrame48).min() ?? 0.0
            let maxT = driftPool.map(\.centerFrame48).max() ?? 0.0
            let maxSpan = maxT - minT
            let minPairSpan = 4.0 * Double(sampleRateHz)
            if maxSpan >= 8.0 * Double(sampleRateHz) {
                var slopes: [Double] = []
                for i in 0..<driftPool.count {
                    for j in (i + 1)..<driftPool.count {
                        let dt = driftPool[j].centerFrame48 - driftPool[i].centerFrame48
                        if abs(dt) >= minPairSpan {
                            slopes.append((driftPool[j].exactSubLag48 - driftPool[i].exactSubLag48) / dt)
                        }
                    }
                }
                if !slopes.isEmpty {
                    slopes.sort()
                    let rawSlope = percentileSorted(slopes, 0.5)
                    let clampedSlope = min(250e-6, max(-250e-6, rawSlope))
                    var intercepts = driftPool.map { $0.exactSubLag48 - clampedSlope * $0.centerFrame48 }
                    intercepts.sort()
                    let medIntercept = percentileSorted(intercepts, 0.5)
                    let driftSortedLags = driftPool.map(\.exactSubLag48).sorted()
                    let driftMedConst = percentileSorted(driftSortedLags, 0.5)
                    var resLin = driftPool.map { abs($0.exactSubLag48 - (medIntercept + clampedSlope * $0.centerFrame48)) }
                    var resConst = driftPool.map { abs($0.exactSubLag48 - driftMedConst) }
                    resLin.sort()
                    resConst.sort()
                    let madLinear = percentileSorted(resLin, 0.5)
                    let madConst = percentileSorted(resConst, 0.5)
                    let totalDriftSamples = abs(clampedSlope) * Double(vocal.count)
                    if rawSlope.isFinite,
                       medIntercept.isFinite,
                       abs(clampedSlope * 1e6) > 5.0,
                       totalDriftSamples >= 2.5,
                       madLinear <= 3.5,
                       madLinear < 0.35 * max(madConst, 1e-6)
                    {
                        driftSlope = clampedSlope
                        lag0 = medIntercept
                    }
                }
            }
        }

        let maxPassingZ = passing.map(\.zScore).max() ?? bestOverallZ
        return DelayAndDriftEstimate(
            detected: true,
            lagSamples48: Int(lag0.rounded()),
            lag0Exact: lag0,
            driftSlope: driftSlope,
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

    private static func refineLag48kSubsample(
        vocal: [Float],
        bgmL: [Float],
        bgmR: [Float],
        coarseLag: Int,
        windowStart48: Int,
        windowLen48: Int
    ) -> RefinedWindowHit {
        let searchRadius = 36
        let bgRadius = 240
        let bgExcludeRadius = 16
        let fallbackCenter = Double(windowStart48) + 0.5 * Double(windowLen48)
        let bgmCount = min(bgmL.count, bgmR.count)

        let vStart = max(windowStart48, max(0, coarseLag))
        let vEnd = min(vocal.count, windowStart48 + windowLen48, bgmCount + coarseLag)
        let len = vEnd - vStart
        guard len >= 2_048 else {
            return RefinedWindowHit(centerFrame48: fallbackCenter, exactSubLag48: Double(coarseLag), peakZ48: 0.0)
        }

        let bStart = vStart - coarseLag
        var midSq = 0.0
        var sideSq = 0.0
        for i in 0..<len {
            let l = Double(bgmL[bStart + i])
            let r = Double(bgmR[bStart + i])
            let m = 0.5 * (l + r)
            let s = 0.5 * (l - r)
            midSq += m * m
            sideSq += s * s
        }
        let useSide = sideSq > 4.0 * midSq
        var bgmRef = [Float](repeating: 0, count: len)
        var vMean = 0.0
        var bMean = 0.0
        var wSum = 0.0
        var wtSum = 0.0
        for i in 0..<len {
            let bVal = useSide
                ? (0.5 * (bgmL[bStart + i] - bgmR[bStart + i]))
                : (0.5 * (bgmL[bStart + i] + bgmR[bStart + i]))
            bgmRef[i] = bVal
            let bd = Double(bVal)
            let vd = Double(vocal[vStart + i])
            bMean += bd
            vMean += vd
            let e = bd * bd
            wSum += e
            wtSum += e * Double(vStart + i)
        }
        let invLen = 1.0 / Double(len)
        let vMeanF = Float(vMean * invLen)
        let bMeanF = Float(bMean * invLen)
        let center48 = wSum > 1e-15 ? (wtSum / wSum) : (Double(vStart) + 0.5 * Double(len))

        let neededFft = 2 * len
        let log2n = nextPowerOfTwoExponent(neededFft)
        let fftLen = 1 << log2n
        let halfLen = fftLen / 2
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return RefinedWindowHit(centerFrame48: center48, exactSubLag48: Double(coarseLag), peakZ48: 0.0)
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var vRe = [Float](repeating: 0, count: halfLen)
        var vIm = [Float](repeating: 0, count: halfLen)
        var bRe = [Float](repeating: 0, count: halfLen)
        var bIm = [Float](repeating: 0, count: halfLen)

        let kLo = min(halfLen, max(1, Int((80.0 * Double(fftLen) / Double(sampleRateHz)).rounded())))
        var bestDelta = 0
        var bestVal = -1.0
        var subDelta = 0.0
        var peakZ48 = 0.0

        vRe.withUnsafeMutableBufferPointer { vr in
            vIm.withUnsafeMutableBufferPointer { vi in
                bRe.withUnsafeMutableBufferPointer { br in
                    bIm.withUnsafeMutableBufferPointer { bi in
                        guard let vrp = vr.baseAddress, let vip = vi.baseAddress,
                              let brp = br.baseAddress, let bip = bi.baseAddress else { return }

                        let pairs = len / 2
                        for k in 0..<pairs {
                            let i0 = k * 2
                            let i1 = i0 + 1
                            vrp[k] = vocal[vStart + i0] - vMeanF
                            vip[k] = vocal[vStart + i1] - vMeanF
                            brp[k] = bgmRef[i0] - bMeanF
                            bip[k] = bgmRef[i1] - bMeanF
                        }
                        if (len & 1) == 1 {
                            let last = len - 1
                            vrp[pairs] = vocal[vStart + last] - vMeanF
                            brp[pairs] = bgmRef[last] - bMeanF
                        }

                        var vSplit = DSPSplitComplex(realp: vrp, imagp: vip)
                        var bSplit = DSPSplitComplex(realp: brp, imagp: bip)
                        vDSP_fft_zrip(setup, &vSplit, 1, log2n, FFTDirection(kFFTDirection_Forward))
                        vDSP_fft_zrip(setup, &bSplit, 1, log2n, FFTDirection(kFFTDirection_Forward))

                        // Zero DC, Nyquist (packed in vip[0]), and < 80 Hz sub-bass bins.
                        for k in 0..<kLo {
                            vrp[k] = 0.0
                            vip[k] = 0.0
                        }

                        var maxMagSq: Float = 0.0
                        for k in kLo..<halfLen {
                            let re = vrp[k] * brp[k] + vip[k] * bip[k]
                            let im = vip[k] * brp[k] - vrp[k] * bip[k]
                            let magSq = re * re + im * im
                            if magSq > maxMagSq { maxMagSq = magSq }
                            vrp[k] = re
                            vip[k] = im
                        }
                        let eps = max(Float(1e-12), 1e-6 * sqrtf(maxMagSq))
                        for k in kLo..<halfLen {
                            let re = vrp[k]
                            let im = vip[k]
                            let invMag = 1.0 / (sqrtf(re * re + im * im) + eps)
                            vrp[k] = re * invMag
                            vip[k] = im * invMag
                        }

                        vDSP_fft_zrip(setup, &vSplit, 1, log2n, FFTDirection(kFFTDirection_Inverse))

                        @inline(__always)
                        func ccAbs(_ delta: Int) -> Double {
                            let idx = delta >= 0 ? delta : (fftLen + delta)
                            return abs(Double((idx & 1) == 0 ? vrp[idx >> 1] : vip[idx >> 1]))
                        }

                        for delta in -searchRadius...searchRadius {
                            let val = ccAbs(delta)
                            if val > bestVal {
                                bestVal = val
                                bestDelta = delta
                            }
                        }

                        if bestDelta > -searchRadius && bestDelta < searchRadius {
                            let yPrev = ccAbs(bestDelta - 1)
                            let yCenter = bestVal
                            let yNext = ccAbs(bestDelta + 1)
                            let denom = yPrev - 2.0 * yCenter + yNext
                            if yPrev <= yCenter && yNext <= yCenter && denom < -1e-18 {
                                let raw = 0.5 * (yPrev - yNext) / denom
                                if raw.isFinite {
                                    subDelta = min(0.5, max(-0.5, raw))
                                }
                            }
                        }

                        let maxBg = min(bgRadius, halfLen - 1)
                        var bgSum = 0.0
                        var bgSumSq = 0.0
                        var bgCount = 0
                        for d in -maxBg...maxBg where abs(d - bestDelta) > bgExcludeRadius {
                            let val = ccAbs(d)
                            bgSum += val
                            bgSumSq += val * val
                            bgCount += 1
                        }
                        if bgCount >= 8 {
                            let invBg = 1.0 / Double(bgCount)
                            let mean = bgSum * invBg
                            let std = sqrt(max(0.0, bgSumSq * invBg - mean * mean))
                            let z = (bestVal - mean) / (std + 1e-12)
                            if z.isFinite {
                                peakZ48 = max(0.0, z)
                            }
                        }
                    }
                }
            }
        }

        return RefinedWindowHit(
            centerFrame48: center48,
            exactSubLag48: Double(coarseLag + bestDelta) + subDelta,
            peakZ48: peakZ48
        )
    }

    /// Aligns `src` to a `count`-frame target grid. Uses a fast integer copy when `driftSlope == 0`,
    /// and 4-point Catmull-Rom cubic Hermite interpolation at `srcPos = n - (lag0 + driftSlope * n)`
    /// when `driftSlope != 0`.
    internal static func alignReference(
        src: [Float],
        count: Int,
        lag0: Double,
        driftSlope: Double
    ) -> [Float] {
        guard count > 0, !src.isEmpty else {
            return [Float](repeating: 0.0, count: max(0, count))
        }
        var dst = [Float](repeating: 0.0, count: count)
        let srcCount = src.count

        if driftSlope == 0.0 {
            let lagInt = Int(lag0.rounded())
            let dstStart = max(0, lagInt)
            let dstEnd = min(count, srcCount + lagInt)
            let copyLen = dstEnd - dstStart
            if copyLen > 0 {
                let srcStart = dstStart - lagInt
                src.withUnsafeBufferPointer { sB in
                    dst.withUnsafeMutableBufferPointer { dB in
                        guard let sp = sB.baseAddress, let dp = dB.baseAddress else { return }
                        dp.advanced(by: dstStart).update(from: sp.advanced(by: srcStart), count: copyLen)
                    }
                }
            }
            return dst
        }

        src.withUnsafeBufferPointer { sB in
            dst.withUnsafeMutableBufferPointer { dB in
                guard let sp = sB.baseAddress, let dp = dB.baseAddress else { return }
                let lastIdx = srcCount - 1
                let safeFastEnd = srcCount - 2
                for n in 0..<count {
                    let dn = Double(n)
                    let srcPos = dn - (lag0 + driftSlope * dn)
                    let i1 = Int(floor(srcPos))
                    if i1 >= 1 && i1 < safeFastEnd {
                        let t = Float(srcPos - Double(i1))
                        let t2 = t * t
                        let t3 = t2 * t
                        let p0 = sp[i1 - 1]
                        let p1 = sp[i1]
                        let p2 = sp[i1 + 1]
                        let p3 = sp[i1 + 2]
                        dp[n] = 0.5 * (
                            (2.0 * p1)
                            + (-p0 + p2) * t
                            + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
                            + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
                        )
                    } else if i1 >= -1 && i1 <= srcCount {
                        let t = Float(srcPos - Double(i1))
                        let t2 = t * t
                        let t3 = t2 * t
                        let p0: Float = (i1 - 1 >= 0 && i1 - 1 <= lastIdx) ? sp[i1 - 1] : 0.0
                        let p1: Float = (i1 >= 0 && i1 <= lastIdx) ? sp[i1] : 0.0
                        let p2: Float = (i1 + 1 >= 0 && i1 + 1 <= lastIdx) ? sp[i1 + 1] : 0.0
                        let p3: Float = (i1 + 2 >= 0 && i1 + 2 <= lastIdx) ? sp[i1 + 2] : 0.0
                        dp[n] = 0.5 * (
                            (2.0 * p1)
                            + (-p0 + p2) * t
                            + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
                            + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
                        )
                    }
                }
            }
        }
        return dst
    }

    // MARK: - Stage 2: 26-basis Hammerstein STFT IRLS + Wiener/MLP RES

    internal struct STFTWindowParams: Sendable {
        let window: [Float]
        let windowSq: [Float]
        let fwdScale: Float
        let invScale: Float
    }

    internal enum IRLSRobustMode: Sendable {
        case doubleTalkCauchy
        case calibrationMild
    }

    internal struct HammersteinSolveResult: Sendable {
        var eRe: [Float]
        var eIm: [Float]
        var pYhat: [Float]
        var pErr: [Float]
        var pRev: [Float]
        var pOrig: [Float]?
        var alphaRaw: [Double]
        let relScale: [Double]
        var weightsRe: [Float]
        var weightsIm: [Float]
        var eErrFrame: [Double]
    }

    internal static func makeSTFTWindowParams() -> STFTWindowParams {
        let nFft = stftN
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
        let fwdScale = Float(0.5 / winL1)
        let invScale = Float(winL1 / Double(nFft))
        return STFTWindowParams(window: win, windowSq: winSq, fwdScale: fwdScale, invScale: invScale)
    }

    /// Builds fixed-scale Hammerstein nonlinear channels (`nlOdd = xM * |xM|`,
    /// `nlComp = xM * sqrt(envSq)` with a 35 ms 1-pole RMS envelope of `0.5 * (xM^2 + xS^2)`).
    internal static func buildHammersteinChannels(
        xM: [Float],
        xS: [Float]
    ) -> (nlOdd: [Float], nlComp: [Float]) {
        let count = min(xM.count, xS.count)
        guard count > 0 else { return ([], []) }

        var absM = [Float](repeating: 0.0, count: count)
        var nlOdd = [Float](repeating: 0.0, count: count)
        vDSP_vabs(xM, 1, &absM, 1, vDSP_Length(count))
        vDSP_vmul(xM, 1, absM, 1, &nlOdd, 1, vDSP_Length(count))

        var nlComp = [Float](repeating: 0.0, count: count)
        let alpha = exp(-1.0 / (0.035 * Double(sampleRateHz)))
        let oneMinusAlpha = 1.0 - alpha
        var envSq = 0.0
        xM.withUnsafeBufferPointer { mB in
            xS.withUnsafeBufferPointer { sB in
                nlComp.withUnsafeMutableBufferPointer { cB in
                    guard let mp = mB.baseAddress, let sp = sB.baseAddress, let cp = cB.baseAddress else { return }
                    for n in 0..<count {
                        let xm = Double(mp[n])
                        let xs = Double(sp[n])
                        envSq = alpha * envSq + oneMinusAlpha * 0.5 * (xm * xm + xs * xs)
                        cp[n] = Float(xm * sqrt(max(0.0, envSq)))
                    }
                }
            }
        }
        return (nlOdd, nlComp)
    }

    internal static func computeFrameEnergies(
        yRe: [Float],
        yIm: [Float],
        xmRe: [Float],
        xmIm: [Float],
        xsRe: [Float],
        xsIm: [Float],
        numBins: Int,
        numFrames: Int
    ) -> (eMicFrame: [Double], eRefFrame: [Double]) {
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
        return (eMicFrame, eRefFrame)
    }

    private struct HammersteinReadBundle: @unchecked Sendable {
        let yr: UnsafePointer<Float>
        let yi: UnsafePointer<Float>
        let mr: UnsafePointer<Float>
        let mi: UnsafePointer<Float>
        let sr: UnsafePointer<Float>
        let si: UnsafePointer<Float>
        let nor: UnsafePointer<Float>
        let noi: UnsafePointer<Float>
        let ncr: UnsafePointer<Float>
        let nci: UnsafePointer<Float>
        let omr: UnsafePointer<Float>?
        let omi: UnsafePointer<Float>?
        let osr: UnsafePointer<Float>?
        let osi: UnsafePointer<Float>?
    }

    private struct HammersteinWriteBundle: @unchecked Sendable {
        let er: UnsafeMutablePointer<Float>?
        let ei: UnsafeMutablePointer<Float>?
        let py: UnsafeMutablePointer<Float>
        let pe: UnsafeMutablePointer<Float>
        let pr: UnsafeMutablePointer<Float>
        let po: UnsafeMutablePointer<Float>?
        let al: UnsafeMutablePointer<Double>
        let rs: UnsafeMutablePointer<Double>
        let wr: UnsafeMutablePointer<Float>?
        let wi: UnsafeMutablePointer<Float>?
        let chunkErrFrames: UnsafeMutablePointer<Double>
    }

    private struct BasisTerm: Sendable {
        // 0 = Mid, 1 = Side, 2 = nlOdd, 3 = nlComp
        let channel: Int
        let shift: Int
        let ridge: Double
    }

    internal static func solveHammersteinIRLS(
        yRe: [Float], yIm: [Float],
        xmRe: [Float], xmIm: [Float],
        xsRe: [Float], xsIm: [Float],
        noRe: [Float], noIm: [Float],
        ncRe: [Float], ncIm: [Float],
        omRe: [Float]?, omIm: [Float]?,
        osRe: [Float]?, osIm: [Float]?,
        numFrames: Int,
        activeIndices: [Int],
        alphaIndices: [Int],
        swInit: [Float],
        iterations: Int,
        robustMode: IRLSRobustMode,
        priorProfile: SpeakerAcousticProfile?,
        priorSubLagSamples: Double = 0.0,
        priorGainScale: Double = 1.0,
        storeWeights: Bool,
        storeResidualComplex: Bool
    ) -> HammersteinSolveResult {
        let numBins = stftBins
        let totalTF = numBins * numFrames
        let kTotal = SpeakerAcousticProfile.basisCount
        let midTaps = SpeakerAcousticProfile.midTaps
        let sideTaps = SpeakerAcousticProfile.sideTaps
        let nlOddTaps = SpeakerAcousticProfile.nlOddTaps
        let nlCompTaps = SpeakerAcousticProfile.nlCompTaps
        let midCount = midTaps.count
        let sideCount = sideTaps.count
        let linearCount = midCount + sideCount

        let nlRidge: Double = activeIndices.count < 80 ? 5e-2 : 8e-3
        var basis: [BasisTerm] = []
        basis.reserveCapacity(kTotal)
        for m in midTaps { basis.append(BasisTerm(channel: 0, shift: m, ridge: 1e-3)) }
        for m in sideTaps { basis.append(BasisTerm(channel: 1, shift: m, ridge: 5e-3)) }
        for m in nlOddTaps { basis.append(BasisTerm(channel: 2, shift: m, ridge: nlRidge)) }
        for m in nlCompTaps { basis.append(BasisTerm(channel: 3, shift: m, ridge: nlRidge)) }
        let basisSnapshot = basis

        let hasOrig = (omRe?.count ?? 0) >= totalTF
            && (omIm?.count ?? 0) >= totalTF
            && (osRe?.count ?? 0) >= totalTF
            && (osIm?.count ?? 0) >= totalTF

        var eRe = storeResidualComplex ? [Float](repeating: 0.0, count: totalTF) : []
        var eIm = storeResidualComplex ? [Float](repeating: 0.0, count: totalTF) : []
        var pYhat = [Float](repeating: 0.0, count: totalTF)
        var pErr = [Float](repeating: 0.0, count: totalTF)
        var pRev = [Float](repeating: 0.0, count: totalTF)
        var pOrig: [Float]? = hasOrig ? [Float](repeating: 0.0, count: totalTF) : nil
        var alphaRaw = [Double](repeating: 0.25, count: numBins)
        var relScaleOut = [Double](repeating: 0.1, count: numBins)
        var weightsRe = storeWeights ? [Float](repeating: 0.0, count: numBins * kTotal) : []
        var weightsIm = storeWeights ? [Float](repeating: 0.0, count: numBins * kTotal) : []

        let chunkCount = 32
        var chunkErrFrames = [Double](repeating: 0.0, count: chunkCount * numFrames)

        let activeSnapshot = activeIndices
        let alphaSnapshot = alphaIndices
        let swInitSnapshot = swInit
        let priorWeightsRe: [Float]? = priorProfile?.weightsRe
        let priorWeightsIm: [Float]? = priorProfile?.weightsIm
        let hasPrior = (priorWeightsRe?.count ?? 0) == numBins * kTotal
            && (priorWeightsIm?.count ?? 0) == numBins * kTotal

        let dummyFloat: [Float] = [0.0]
        let omReRef = hasOrig ? omRe! : dummyFloat
        let omImRef = hasOrig ? omIm! : dummyFloat
        let osReRef = hasOrig ? osRe! : dummyFloat
        let osImRef = hasOrig ? osIm! : dummyFloat
        var pOrigBuf = pOrig ?? []

        let runBody: (HammersteinReadBundle, HammersteinWriteBundle) -> Void = { rb, wb in
            DispatchQueue.concurrentPerform(iterations: chunkCount) { chunk in
                let fStart = (chunk * numBins) / chunkCount
                let fEnd = ((chunk + 1) * numBins) / chunkCount
                if fStart >= fEnd { return }

                let vLen = vDSP_Length(numFrames)
                let chunkErrPtr = wb.chunkErrFrames.advanced(by: chunk * numFrames)

                var sw = [Float](repeating: 0, count: numFrames)
                var aRe = [Float](repeating: 0, count: kTotal * numFrames)
                var aIm = [Float](repeating: 0, count: kTotal * numFrames)
                var ywRe = [Float](repeating: 0, count: numFrames)
                var ywIm = [Float](repeating: 0, count: numFrames)
                var yhRe = [Float](repeating: 0, count: numFrames)
                var yhIm = [Float](repeating: 0, count: numFrames)
                var yoRe = hasOrig ? [Float](repeating: 0, count: numFrames) : []
                var yoIm = hasOrig ? [Float](repeating: 0, count: numFrames) : []

                var errSqActive = [Double](repeating: 0, count: activeSnapshot.count)
                var binRefSq = [Double](repeating: 0, count: numFrames)
                var refSqActive = robustMode == .calibrationMild ? [Double](repeating: 0, count: activeSnapshot.count) : []
                var ratioVals: [Double] = []
                ratioVals.reserveCapacity(alphaSnapshot.count)
                var ratioAllVals = [Double](repeating: 0, count: alphaSnapshot.count)

                var rRe = [Double](repeating: 0, count: kTotal * kTotal)
                var rIm = [Double](repeating: 0, count: kTotal * kTotal)
                var pRe = [Double](repeating: 0, count: kTotal)
                var pIm = [Double](repeating: 0, count: kTotal)
                var rEqRe = [Double](repeating: 0, count: kTotal * kTotal)
                var rEqIm = [Double](repeating: 0, count: kTotal * kTotal)
                var pEqRe = [Double](repeating: 0, count: kTotal)
                var pEqIm = [Double](repeating: 0, count: kTotal)
                var scaleDiag = [Double](repeating: 1.0, count: kTotal)
                var lRe = [Double](repeating: 0, count: kTotal * kTotal)
                var lIm = [Double](repeating: 0, count: kTotal * kTotal)
                var zRe = [Double](repeating: 0, count: kTotal)
                var zIm = [Double](repeating: 0, count: kTotal)
                var uRe = [Double](repeating: 0, count: kTotal)
                var uIm = [Double](repeating: 0, count: kTotal)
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
                                                let yBinRe = rb.yr.advanced(by: off)
                                                let yBinIm = rb.yi.advanced(by: off)
                                                let mBinRe = rb.mr.advanced(by: off)
                                                let mBinIm = rb.mi.advanced(by: off)
                                                let sBinRe = rb.sr.advanced(by: off)
                                                let sBinIm = rb.si.advanced(by: off)
                                                let noBinRe = rb.nor.advanced(by: off)
                                                let noBinIm = rb.noi.advanced(by: off)
                                                let ncBinRe = rb.ncr.advanced(by: off)
                                                let ncBinIm = rb.nci.advanced(by: off)
                                                let isRealOnlyBin = (f == 0 || f == numBins - 1)
                                                let binEnergyScale: Double = isRealOnlyBin ? 1.0 : 2.0

                                                swInitSnapshot.withUnsafeBufferPointer { initB in
                                                    swPtr.update(from: initB.baseAddress!, count: numFrames)
                                                }

                                                // Precompute per-frame local reference neighborhood energy for
                                                // reference-normalized Cauchy IRLS reweighting (avoids crushing
                                                // loud chorus echo-only frames relative to quiet intro/empty bins).
                                                var prevCur = 0.0
                                                for t in 0..<numFrames {
                                                    let mr = Double(mBinRe[t])
                                                    let mi = isRealOnlyBin ? 0.0 : Double(mBinIm[t])
                                                    let sr = Double(sBinRe[t])
                                                    let si = isRealOnlyBin ? 0.0 : Double(sBinIm[t])
                                                    let cur = mr * mr + mi * mi + sr * sr + si * si
                                                    binRefSq[t] = cur + 0.35 * prevCur
                                                    prevCur = cur
                                                }
                                                var maxBinRefSq = 0.0
                                                for t in activeSnapshot {
                                                    let v = binRefSq[t]
                                                    if v > maxBinRefSq { maxBinRefSq = v }
                                                }
                                                let binRefFloor = max(1e-15, 3e-3 * maxBinRefSq)
                                                var latestRelScale = 0.1

                                                // Precompute prior micro-phase rotation e^{-j * 2 * pi * f * subLag / N}
                                                // and broadband gain adaptation (bulk lag is already removed by alignReference).
                                                var rotRe = priorGainScale
                                                var rotIm = 0.0
                                                if hasPrior && abs(priorSubLagSamples) > 1e-6 {
                                                    if isRealOnlyBin {
                                                        rotRe = (f == 0) ? priorGainScale : (priorGainScale * cos(Double.pi * priorSubLagSamples))
                                                        rotIm = 0.0
                                                    } else {
                                                        let phi = -2.0 * Double.pi * Double(f) * priorSubLagSamples / Double(stftN)
                                                        rotRe = priorGainScale * cos(phi)
                                                        rotIm = priorGainScale * sin(phi)
                                                    }
                                                }

                                                for iter in 0..<iterations {
                                                    // 1. Build weighted regressor rows A[j, t] = sw[t] * Phi[j, t].
                                                    for j in 0..<kTotal {
                                                        let term = basisSnapshot[j]
                                                        let srcRe: UnsafePointer<Float>
                                                        let srcIm: UnsafePointer<Float>
                                                        switch term.channel {
                                                        case 0: srcRe = mBinRe; srcIm = mBinIm
                                                        case 1: srcRe = sBinRe; srcIm = sBinIm
                                                        case 2: srcRe = noBinRe; srcIm = noBinIm
                                                        default: srcRe = ncBinRe; srcIm = ncBinIm
                                                        }
                                                        let dstRe = aRePtr.advanced(by: j * numFrames)
                                                        let dstIm = aImPtr.advanced(by: j * numFrames)
                                                        multiplyShifted(src: srcRe, weight: swPtr, dst: dstRe, shift: term.shift, count: numFrames)
                                                        if isRealOnlyBin {
                                                            vDSP_vclr(dstIm, 1, vLen)
                                                        } else {
                                                            multiplyShifted(src: srcIm, weight: swPtr, dst: dstIm, shift: term.shift, count: numFrames)
                                                        }
                                                    }
                                                    vDSP_vmul(yBinRe, 1, swPtr, 1, ywRePtr, 1, vLen)
                                                    if isRealOnlyBin {
                                                        vDSP_vclr(ywImPtr, 1, vLen)
                                                    } else {
                                                        vDSP_vmul(yBinIm, 1, swPtr, 1, ywImPtr, 1, vLen)
                                                    }

                                                    // 2. Assemble Hermitian R = A^* A^T and RHS p = A^* yw.
                                                    var traceSum = 0.0
                                                    var maxMidDiag = 0.0
                                                    var maxSideDiag = 0.0
                                                    var maxNlOddDiag = 0.0
                                                    var maxNlCompDiag = 0.0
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
                                                                let diag = max(0.0, Double(rr1) + Double(rr2))
                                                                rRe[j * kTotal + j] = diag
                                                                rIm[j * kTotal + j] = 0.0
                                                                traceSum += diag
                                                                let ch = basisSnapshot[j].channel
                                                                if ch == 0 {
                                                                    if diag > maxMidDiag { maxMidDiag = diag }
                                                                } else if ch == 1 {
                                                                    if diag > maxSideDiag { maxSideDiag = diag }
                                                                } else if ch == 2 {
                                                                    if diag > maxNlOddDiag { maxNlOddDiag = diag }
                                                                } else {
                                                                    if diag > maxNlCompDiag { maxNlCompDiag = diag }
                                                                }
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

                                                    let tr = max(1e-14, traceSum / Double(kTotal))

                                                    // 3. Optional calibrated MAP prior before equilibration.
                                                    // Skip uncalibrated bins (stored as all zeros outside the stimulus band).
                                                    if hasPrior, let pwRe = priorWeightsRe, let pwIm = priorWeightsIm {
                                                        let pOff = f * kTotal
                                                        var priorLinNormSq = 0.0
                                                        var priorNlNormSq = 0.0
                                                        for j in 0..<kTotal {
                                                            let wr0 = Double(pwRe[pOff + j])
                                                            let wi0 = isRealOnlyBin ? 0.0 : Double(pwIm[pOff + j])
                                                            let m2 = wr0 * wr0 + wi0 * wi0
                                                            if j < linearCount { priorLinNormSq += m2 } else { priorNlNormSq += m2 }
                                                        }
                                                        let useLinPrior = priorLinNormSq > 1e-12
                                                        let useNlPrior = priorNlNormSq > 1e-12
                                                        if useLinPrior || useNlPrior {
                                                            for j in 0..<kTotal {
                                                                if j < linearCount ? !useLinPrior : !useNlPrior { continue }
                                                                let wr0 = Double(pwRe[pOff + j])
                                                                let wi0 = isRealOnlyBin ? 0.0 : Double(pwIm[pOff + j])
                                                                let wpRe = wr0 * rotRe - wi0 * rotIm
                                                                let wpIm = isRealOnlyBin ? 0.0 : (wr0 * rotIm + wi0 * rotRe)
                                                                let effDiag = max(rRe[j * kTotal + j], 1e-6 * tr)
                                                                let lam = (j < linearCount ? 0.15 : 0.04) * effDiag
                                                                rRe[j * kTotal + j] += lam
                                                                pRe[j] += lam * wpRe
                                                                pIm[j] += lam * wpIm
                                                            }
                                                        }
                                                    }

                                                    // 4. Per-channel-group raw diagonal floors before equilibration:
                                                    // keeps starved taps (e.g. inside trailing silence gaps) and
                                                    // dead/collinear channels from amplifying noise while preserving
                                                    // exact cross-group equilibration across Mid / Side / nlOdd / nlComp.
                                                    let midFloor = max(1e-12, 1e-3 * maxMidDiag)
                                                    let sideFloor = max(1e-12, max(1e-3 * maxSideDiag, 1e-4 * maxMidDiag))
                                                    let nlOddFloor = max(1e-14, max(1e-3 * maxNlOddDiag, 1e-6 * maxMidDiag))
                                                    let nlCompFloor = max(1e-14, max(1e-3 * maxNlCompDiag, 1e-6 * maxMidDiag))
                                                    for j in 0..<kTotal {
                                                        switch basisSnapshot[j].channel {
                                                        case 0: rRe[j * kTotal + j] += midFloor
                                                        case 1: rRe[j * kTotal + j] += sideFloor
                                                        case 2: rRe[j * kTotal + j] += nlOddFloor
                                                        default: rRe[j * kTotal + j] += nlCompFloor
                                                        }
                                                    }

                                                    // 5. Column equilibration S R S + diag(ridge) u = S p, h = S u.
                                                    for j in 0..<kTotal {
                                                        let diag = max(rRe[j * kTotal + j], 1e-18)
                                                        scaleDiag[j] = 1.0 / sqrt(diag)
                                                        pEqRe[j] = scaleDiag[j] * pRe[j]
                                                        pEqIm[j] = scaleDiag[j] * pIm[j]
                                                    }
                                                    for j in 0..<kTotal {
                                                        let sj = scaleDiag[j]
                                                        rEqRe[j * kTotal + j] = 1.0 + basisSnapshot[j].ridge
                                                        rEqIm[j * kTotal + j] = 0.0
                                                        for k in (j + 1)..<kTotal {
                                                            let s = sj * scaleDiag[k]
                                                            let vr = rRe[j * kTotal + k] * s
                                                            let vi = rIm[j * kTotal + k] * s
                                                            rEqRe[j * kTotal + k] = vr
                                                            rEqIm[j * kTotal + k] = vi
                                                            rEqRe[k * kTotal + j] = vr
                                                            rEqIm[k * kTotal + j] = -vi
                                                        }
                                                    }

                                                    let solved = solveHermitianCholesky(
                                                        dim: kTotal,
                                                        rRe: rEqRe,
                                                        rIm: rEqIm,
                                                        pRe: pEqRe,
                                                        pIm: pEqIm,
                                                        lRe: &lRe,
                                                        lIm: &lIm,
                                                        zRe: &zRe,
                                                        zIm: &zIm,
                                                        hRe: &uRe,
                                                        hIm: &uIm
                                                    )
                                                    if !solved {
                                                        for j in 0..<kTotal { hRe[j] = 0; hIm[j] = 0 }
                                                    } else {
                                                        var normSqLin = 0.0
                                                        var normSqNL = 0.0
                                                        var allFinite = true
                                                        for j in 0..<kTotal {
                                                            let hr = scaleDiag[j] * uRe[j]
                                                            let hi = isRealOnlyBin ? 0.0 : (scaleDiag[j] * uIm[j])
                                                            if !hr.isFinite || !hi.isFinite {
                                                                allFinite = false
                                                                break
                                                            }
                                                            hRe[j] = hr
                                                            hIm[j] = hi
                                                            let magSq = hr * hr + hi * hi
                                                            if j < linearCount { normSqLin += magSq } else { normSqNL += magSq }
                                                        }
                                                        if !allFinite {
                                                            for j in 0..<kTotal { hRe[j] = 0; hIm[j] = 0 }
                                                        } else {
                                                            if normSqLin > 400.0 {
                                                                let sc = sqrt(400.0 / normSqLin)
                                                                for j in 0..<linearCount { hRe[j] *= sc; hIm[j] *= sc }
                                                            }
                                                            if normSqNL > 400.0 {
                                                                let sc = sqrt(400.0 / normSqNL)
                                                                for j in linearCount..<kTotal { hRe[j] *= sc; hIm[j] *= sc }
                                                            }
                                                        }
                                                    }

                                                    // 6. Predict echo Y_hat[f, t] = sum_j h[j] * Phi[j, t].
                                                    vDSP_vclr(yhRePtr, 1, vLen)
                                                    vDSP_vclr(yhImPtr, 1, vLen)
                                                    for j in 0..<kTotal {
                                                        let term = basisSnapshot[j]
                                                        let srcRe: UnsafePointer<Float>
                                                        let srcIm: UnsafePointer<Float>
                                                        switch term.channel {
                                                        case 0: srcRe = mBinRe; srcIm = mBinIm
                                                        case 1: srcRe = sBinRe; srcIm = sBinIm
                                                        case 2: srcRe = noBinRe; srcIm = noBinIm
                                                        default: srcRe = ncBinRe; srcIm = ncBinIm
                                                        }
                                                        accumulateComplexTap(
                                                            srcRe: srcRe, srcIm: srcIm,
                                                            hRe: Float(hRe[j]), hIm: isRealOnlyBin ? 0 : Float(hIm[j]),
                                                            dstRe: yhRePtr, dstIm: yhImPtr,
                                                            shift: term.shift, count: numFrames, realOnly: isRealOnlyBin
                                                        )
                                                    }

                                                    // 7. Robust IRLS reweighting.
                                                    if iter + 1 < iterations {
                                                        switch robustMode {
                                                        case .doubleTalkCauchy:
                                                            var binActiveCount = 0
                                                            for t in activeSnapshot {
                                                                let rq = binRefSq[t]
                                                                if rq >= binRefFloor {
                                                                    let dr = Double(yBinRe[t] - yhRePtr[t])
                                                                    let di = isRealOnlyBin ? 0.0 : Double(yBinIm[t] - yhImPtr[t])
                                                                    errSqActive[binActiveCount] = (dr * dr + di * di) / (rq + binRefFloor)
                                                                    binActiveCount += 1
                                                                }
                                                            }
                                                            let relScale: Double
                                                            if binActiveCount >= 6 {
                                                                errSqActive[0..<binActiveCount].sort()
                                                                let pos = 0.30 * Double(binActiveCount - 1)
                                                                let lo = Int(pos.rounded(.down))
                                                                let hi = min(binActiveCount - 1, lo + 1)
                                                                let q30 = errSqActive[lo] + (pos - Double(lo)) * (errSqActive[hi] - errSqActive[lo])
                                                                relScale = max(1e-8, q30.isFinite ? q30 : 0.1)
                                                            } else {
                                                                for (ai, t) in activeSnapshot.enumerated() {
                                                                    let dr = Double(yBinRe[t] - yhRePtr[t])
                                                                    let di = isRealOnlyBin ? 0.0 : Double(yBinIm[t] - yhImPtr[t])
                                                                    errSqActive[ai] = (dr * dr + di * di) / (binRefSq[t] + binRefFloor)
                                                                }
                                                                errSqActive.sort()
                                                                let q30 = percentileSorted(errSqActive, 0.30)
                                                                relScale = max(1e-8, q30.isFinite ? q30 : 0.1)
                                                            }
                                                            latestRelScale = relScale
                                                            vDSP_vclr(swPtr, 1, vLen)
                                                            for t in activeSnapshot {
                                                                let dr = Double(yBinRe[t] - yhRePtr[t])
                                                                let di = isRealOnlyBin ? 0.0 : Double(yBinIm[t] - yhImPtr[t])
                                                                let denom = max(1e-18, 1.35 * relScale * (binRefSq[t] + binRefFloor))
                                                                let u = (dr * dr + di * di) / denom
                                                                let w = 1.0 / (1.0 + u * sqrt(u))
                                                                swPtr[t] = Float(sqrt(w))
                                                            }
                                                        case .calibrationMild:
                                                            // Anchor outlier scale to bin-active frames so sparse sweeps
                                                            // are never misclassified as transient coughs/taps.
                                                            var maxRefSq = 0.0
                                                            for (ai, t) in activeSnapshot.enumerated() {
                                                                let mr = Double(mBinRe[t])
                                                                let mi = isRealOnlyBin ? 0.0 : Double(mBinIm[t])
                                                                let sr = Double(sBinRe[t])
                                                                let si = isRealOnlyBin ? 0.0 : Double(sBinIm[t])
                                                                let rq = mr * mr + mi * mi + sr * sr + si * si
                                                                refSqActive[ai] = rq
                                                                if rq > maxRefSq { maxRefSq = rq }
                                                            }
                                                            let refGate = max(1e-15, 1e-3 * maxRefSq)
                                                            var binActiveCount = 0
                                                            for (ai, t) in activeSnapshot.enumerated() where refSqActive[ai] >= refGate {
                                                                let dr = Double(yBinRe[t] - yhRePtr[t])
                                                                let di = isRealOnlyBin ? 0.0 : Double(yBinIm[t] - yhImPtr[t])
                                                                errSqActive[binActiveCount] = dr * dr + di * di
                                                                binActiveCount += 1
                                                            }
                                                            let resScale: Double
                                                            if binActiveCount >= 4 {
                                                                errSqActive[0..<binActiveCount].sort()
                                                                let pos = 0.75 * Double(binActiveCount - 1)
                                                                let lo = Int(pos.rounded(.down))
                                                                let hi = min(binActiveCount - 1, lo + 1)
                                                                resScale = max(1e-15, errSqActive[lo] + (pos - Double(lo)) * (errSqActive[hi] - errSqActive[lo]))
                                                            } else {
                                                                resScale = 1.0
                                                            }
                                                            let invDenom = 1.0 / (6.0 * resScale)
                                                            vDSP_vclr(swPtr, 1, vLen)
                                                            for t in activeSnapshot {
                                                                let dr = Double(yBinRe[t] - yhRePtr[t])
                                                                let di = isRealOnlyBin ? 0.0 : Double(yBinIm[t] - yhImPtr[t])
                                                                let e2 = dr * dr + di * di
                                                                if e2 <= 6.0 * resScale {
                                                                    swPtr[t] = 1.0
                                                                } else {
                                                                    let u = e2 * invDenom
                                                                    swPtr[t] = Float(1.0 / sqrt(1.0 + u))
                                                                }
                                                            }
                                                        }
                                                    }
                                                }

                                                wb.rs[f] = latestRelScale.isFinite ? max(1e-8, latestRelScale) : 0.1

                                                // Store calibrated Hammerstein weights if requested.
                                                if let wrP = wb.wr, let wiP = wb.wi {
                                                    let wOff = f * kTotal
                                                    for j in 0..<kTotal {
                                                        wrP[wOff + j] = Float(hRe[j])
                                                        wiP[wOff + j] = isRealOnlyBin ? 0.0 : Float(hIm[j])
                                                    }
                                                }

                                                // Optional original-singer-only linear echo prediction pOrig[f, t].
                                                if hasOrig, let omrBase = rb.omr, let omiBase = rb.omi,
                                                   let osrBase = rb.osr, let osiBase = rb.osi,
                                                   let dstPOBase = wb.po {
                                                    let omBinRe = omrBase.advanced(by: off)
                                                    let omBinIm = omiBase.advanced(by: off)
                                                    let osBinRe = osrBase.advanced(by: off)
                                                    let osBinIm = osiBase.advanced(by: off)
                                                    let dstPO = dstPOBase.advanced(by: off)
                                                    yoRe.withUnsafeMutableBufferPointer { yorB in
                                                        yoIm.withUnsafeMutableBufferPointer { yoiB in
                                                            let yorP = yorB.baseAddress!
                                                            let yoiP = yoiB.baseAddress!
                                                            vDSP_vclr(yorP, 1, vLen)
                                                            vDSP_vclr(yoiP, 1, vLen)
                                                            for j in 0..<midCount {
                                                                accumulateComplexTap(
                                                                    srcRe: omBinRe, srcIm: omBinIm,
                                                                    hRe: Float(hRe[j]), hIm: isRealOnlyBin ? 0 : Float(hIm[j]),
                                                                    dstRe: yorP, dstIm: yoiP,
                                                                    shift: basisSnapshot[j].shift, count: numFrames, realOnly: isRealOnlyBin
                                                                )
                                                            }
                                                            for j in midCount..<linearCount {
                                                                accumulateComplexTap(
                                                                    srcRe: osBinRe, srcIm: osBinIm,
                                                                    hRe: Float(hRe[j]), hIm: isRealOnlyBin ? 0 : Float(hIm[j]),
                                                                    dstRe: yorP, dstIm: yoiP,
                                                                    shift: basisSnapshot[j].shift, count: numFrames, realOnly: isRealOnlyBin
                                                                )
                                                            }
                                                            for t in 0..<numFrames {
                                                                let orv = Double(yorP[t])
                                                                let oiv = isRealOnlyBin ? 0.0 : Double(yoiP[t])
                                                                let po = orv * orv + oiv * oiv
                                                                dstPO[t] = po.isFinite ? Float(po) : 0.0
                                                            }
                                                        }
                                                    }
                                                }

                                                // Write residual, powers, late-reverb envelope (0.90 / 0.10), and alpha(f).
                                                let dstERe = wb.er?.advanced(by: off)
                                                let dstEIm = wb.ei?.advanced(by: off)
                                                let dstPY = wb.py.advanced(by: off)
                                                let dstPE = wb.pe.advanced(by: off)
                                                let dstPR = wb.pr.advanced(by: off)

                                                var maxDenom = 0.0
                                                var revState = 0.0
                                                var lowPtr = 0
                                                let lowCount = alphaSnapshot.count
                                                var nextLow = lowCount > 0 ? alphaSnapshot[0] : -1
                                                for t in 0..<numFrames {
                                                    let yr = yBinRe[t]
                                                    let yi = isRealOnlyBin ? 0.0 : yBinIm[t]
                                                    let phr = yhRePtr[t].isFinite ? yhRePtr[t] : 0.0
                                                    let phi = (isRealOnlyBin || !yhImPtr[t].isFinite) ? 0.0 : yhImPtr[t]
                                                    let dr = yr - phr
                                                    let di = yi - phi
                                                    let safeDr: Float = dr.isFinite ? dr : 0.0
                                                    let safeDi: Float = di.isFinite ? di : 0.0
                                                    if let erOut = dstERe, let eiOut = dstEIm {
                                                        erOut[t] = safeDr
                                                        eiOut[t] = safeDi
                                                    }
                                                    let py = Double(phr) * Double(phr) + Double(phi) * Double(phi)
                                                    let pe = Double(safeDr) * Double(safeDr) + Double(safeDi) * Double(safeDi)
                                                    dstPY[t] = Float(py)
                                                    dstPE[t] = Float(pe)
                                                    dstPR[t] = Float(revState)
                                                    chunkErrPtr[t] += binEnergyScale * pe
                                                    if t == nextLow {
                                                        let denom = py + 0.35 * revState
                                                        if denom > maxDenom { maxDenom = denom }
                                                        ratioAllVals[lowPtr] = pe / (denom + 1e-15)
                                                        lowPtr += 1
                                                        nextLow = lowPtr < lowCount ? alphaSnapshot[lowPtr] : -1
                                                    }
                                                    revState = 0.90 * revState + 0.10 * py
                                                }

                                                ratioVals.removeAll(keepingCapacity: true)
                                                let pyGate = max(1e-13, 0.01 * maxDenom)
                                                for (li, t) in alphaSnapshot.enumerated() {
                                                    let denom = Double(dstPY[t]) + 0.35 * Double(dstPR[t])
                                                    if denom >= pyGate {
                                                        ratioVals.append(ratioAllVals[li])
                                                    }
                                                }
                                                let rawAlpha: Double
                                                if ratioVals.count >= 3 {
                                                    ratioVals.sort()
                                                    rawAlpha = percentileSorted(ratioVals, 0.78)
                                                } else if !ratioAllVals.isEmpty {
                                                    ratioAllVals.sort()
                                                    rawAlpha = percentileSorted(ratioAllVals, 0.78)
                                                } else {
                                                    rawAlpha = 0.25
                                                }
                                                wb.al[f] = min(0.95, max(0.012, rawAlpha.isFinite ? rawAlpha : 0.25))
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

        yRe.withUnsafeBufferPointer { yrB in
            yIm.withUnsafeBufferPointer { yiB in
                xmRe.withUnsafeBufferPointer { mrB in
                    xmIm.withUnsafeBufferPointer { miB in
                        xsRe.withUnsafeBufferPointer { srB in
                            xsIm.withUnsafeBufferPointer { siB in
                                noRe.withUnsafeBufferPointer { norB in
                                    noIm.withUnsafeBufferPointer { noiB in
                                        ncRe.withUnsafeBufferPointer { ncrB in
                                            ncIm.withUnsafeBufferPointer { nciB in
                                                omReRef.withUnsafeBufferPointer { omrB in
                                                    omImRef.withUnsafeBufferPointer { omiB in
                                                        osReRef.withUnsafeBufferPointer { osrB in
                                                            osImRef.withUnsafeBufferPointer { osiB in
                                                                let rb = HammersteinReadBundle(
                                                                    yr: yrB.baseAddress!, yi: yiB.baseAddress!,
                                                                    mr: mrB.baseAddress!, mi: miB.baseAddress!,
                                                                    sr: srB.baseAddress!, si: siB.baseAddress!,
                                                                    nor: norB.baseAddress!, noi: noiB.baseAddress!,
                                                                    ncr: ncrB.baseAddress!, nci: nciB.baseAddress!,
                                                                    omr: hasOrig ? omrB.baseAddress : nil,
                                                                    omi: hasOrig ? omiB.baseAddress : nil,
                                                                    osr: hasOrig ? osrB.baseAddress : nil,
                                                                    osi: hasOrig ? osiB.baseAddress : nil
                                                                )
                                                                eRe.withUnsafeMutableBufferPointer { erB in
                                                                    eIm.withUnsafeMutableBufferPointer { eiB in
                                                                        pYhat.withUnsafeMutableBufferPointer { pyB in
                                                                            pErr.withUnsafeMutableBufferPointer { peB in
                                                                                pRev.withUnsafeMutableBufferPointer { prB in
                                                                                    pOrigBuf.withUnsafeMutableBufferPointer { poB in
                                                                                        alphaRaw.withUnsafeMutableBufferPointer { alB in
                                                                                            relScaleOut.withUnsafeMutableBufferPointer { rsB in
                                                                                                weightsRe.withUnsafeMutableBufferPointer { wrB in
                                                                                                    weightsIm.withUnsafeMutableBufferPointer { wiB in
                                                                                                        chunkErrFrames.withUnsafeMutableBufferPointer { ceB in
                                                                                                            let wb = HammersteinWriteBundle(
                                                                                                                er: storeResidualComplex ? erB.baseAddress : nil,
                                                                                                                ei: storeResidualComplex ? eiB.baseAddress : nil,
                                                                                                                py: pyB.baseAddress!,
                                                                                                                pe: peB.baseAddress!,
                                                                                                                pr: prB.baseAddress!,
                                                                                                                po: hasOrig ? poB.baseAddress : nil,
                                                                                                                al: alB.baseAddress!,
                                                                                                                rs: rsB.baseAddress!,
                                                                                                                wr: storeWeights ? wrB.baseAddress : nil,
                                                                                                                wi: storeWeights ? wiB.baseAddress : nil,
                                                                                                                chunkErrFrames: ceB.baseAddress!
                                                                                                            )
                                                                                                            runBody(rb, wb)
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
                        }
                    }
                }
            }
        }

        if hasOrig {
            pOrig = pOrigBuf
        }

        var eErrFrame = [Double](repeating: 0.0, count: numFrames)
        for chunk in 0..<chunkCount {
            let off = chunk * numFrames
            for t in 0..<numFrames {
                eErrFrame[t] += chunkErrFrames[off + t]
            }
        }

        return HammersteinSolveResult(
            eRe: eRe,
            eIm: eIm,
            pYhat: pYhat,
            pErr: pErr,
            pRev: pRev,
            pOrig: pOrig,
            alphaRaw: alphaRaw,
            relScale: relScaleOut,
            weightsRe: weightsRe,
            weightsIm: weightsIm,
            eErrFrame: eErrFrame
        )
    }

    /// Overlays 16-second overlapping Hann-blended local linear (14 Mid + 8 Side) solves
    /// anchored to `solved.weightsRe/Im` via a MAP prior, tracking Smart-Amp dynamic EQ and
    /// slow posture shifts across long takes (>= 24 s) while holding the global nonlinear taps.
    private static func refineLocalLinearSegments(
        yRe: [Float], yIm: [Float],
        xmRe: [Float], xmIm: [Float],
        xsRe: [Float], xsIm: [Float],
        noRe: [Float], noIm: [Float],
        ncRe: [Float], ncIm: [Float],
        omRe: [Float]?, omIm: [Float]?,
        osRe: [Float]?, osIm: [Float]?,
        numFrames: Int,
        activeMask: [UInt8],
        alphaIndices: [Int],
        solved: inout HammersteinSolveResult
    ) {
        let numBins = stftBins
        let totalTF = numBins * numFrames
        let kTotal = SpeakerAcousticProfile.basisCount
        let midTaps = SpeakerAcousticProfile.midTaps
        let sideTaps = SpeakerAcousticProfile.sideTaps
        let nlOddTaps = SpeakerAcousticProfile.nlOddTaps
        let nlCompTaps = SpeakerAcousticProfile.nlCompTaps
        let midCount = midTaps.count
        let linCount = midCount + sideTaps.count

        guard solved.weightsRe.count == numBins * kTotal,
              solved.weightsIm.count == numBins * kTotal,
              solved.relScale.count == numBins,
              solved.eRe.count == totalTF,
              solved.eIm.count == totalTF else {
            return
        }

        let segLen = 1_500 // ~16.0 s
        let segHop = 750   // ~8.0 s (50% overlap)
        var segStarts: [Int] = []
        var pos = 0
        while pos + segLen <= numFrames {
            segStarts.append(pos)
            pos += segHop
        }
        if segStarts.isEmpty {
            segStarts.append(0)
        } else if segStarts[segStarts.count - 1] + segLen < numFrames {
            segStarts.append(max(0, numFrames - segLen))
        }
        let segCount = segStarts.count
        if segCount <= 1 {
            return
        }

        var tapers: [[Float]] = []
        tapers.reserveCapacity(segCount)
        var taperSum = [Float](repeating: 0.0, count: numFrames)
        var segActiveCounts = [Int](repeating: 0, count: segCount)
        for s in 0..<segCount {
            let s0 = segStarts[s]
            let s1 = min(numFrames, s0 + segLen)
            let len = s1 - s0
            var tap = [Float](repeating: 1.0, count: len)
            if len >= 2 {
                let twoPiOverNm1 = 2.0 * Double.pi / Double(len - 1)
                for i in 0..<len {
                    tap[i] = Float(0.5 * (1.0 - cos(twoPiOverNm1 * Double(i))))
                }
                let half = len / 2
                if s == 0 {
                    for i in 0..<half { tap[i] = 1.0 }
                }
                if s == segCount - 1 {
                    for i in half..<len { tap[i] = 1.0 }
                }
            }
            var actCnt = 0
            for i in 0..<len {
                taperSum[s0 + i] += tap[i]
                if activeMask[s0 + i] != 0 { actCnt += 1 }
            }
            segActiveCounts[s] = actCnt
            tapers.append(tap)
        }
        var invTaperSum = [Float](repeating: 1.0, count: numFrames)
        for t in 0..<numFrames {
            invTaperSum[t] = taperSum[t] > 1e-8 ? (1.0 / taperSum[t]) : 1.0
        }

        var linBasis: [BasisTerm] = []
        linBasis.reserveCapacity(linCount)
        for m in midTaps { linBasis.append(BasisTerm(channel: 0, shift: m, ridge: 1e-3)) }
        for m in sideTaps { linBasis.append(BasisTerm(channel: 1, shift: m, ridge: 5e-3)) }
        let linBasisSnap = linBasis

        let hasOrig = (omRe?.count ?? 0) >= totalTF
            && (omIm?.count ?? 0) >= totalTF
            && (osRe?.count ?? 0) >= totalTF
            && (osIm?.count ?? 0) >= totalTF
            && (solved.pOrig?.count ?? 0) >= totalTF

        var eRe: [Float] = []
        var eIm: [Float] = []
        var pYhat: [Float] = []
        var pErr: [Float] = []
        var pRev: [Float] = []
        var pOrigBuf: [Float] = []
        var alphaRaw: [Double] = []
        swap(&eRe, &solved.eRe)
        swap(&eIm, &solved.eIm)
        swap(&pYhat, &solved.pYhat)
        swap(&pErr, &solved.pErr)
        swap(&pRev, &solved.pRev)
        if hasOrig {
            swap(&pOrigBuf, &solved.pOrig!)
            solved.pOrig = nil
        }
        swap(&alphaRaw, &solved.alphaRaw)
        let weightsRe = solved.weightsRe
        let weightsIm = solved.weightsIm
        let relScaleGlobal = solved.relScale

        let chunkCount = 32
        var chunkErrFrames = [Double](repeating: 0.0, count: chunkCount * numFrames)
        let dummyFloat: [Float] = [0.0]
        let omReRef = hasOrig ? omRe! : dummyFloat
        let omImRef = hasOrig ? omIm! : dummyFloat
        let osReRef = hasOrig ? osRe! : dummyFloat
        let osImRef = hasOrig ? osIm! : dummyFloat

        let segStartsSnap = segStarts
        let tapersSnap = tapers
        let invTaperSnap = invTaperSum
        let segActSnap = segActiveCounts
        let activeMaskSnap = activeMask
        let alphaSnap = alphaIndices
        let weightsReSnap = weightsRe
        let weightsImSnap = weightsIm
        let relScaleSnap = relScaleGlobal
        let nlOddSnap = nlOddTaps
        let nlCompSnap = nlCompTaps

        struct LocalWriteBundle: @unchecked Sendable {
            let er: UnsafeMutablePointer<Float>
            let ei: UnsafeMutablePointer<Float>
            let py: UnsafeMutablePointer<Float>
            let pe: UnsafeMutablePointer<Float>
            let pr: UnsafeMutablePointer<Float>
            let po: UnsafeMutablePointer<Float>?
            let al: UnsafeMutablePointer<Double>
            let chunkErrFrames: UnsafeMutablePointer<Double>
        }

        let runBody: (HammersteinReadBundle, LocalWriteBundle) -> Void = { rb, wb in
            DispatchQueue.concurrentPerform(iterations: chunkCount) { chunk in
                let fStart = (chunk * numBins) / chunkCount
                let fEnd = ((chunk + 1) * numBins) / chunkCount
                if fStart >= fEnd { return }

                let chunkErrPtr = wb.chunkErrFrames.advanced(by: chunk * numFrames)
                let vLenFull = vDSP_Length(numFrames)

                var yhNLRe = [Float](repeating: 0, count: numFrames)
                var yhNLIm = [Float](repeating: 0, count: numFrames)
                var yTgtRe = [Float](repeating: 0, count: numFrames)
                var yTgtIm = [Float](repeating: 0, count: numFrames)
                var yhLinAccRe = [Float](repeating: 0, count: numFrames)
                var yhLinAccIm = [Float](repeating: 0, count: numFrames)
                var yoAccRe = hasOrig ? [Float](repeating: 0, count: numFrames) : []
                var yoAccIm = hasOrig ? [Float](repeating: 0, count: numFrames) : []
                var binRefSq = [Double](repeating: 0, count: numFrames)

                var swSeg = [Float](repeating: 0, count: segLen)
                var aRe = [Float](repeating: 0, count: linCount * segLen)
                var aIm = [Float](repeating: 0, count: linCount * segLen)
                var ywRe = [Float](repeating: 0, count: segLen)
                var ywIm = [Float](repeating: 0, count: segLen)
                var yhSegRe = [Float](repeating: 0, count: segLen)
                var yhSegIm = [Float](repeating: 0, count: segLen)
                var yoSegRe = hasOrig ? [Float](repeating: 0, count: segLen) : []
                var yoSegIm = hasOrig ? [Float](repeating: 0, count: segLen) : []

                var rRe = [Double](repeating: 0, count: linCount * linCount)
                var rIm = [Double](repeating: 0, count: linCount * linCount)
                var pRe = [Double](repeating: 0, count: linCount)
                var pIm = [Double](repeating: 0, count: linCount)
                var rEqRe = [Double](repeating: 0, count: linCount * linCount)
                var rEqIm = [Double](repeating: 0, count: linCount * linCount)
                var pEqRe = [Double](repeating: 0, count: linCount)
                var pEqIm = [Double](repeating: 0, count: linCount)
                var scaleDiag = [Double](repeating: 1.0, count: linCount)
                var lRe = [Double](repeating: 0, count: linCount * linCount)
                var lIm = [Double](repeating: 0, count: linCount * linCount)
                var zRe = [Double](repeating: 0, count: linCount)
                var zIm = [Double](repeating: 0, count: linCount)
                var uRe = [Double](repeating: 0, count: linCount)
                var uIm = [Double](repeating: 0, count: linCount)
                var hSegRe = [Double](repeating: 0, count: linCount)
                var hSegIm = [Double](repeating: 0, count: linCount)

                var ratioVals: [Double] = []
                ratioVals.reserveCapacity(alphaSnap.count)
                var ratioAllVals = [Double](repeating: 0, count: alphaSnap.count)

                swSeg.withUnsafeMutableBufferPointer { swB in
                    aRe.withUnsafeMutableBufferPointer { aReB in
                        aIm.withUnsafeMutableBufferPointer { aImB in
                            ywRe.withUnsafeMutableBufferPointer { ywReB in
                                ywIm.withUnsafeMutableBufferPointer { ywImB in
                                    yhSegRe.withUnsafeMutableBufferPointer { yhReB in
                                        yhSegIm.withUnsafeMutableBufferPointer { yhImB in
                                            let swP = swB.baseAddress!
                                            let aReP = aReB.baseAddress!
                                            let aImP = aImB.baseAddress!
                                            let ywReP = ywReB.baseAddress!
                                            let ywImP = ywImB.baseAddress!
                                            let yhReP = yhReB.baseAddress!
                                            let yhImP = yhImB.baseAddress!

                                            for f in fStart..<fEnd {
                                                if Task.isCancelled { return }
                                                let off = f * numFrames
                                                let wOff = f * kTotal
                                                let isReal = (f == 0 || f == numBins - 1)
                                                let binEnergyScale: Double = isReal ? 1.0 : 2.0

                                                let yBinRe = rb.yr.advanced(by: off)
                                                let yBinIm = rb.yi.advanced(by: off)
                                                let mBinRe = rb.mr.advanced(by: off)
                                                let mBinIm = rb.mi.advanced(by: off)
                                                let sBinRe = rb.sr.advanced(by: off)
                                                let sBinIm = rb.si.advanced(by: off)
                                                let noBinRe = rb.nor.advanced(by: off)
                                                let noBinIm = rb.noi.advanced(by: off)
                                                let ncBinRe = rb.ncr.advanced(by: off)
                                                let ncBinIm = rb.nci.advanced(by: off)
                                                let peBin = wb.pe.advanced(by: off)

                                                // 1. Global nonlinear component yhNL[0..<numFrames] & target yTarget = Y - yhNL.
                                                yhNLRe.withUnsafeMutableBufferPointer { nlrB in
                                                    yhNLIm.withUnsafeMutableBufferPointer { nliB in
                                                        let nlrP = nlrB.baseAddress!
                                                        let nliP = nliB.baseAddress!
                                                        vDSP_vclr(nlrP, 1, vLenFull)
                                                        vDSP_vclr(nliP, 1, vLenFull)
                                                        var nlIdx = linCount
                                                        for sh in nlOddSnap {
                                                            accumulateComplexTap(
                                                                srcRe: noBinRe, srcIm: noBinIm,
                                                                hRe: weightsReSnap[wOff + nlIdx],
                                                                hIm: isReal ? 0 : weightsImSnap[wOff + nlIdx],
                                                                dstRe: nlrP, dstIm: nliP,
                                                                shift: sh, count: numFrames, realOnly: isReal
                                                            )
                                                            nlIdx += 1
                                                        }
                                                        for sh in nlCompSnap {
                                                            accumulateComplexTap(
                                                                srcRe: ncBinRe, srcIm: ncBinIm,
                                                                hRe: weightsReSnap[wOff + nlIdx],
                                                                hIm: isReal ? 0 : weightsImSnap[wOff + nlIdx],
                                                                dstRe: nlrP, dstIm: nliP,
                                                                shift: sh, count: numFrames, realOnly: isReal
                                                            )
                                                            nlIdx += 1
                                                        }
                                                        for t in 0..<numFrames {
                                                            yTgtRe[t] = yBinRe[t] - nlrP[t]
                                                            yTgtIm[t] = isReal ? 0.0 : (yBinIm[t] - nliP[t])
                                                        }
                                                    }
                                                }

                                                // 2. Per-bin reference neighborhood energy & global floor for MAP prior.
                                                var prevCur = 0.0
                                                var maxBinRefSq = 0.0
                                                var totalActiveBinRef = 0.0
                                                for t in 0..<numFrames {
                                                    let mr = Double(mBinRe[t])
                                                    let mi = isReal ? 0.0 : Double(mBinIm[t])
                                                    let sr = Double(sBinRe[t])
                                                    let si = isReal ? 0.0 : Double(sBinIm[t])
                                                    let cur = mr * mr + mi * mi + sr * sr + si * si
                                                    let rq = cur + 0.35 * prevCur
                                                    binRefSq[t] = rq
                                                    prevCur = cur
                                                    if activeMaskSnap[t] != 0 {
                                                        if rq > maxBinRefSq { maxBinRefSq = rq }
                                                        totalActiveBinRef += rq
                                                    }
                                                }
                                                let binRefFloor = max(1e-15, 3e-3 * maxBinRefSq)
                                                let globalAvgMidDiagPerSeg = (totalActiveBinRef * Double(segLen)) / Double(max(1, numFrames))
                                                let relScaleG = max(1e-8, relScaleSnap[f])

                                                for t in 0..<numFrames {
                                                    yhLinAccRe[t] = 0.0
                                                    yhLinAccIm[t] = 0.0
                                                }
                                                if hasOrig {
                                                    for t in 0..<numFrames {
                                                        yoAccRe[t] = 0.0
                                                        yoAccIm[t] = 0.0
                                                    }
                                                }

                                                // 3. Solve 22-tap linear system per overlapping 16 s segment anchored to W_global.
                                                for s in 0..<segCount {
                                                    let s0 = segStartsSnap[s]
                                                    let len = min(numFrames - s0, segLen)
                                                    let vLenSeg = vDSP_Length(len)
                                                    let taper = tapersSnap[s]

                                                    var useGlobal = segActSnap[s] < 40
                                                    if !useGlobal {
                                                        for i in 0..<len {
                                                            let t = s0 + i
                                                            if activeMaskSnap[t] == 0 {
                                                                swP[i] = 0.0
                                                            } else {
                                                                let pe = Double(peBin[t])
                                                                let denom = max(1e-18, 1.35 * relScaleG * (binRefSq[t] + binRefFloor))
                                                                let u = pe / denom
                                                                swP[i] = Float(sqrt(1.0 / (1.0 + u * sqrt(u))))
                                                            }
                                                        }

                                                        for j in 0..<linCount {
                                                            let term = linBasisSnap[j]
                                                            let srcRe = term.channel == 0 ? mBinRe : sBinRe
                                                            let srcIm = term.channel == 0 ? mBinIm : sBinIm
                                                            let dstRe = aReP.advanced(by: j * segLen)
                                                            let dstIm = aImP.advanced(by: j * segLen)
                                                            multiplyShiftedSegment(
                                                                srcFull: srcRe, fullCount: numFrames,
                                                                segStart: s0, segLen: len,
                                                                weightSeg: swP, dstSeg: dstRe, shift: term.shift
                                                            )
                                                            if isReal {
                                                                vDSP_vclr(dstIm, 1, vLenSeg)
                                                            } else {
                                                                multiplyShiftedSegment(
                                                                    srcFull: srcIm, fullCount: numFrames,
                                                                    segStart: s0, segLen: len,
                                                                    weightSeg: swP, dstSeg: dstIm, shift: term.shift
                                                                )
                                                            }
                                                        }
                                                        yTgtRe.withUnsafeBufferPointer { ytReB in
                                                            vDSP_vmul(ytReB.baseAddress!.advanced(by: s0), 1, swP, 1, ywReP, 1, vLenSeg)
                                                        }
                                                        if isReal {
                                                            vDSP_vclr(ywImP, 1, vLenSeg)
                                                        } else {
                                                            yTgtIm.withUnsafeBufferPointer { ytImB in
                                                                vDSP_vmul(ytImB.baseAddress!.advanced(by: s0), 1, swP, 1, ywImP, 1, vLenSeg)
                                                            }
                                                        }

                                                        var maxMidDiagSeg = 0.0
                                                        var maxSideDiagSeg = 0.0
                                                        for j in 0..<linCount {
                                                            let ajr = aReP.advanced(by: j * segLen)
                                                            let aji = aImP.advanced(by: j * segLen)
                                                            var pr1: Float = 0, pr2: Float = 0
                                                            vDSP_dotpr(ajr, 1, ywReP, 1, &pr1, vLenSeg)
                                                            if isReal {
                                                                pRe[j] = Double(pr1)
                                                                pIm[j] = 0.0
                                                            } else {
                                                                var pi1: Float = 0, pi2: Float = 0
                                                                vDSP_dotpr(aji, 1, ywImP, 1, &pr2, vLenSeg)
                                                                vDSP_dotpr(ajr, 1, ywImP, 1, &pi1, vLenSeg)
                                                                vDSP_dotpr(aji, 1, ywReP, 1, &pi2, vLenSeg)
                                                                pRe[j] = Double(pr1) + Double(pr2)
                                                                pIm[j] = Double(pi1) - Double(pi2)
                                                            }
                                                            for k in j..<linCount {
                                                                let akr = aReP.advanced(by: k * segLen)
                                                                let aki = aImP.advanced(by: k * segLen)
                                                                var rr1: Float = 0, rr2: Float = 0
                                                                vDSP_dotpr(ajr, 1, akr, 1, &rr1, vLenSeg)
                                                                if j == k {
                                                                    if !isReal {
                                                                        vDSP_dotpr(aji, 1, aki, 1, &rr2, vLenSeg)
                                                                    }
                                                                    let diag = max(0.0, Double(rr1) + Double(rr2))
                                                                    rRe[j * linCount + j] = diag
                                                                    rIm[j * linCount + j] = 0.0
                                                                    if linBasisSnap[j].channel == 0 {
                                                                        if diag > maxMidDiagSeg { maxMidDiagSeg = diag }
                                                                    } else {
                                                                        if diag > maxSideDiagSeg { maxSideDiagSeg = diag }
                                                                    }
                                                                } else if isReal {
                                                                    let val = Double(rr1)
                                                                    rRe[j * linCount + k] = val
                                                                    rIm[j * linCount + k] = 0.0
                                                                    rRe[k * linCount + j] = val
                                                                    rIm[k * linCount + j] = 0.0
                                                                } else {
                                                                    var ri1: Float = 0, ri2: Float = 0
                                                                    vDSP_dotpr(aji, 1, aki, 1, &rr2, vLenSeg)
                                                                    vDSP_dotpr(ajr, 1, aki, 1, &ri1, vLenSeg)
                                                                    vDSP_dotpr(aji, 1, akr, 1, &ri2, vLenSeg)
                                                                    let vr = Double(rr1) + Double(rr2)
                                                                    let vi = Double(ri1) - Double(ri2)
                                                                    rRe[j * linCount + k] = vr
                                                                    rIm[j * linCount + k] = vi
                                                                    rRe[k * linCount + j] = vr
                                                                    rIm[k * linCount + j] = -vi
                                                                }
                                                            }
                                                        }

                                                        // MAP prior anchored to W_global[f, 0..<22].
                                                        let priorFloor = max(0.08 * maxMidDiagSeg, 0.05 * globalAvgMidDiagPerSeg)
                                                        for j in 0..<linCount {
                                                            let anchorDiag = max(rRe[j * linCount + j], priorFloor)
                                                            let lam = 0.22 * anchorDiag
                                                            rRe[j * linCount + j] += lam
                                                            pRe[j] += lam * Double(weightsReSnap[wOff + j])
                                                            if !isReal {
                                                                pIm[j] += lam * Double(weightsImSnap[wOff + j])
                                                            }
                                                        }

                                                        let midFloor = max(1e-12, 1e-3 * max(maxMidDiagSeg, globalAvgMidDiagPerSeg))
                                                        let sideFloor = max(1e-12, max(1e-3 * maxSideDiagSeg, 1e-4 * max(maxMidDiagSeg, globalAvgMidDiagPerSeg)))
                                                        for j in 0..<linCount {
                                                            rRe[j * linCount + j] += (linBasisSnap[j].channel == 0) ? midFloor : sideFloor
                                                        }

                                                        for j in 0..<linCount {
                                                            let diag = max(rRe[j * linCount + j], 1e-18)
                                                            scaleDiag[j] = 1.0 / sqrt(diag)
                                                            pEqRe[j] = scaleDiag[j] * pRe[j]
                                                            pEqIm[j] = scaleDiag[j] * pIm[j]
                                                        }
                                                        for j in 0..<linCount {
                                                            let sj = scaleDiag[j]
                                                            rEqRe[j * linCount + j] = 1.0 + linBasisSnap[j].ridge
                                                            rEqIm[j * linCount + j] = 0.0
                                                            for k in (j + 1)..<linCount {
                                                                let sc = sj * scaleDiag[k]
                                                                let vr = rRe[j * linCount + k] * sc
                                                                let vi = rIm[j * linCount + k] * sc
                                                                rEqRe[j * linCount + k] = vr
                                                                rEqIm[j * linCount + k] = vi
                                                                rEqRe[k * linCount + j] = vr
                                                                rEqIm[k * linCount + j] = -vi
                                                            }
                                                        }

                                                        let ok = solveHermitianCholesky(
                                                            dim: linCount,
                                                            rRe: rEqRe, rIm: rEqIm,
                                                            pRe: pEqRe, pIm: pEqIm,
                                                            lRe: &lRe, lIm: &lIm,
                                                            zRe: &zRe, zIm: &zIm,
                                                            hRe: &uRe, hIm: &uIm
                                                        )
                                                        if !ok {
                                                            useGlobal = true
                                                        } else {
                                                            var normSq = 0.0
                                                            var finite = true
                                                            for j in 0..<linCount {
                                                                let hr = scaleDiag[j] * uRe[j]
                                                                let hi = isReal ? 0.0 : (scaleDiag[j] * uIm[j])
                                                                if !hr.isFinite || !hi.isFinite {
                                                                    finite = false
                                                                    break
                                                                }
                                                                hSegRe[j] = hr
                                                                hSegIm[j] = hi
                                                                normSq += hr * hr + hi * hi
                                                            }
                                                            if !finite {
                                                                useGlobal = true
                                                            } else if normSq > 400.0 {
                                                                let sc = sqrt(400.0 / normSq)
                                                                for j in 0..<linCount { hSegRe[j] *= sc; hSegIm[j] *= sc }
                                                            }
                                                        }
                                                    }

                                                    if useGlobal {
                                                        for j in 0..<linCount {
                                                            hSegRe[j] = Double(weightsReSnap[wOff + j])
                                                            hSegIm[j] = isReal ? 0.0 : Double(weightsImSnap[wOff + j])
                                                        }
                                                    }

                                                    vDSP_vclr(yhReP, 1, vLenSeg)
                                                    vDSP_vclr(yhImP, 1, vLenSeg)
                                                    for j in 0..<linCount {
                                                        let term = linBasisSnap[j]
                                                        accumulateComplexTapSegment(
                                                            srcFullRe: term.channel == 0 ? mBinRe : sBinRe,
                                                            srcFullIm: term.channel == 0 ? mBinIm : sBinIm,
                                                            fullCount: numFrames,
                                                            segStart: s0, segLen: len,
                                                            hRe: Float(hSegRe[j]), hIm: isReal ? 0 : Float(hSegIm[j]),
                                                            dstSegRe: yhReP, dstSegIm: yhImP,
                                                            shift: term.shift, realOnly: isReal
                                                        )
                                                    }
                                                    for i in 0..<len {
                                                        let w = taper[i]
                                                        yhLinAccRe[s0 + i] += w * yhReP[i]
                                                        if !isReal { yhLinAccIm[s0 + i] += w * yhImP[i] }
                                                    }

                                                    if hasOrig, let omrBase = rb.omr, let omiBase = rb.omi,
                                                       let osrBase = rb.osr, let osiBase = rb.osi
                                                    {
                                                        let omBinRe = omrBase.advanced(by: off)
                                                        let omBinIm = omiBase.advanced(by: off)
                                                        let osBinRe = osrBase.advanced(by: off)
                                                        let osBinIm = osiBase.advanced(by: off)
                                                        yoSegRe.withUnsafeMutableBufferPointer { yorB in
                                                            yoSegIm.withUnsafeMutableBufferPointer { yoiB in
                                                                let yorP = yorB.baseAddress!
                                                                let yoiP = yoiB.baseAddress!
                                                                vDSP_vclr(yorP, 1, vLenSeg)
                                                                vDSP_vclr(yoiP, 1, vLenSeg)
                                                                for j in 0..<linCount {
                                                                    let term = linBasisSnap[j]
                                                                    accumulateComplexTapSegment(
                                                                        srcFullRe: term.channel == 0 ? omBinRe : osBinRe,
                                                                        srcFullIm: term.channel == 0 ? omBinIm : osBinIm,
                                                                        fullCount: numFrames,
                                                                        segStart: s0, segLen: len,
                                                                        hRe: Float(hSegRe[j]), hIm: isReal ? 0 : Float(hSegIm[j]),
                                                                        dstSegRe: yorP, dstSegIm: yoiP,
                                                                        shift: term.shift, realOnly: isReal
                                                                    )
                                                                }
                                                                for i in 0..<len {
                                                                    let w = taper[i]
                                                                    yoAccRe[s0 + i] += w * yorP[i]
                                                                    if !isReal { yoAccIm[s0 + i] += w * yoiP[i] }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }

                                                // 4. Write blended refined residuals, powers, pOrig, and recomputed alphaRaw.
                                                let dstERe = wb.er.advanced(by: off)
                                                let dstEIm = wb.ei.advanced(by: off)
                                                let dstPY = wb.py.advanced(by: off)
                                                let dstPE = wb.pe.advanced(by: off)
                                                let dstPR = wb.pr.advanced(by: off)
                                                let dstPO = hasOrig ? wb.po?.advanced(by: off) : nil

                                                var maxDenom = 0.0
                                                var revState = 0.0
                                                var lowPtr = 0
                                                let lowCount = alphaSnap.count
                                                var nextLow = lowCount > 0 ? alphaSnap[0] : -1
                                                for t in 0..<numFrames {
                                                    let invT = invTaperSnap[t]
                                                    let phrRaw = yhLinAccRe[t] * invT + yhNLRe[t]
                                                    let phiRaw = isReal ? 0.0 : (yhLinAccIm[t] * invT + yhNLIm[t])
                                                    let phr: Float = phrRaw.isFinite ? phrRaw : 0.0
                                                    let phi: Float = phiRaw.isFinite ? phiRaw : 0.0
                                                    let yr = yBinRe[t]
                                                    let yi = isReal ? 0.0 : yBinIm[t]
                                                    let dr = yr - phr
                                                    let di = yi - phi
                                                    let safeDr: Float = dr.isFinite ? dr : 0.0
                                                    let safeDi: Float = di.isFinite ? di : 0.0
                                                    dstERe[t] = safeDr
                                                    dstEIm[t] = safeDi
                                                    let py = Double(phr) * Double(phr) + Double(phi) * Double(phi)
                                                    let pe = Double(safeDr) * Double(safeDr) + Double(safeDi) * Double(safeDi)
                                                    dstPY[t] = Float(py)
                                                    dstPE[t] = Float(pe)
                                                    dstPR[t] = Float(revState)
                                                    chunkErrPtr[t] += binEnergyScale * pe
                                                    if let poPtr = dstPO {
                                                        let orv = Double(yoAccRe[t] * invT)
                                                        let oiv = isReal ? 0.0 : Double(yoAccIm[t] * invT)
                                                        let po = orv * orv + oiv * oiv
                                                        poPtr[t] = po.isFinite ? Float(po) : 0.0
                                                    }
                                                    if t == nextLow {
                                                        let denom = py + 0.35 * revState
                                                        if denom > maxDenom { maxDenom = denom }
                                                        ratioAllVals[lowPtr] = pe / (denom + 1e-15)
                                                        lowPtr += 1
                                                        nextLow = lowPtr < lowCount ? alphaSnap[lowPtr] : -1
                                                    }
                                                    revState = 0.90 * revState + 0.10 * py
                                                }

                                                ratioVals.removeAll(keepingCapacity: true)
                                                let pyGate = max(1e-13, 0.01 * maxDenom)
                                                for (li, t) in alphaSnap.enumerated() {
                                                    let denom = Double(dstPY[t]) + 0.35 * Double(dstPR[t])
                                                    if denom >= pyGate {
                                                        ratioVals.append(ratioAllVals[li])
                                                    }
                                                }
                                                let rawAlpha: Double
                                                if ratioVals.count >= 3 {
                                                    ratioVals.sort()
                                                    rawAlpha = percentileSorted(ratioVals, 0.78)
                                                } else if !ratioAllVals.isEmpty {
                                                    ratioAllVals.sort()
                                                    rawAlpha = percentileSorted(ratioAllVals, 0.78)
                                                } else {
                                                    rawAlpha = 0.25
                                                }
                                                wb.al[f] = min(0.95, max(0.012, rawAlpha.isFinite ? rawAlpha : 0.25))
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

        yRe.withUnsafeBufferPointer { yrB in
            yIm.withUnsafeBufferPointer { yiB in
                xmRe.withUnsafeBufferPointer { mrB in
                    xmIm.withUnsafeBufferPointer { miB in
                        xsRe.withUnsafeBufferPointer { srB in
                            xsIm.withUnsafeBufferPointer { siB in
                                noRe.withUnsafeBufferPointer { norB in
                                    noIm.withUnsafeBufferPointer { noiB in
                                        ncRe.withUnsafeBufferPointer { ncrB in
                                            ncIm.withUnsafeBufferPointer { nciB in
                                                omReRef.withUnsafeBufferPointer { omrB in
                                                    omImRef.withUnsafeBufferPointer { omiB in
                                                        osReRef.withUnsafeBufferPointer { osrB in
                                                            osImRef.withUnsafeBufferPointer { osiB in
                                                                let rb = HammersteinReadBundle(
                                                                    yr: yrB.baseAddress!, yi: yiB.baseAddress!,
                                                                    mr: mrB.baseAddress!, mi: miB.baseAddress!,
                                                                    sr: srB.baseAddress!, si: siB.baseAddress!,
                                                                    nor: norB.baseAddress!, noi: noiB.baseAddress!,
                                                                    ncr: ncrB.baseAddress!, nci: nciB.baseAddress!,
                                                                    omr: hasOrig ? omrB.baseAddress : nil,
                                                                    omi: hasOrig ? omiB.baseAddress : nil,
                                                                    osr: hasOrig ? osrB.baseAddress : nil,
                                                                    osi: hasOrig ? osiB.baseAddress : nil
                                                                )
                                                                eRe.withUnsafeMutableBufferPointer { erB in
                                                                    eIm.withUnsafeMutableBufferPointer { eiB in
                                                                        pYhat.withUnsafeMutableBufferPointer { pyB in
                                                                            pErr.withUnsafeMutableBufferPointer { peB in
                                                                                pRev.withUnsafeMutableBufferPointer { prB in
                                                                                    pOrigBuf.withUnsafeMutableBufferPointer { poB in
                                                                                        alphaRaw.withUnsafeMutableBufferPointer { alB in
                                                                                            chunkErrFrames.withUnsafeMutableBufferPointer { ceB in
                                                                                                let wb = LocalWriteBundle(
                                                                                                    er: erB.baseAddress!,
                                                                                                    ei: eiB.baseAddress!,
                                                                                                    py: pyB.baseAddress!,
                                                                                                    pe: peB.baseAddress!,
                                                                                                    pr: prB.baseAddress!,
                                                                                                    po: hasOrig ? poB.baseAddress : nil,
                                                                                                    al: alB.baseAddress!,
                                                                                                    chunkErrFrames: ceB.baseAddress!
                                                                                                )
                                                                                                runBody(rb, wb)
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
            }
        }

        var eErrFrame = [Double](repeating: 0.0, count: numFrames)
        for chunk in 0..<chunkCount {
            let off = chunk * numFrames
            for t in 0..<numFrames {
                eErrFrame[t] += chunkErrFrames[off + t]
            }
        }
        swap(&eRe, &solved.eRe)
        swap(&eIm, &solved.eIm)
        swap(&pYhat, &solved.pYhat)
        swap(&pErr, &solved.pErr)
        swap(&pRev, &solved.pRev)
        if hasOrig {
            solved.pOrig = []
            swap(&pOrigBuf, &solved.pOrig!)
        } else {
            solved.pOrig = nil
        }
        swap(&alphaRaw, &solved.alphaRaw)
        solved.weightsRe = []
        solved.weightsIm = []
        solved.eErrFrame = eErrFrame
    }

    internal static func applyResidualPostFilter(
        pErr: [Float],
        pYhat: [Float],
        pRev: [Float],
        pOrig: [Float]?,
        alphaRaw: [Double],
        micNoisePowerBins: [Float],
        eRefFrame: [Double],
        mlp: TinyResidualMLP?,
        vocalCount: Int,
        numBins: Int,
        numFrames: Int,
        eRe: inout [Float],
        eIm: inout [Float],
        applyToComplex: Bool
    ) -> [Double] {
        _ = vocalCount
        // 15-bin median smoothing on alphaRaw.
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

        let hasOrig = (pOrig?.count ?? 0) >= numBins * numFrames
        let dummyFloat: [Float] = [0.0]
        let pOrigRef = hasOrig ? pOrig! : dummyFloat

        // Per-frame vocal activity confidence over 120..4000 Hz, smoothed +-2 frames (~53 ms)
        // so short 0.15-0.45 s inter-word breath gaps drop cleanly to u = 0.
        let fVocalLo = max(1, Int((120.0 * Double(stftN) / Double(sampleRateHz)).rounded()))
        let fVocalHi = min(numBins - 1, Int((4_000.0 * Double(stftN) / Double(sampleRateHz)).rounded()))
        var rawVocalScore = [Double](repeating: 0.0, count: numFrames)

        pYhat.withUnsafeBufferPointer { pyB in
            pErr.withUnsafeBufferPointer { peB in
                pRev.withUnsafeBufferPointer { prB in
                    pOrigRef.withUnsafeBufferPointer { poB in
                        micNoisePowerBins.withUnsafeBufferPointer { mnB in
                            guard let pyP = pyB.baseAddress, let peP = peB.baseAddress,
                                  let prP = prB.baseAddress, let poP = poB.baseAddress,
                                  let mnP = mnB.baseAddress else { return }
                            var poRevScore = hasOrig ? [Double](repeating: 0.0, count: numBins) : []
                            for t in 0..<numFrames {
                                var excessE = 0.0
                                var totalE = 0.0
                                for f in fVocalLo...fVocalHi {
                                    let idx = f * numFrames + t
                                    let py = Double(pyP[idx])
                                    let pe = Double(peP[idx])
                                    let pr = Double(prP[idx])
                                    let mn = Double(mnP[f])
                                    let po = hasOrig ? Double(poP[idx]) : 0.0
                                    let poEff: Double
                                    if hasOrig {
                                        let poRev = poRevScore[f]
                                        poEff = po + 0.35 * poRev
                                        poRevScore[f] = 0.88 * poRev + 0.12 * po
                                    } else {
                                        poEff = 0.0
                                    }
                                    let a = alphaSmooth[f]
                                    let pRes = 1.75 * a * (py + 0.35 * pr) + 1.35 * mn + (hasOrig ? 2.4 * a * poEff : 0.0)
                                    totalE += pe
                                    if pe > 2.5 * pRes && pe > 4.0 * mn {
                                        excessE += pe
                                    }
                                }
                                rawVocalScore[t] = excessE / (totalE + 1e-14)
                            }
                        }
                    }
                }
            }
        }

        let floorActive = 0.025
        let floorSilent = 0.0025
        var uFrame = [Double](repeating: 0.0, count: numFrames)
        var gFloorFrame = [Double](repeating: floorSilent, count: numFrames)
        let smoothRadius = 2
        for t in 0..<numFrames {
            let lo = max(0, t - smoothRadius)
            let hi = min(numFrames - 1, t + smoothRadius)
            var sum = 0.0
            for k in lo...hi { sum += rawVocalScore[k] }
            let avg = sum / Double(hi - lo + 1)
            let u = min(1.0, max(0.0, (avg - 0.16) / 0.24))
            uFrame[t] = u
            gFloorFrame[t] = floorSilent + u * (floorActive - floorSilent)
        }

        var mlpWorkspace = mlp.flatMap { TinyResidualMLP.BatchWorkspace(mlp: $0, maxCount: numBins) }
        let hasMLP = mlpWorkspace != nil
        var gMLP = [Float](repeating: 1.0, count: numBins)
        let logFreqTable = hasMLP ? TinyResidualMLP.makeLogFreqTable(numBins: numBins) : []

        var peFrame = [Float](repeating: 0.0, count: numBins)
        var pyFrame = [Float](repeating: 0.0, count: numBins)
        var prFrame = [Float](repeating: 0.0, count: numBins)
        var poFrame = [Float](repeating: 0.0, count: numBins)
        var xiPrev = [Double](repeating: 0.0, count: numBins)
        var gWienerBuf = [Double](repeating: 1.0, count: numBins)
        var gRaw = [Double](repeating: 1.0, count: numBins)
        var ratioBuf = [Double](repeating: 0.0, count: numBins)
        var eFinalFrame = [Double](repeating: 0.0, count: numFrames)
        let epsF = TinyResidualMLP.featureEps

        pYhat.withUnsafeBufferPointer { pyB in
            pErr.withUnsafeBufferPointer { peB in
                pRev.withUnsafeBufferPointer { prB in
                    pOrigRef.withUnsafeBufferPointer { poB in
                        micNoisePowerBins.withUnsafeBufferPointer { mnB in
                            eRe.withUnsafeMutableBufferPointer { erB in
                                eIm.withUnsafeMutableBufferPointer { eiB in
                                    guard let pyP = pyB.baseAddress, let peP = peB.baseAddress,
                                          let prP = prB.baseAddress, let poP = poB.baseAddress,
                                          let mnP = mnB.baseAddress else { return }
                                    let erP = applyToComplex ? erB.baseAddress : nil
                                    let eiP = applyToComplex ? eiB.baseAddress : nil

                                    var poRevPrev = hasOrig ? [Double](repeating: 0.0, count: numBins) : []
                                    for t in 0..<numFrames {
                                        let u = uFrame[t]
                                        let origWeight = hasOrig ? (2.4 + 3.6 * (1.0 - u)) : 0.0
                                        for f in 0..<numBins {
                                            let idx = f * numFrames + t
                                            let pyF = pyP[idx]
                                            let peF = peP[idx]
                                            let prF = prP[idx]
                                            let po = hasOrig ? Double(poP[idx]) : 0.0
                                            let poEff: Double
                                            if hasOrig {
                                                let poRev = poRevPrev[f]
                                                poEff = po + 0.35 * poRev
                                                poRevPrev[f] = 0.88 * poRev + 0.12 * po
                                            } else {
                                                poEff = 0.0
                                            }
                                            peFrame[f] = peF
                                            pyFrame[f] = pyF
                                            prFrame[f] = prF
                                            poFrame[f] = Float(poEff)

                                            let py = Double(pyF)
                                            let pe = Double(peF)
                                            let pr = Double(prF)
                                            let mn = Double(mnP[f])
                                            let a = alphaSmooth[f]
                                            let pRes = 1.75 * a * (py + 0.35 * pr) + 1.35 * mn + origWeight * a * poEff
                                            let ratio = pe / (pRes + 1e-15)
                                            let postSNR = max(ratio - 1.0, 0.0)
                                            let prevXi = xiPrev[f]
                                            let ddAlpha: Double
                                            if postSNR >= prevXi {
                                                ddAlpha = 0.65
                                            } else if hasOrig && poEff > 0.12 * (py + 1e-15) {
                                                ddAlpha = 0.22
                                            } else {
                                                ddAlpha = 0.42
                                            }
                                            let xi = ddAlpha * prevXi + (1.0 - ddAlpha) * postSNR
                                            gWienerBuf[f] = xi / (1.0 + xi)
                                            ratioBuf[f] = ratio
                                        }

                                        if hasMLP, var ws = mlpWorkspace.take() {
                                            defer { mlpWorkspace = ws }
                                            let logERef = log10f(Float(max(0.0, eRefFrame[t])) + epsF)
                                            ws.xNorm.withUnsafeMutableBufferPointer { xB in
                                                ws.mean.withUnsafeBufferPointer { mB in
                                                    ws.invStd.withUnsafeBufferPointer { sB in
                                                        guard let xp = xB.baseAddress,
                                                              let mp = mB.baseAddress,
                                                              let sp = sB.baseAddress else { return }
                                                        for f in 0..<numBins {
                                                            var nbSum: Float = 0.0
                                                            var nbCnt: Float = 0.0
                                                            if f >= 2 { nbSum += peFrame[f - 2]; nbCnt += 1.0 }
                                                            if f >= 1 { nbSum += peFrame[f - 1]; nbCnt += 1.0 }
                                                            if f + 1 < numBins { nbSum += peFrame[f + 1]; nbCnt += 1.0 }
                                                            if f + 2 < numBins { nbSum += peFrame[f + 2]; nbCnt += 1.0 }
                                                            let avgNb = nbCnt > 0.0 ? (nbSum / nbCnt) : 0.0
                                                            TinyResidualMLP.writeStandardizedFeatures(
                                                                pe: peFrame[f],
                                                                py: pyFrame[f],
                                                                pr: prFrame[f],
                                                                micNoise: mnP[f],
                                                                avgNb: avgNb,
                                                                logFreq: logFreqTable[f],
                                                                logERef: logERef,
                                                                pOrig: poFrame[f],
                                                                mean: mp,
                                                                invStd: sp,
                                                                dst: xp.advanced(by: f * TinyResidualMLP.inputDim)
                                                            )
                                                        }
                                                    }
                                                }
                                            }
                                            ws.predictStandardized(count: numBins, into: &gMLP)

                                            for f in 0..<numBins {
                                                let gw = gWienerBuf[f]
                                                let gm = Double(gMLP[f])
                                                var gBlend = sqrt(max(0.0, gw * gm))
                                                let ratio = ratioBuf[f]
                                                if ratio > 16.0 && gm > 0.20 && (!hasOrig || Double(poFrame[f]) <= 0.12 * Double(peFrame[f])) {
                                                    let prot = min(1.0, (ratio - 16.0) / 32.0)
                                                    gBlend += prot * (gw - gBlend)
                                                }
                                                gRaw[f] = gBlend
                                            }
                                        } else {
                                            for f in 0..<numBins {
                                                gRaw[f] = gWienerBuf[f]
                                            }
                                        }

                                        let gFloor = gFloorFrame[t]
                                        var frameE = 0.0
                                        for f in 0..<numBins {
                                            let leftNb = f > 0 ? gRaw[f - 1] : 0.0
                                            let rightNb = (f + 1) < numBins ? gRaw[f + 1] : 0.0
                                            let dilated = max(gRaw[f], 0.65 * max(leftNb, rightNb))
                                            let g = min(1.0, max(gFloor, dilated.isFinite ? dilated : gFloor))
                                            xiPrev[f] = (g * g) * ratioBuf[f]
                                            let scale: Double = (f == 0 || f == numBins - 1) ? 1.0 : 2.0
                                            if let erPtr = erP, let eiPtr = eiP {
                                                let gf = Float(g)
                                                let idx = f * numFrames + t
                                                let rawR = erPtr[idx] * gf
                                                let rawI = eiPtr[idx] * gf
                                                let nr: Float = rawR.isFinite ? rawR : 0.0
                                                let ni: Float = rawI.isFinite ? rawI : 0.0
                                                erPtr[idx] = nr
                                                eiPtr[idx] = ni
                                                frameE += scale * (Double(nr) * Double(nr) + Double(ni) * Double(ni))
                                            } else {
                                                frameE += scale * (g * g) * Double(peFrame[f])
                                            }
                                        }
                                        eFinalFrame[t] = frameE
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        return eFinalFrame
    }

    /// Estimates a 2-parameter global broadband linear adaptation (`gainScale`, `subLagSamples`)
    /// aligning a calibrated `SpeakerAcousticProfile`'s linear weights to the current take's
    /// aligned STFTs without risking vocal overfitting.
    internal static func estimateProfilePriorAdaptation(
        profile: SpeakerAcousticProfile,
        yRe: [Float], yIm: [Float],
        xmRe: [Float], xmIm: [Float],
        xsRe: [Float], xsIm: [Float],
        swInit: [Float],
        numFrames: Int
    ) -> (gainScale: Double, subLagSamples: Double) {
        let numBins = stftBins
        let kTotal = SpeakerAcousticProfile.basisCount
        let midTaps = SpeakerAcousticProfile.midTaps
        let sideTaps = SpeakerAcousticProfile.sideTaps
        let midCount = midTaps.count
        let linCount = midCount + sideTaps.count
        guard profile.hasValidDimensions, numFrames > 0 else {
            return (1.0, 0.0)
        }

        let fLo = max(1, Int((200.0 * Double(stftN) / Double(sampleRateHz)).rounded()))
        let fHi = min(numBins - 2, Int((4_000.0 * Double(stftN) / Double(sampleRateHz)).rounded()))
        guard fHi >= fLo else { return (1.0, 0.0) }

        var wSq = [Float](repeating: 0.0, count: numFrames)
        vDSP_vsq(swInit, 1, &wSq, 1, vDSP_Length(numFrames))

        let bandCount = fHi - fLo + 1
        var numRe = [Double](repeating: 0.0, count: bandCount)
        var numIm = [Double](repeating: 0.0, count: bandCount)
        var totalDen = 0.0

        var yhRe = [Float](repeating: 0.0, count: numFrames)
        var yhIm = [Float](repeating: 0.0, count: numFrames)
        let vLen = vDSP_Length(numFrames)

        yRe.withUnsafeBufferPointer { yrB in
            yIm.withUnsafeBufferPointer { yiB in
                xmRe.withUnsafeBufferPointer { mrB in
                    xmIm.withUnsafeBufferPointer { miB in
                        xsRe.withUnsafeBufferPointer { srB in
                            xsIm.withUnsafeBufferPointer { siB in
                                wSq.withUnsafeBufferPointer { wB in
                                    yhRe.withUnsafeMutableBufferPointer { yhrB in
                                        yhIm.withUnsafeMutableBufferPointer { yhiB in
                                            guard let yrP = yrB.baseAddress, let yiP = yiB.baseAddress,
                                                  let mrP = mrB.baseAddress, let miP = miB.baseAddress,
                                                  let srP = srB.baseAddress, let siP = siB.baseAddress,
                                                  let wP = wB.baseAddress,
                                                  let yhrP = yhrB.baseAddress, let yhiP = yhiB.baseAddress else { return }

                                            for f in fLo...fHi {
                                                let pOff = f * kTotal
                                                var normSq = 0.0
                                                for j in 0..<linCount {
                                                    let wr = Double(profile.weightsRe[pOff + j])
                                                    let wi = Double(profile.weightsIm[pOff + j])
                                                    normSq += wr * wr + wi * wi
                                                }
                                                if normSq <= 1e-12 { continue }

                                                let off = f * numFrames
                                                let mBinRe = mrP.advanced(by: off)
                                                let mBinIm = miP.advanced(by: off)
                                                let sBinRe = srP.advanced(by: off)
                                                let sBinIm = siP.advanced(by: off)
                                                let yBinRe = yrP.advanced(by: off)
                                                let yBinIm = yiP.advanced(by: off)

                                                vDSP_vclr(yhrP, 1, vLen)
                                                vDSP_vclr(yhiP, 1, vLen)
                                                for j in 0..<midCount {
                                                    accumulateComplexTap(
                                                        srcRe: mBinRe, srcIm: mBinIm,
                                                        hRe: profile.weightsRe[pOff + j],
                                                        hIm: profile.weightsIm[pOff + j],
                                                        dstRe: yhrP, dstIm: yhiP,
                                                        shift: midTaps[j], count: numFrames, realOnly: false
                                                    )
                                                }
                                                for j in 0..<sideTaps.count {
                                                    accumulateComplexTap(
                                                        srcRe: sBinRe, srcIm: sBinIm,
                                                        hRe: profile.weightsRe[pOff + midCount + j],
                                                        hIm: profile.weightsIm[pOff + midCount + j],
                                                        dstRe: yhrP, dstIm: yhiP,
                                                        shift: sideTaps[j], count: numFrames, realOnly: false
                                                    )
                                                }

                                                var nr = 0.0
                                                var ni = 0.0
                                                var dn = 0.0
                                                for t in 0..<numFrames {
                                                    let wt = Double(wP[t])
                                                    if wt <= 1e-8 { continue }
                                                    let ar = Double(yhrP[t])
                                                    let ai = Double(yhiP[t])
                                                    let br = Double(yBinRe[t])
                                                    let bi = Double(yBinIm[t])
                                                    nr += wt * (ar * br + ai * bi)
                                                    ni += wt * (ar * bi - ai * br)
                                                    dn += wt * (ar * ar + ai * ai)
                                                }
                                                let idx = f - fLo
                                                numRe[idx] = nr
                                                numIm[idx] = ni
                                                totalDen += dn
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

        guard totalDen > 1e-12 else { return (1.0, 0.0) }

        var bestSubLag = 0.0
        var bestCorr = -Double.infinity
        let twoPiOverN = 2.0 * Double.pi / Double(stftN)
        for step in -40...40 {
            let candidate = Double(step) * 0.1
            var corr = 0.0
            for idx in 0..<bandCount {
                let nr = numRe[idx]
                let ni = numIm[idx]
                if nr == 0.0 && ni == 0.0 { continue }
                let phi = -twoPiOverN * Double(fLo + idx) * candidate
                corr += cos(phi) * nr + sin(phi) * ni
            }
            if corr > bestCorr {
                bestCorr = corr
                bestSubLag = candidate
            }
        }

        guard bestCorr > 0.0 else { return (1.0, 0.0) }
        let rawGain = bestCorr / (totalDen + 1e-15)
        let clampedGain = rawGain.isFinite ? min(3.5, max(0.25, rawGain)) : 1.0
        return (clampedGain, bestSubLag)
    }

    /// Hole-free Stage 1 post-filter for downstream neural stages (`UVR-MDX-NET` + `DeepFilterNet3`):
    /// leaves active singing frames (`u >= 0.28`) strictly untouched (`g = 1.0`, pure additive
    /// complex subtraction `E = Y - Y_hat`) and applies only smooth wide-band (`±8` bins ≈ 375 Hz)
    /// echo/original-singer attenuation during non-singing gaps (`g >= 0.08`).
    internal static func applyNeuralStageFriendlyPostFilter(
        pErr: [Float],
        pYhat: [Float],
        pRev: [Float],
        pOrig: [Float]?,
        alphaRaw: [Double],
        micNoisePowerBins: [Float],
        numBins: Int,
        numFrames: Int,
        eRe: inout [Float],
        eIm: inout [Float]
    ) -> [Double] {
        var alphaSmooth = [Double](repeating: 0.25, count: numBins)
        var medWin = [Double](repeating: 0.0, count: 15)
        for f in 0..<numBins {
            let lo = max(0, f - 7)
            let hi = min(numBins - 1, f + 7)
            let cnt = hi - lo + 1
            for i in 0..<cnt { medWin[i] = alphaRaw[lo + i] }
            medWin[0..<cnt].sort()
            alphaSmooth[f] = medWin[cnt / 2]
        }

        let hasOrig = (pOrig?.count ?? 0) >= numBins * numFrames
        let dummyFloat: [Float] = [0.0]
        let pOrigRef = hasOrig ? pOrig! : dummyFloat

        let fVocalLo = min(numBins - 1, max(1, Int((120.0 * Double(stftN) / Double(sampleRateHz)).rounded())))
        let fVocalHi = min(numBins - 1, max(fVocalLo, Int((4_000.0 * Double(stftN) / Double(sampleRateHz)).rounded())))
        let fConsLo = min(numBins - 1, max(1, Int((2_500.0 * Double(stftN) / Double(sampleRateHz)).rounded())))
        let fConsHi = min(numBins - 1, max(fConsLo, Int((10_000.0 * Double(stftN) / Double(sampleRateHz)).rounded())))
        var rawVocalScore = [Double](repeating: 0.0, count: numFrames)
        var hfVocalScore = [Double](repeating: 0.0, count: numFrames)

        pYhat.withUnsafeBufferPointer { pyB in
            pErr.withUnsafeBufferPointer { peB in
                pRev.withUnsafeBufferPointer { prB in
                    pOrigRef.withUnsafeBufferPointer { poB in
                        micNoisePowerBins.withUnsafeBufferPointer { mnB in
                            guard let pyP = pyB.baseAddress, let peP = peB.baseAddress,
                                  let prP = prB.baseAddress, let poP = poB.baseAddress,
                                  let mnP = mnB.baseAddress else { return }
                            var poRevScore = hasOrig ? [Double](repeating: 0.0, count: numBins) : []
                            for t in 0..<numFrames {
                                var excessE = 0.0
                                var totalE = 0.0
                                var hfExcessE = 0.0
                                var hfTotalE = 0.0
                                for f in fVocalLo...fConsHi {
                                    let idx = f * numFrames + t
                                    let py = Double(pyP[idx])
                                    let pe = Double(peP[idx])
                                    let pr = Double(prP[idx])
                                    let mn = Double(mnP[f])
                                    let po = hasOrig ? Double(poP[idx]) : 0.0
                                    let poEff: Double
                                    if hasOrig {
                                        let poRev = poRevScore[f]
                                        poEff = po + 0.35 * poRev
                                        poRevScore[f] = 0.88 * poRev + 0.12 * po
                                    } else {
                                        poEff = 0.0
                                    }
                                    let a = alphaSmooth[f]
                                    let pRes = 1.75 * a * (py + 0.35 * pr) + 1.35 * mn + (hasOrig ? 2.4 * a * poEff : 0.0)
                                    if f <= fVocalHi {
                                        totalE += pe
                                        if pe > 2.5 * pRes && pe > 4.0 * mn {
                                            excessE += pe
                                        }
                                    }
                                    if f >= fConsLo {
                                        hfTotalE += pe
                                        if pe > 2.2 * pRes && pe > 3.5 * mn {
                                            hfExcessE += pe
                                        }
                                    }
                                }
                                rawVocalScore[t] = excessE / (totalE + 1e-14)
                                hfVocalScore[t] = hfExcessE / (hfTotalE + 1e-14)
                            }
                        }
                    }
                }
            }
        }

        var uVoiced = [Double](repeating: 0.0, count: numFrames)
        let smoothRadius = 3
        for t in 0..<numFrames {
            let lo = max(0, t - smoothRadius)
            let hi = min(numFrames - 1, t + smoothRadius)
            var sum = 0.0
            for k in lo...hi { sum += rawVocalScore[k] }
            let avg = sum / Double(hi - lo + 1)
            uVoiced[t] = min(1.0, max(0.0, (avg - 0.16) / 0.24))
        }

        let activeThreshold = 0.28
        let consonantLinkRadius = 6
        var uFrame = [Double](repeating: 0.0, count: numFrames)
        for t in 0..<numFrames {
            if uVoiced[t] >= activeThreshold {
                uFrame[t] = uVoiced[t]
            } else {
                let lo = max(0, t - consonantLinkRadius)
                let hi = min(numFrames - 1, t + consonantLinkRadius)
                var nearVoiced = false
                for k in lo...hi where uVoiced[k] >= activeThreshold {
                    nearVoiced = true
                    break
                }
                if nearVoiced {
                    let uCons = min(1.0, max(0.0, (hfVocalScore[t] - 0.22) / 0.25))
                    uFrame[t] = max(uVoiced[t], uCons)
                } else {
                    uFrame[t] = uVoiced[t]
                }
            }
        }

        var gGapRaw = [Double](repeating: 1.0, count: numBins)
        var gGapPrefix = [Double](repeating: 0.0, count: numBins + 1)
        var eFinalFrame = [Double](repeating: 0.0, count: numFrames)
        let gapFloor = 0.08
        let presenceBinFloor = max(gapFloor, 0.35)
        let freqSmoothRadius = 8
        let fPresenceStart = max(1, Int((2_000.0 * Double(stftN) / Double(sampleRateHz)).rounded()))

        pYhat.withUnsafeBufferPointer { pyB in
            pErr.withUnsafeBufferPointer { peB in
                pRev.withUnsafeBufferPointer { prB in
                    pOrigRef.withUnsafeBufferPointer { poB in
                        micNoisePowerBins.withUnsafeBufferPointer { mnB in
                            eRe.withUnsafeMutableBufferPointer { erB in
                                eIm.withUnsafeMutableBufferPointer { eiB in
                                    guard let pyP = pyB.baseAddress, let peP = peB.baseAddress,
                                          let prP = prB.baseAddress, let poP = poB.baseAddress,
                                          let mnP = mnB.baseAddress,
                                          let erP = erB.baseAddress, let eiP = eiB.baseAddress else { return }
                                    var poRevPrev = hasOrig ? [Double](repeating: 0.0, count: numBins) : []
                                    for t in 0..<numFrames {
                                        let u = uFrame[t]
                                        if hasOrig {
                                            for f in 0..<numBins {
                                                let idx = f * numFrames + t
                                                let po = Double(poP[idx])
                                                poRevPrev[f] = 0.88 * poRevPrev[f] + 0.12 * po
                                            }
                                        }
                                        if u >= activeThreshold {
                                            var frameE = 0.0
                                            for f in 0..<numBins {
                                                let scale: Double = (f == 0 || f == numBins - 1) ? 1.0 : 2.0
                                                frameE += scale * Double(peP[f * numFrames + t])
                                            }
                                            eFinalFrame[t] = frameE
                                            continue
                                        }

                                        let blend = u / activeThreshold
                                        gGapPrefix[0] = 0.0
                                        for f in 0..<numBins {
                                            let idx = f * numFrames + t
                                            let py = Double(pyP[idx])
                                            let pe = Double(peP[idx])
                                            let pr = Double(prP[idx])
                                            let mn = Double(mnP[f])
                                            let po = hasOrig ? Double(poP[idx]) : 0.0
                                            let poEff = hasOrig ? (po + 0.35 * poRevPrev[f]) : 0.0
                                            let a = alphaSmooth[f]
                                            let pEcho = 1.65 * a * (py + 0.35 * pr) + (hasOrig ? 4.5 * a * poEff : 0.0)
                                            let excess = max(pe - pEcho, 0.0)
                                            let gBin = excess / (pe + 1e-15)
                                            let binFloor = (f >= fPresenceStart && pe > 2.2 * (pEcho + 1.35 * mn))
                                                ? presenceBinFloor
                                                : gapFloor
                                            gGapRaw[f] = min(1.0, max(binFloor, gBin.isFinite ? gBin : binFloor))
                                            gGapPrefix[f + 1] = gGapPrefix[f] + gGapRaw[f]
                                        }

                                        var frameE = 0.0
                                        for f in 0..<numBins {
                                            let lo = max(0, f - freqSmoothRadius)
                                            let hi = min(numBins - 1, f + freqSmoothRadius)
                                            let gSmooth = (gGapPrefix[hi + 1] - gGapPrefix[lo]) / Double(hi - lo + 1)
                                            let g = min(1.0, max(gapFloor, gSmooth + blend * (1.0 - gSmooth)))
                                            let gf = Float(g)
                                            let idx = f * numFrames + t
                                            let nr = erP[idx] * gf
                                            let ni = eiP[idx] * gf
                                            let safeR: Float = nr.isFinite ? nr : 0.0
                                            let safeI: Float = ni.isFinite ? ni : 0.0
                                            erP[idx] = safeR
                                            eiP[idx] = safeI
                                            let scale: Double = (f == 0 || f == numBins - 1) ? 1.0 : 2.0
                                            frameE += scale * (Double(safeR) * Double(safeR) + Double(safeI) * Double(safeI))
                                        }
                                        eFinalFrame[t] = frameE
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return eFinalFrame
    }

    private static func runStereoSTFTIRLSCanceller(
        vocal: [Float],
        bgmL: [Float],
        bgmR: [Float],
        instL: [Float]?,
        instR: [Float]?,
        delay: DelayAndDriftEstimate,
        acousticProfile: SpeakerAcousticProfile?,
        preserveNaturalResidualForNeuralStage: Bool,
        onProgress: (@Sendable (Double, String) -> Void)?
    ) throws -> (output: [Float], erleDb: Double, usedProfile: Bool) {
        let vocalCount = vocal.count
        guard vocalCount >= minFrames else {
            return (vocal, 0.0, false)
        }

        try Task.checkCancellation()
        onProgress?(0.12, "Aligning reference")

        // 1. Align stereo reference (with optional drift compensation) and convert to Mid/Side.
        var xM = [Float](repeating: 0, count: vocalCount)
        var xS = [Float](repeating: 0, count: vocalCount)
        do {
            let alignedL = alignReference(src: bgmL, count: vocalCount, lag0: delay.lag0Exact, driftSlope: delay.driftSlope)
            let alignedR = alignReference(src: bgmR, count: vocalCount, lag0: delay.lag0Exact, driftSlope: delay.driftSlope)
            for n in 0..<vocalCount {
                let l = alignedL[n]
                let r = alignedR[n]
                xM[n] = 0.5 * (l + r)
                xS[n] = 0.5 * (l - r)
            }
        }
        var (nlOdd, nlComp) = buildHammersteinChannels(xM: xM, xS: xS)

        var origM: [Float]?
        var origS: [Float]?
        if let iL = instL, let iR = instR {
            let alInstL = alignReference(src: iL, count: vocalCount, lag0: delay.lag0Exact, driftSlope: delay.driftSlope)
            let alInstR = alignReference(src: iR, count: vocalCount, lag0: delay.lag0Exact, driftSlope: delay.driftSlope)
            var om = [Float](repeating: 0, count: vocalCount)
            var os = [Float](repeating: 0, count: vocalCount)
            for n in 0..<vocalCount {
                let il = alInstL[n]
                let ir = alInstR[n]
                om[n] = xM[n] - 0.5 * (il + ir)
                os[n] = xS[n] - 0.5 * (il - ir)
            }
            origM = om
            origS = os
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
        let winParams = makeSTFTWindowParams()
        let win = winParams.window
        let winSq = winParams.windowSq
        let fwdScale = winParams.fwdScale
        let invScale = winParams.invScale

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
        var noRe = [Float](repeating: 0, count: totalTF)
        var noIm = [Float](repeating: 0, count: totalTF)
        var ncRe = [Float](repeating: 0, count: totalTF)
        var ncIm = [Float](repeating: 0, count: totalTF)

        onProgress?(0.15, "Computing STFTs")
        forwardSTFTBinMajor(signal: vocal, window: win, setup: setup, numFrames: numFrames, fwdScale: fwdScale, outRe: &yRe, outIm: &yIm)
        try Task.checkCancellation()
        forwardSTFTBinMajor(signal: xM, window: win, setup: setup, numFrames: numFrames, fwdScale: fwdScale, outRe: &xmRe, outIm: &xmIm)
        try Task.checkCancellation()
        forwardSTFTBinMajor(signal: xS, window: win, setup: setup, numFrames: numFrames, fwdScale: fwdScale, outRe: &xsRe, outIm: &xsIm)
        try Task.checkCancellation()
        forwardSTFTBinMajor(signal: nlOdd, window: win, setup: setup, numFrames: numFrames, fwdScale: fwdScale, outRe: &noRe, outIm: &noIm)
        try Task.checkCancellation()
        forwardSTFTBinMajor(signal: nlComp, window: win, setup: setup, numFrames: numFrames, fwdScale: fwdScale, outRe: &ncRe, outIm: &ncIm)

        var omRe: [Float]?
        var omIm: [Float]?
        var osRe: [Float]?
        var osIm: [Float]?
        if let om = origM, let os = origS {
            try Task.checkCancellation()
            var omr = [Float](repeating: 0, count: totalTF)
            var omi = [Float](repeating: 0, count: totalTF)
            var osr = [Float](repeating: 0, count: totalTF)
            var osi = [Float](repeating: 0, count: totalTF)
            forwardSTFTBinMajor(signal: om, window: win, setup: setup, numFrames: numFrames, fwdScale: fwdScale, outRe: &omr, outIm: &omi)
            forwardSTFTBinMajor(signal: os, window: win, setup: setup, numFrames: numFrames, fwdScale: fwdScale, outRe: &osr, outIm: &osi)
            omRe = omr
            omIm = omi
            osRe = osr
            osIm = osi
        }
        xM = []
        xS = []
        nlOdd = []
        nlComp = []
        origM = nil
        origS = nil

        // 3. Per-frame broadband energies and active / non-singing frame masks.
        let (eMicFrame, eRefFrame) = computeFrameEnergies(
            yRe: yRe, yIm: yIm,
            xmRe: xmRe, xmIm: xmIm,
            xsRe: xsRe, xsIm: xsIm,
            numBins: numBins, numFrames: numFrames
        )

        let positiveRefs = eRefFrame.filter { $0 > 1e-12 }.sorted()
        guard !positiveRefs.isEmpty else {
            return (vocal, 0.0, false)
        }
        let medRef = positiveRefs[positiveRefs.count / 2]
        let activeThreshold = max(1e-10, 0.02 * medRef)

        var activeIndices: [Int] = []
        activeIndices.reserveCapacity(numFrames)
        var activeMask = [UInt8](repeating: 0, count: numFrames)
        for t in 0..<numFrames where eRefFrame[t] > activeThreshold {
            activeIndices.append(t)
            activeMask[t] = 1
        }
        guard activeIndices.count >= 8 else {
            return (vocal, 0.0, false)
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

        // Block-stratified (~10.7 s) initialization & low-vocal anchor selection so brief
        // non-singing gaps inside loud choruses are weighted alongside quiet intros.
        var swInit = [Float](repeating: 0.0, count: numFrames)
        var lowVocalIndices: [Int] = []
        lowVocalIndices.reserveCapacity(activeIndices.count)
        let blockFrames = 1_000
        var blockRatios: [Double] = []
        blockRatios.reserveCapacity(blockFrames)
        var bStart = 0
        while bStart < numFrames {
            let bEnd = min(numFrames, bStart + blockFrames)
            blockRatios.removeAll(keepingCapacity: true)
            for t in bStart..<bEnd where activeMask[t] != 0 {
                blockRatios.append(eMicFrame[t] / (eRefFrame[t] + 1e-12))
            }
            let localP25: Double
            let localP20: Double
            if blockRatios.count >= 12 {
                blockRatios.sort()
                let bp25 = percentileSorted(blockRatios, 0.25)
                let bp20 = percentileSorted(blockRatios, 0.20)
                localP25 = min(2.2 * p25, max(0.35 * p25, bp25))
                localP20 = min(1.8 * p20, max(0.35 * p20, bp20))
            } else {
                localP25 = p25
                localP20 = p20
            }
            let localLowThresh = min(1.35 * localP20, 2.4 * p20)
            for t in bStart..<bEnd where activeMask[t] != 0 {
                let refE = eRefFrame[t]
                let micE = eMicFrame[t]
                let r = micE / (localP25 * refE + 1e-12)
                swInit[t] = Float(sqrt(1.0 / (1.0 + r * r)))
                if micE <= localLowThresh * refE {
                    lowVocalIndices.append(t)
                }
            }
            bStart = bEnd
        }
        if lowVocalIndices.count < 6 {
            lowVocalIndices.removeAll(keepingCapacity: true)
            let lowThresh = 1.35 * p20
            for t in activeIndices where eMicFrame[t] <= lowThresh * eRefFrame[t] {
                lowVocalIndices.append(t)
            }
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

        // Validate optional calibrated acoustic profile delay match (<= 4800 samples = 100 ms
        // across .filePlayback vs .systemPassthrough). Because `alignReference` already aligns
        // both calibration and take references to relative lag 0, adapt only broadband gain and
        // micro sub-sample phase offset (`<= ±4` samples) rather than re-rotating by bulk delta lag.
        let matchedProfile: SpeakerAcousticProfile?
        var priorGainScale = 1.0
        var priorSubLagSamples = 0.0
        if let profile = acousticProfile, profile.hasValidDimensions {
            let delta = delay.lagSamples48 - profile.summary.nominalLagSamples48
            if abs(delta) <= profileMaxDeltaLagSamples {
                matchedProfile = profile
                let adapted = estimateProfilePriorAdaptation(
                    profile: profile,
                    yRe: yRe, yIm: yIm,
                    xmRe: xmRe, xmIm: xmIm,
                    xsRe: xsRe, xsIm: xsIm,
                    swInit: swInit,
                    numFrames: numFrames
                )
                priorGainScale = adapted.gainScale
                priorSubLagSamples = adapted.subLagSamples
            } else {
                matchedProfile = nil
            }
        } else {
            matchedProfile = nil
        }

        // 4. Parallel per-bin 26-basis Hammerstein Cauchy-IRLS Hermitian Cholesky solver.
        try Task.checkCancellation()
        onProgress?(0.28, "Solving room echo filter")

        var solved = solveHammersteinIRLS(
            yRe: yRe, yIm: yIm,
            xmRe: xmRe, xmIm: xmIm,
            xsRe: xsRe, xsIm: xsIm,
            noRe: noRe, noIm: noIm,
            ncRe: ncRe, ncIm: ncIm,
            omRe: omRe, omIm: omIm,
            osRe: osRe, osIm: osIm,
            numFrames: numFrames,
            activeIndices: activeIndices,
            alphaIndices: lowVocalIndices,
            swInit: swInit,
            iterations: irlsIterations,
            robustMode: .doubleTalkCauchy,
            priorProfile: matchedProfile,
            priorSubLagSamples: priorSubLagSamples,
            priorGainScale: priorGainScale,
            storeWeights: numFrames >= 2_250,
            storeResidualComplex: true
        )

        // 4b. For recordings >= 24 s, refine the 22 linear taps in overlapping 16 s segments
        // anchored to the global Hammerstein weights to track Smart-Amp EQ & posture shifts.
        if numFrames >= 2_250 {
            try Task.checkCancellation()
            onProgress?(0.56, "Adapting local echo filter")
            refineLocalLinearSegments(
                yRe: yRe, yIm: yIm,
                xmRe: xmRe, xmIm: xmIm,
                xsRe: xsRe, xsIm: xsIm,
                noRe: noRe, noIm: noIm,
                ncRe: ncRe, ncIm: ncIm,
                omRe: omRe, omIm: omIm,
                osRe: osRe, osIm: osIm,
                numFrames: numFrames,
                activeMask: activeMask,
                alphaIndices: lowVocalIndices,
                solved: &solved
            )
        }
        xmRe = []
        xmIm = []
        xsRe = []
        xsIm = []
        noRe = []
        noIm = []
        ncRe = []
        ncIm = []
        omRe = nil
        omIm = nil
        osRe = nil
        osIm = nil

        // 5. Stationary microphone noise spectrum estimation (interior non-padded frames).
        try Task.checkCancellation()
        let firstFullFrame = (pad + hop - 1) / hop
        let lastFullFrame = min(numFrames - 1, (vocalCount + pad - nFft) / hop)
        var quietRefFrames: [Int] = []
        if lastFullFrame >= firstFullFrame {
            for t in firstFullFrame...lastFullFrame where eRefFrame[t] <= activeThreshold {
                quietRefFrames.append(t)
            }
        }

        var quietFrames: [Int] = []
        if quietRefFrames.count >= 10 {
            let quietMicSorted = quietRefFrames.map { eMicFrame[$0] }.sorted()
            let medQuiet = percentileSorted(quietMicSorted, 0.5)
            quietFrames = quietRefFrames.filter { eMicFrame[$0] <= 3.0 * medQuiet }
            if quietFrames.count < 10 {
                quietFrames = Array(quietRefFrames.sorted { eMicFrame[$0] < eMicFrame[$1] }.prefix(10))
            }
        }

        var micNoise = [Float](repeating: 1e-18, count: numBins)
        if quietFrames.count >= 10 {
            var scratch = [Double](repeating: 0.0, count: quietFrames.count)
            yRe.withUnsafeBufferPointer { yrB in
                yIm.withUnsafeBufferPointer { yiB in
                    guard let yr = yrB.baseAddress, let yi = yiB.baseAddress else { return }
                    for f in 0..<numBins {
                        let off = f * numFrames
                        for (i, t) in quietFrames.enumerated() {
                            let a = Double(yr[off + t])
                            let b = (f == 0 || f == numBins - 1) ? 0.0 : Double(yi[off + t])
                            scratch[i] = a * a + b * b
                        }
                        scratch.sort()
                        let p35 = percentileSorted(scratch, 0.35)
                        let takeVal = Float(max(1e-18, p35.isFinite ? p35 : 1e-18))
                        if let profile = matchedProfile {
                            micNoise[f] = max(1e-18, min(takeVal, profile.micNoisePowerBins[f] * 2.0))
                        } else {
                            micNoise[f] = takeVal
                        }
                    }
                }
            }
        } else if let profile = matchedProfile {
            for f in 0..<numBins {
                let pv = profile.micNoisePowerBins[f]
                micNoise[f] = max(1e-18, pv.isFinite ? pv : 1e-18)
            }
        } else {
            let interiorStart = lastFullFrame >= firstFullFrame ? firstFullFrame : 0
            let interiorEnd = lastFullFrame >= firstFullFrame ? lastFullFrame : (numFrames - 1)
            let span = interiorEnd - interiorStart + 1
            var scratch = [Double](repeating: 0.0, count: max(1, span))
            solved.pErr.withUnsafeBufferPointer { peB in
                guard let pe = peB.baseAddress else { return }
                for f in 0..<numBins {
                    let off = f * numFrames
                    for i in 0..<span {
                        scratch[i] = Double(pe[off + interiorStart + i])
                    }
                    scratch.sort()
                    let p05 = percentileSorted(scratch, 0.05) * 0.5
                    micNoise[f] = Float(max(1e-18, p05.isFinite ? p05 : 1e-18))
                }
            }
        }

        // 6. Residual post-filter: hole-free additive handoff when downstream neural stages run,
        // or standalone TinyResidualMLP + Wiener post-filter when zero ML packs are active.
        try Task.checkCancellation()
        onProgress?(0.72, "Suppressing residual echo")

        var eReMut = solved.eRe
        var eImMut = solved.eIm
        let pYhatRef = solved.pYhat
        let pErrRef = solved.pErr
        let pRevRef = solved.pRev
        let pOrigRef = solved.pOrig
        let alphaRawRef = solved.alphaRaw
        solved = HammersteinSolveResult(
            eRe: [], eIm: [],
            pYhat: [], pErr: [], pRev: [], pOrig: nil,
            alphaRaw: [], relScale: [], weightsRe: [], weightsIm: [], eErrFrame: solved.eErrFrame
        )

        let eFinalFrame: [Double]
        if preserveNaturalResidualForNeuralStage {
            eFinalFrame = applyNeuralStageFriendlyPostFilter(
                pErr: pErrRef,
                pYhat: pYhatRef,
                pRev: pRevRef,
                pOrig: pOrigRef,
                alphaRaw: alphaRawRef,
                micNoisePowerBins: micNoise,
                numBins: numBins,
                numFrames: numFrames,
                eRe: &eReMut,
                eIm: &eImMut
            )
        } else {
            let activeMLP: TinyResidualMLP?
            if lowVocalIndices.count >= 16 {
                activeMLP = TinyResidualMLP.trainOnResiduals(
                    initial: matchedProfile?.mlp,
                    epochs: matchedProfile != nil ? 40 : 80,
                    pErr: pErrRef,
                    pYhat: pYhatRef,
                    pRev: pRevRef,
                    pOrig: pOrigRef,
                    micNoisePowerBins: micNoise,
                    eRefFrame: eRefFrame,
                    trainFrameIndices: lowVocalIndices,
                    numBins: numBins,
                    numFrames: numFrames
                )
            } else {
                activeMLP = matchedProfile?.mlp
            }

            eFinalFrame = applyResidualPostFilter(
                pErr: pErrRef,
                pYhat: pYhatRef,
                pRev: pRevRef,
                pOrig: pOrigRef,
                alphaRaw: alphaRawRef,
                micNoisePowerBins: micNoise,
                eRefFrame: eRefFrame,
                mlp: activeMLP,
                vocalCount: vocalCount,
                numBins: numBins,
                numFrames: numFrames,
                eRe: &eReMut,
                eIm: &eImMut,
                applyToComplex: true
            )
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

        // 7. Inverse STFT overlap-add with synthesis Hann window normalization and safety clamp.
        try Task.checkCancellation()
        onProgress?(0.90, "Reconstructing cleaned vocal")

        let paddedOutLen = max(pad + vocalCount, (numFrames - 1) * hop + nFft)
        var outAccum = [Float](repeating: 0, count: paddedOutLen)
        var winSum = [Float](repeating: 0, count: paddedOutLen)
        var splitRe = [Float](repeating: 0, count: half)
        var splitIm = [Float](repeating: 0, count: half)

        eReMut.withUnsafeBufferPointer { erB in
            eImMut.withUnsafeBufferPointer { eiB in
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
        return (output, erleDb, matchedProfile != nil)
    }

    internal static func forwardSTFTBinMajor(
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
    internal static func multiplyShifted(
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
    internal static func accumulateComplexTap(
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

    @inline(__always)
    private static func multiplyShiftedSegment(
        srcFull: UnsafePointer<Float>,
        fullCount: Int,
        segStart s0: Int,
        segLen len: Int,
        weightSeg: UnsafePointer<Float>,
        dstSeg: UnsafeMutablePointer<Float>,
        shift m: Int
    ) {
        let lo = max(0, m - s0)
        let hi = min(len, fullCount + m - s0)
        if lo > 0 {
            vDSP_vclr(dstSeg, 1, vDSP_Length(min(len, lo)))
        }
        if hi < len {
            let tailStart = max(0, hi)
            if tailStart < len {
                vDSP_vclr(dstSeg.advanced(by: tailStart), 1, vDSP_Length(len - tailStart))
            }
        }
        if hi > lo {
            vDSP_vmul(
                srcFull.advanced(by: s0 + lo - m), 1,
                weightSeg.advanced(by: lo), 1,
                dstSeg.advanced(by: lo), 1,
                vDSP_Length(hi - lo)
            )
        }
    }

    @inline(__always)
    private static func accumulateComplexTapSegment(
        srcFullRe: UnsafePointer<Float>,
        srcFullIm: UnsafePointer<Float>,
        fullCount: Int,
        segStart s0: Int,
        segLen len: Int,
        hRe: Float,
        hIm: Float,
        dstSegRe: UnsafeMutablePointer<Float>,
        dstSegIm: UnsafeMutablePointer<Float>,
        shift m: Int,
        realOnly: Bool
    ) {
        let lo = max(0, m - s0)
        let hi = min(len, fullCount + m - s0)
        guard hi > lo else { return }
        let cnt = vDSP_Length(hi - lo)
        let sr = srcFullRe.advanced(by: s0 + lo - m)
        let dr = dstSegRe.advanced(by: lo)
        var hr = hRe
        vDSP_vsma(sr, 1, &hr, dr, 1, dr, 1, cnt)
        if !realOnly {
            let si = srcFullIm.advanced(by: s0 + lo - m)
            let di = dstSegIm.advanced(by: lo)
            var negHi = -hIm
            var hiVal = hIm
            vDSP_vsma(si, 1, &negHi, dr, 1, dr, 1, cnt)
            vDSP_vsma(sr, 1, &hiVal, di, 1, di, 1, cnt)
            vDSP_vsma(si, 1, &hr, di, 1, di, 1, cnt)
        }
    }

    internal static func solveHermitianCholesky(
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
    internal static func percentileSorted(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        let clamped = min(1.0, max(0.0, q))
        let pos = clamped * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down))
        let hi = min(sorted.count - 1, lo + 1)
        let frac = pos - Double(lo)
        return sorted[lo] + frac * (sorted[hi] - sorted[lo])
    }

    // MARK: - Small DSP helpers

    internal static func downsampleMono3x(_ input: [Float]) -> [Float] {
        let outCount = input.count / 3
        var out = [Float](repeating: 0, count: outCount)
        let inv: Float = 1.0 / 3.0
        for i in 0..<outCount {
            let base = i * 3
            out[i] = (input[base] + input[base + 1] + input[base + 2]) * inv
        }
        return out
    }

    internal static func downsampleStereoToMono3x(left: [Float], right: [Float]) -> [Float] {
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

    internal static func windowRMS(_ signal: [Float], start: Int, count: Int) -> Double {
        guard count > 0, start >= 0, start + count <= signal.count else { return 0.0 }
        var sumSq: Double = 0
        for i in start..<(start + count) {
            let s = Double(signal[i])
            sumSq += s * s
        }
        return sqrt(sumSq / Double(count))
    }

    internal static func nextPowerOfTwoExponent(_ n: Int) -> vDSP_Length {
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
