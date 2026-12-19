// SPDX-License-Identifier: Apache-2.0

import Accelerate
import CryptoKit
import Dispatch
import Foundation

/// Compact diagnostics and metadata for a locally calibrated speaker-to-microphone acoustic profile.
public struct SpeakerAcousticProfileSummary: Sendable, Equatable, Codable {
    public let fingerprint: String
    public let createdAtISO8601: String
    public let nominalDelayMs: Double
    public let nominalLagSamples48: Int
    public let measuredDriftPpm: Double
    public let micNoiseFloorDbfs: Double
    public let erleLinearNonlinearDb: Double
    public let erleTotalDb: Double

    public init(
        fingerprint: String,
        createdAtISO8601: String,
        nominalDelayMs: Double,
        nominalLagSamples48: Int,
        measuredDriftPpm: Double,
        micNoiseFloorDbfs: Double,
        erleLinearNonlinearDb: Double,
        erleTotalDb: Double
    ) {
        self.fingerprint = fingerprint
        self.createdAtISO8601 = createdAtISO8601
        self.nominalDelayMs = nominalDelayMs
        self.nominalLagSamples48 = nominalLagSamples48
        self.measuredDriftPpm = measuredDriftPpm
        self.micNoiseFloorDbfs = micNoiseFloorDbfs
        self.erleLinearNonlinearDb = erleLinearNonlinearDb
        self.erleTotalDb = erleTotalDb
    }
}

/// Lightweight deterministic 8 -> 24 (ReLU) -> 1 (sigmoid) residual-echo mask MLP trained purely
/// on local CPU with self-supervised synthetic harmonic vocal mixup (zero external weights).
public struct TinyResidualMLP: Sendable, Equatable, Codable {
    public static let inputDim: Int = 8
    public static let hiddenDim: Int = 24
    internal static let featureEps: Float = 1e-15

    public let w1: [Float]
    public let b1: [Float]
    public let w2: [Float]
    public let b2: Float
    public let featureMean: [Float]
    public let featureInvStd: [Float]

    public init(
        w1: [Float],
        b1: [Float],
        w2: [Float],
        b2: Float,
        featureMean: [Float],
        featureInvStd: [Float]
    ) {
        self.w1 = w1
        self.b1 = b1
        self.w2 = w2
        self.b2 = b2
        self.featureMean = featureMean
        self.featureInvStd = featureInvStd
    }

    /// Returns a neutral fallback MLP (zero weights, unit normalization; outputs `0.5`).
    public static func identityDefault() -> TinyResidualMLP {
        TinyResidualMLP(
            w1: [Float](repeating: 0.0, count: hiddenDim * inputDim),
            b1: [Float](repeating: 0.0, count: hiddenDim),
            w2: [Float](repeating: 0.0, count: hiddenDim),
            b2: 0.0,
            featureMean: [Float](repeating: 0.0, count: inputDim),
            featureInvStd: [Float](repeating: 1.0, count: inputDim)
        )
    }

    /// Returns a deterministically Xavier/He-initialized MLP suitable for training from scratch.
    public static func xavierInitialized(
        seed: UInt64 = 0x514E_67EE_2501_A7C3,
        featureMean: [Float] = [Float](repeating: 0.0, count: inputDim),
        featureInvStd: [Float] = [Float](repeating: 1.0, count: inputDim)
    ) -> TinyResidualMLP {
        var rng = XorShift64(seed: seed)
        let lim1 = sqrtf(6.0 / Float(inputDim + hiddenDim))
        let lim2 = sqrtf(6.0 / Float(hiddenDim + 1))
        var w1 = [Float](repeating: 0.0, count: hiddenDim * inputDim)
        for i in 0..<w1.count {
            w1[i] = rng.nextSignedFloat() * lim1
        }
        let b1 = [Float](repeating: 0.02, count: hiddenDim)
        var w2 = [Float](repeating: 0.0, count: hiddenDim)
        for i in 0..<w2.count {
            w2[i] = rng.nextSignedFloat() * lim2
        }
        let safeMean = featureMean.count == inputDim ? featureMean : [Float](repeating: 0.0, count: inputDim)
        let safeInvStd = featureInvStd.count == inputDim ? featureInvStd : [Float](repeating: 1.0, count: inputDim)
        return TinyResidualMLP(
            w1: w1,
            b1: b1,
            w2: w2,
            b2: 0.0,
            featureMean: safeMean,
            featureInvStd: safeInvStd
        )
    }

    internal var hasValidShapeAndFiniteValues: Bool {
        guard w1.count == Self.hiddenDim * Self.inputDim,
              b1.count == Self.hiddenDim,
              w2.count == Self.hiddenDim,
              featureMean.count == Self.inputDim,
              featureInvStd.count == Self.inputDim,
              b2.isFinite else {
            return false
        }
        for v in w1 where !v.isFinite { return false }
        for v in b1 where !v.isFinite { return false }
        for v in w2 where !v.isFinite { return false }
        for v in featureMean where !v.isFinite { return false }
        for v in featureInvStd where !v.isFinite || v <= 0.0 { return false }
        return true
    }

    @inline(__always)
    public func predict(features: UnsafePointer<Float>) -> Float {
        predict8(
            features[0], features[1], features[2], features[3],
            features[4], features[5], features[6], features[7]
        )
    }

    /// Fast non-allocating inference taking all 8 raw features directly.
    @inline(__always)
    public func predict8(
        _ x0: Float, _ x1: Float, _ x2: Float, _ x3: Float,
        _ x4: Float, _ x5: Float, _ x6: Float, _ x7: Float
    ) -> Float {
        guard hasValidShapeQuick else { return 0.5 }
        return w1.withUnsafeBufferPointer { w1B in
            b1.withUnsafeBufferPointer { b1B in
                w2.withUnsafeBufferPointer { w2B in
                    featureMean.withUnsafeBufferPointer { mB in
                        featureInvStd.withUnsafeBufferPointer { sB in
                            Self.predict8Raw(
                                x0, x1, x2, x3, x4, x5, x6, x7,
                                w1: w1B.baseAddress!,
                                b1: b1B.baseAddress!,
                                w2: w2B.baseAddress!,
                                b2: b2,
                                mean: mB.baseAddress!,
                                invStd: sB.baseAddress!
                            )
                        }
                    }
                }
            }
        }
    }

    @inline(__always)
    private var hasValidShapeQuick: Bool {
        w1.count == Self.hiddenDim * Self.inputDim
            && b1.count == Self.hiddenDim
            && w2.count == Self.hiddenDim
            && featureMean.count == Self.inputDim
            && featureInvStd.count == Self.inputDim
    }

    @inline(__always)
    internal static func clampFeature(_ v: Float) -> Float {
        if !v.isFinite { return 0.0 }
        return min(8.0, max(-8.0, v))
    }

    @inline(__always)
    internal static func sigmoid(_ z: Float) -> Float {
        if !z.isFinite { return z.sign == .minus ? 0.0 : 1.0 }
        let p: Float
        if z >= 0.0 {
            let e = expf(-z)
            p = 1.0 / (1.0 + e)
        } else {
            let e = expf(z)
            p = e / (1.0 + e)
        }
        return min(1.0, max(0.0, p))
    }

    @inline(__always)
    internal static func predict8Raw(
        _ x0: Float, _ x1: Float, _ x2: Float, _ x3: Float,
        _ x4: Float, _ x5: Float, _ x6: Float, _ x7: Float,
        w1: UnsafePointer<Float>,
        b1: UnsafePointer<Float>,
        w2: UnsafePointer<Float>,
        b2: Float,
        mean: UnsafePointer<Float>,
        invStd: UnsafePointer<Float>
    ) -> Float {
        let n0 = clampFeature((x0 - mean[0]) * invStd[0])
        let n1 = clampFeature((x1 - mean[1]) * invStd[1])
        let n2 = clampFeature((x2 - mean[2]) * invStd[2])
        let n3 = clampFeature((x3 - mean[3]) * invStd[3])
        let n4 = clampFeature((x4 - mean[4]) * invStd[4])
        let n5 = clampFeature((x5 - mean[5]) * invStd[5])
        let n6 = clampFeature((x6 - mean[6]) * invStd[6])
        let n7 = clampFeature((x7 - mean[7]) * invStd[7])

        var z = b2
        for j in 0..<hiddenDim {
            let row = w1.advanced(by: j * inputDim)
            let pre = b1[j]
                + row[0] * n0 + row[1] * n1 + row[2] * n2 + row[3] * n3
                + row[4] * n4 + row[5] * n5 + row[6] * n6 + row[7] * n7
            if pre > 0.0 {
                z += w2[j] * pre
            }
        }
        return sigmoid(z)
    }

    /// Reusable scratch workspace for fast vectorized `vDSP_mmul` frame-batch inference.
    internal struct BatchWorkspace {
        let w1T: [Float]
        let b1: [Float]
        let w2: [Float]
        let b2: Float
        let mean: [Float]
        let invStd: [Float]
        var xNorm: [Float]
        var hidden: [Float]
        var logits: [Float]
        let maxCount: Int

        init?(mlp: TinyResidualMLP, maxCount: Int) {
            guard mlp.hasValidShapeAndFiniteValues, maxCount > 0 else { return nil }
            var transposed = [Float](repeating: 0.0, count: TinyResidualMLP.inputDim * TinyResidualMLP.hiddenDim)
            vDSP_mtrans(
                mlp.w1, 1,
                &transposed, 1,
                vDSP_Length(TinyResidualMLP.inputDim),
                vDSP_Length(TinyResidualMLP.hiddenDim)
            )
            self.w1T = transposed
            self.b1 = mlp.b1
            self.w2 = mlp.w2
            self.b2 = mlp.b2
            self.mean = mlp.featureMean
            self.invStd = mlp.featureInvStd
            self.xNorm = [Float](repeating: 0.0, count: maxCount * TinyResidualMLP.inputDim)
            self.hidden = [Float](repeating: 0.0, count: maxCount * TinyResidualMLP.hiddenDim)
            self.logits = [Float](repeating: 0.0, count: maxCount)
            self.maxCount = maxCount
        }

        /// Runs MLP inference on `count` rows already standardized & clamped into `xNorm[0..<count*8]`.
        mutating func predictStandardized(count: Int, into output: inout [Float]) {
            let n = min(count, maxCount, output.count)
            guard n > 0 else { return }
            let hDim = TinyResidualMLP.hiddenDim
            let iDim = TinyResidualMLP.inputDim
            vDSP_mmul(
                xNorm, 1,
                w1T, 1,
                &hidden, 1,
                vDSP_Length(n),
                vDSP_Length(hDim),
                vDSP_Length(iDim)
            )
            hidden.withUnsafeMutableBufferPointer { hB in
                b1.withUnsafeBufferPointer { b1B in
                    guard let hp = hB.baseAddress, let bp = b1B.baseAddress else { return }
                    for i in 0..<n {
                        let base = i * hDim
                        for j in 0..<hDim {
                            let v = hp[base + j] + bp[j]
                            hp[base + j] = v > 0.0 ? v : 0.0
                        }
                    }
                }
            }
            vDSP_mmul(
                hidden, 1,
                w2, 1,
                &logits, 1,
                vDSP_Length(n),
                1,
                vDSP_Length(hDim)
            )
            let bias = b2
            logits.withUnsafeBufferPointer { zB in
                output.withUnsafeMutableBufferPointer { oB in
                    guard let zp = zB.baseAddress, let op = oB.baseAddress else { return }
                    for i in 0..<n {
                        op[i] = TinyResidualMLP.sigmoid(zp[i] + bias)
                    }
                }
            }
        }
    }

    @inline(__always)
    internal static func writeStandardizedFeatures(
        pe: Float,
        py: Float,
        pr: Float,
        micNoise: Float,
        avgNb: Float,
        logFreq: Float,
        logERef: Float,
        pOrig: Float,
        mean: UnsafePointer<Float>,
        invStd: UnsafePointer<Float>,
        dst: UnsafeMutablePointer<Float>
    ) {
        let eps = featureEps
        let peE = max(0.0, pe) + eps
        let logPE = log10f(peE)
        let f0 = logPE
        let f1 = logPE - log10f(max(0.0, py) + eps)
        let f2 = logPE - log10f(max(0.0, pr) + eps)
        let f3 = logPE - log10f(max(0.0, micNoise) + eps)
        let f4 = logFreq
        let f5 = logPE - log10f(max(0.0, avgNb) + eps)
        let f6 = logERef
        let f7 = log10f(max(0.0, pOrig) + eps) - logPE

        dst[0] = clampFeature((f0 - mean[0]) * invStd[0])
        dst[1] = clampFeature((f1 - mean[1]) * invStd[1])
        dst[2] = clampFeature((f2 - mean[2]) * invStd[2])
        dst[3] = clampFeature((f3 - mean[3]) * invStd[3])
        dst[4] = clampFeature((f4 - mean[4]) * invStd[4])
        dst[5] = clampFeature((f5 - mean[5]) * invStd[5])
        dst[6] = clampFeature((f6 - mean[6]) * invStd[6])
        dst[7] = clampFeature((f7 - mean[7]) * invStd[7])
    }

    @inline(__always)
    internal static func makeLogFreqTable(numBins: Int) -> [Float] {
        var table = [Float](repeating: 0.0, count: numBins)
        for f in 0..<numBins {
            table[f] = log10f(Float(f + 1))
        }
        return table
    }

    /// Trains or fine-tunes `TinyResidualMLP` on residual STFT bins using self-supervised
    /// synthetic harmonic vocal mixup and Adam optimization with BCE loss + tiny L2 weight decay.
    public static func trainOnResiduals(
        initial: TinyResidualMLP? = nil,
        epochs: Int? = nil,
        pErr: [Float],
        pYhat: [Float],
        pRev: [Float],
        pOrig: [Float]? = nil,
        micNoisePowerBins: [Float],
        eRefFrame: [Double],
        trainFrameIndices: [Int],
        numBins: Int,
        numFrames: Int
    ) -> TinyResidualMLP {
        let validInitial: TinyResidualMLP? = {
            guard let initMLP = initial, initMLP.hasValidShapeAndFiniteValues else { return nil }
            let hasNonZero = initMLP.w1.contains { abs($0) > 1e-12 } || initMLP.w2.contains { abs($0) > 1e-12 }
            return hasNonZero ? initMLP : nil
        }()
        let fallback = validInitial ?? identityDefault()

        let expectedTF = numBins * numFrames
        guard numBins >= 8,
              numFrames >= 1,
              pErr.count >= expectedTF,
              pYhat.count >= expectedTF,
              pRev.count >= expectedTF,
              micNoisePowerBins.count >= numBins,
              eRefFrame.count >= numFrames,
              !trainFrameIndices.isEmpty else {
            return fallback
        }

        let validFrames = trainFrameIndices.filter { $0 >= 0 && $0 < numFrames }
        guard !validFrames.isEmpty else { return fallback }

        let hasOrig = (pOrig?.count ?? 0) >= expectedTF
        let origArray = hasOrig ? pOrig : nil

        // Prefer active reference frames via energy-ordered stratification while keeping full coverage.
        let sortedByEnergy = validFrames.sorted { eRefFrame[$0] > eRefFrame[$1] }
        let activeCut = max(1, (sortedByEnergy.count * 3) / 4)
        let activePool = Array(sortedByEnergy[0..<activeCut])

        let totalSamples = 4_096
        let halfSamples = totalSamples / 2
        let iDim = inputDim
        let hDim = hiddenDim
        let eps = featureEps
        let binHz = Float(OfflineEchoCanceller.sampleRateHz) / Float(OfflineEchoCanceller.stftN)
        let logFreqTable = makeLogFreqTable(numBins: numBins)

        var rng = XorShift64(seed: 0xA5C3_91E7_42B0_6D19 ^ UInt64(numFrames &* 2_654_435_761))

        // Build matched frequency schedule (uniform coverage across 1..numBins-1 plus realistic
        // harmonic singing bins F0 in [100, 680] Hz) so positive and negative classes share the
        // exact same frequency distribution and the network cannot shortcut on frequency alone.
        var posBins = [Int](repeating: 1, count: halfSamples)
        for i in 0..<halfSamples {
            let u = rng.nextUnitFloat()
            if u < 0.72 {
                let f0 = 100.0 * powf(6.8, rng.nextUnitFloat()) // 100..680 Hz log-uniform
                let harmonic = 1 + Int(rng.nextUInt64() % 14)
                let freq = f0 * Float(harmonic)
                let bin = Int((freq / binHz).rounded())
                posBins[i] = min(numBins - 1, max(1, bin))
            } else {
                // Stratified uniform sweep across 1..numBins-1 for fricatives / high overtones.
                let bin = 1 + Int(((Float(i) + rng.nextUnitFloat()) / Float(halfSamples)) * Float(numBins - 1))
                posBins[i] = min(numBins - 1, max(1, bin))
            }
        }

        var negBins = posBins
        // Shuffle negative bins independently while keeping identical marginal frequency coverage.
        for i in stride(from: halfSamples - 1, through: 1, by: -1) {
            let j = Int(rng.nextUInt64() % UInt64(i + 1))
            negBins.swapAt(i, j)
        }

        var rawX = [Float](repeating: 0.0, count: totalSamples * iDim)
        var targets = [Float](repeating: 0.0, count: totalSamples)

        func pickFrame() -> Int {
            if rng.nextUnitFloat() < 0.80 {
                return activePool[Int(rng.nextUInt64() % UInt64(activePool.count))]
            }
            return validFrames[Int(rng.nextUInt64() % UInt64(validFrames.count))]
        }

        func neighborAverage(pErrPtr: UnsafePointer<Float>, f: Int, t: Int) -> Float {
            var sum: Float = 0.0
            var cnt: Float = 0.0
            let fLo = max(0, f - 2)
            let fHi = min(numBins - 1, f + 2)
            for nb in fLo...fHi where nb != f {
                let v = pErrPtr[nb * numFrames + t]
                sum += v.isFinite ? max(0.0, v) : 0.0
                cnt += 1.0
            }
            return cnt > 0.0 ? (sum / cnt) : 0.0
        }

        pErr.withUnsafeBufferPointer { peB in
            pYhat.withUnsafeBufferPointer { pyB in
                pRev.withUnsafeBufferPointer { prB in
                    micNoisePowerBins.withUnsafeBufferPointer { mnB in
                        rawX.withUnsafeMutableBufferPointer { xB in
                            guard let peP = peB.baseAddress, let pyP = pyB.baseAddress,
                                  let prP = prB.baseAddress, let mnP = mnB.baseAddress,
                                  let xP = xB.baseAddress else { return }

                            // 50% pure recorded residual (S = 0, target = 0.0).
                            for i in 0..<halfSamples {
                                let f = negBins[i]
                                let t = pickFrame()
                                let idx = f * numFrames + t
                                let prVal = max(0.0, peP[idx].isFinite ? peP[idx] : 0.0)
                                let pyVal = max(0.0, pyP[idx].isFinite ? pyP[idx] : 0.0)
                                let revVal = max(0.0, prP[idx].isFinite ? prP[idx] : 0.0)
                                let mnVal = max(eps, mnP[f].isFinite ? mnP[f] : eps)
                                let avgNb = neighborAverage(pErrPtr: peP, f: f, t: t)
                                let logERef = log10f(Float(max(0.0, eRefFrame[t])) + eps)

                                let poVal: Float
                                if let orig = origArray {
                                    let v = orig[idx]
                                    poVal = max(0.0, v.isFinite ? v : 0.0)
                                } else if rng.nextUnitFloat() < 0.20 {
                                    // Synthesize matching original-singer residual so the MLP learns
                                    // to suppress bins where `pOrig` aligns with or exceeds `pErr`.
                                    let gainDb = -2.0 + 14.0 * rng.nextUnitFloat() // -2 .. +12 dB
                                    poVal = max(prVal, mnVal) * powf(10.0, gainDb / 10.0)
                                } else {
                                    poVal = 0.0
                                }

                                let logPE = log10f(prVal + eps)
                                let off = i * iDim
                                xP[off + 0] = logPE
                                xP[off + 1] = logPE - log10f(pyVal + eps)
                                xP[off + 2] = logPE - log10f(revVal + eps)
                                xP[off + 3] = logPE - log10f(mnVal + eps)
                                xP[off + 4] = logFreqTable[f]
                                xP[off + 5] = logPE - log10f(avgNb + eps)
                                xP[off + 6] = logERef
                                xP[off + 7] = log10f(poVal + eps) - logPE
                                targets[i] = 0.0
                            }

                            // 50% synthetic harmonic vocal mixup (target = pS / (pS + pR)).
                            for i in 0..<halfSamples {
                                let row = halfSamples + i
                                let f = posBins[i]
                                let t = pickFrame()
                                let idx = f * numFrames + t
                                let prVal = max(0.0, peP[idx].isFinite ? peP[idx] : 0.0)
                                let pyVal = max(0.0, pyP[idx].isFinite ? pyP[idx] : 0.0)
                                let revVal = max(0.0, prP[idx].isFinite ? prP[idx] : 0.0)
                                let mnVal = max(eps, mnP[f].isFinite ? mnP[f] : eps)
                                let avgNb = neighborAverage(pErrPtr: peP, f: f, t: t)
                                let logERef = log10f(Float(max(0.0, eRefFrame[t])) + eps)

                                let baseFloor = max(prVal, mnVal, 1e-13)
                                let snrDb = -4.0 + 28.0 * rng.nextUnitFloat() // -4 .. +24 dB
                                let pS = baseFloor * powf(10.0, snrDb / 10.0)
                                let pMix = prVal + pS
                                // Realistic 2048-pt Hann mainlobe skirt into adjacent bins f+-1.
                                let skirtFactor = 0.10 + 0.18 * rng.nextUnitFloat()
                                let avgNbMix = avgNb + skirtFactor * pS

                                let poVal: Float
                                if let orig = origArray {
                                    let v = orig[idx]
                                    poVal = max(0.0, v.isFinite ? v : 0.0)
                                } else if rng.nextUnitFloat() < 0.20 {
                                    // Synthesize original-singer echo power alongside synthetic vocal
                                    // mixup so feature 7 discriminates `pMix >> pOrig` from `pErr ~ pOrig`.
                                    let gainDb = -2.0 + 14.0 * rng.nextUnitFloat() // -2 .. +12 dB
                                    poVal = max(prVal, mnVal) * powf(10.0, gainDb / 10.0)
                                } else {
                                    poVal = 0.0
                                }

                                let logPMix = log10f(pMix + eps)
                                let off = row * iDim
                                xP[off + 0] = logPMix
                                xP[off + 1] = logPMix - log10f(pyVal + eps)
                                xP[off + 2] = logPMix - log10f(revVal + eps)
                                xP[off + 3] = logPMix - log10f(mnVal + eps)
                                xP[off + 4] = logFreqTable[f]
                                xP[off + 5] = logPMix - log10f(avgNbMix + eps)
                                xP[off + 6] = logERef
                                xP[off + 7] = log10f(poVal + eps) - logPMix
                                targets[row] = min(1.0, max(0.0, pS / (pMix + 1e-18)))
                            }
                        }
                    }
                }
            }
        }

        // Feature normalization: preserve `initial`'s stats when fine-tuning; compute otherwise.
        let mean: [Float]
        let invStd: [Float]
        if let initMLP = validInitial {
            mean = initMLP.featureMean
            invStd = initMLP.featureInvStd
        } else {
            var sum = [Double](repeating: 0.0, count: iDim)
            var sumSq = [Double](repeating: 0.0, count: iDim)
            for i in 0..<totalSamples {
                let off = i * iDim
                for d in 0..<iDim {
                    let v = Double(rawX[off + d])
                    sum[d] += v
                    sumSq[d] += v * v
                }
            }
            let invN = 1.0 / Double(totalSamples)
            var m = [Float](repeating: 0.0, count: iDim)
            var s = [Float](repeating: 1.0, count: iDim)
            for d in 0..<iDim {
                let mu = sum[d] * invN
                let variance = max(0.0, sumSq[d] * invN - mu * mu)
                let std = sqrt(variance)
                m[d] = Float(mu)
                s[d] = std > 1e-4 ? Float(1.0 / std) : 1.0
            }
            mean = m
            invStd = s
        }

        var xAll = [Float](repeating: 0.0, count: totalSamples * iDim)
        for i in 0..<totalSamples {
            let off = i * iDim
            for d in 0..<iDim {
                xAll[off + d] = clampFeature((rawX[off + d] - mean[d]) * invStd[d])
            }
        }

        // Initialize parameters & Adam moments.
        let startMLP = validInitial ?? xavierInitialized(
            seed: 0x514E_67EE_2501_A7C3 ^ UInt64(numFrames),
            featureMean: mean,
            featureInvStd: invStd
        )
        var w1 = startMLP.w1
        var b1 = startMLP.b1
        var w2 = startMLP.w2
        var b2 = startMLP.b2

        var mW1 = [Float](repeating: 0.0, count: hDim * iDim)
        var vW1 = [Float](repeating: 0.0, count: hDim * iDim)
        var mB1 = [Float](repeating: 0.0, count: hDim)
        var vB1 = [Float](repeating: 0.0, count: hDim)
        var mW2 = [Float](repeating: 0.0, count: hDim)
        var vW2 = [Float](repeating: 0.0, count: hDim)
        var mB2: Float = 0.0
        var vB2: Float = 0.0

        let lr: Float = validInitial == nil ? 0.015 : 0.004
        let beta1: Float = 0.9
        let beta2: Float = 0.999
        let adamEps: Float = 1e-8
        let weightDecay: Float = 1e-4
        let batchSize = 256
        let numEpochs = max(1, epochs ?? (validInitial == nil ? 90 : 40))

        var order = Array(0..<totalSamples)
        var xBatch = [Float](repeating: 0.0, count: batchSize * iDim)
        var yBatch = [Float](repeating: 0.0, count: batchSize)
        var w1T = [Float](repeating: 0.0, count: iDim * hDim)
        var hBatch = [Float](repeating: 0.0, count: batchSize * hDim)
        var hBatchT = [Float](repeating: 0.0, count: hDim * batchSize)
        var zBatch = [Float](repeating: 0.0, count: batchSize)
        var dzBatch = [Float](repeating: 0.0, count: batchSize)
        var dZ1 = [Float](repeating: 0.0, count: batchSize * hDim)
        var dZ1T = [Float](repeating: 0.0, count: hDim * batchSize)
        var gW1 = [Float](repeating: 0.0, count: hDim * iDim)
        var gB1 = [Float](repeating: 0.0, count: hDim)
        var gW2 = [Float](repeating: 0.0, count: hDim)

        var beta1Pow: Float = 1.0
        var beta2Pow: Float = 1.0

        for _ in 0..<numEpochs {
            // Deterministic Fisher-Yates shuffle.
            for i in stride(from: totalSamples - 1, through: 1, by: -1) {
                let j = Int(rng.nextUInt64() % UInt64(i + 1))
                order.swapAt(i, j)
            }

            var start = 0
            while start < totalSamples {
                let bs = min(batchSize, totalSamples - start)
                let invBs = 1.0 / Float(bs)
                beta1Pow *= beta1
                beta2Pow *= beta2
                let stepLr = lr * sqrtf(1.0 - beta2Pow) / (1.0 - beta1Pow)

                // Gather mini-batch.
                for bi in 0..<bs {
                    let srcIdx = order[start + bi]
                    let sOff = srcIdx * iDim
                    let dOff = bi * iDim
                    for d in 0..<iDim {
                        xBatch[dOff + d] = xAll[sOff + d]
                    }
                    yBatch[bi] = targets[srcIdx]
                }

                // Forward: H = ReLU(X_b * W1^T + b1), z = H * W2 + b2.
                vDSP_mtrans(w1, 1, &w1T, 1, vDSP_Length(iDim), vDSP_Length(hDim))
                vDSP_mmul(xBatch, 1, w1T, 1, &hBatch, 1, vDSP_Length(bs), vDSP_Length(hDim), vDSP_Length(iDim))
                hBatch.withUnsafeMutableBufferPointer { hB in
                    b1.withUnsafeBufferPointer { b1B in
                        guard let hp = hB.baseAddress, let bp = b1B.baseAddress else { return }
                        for bi in 0..<bs {
                            let base = bi * hDim
                            for j in 0..<hDim {
                                let v = hp[base + j] + bp[j]
                                hp[base + j] = v > 0.0 ? v : 0.0
                            }
                        }
                    }
                }
                vDSP_mmul(hBatch, 1, w2, 1, &zBatch, 1, vDSP_Length(bs), 1, vDSP_Length(hDim))

                // Backward: BCE gradient dz = (sigmoid(z + b2) - y) / bs.
                var gB2: Float = 0.0
                for bi in 0..<bs {
                    let p = sigmoid(zBatch[bi] + b2)
                    let dz = (p - yBatch[bi]) * invBs
                    dzBatch[bi] = dz
                    gB2 += dz
                }

                // gW2 = H^T * dz + weightDecay * W2.
                vDSP_mtrans(hBatch, 1, &hBatchT, 1, vDSP_Length(hDim), vDSP_Length(bs))
                vDSP_mmul(hBatchT, 1, dzBatch, 1, &gW2, 1, vDSP_Length(hDim), 1, vDSP_Length(bs))

                // dZ1 = (dz * W2^T) * 1{H > 0}, gB1 = sum_b dZ1.
                for j in 0..<hDim { gB1[j] = 0.0 }
                dZ1.withUnsafeMutableBufferPointer { dB in
                    hBatch.withUnsafeBufferPointer { hB in
                        dzBatch.withUnsafeBufferPointer { dzB in
                            w2.withUnsafeBufferPointer { w2B in
                                gB1.withUnsafeMutableBufferPointer { gbB in
                                    guard let dp = dB.baseAddress, let hp = hB.baseAddress,
                                          let dzp = dzB.baseAddress, let w2p = w2B.baseAddress,
                                          let gbp = gbB.baseAddress else { return }
                                    for bi in 0..<bs {
                                        let dz = dzp[bi]
                                        let base = bi * hDim
                                        for j in 0..<hDim {
                                            if hp[base + j] > 0.0 {
                                                let g = dz * w2p[j]
                                                dp[base + j] = g
                                                gbp[j] += g
                                            } else {
                                                dp[base + j] = 0.0
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // gW1 = dZ1^T * X_b + weightDecay * W1.
                vDSP_mtrans(dZ1, 1, &dZ1T, 1, vDSP_Length(hDim), vDSP_Length(bs))
                vDSP_mmul(dZ1T, 1, xBatch, 1, &gW1, 1, vDSP_Length(hDim), vDSP_Length(iDim), vDSP_Length(bs))

                // Adam updates.
                for idx in 0..<(hDim * iDim) {
                    let g = gW1[idx] + weightDecay * w1[idx]
                    let m = beta1 * mW1[idx] + (1.0 - beta1) * g
                    let v = beta2 * vW1[idx] + (1.0 - beta2) * g * g
                    mW1[idx] = m
                    vW1[idx] = v
                    w1[idx] -= stepLr * m / (sqrtf(v) + adamEps)
                }
                for j in 0..<hDim {
                    let gb = gB1[j]
                    let mb = beta1 * mB1[j] + (1.0 - beta1) * gb
                    let vb = beta2 * vB1[j] + (1.0 - beta2) * gb * gb
                    mB1[j] = mb
                    vB1[j] = vb
                    b1[j] -= stepLr * mb / (sqrtf(vb) + adamEps)

                    let gw = gW2[j] + weightDecay * w2[j]
                    let mw = beta1 * mW2[j] + (1.0 - beta1) * gw
                    let vw = beta2 * vW2[j] + (1.0 - beta2) * gw * gw
                    mW2[j] = mw
                    vW2[j] = vw
                    w2[j] -= stepLr * mw / (sqrtf(vw) + adamEps)
                }
                mB2 = beta1 * mB2 + (1.0 - beta1) * gB2
                vB2 = beta2 * vB2 + (1.0 - beta2) * gB2 * gB2
                b2 -= stepLr * mB2 / (sqrtf(vB2) + adamEps)

                start += bs
            }
        }

        let trained = TinyResidualMLP(
            w1: w1,
            b1: b1,
            w2: w2,
            b2: b2,
            featureMean: mean,
            featureInvStd: invStd
        )
        return trained.hasValidShapeAndFiniteValues ? trained : fallback
    }
}

/// Locally calibrated hybrid Hammerstein (26-basis) + `TinyResidualMLP` acoustic profile
/// for a specific output/input hardware device pair.
public struct SpeakerAcousticProfile: Sendable, Equatable, Codable {
    public static let currentSchemaVersion: Int = 1
    public static let stftBins: Int = 1_025
    public static let midTaps: [Int] = [-1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 15, 19]
    public static let sideTaps: [Int] = [-1, 0, 1, 2, 3, 4, 6, 8]
    public static let nlOddTaps: [Int] = [0, 1]
    public static let nlCompTaps: [Int] = [0, 1]
    public static let basisCount: Int = 26

    public let schemaVersion: Int
    public let summary: SpeakerAcousticProfileSummary
    public let micNoisePowerBins: [Float]
    public let weightsRe: [Float]
    public let weightsIm: [Float]
    public let mlp: TinyResidualMLP

    public init(
        schemaVersion: Int = SpeakerAcousticProfile.currentSchemaVersion,
        summary: SpeakerAcousticProfileSummary,
        micNoisePowerBins: [Float],
        weightsRe: [Float],
        weightsIm: [Float],
        mlp: TinyResidualMLP
    ) {
        self.schemaVersion = schemaVersion
        self.summary = summary
        self.micNoisePowerBins = micNoisePowerBins
        self.weightsRe = weightsRe
        self.weightsIm = weightsIm
        self.mlp = mlp
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case summary
        case micNoisePowerBins
        case weightsRe
        case weightsIm
        case mlp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.currentSchemaVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion,
                in: container,
                debugDescription: "Unsupported speaker acoustic profile schema version \(version)."
            )
        }
        let summary = try container.decode(SpeakerAcousticProfileSummary.self, forKey: .summary)
        let noiseData = try container.decode(Data.self, forKey: .micNoisePowerBins)
        let reData = try container.decode(Data.self, forKey: .weightsRe)
        let imData = try container.decode(Data.self, forKey: .weightsIm)
        let mlp = try container.decode(TinyResidualMLP.self, forKey: .mlp)

        let weightCount = Self.stftBins * Self.basisCount
        let noise = try Self.decodeFloat32LE(noiseData, expectedCount: Self.stftBins, key: .micNoisePowerBins, in: container)
        let re = try Self.decodeFloat32LE(reData, expectedCount: weightCount, key: .weightsRe, in: container)
        let im = try Self.decodeFloat32LE(imData, expectedCount: weightCount, key: .weightsIm, in: container)
        guard mlp.hasValidShapeAndFiniteValues else {
            throw DecodingError.dataCorruptedError(
                forKey: .mlp,
                in: container,
                debugDescription: "Invalid or non-finite TinyResidualMLP weights."
            )
        }

        self.schemaVersion = version
        self.summary = summary
        self.micNoisePowerBins = noise
        self.weightsRe = re
        self.weightsIm = im
        self.mlp = mlp
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(summary, forKey: .summary)
        try container.encode(Self.encodeFloat32LE(micNoisePowerBins), forKey: .micNoisePowerBins)
        try container.encode(Self.encodeFloat32LE(weightsRe), forKey: .weightsRe)
        try container.encode(Self.encodeFloat32LE(weightsIm), forKey: .weightsIm)
        try container.encode(mlp, forKey: .mlp)
    }

    internal var hasValidDimensions: Bool {
        schemaVersion == Self.currentSchemaVersion
            && micNoisePowerBins.count == Self.stftBins
            && weightsRe.count == Self.stftBins * Self.basisCount
            && weightsIm.count == Self.stftBins * Self.basisCount
            && mlp.hasValidShapeAndFiniteValues
    }

    private static func encodeFloat32LE(_ values: [Float]) -> Data {
        var data = Data(count: values.count * 4)
        data.withUnsafeMutableBytes { raw in
            guard let dst = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            values.withUnsafeBufferPointer { srcB in
                guard let src = srcB.baseAddress else { return }
                for i in 0..<values.count {
                    let clean: Float = src[i].isFinite ? src[i] : 0.0
                    let bits = clean.bitPattern.littleEndian
                    let off = i * 4
                    dst[off] = UInt8(truncatingIfNeeded: bits)
                    dst[off + 1] = UInt8(truncatingIfNeeded: bits >> 8)
                    dst[off + 2] = UInt8(truncatingIfNeeded: bits >> 16)
                    dst[off + 3] = UInt8(truncatingIfNeeded: bits >> 24)
                }
            }
        }
        return data
    }

    private static func decodeFloat32LE(
        _ data: Data,
        expectedCount: Int,
        key: CodingKeys,
        in container: KeyedDecodingContainer<CodingKeys>
    ) throws -> [Float] {
        guard data.count == expectedCount * 4 else {
            throw DecodingError.dataCorruptedError(
                forKey: key,
                in: container,
                debugDescription: "Unexpected float32 blob byte length \(data.count)."
            )
        }
        var out = [Float](repeating: 0.0, count: expectedCount)
        var foundNonFinite = false
        data.withUnsafeBytes { raw in
            guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            out.withUnsafeMutableBufferPointer { dstB in
                guard let dst = dstB.baseAddress else { return }
                for i in 0..<expectedCount {
                    let off = i * 4
                    let bits = UInt32(src[off])
                        | (UInt32(src[off + 1]) << 8)
                        | (UInt32(src[off + 2]) << 16)
                        | (UInt32(src[off + 3]) << 24)
                    let val = Float(bitPattern: bits)
                    if !val.isFinite {
                        foundNonFinite = true
                        return
                    }
                    dst[i] = val
                }
            }
        }
        if foundNonFinite {
            throw DecodingError.dataCorruptedError(
                forKey: key,
                in: container,
                debugDescription: "Float32 blob contained non-finite value."
            )
        }
        return out
    }
}

/// Deterministic 18-second stereo calibration stimulus at 48 kHz combining a silence floor,
/// three multi-level decorrelated log-sine sweeps, and a dynamically modulated stereo multitone.
public enum SpeakerCalibrationStimulus: Sendable {
    public static let sampleRateHz: Int = 48_000
    public static let durationSeconds: Double = 18.0
    public static let frameCount: Int = 864_000

    /// Generates the deterministic 18-second stereo calibration stimulus and atomically writes
    /// an IEEE-754 float32 WAV file (48 kHz, 2 channels) to `outputURL`.
    public static func writeStereo48kWav(to outputURL: URL) throws {
        let (left, right) = generateStereo48k()
        try WavFloat32Writer.writeStereo(
            left: left,
            right: right,
            sampleRateHz: sampleRateHz,
            to: outputURL
        )
    }

    public static func generateStereo48k() -> (left: [Float], right: [Float]) {
        let sr = Double(sampleRateHz)
        let total = frameCount
        var left = [Float](repeating: 0.0, count: total)
        var right = [Float](repeating: 0.0, count: total)

        // 0.0 .. 2.5 s (0 ..< 120_000): exact silence.
        // 2.5 .. 10.0 s: 3 x 2.5 s exponential log-sine sweeps (55 -> 16,000 Hz, 50 ms fades, 150 ms gap).
        let slotFrames = 120_000 // 2.5 s
        let gapFrames = 7_200    // 0.15 s
        let sweepFrames = slotFrames - gapFrames // 112_800 (2.35 s)
        let fadeFrames = 2_400   // 0.05 s
        let sweepDur = Double(sweepFrames) / sr
        let fStart = 55.0
        let fEnd = 16_000.0
        let lnRatio = log(fEnd / fStart)
        let phaseScale = 2.0 * Double.pi * fStart * sweepDur / lnRatio
        let rateScale = lnRatio / sweepDur

        let sweepSpecs: [(offset: Int, dbfs: Double, gL: Double, gR: Double)] = [
            (120_000, -24.0, 0.95, 0.30),
            (240_000, -12.0, 0.30, 0.95),
            (360_000, -3.5, 0.75, -0.65),
        ]

        var sweepMono = [Float](repeating: 0.0, count: sweepFrames)
        let fadeDenom = Double(fadeFrames)
        for i in 0..<sweepFrames {
            let t = Double(i) / sr
            var env = 1.0
            if i < fadeFrames {
                env = 0.5 * (1.0 - cos(Double.pi * Double(i) / fadeDenom))
            } else if i >= sweepFrames - fadeFrames {
                let rem = sweepFrames - 1 - i
                env = 0.5 * (1.0 - cos(Double.pi * Double(rem) / fadeDenom))
            }
            let phi = phaseScale * (exp(rateScale * t) - 1.0)
            sweepMono[i] = Float(env * sin(phi))
        }

        for spec in sweepSpecs {
            let amp = pow(10.0, spec.dbfs / 20.0)
            let aL = Float(amp * spec.gL)
            let aR = Float(amp * spec.gR)
            for i in 0..<sweepFrames {
                let s = sweepMono[i]
                left[spec.offset + i] = s * aL
                right[spec.offset + i] = s * aR
            }
        }

        // 10.0 .. 18.0 s (480_000 ..< 864_000): deterministic 64-tone pink-tilted inharmonic multitone
        // modulated by fast + slow dynamic swells (-28 .. -2.5 dBFS) and smooth stereo panning.
        let mtOffset = 480_000
        let mtFrames = total - mtOffset // 384_000 (8.0 s)
        let toneCount = 64
        let mtF0 = 65.0
        let mtF1 = 14_000.0
        let mtRatio = mtF1 / mtF0
        var mtRng = XorShift64(seed: 0xC0A1_571B_2026_0064)

        var multitone = [Float](repeating: 0.0, count: mtFrames)
        var toneBuf = [Float](repeating: 0.0, count: mtFrames)
        let twoPi = 2.0 * Double.pi
        for k in 0..<toneCount {
            let frac = Double(k) / Double(toneCount - 1)
            let jitter = 1.0 + 0.011 * Double(mtRng.nextSignedFloat())
            let freq = mtF0 * pow(mtRatio, frac) * jitter
            let omega = twoPi * freq / sr
            let cStep = cos(omega)
            let sStep = sin(omega)
            let initPhase = twoPi * Double(mtRng.nextUnitFloat())
            var cr = cos(initPhase)
            var ci = sin(initPhase)
            let tiltAmp = Float(pow(mtF0 / freq, 0.35))

            toneBuf.withUnsafeMutableBufferPointer { tB in
                guard let tp = tB.baseAddress else { return }
                for n in 0..<mtFrames {
                    tp[n] = Float(ci)
                    let nextR = cr * cStep - ci * sStep
                    let nextI = cr * sStep + ci * cStep
                    cr = nextR
                    ci = nextI
                    if (n & 4_095) == 4_095 {
                        let invMag = 1.0 / sqrt(cr * cr + ci * ci)
                        cr *= invMag
                        ci *= invMag
                    }
                }
            }
            var gain = tiltAmp
            vDSP_vsma(toneBuf, 1, &gain, multitone, 1, &multitone, 1, vDSP_Length(mtFrames))
        }

        var mtPeak: Float = 0.0
        vDSP_maxmgv(multitone, 1, &mtPeak, vDSP_Length(mtFrames))
        let normScale: Double = mtPeak > 1e-8 ? (1.0 / Double(mtPeak)) : 0.0

        for n in 0..<mtFrames {
            let t = Double(n) / sr
            var fade = 1.0
            if n < fadeFrames {
                fade = 0.5 * (1.0 - cos(Double.pi * Double(n) / fadeDenom))
            } else if n >= mtFrames - fadeFrames {
                let rem = mtFrames - 1 - n
                fade = 0.5 * (1.0 - cos(Double.pi * Double(rem) / fadeDenom))
            }
            let swell = min(1.0, max(0.0,
                0.50 + 0.30 * sin(twoPi * 0.42 * t - 0.8) + 0.20 * sin(twoPi * 2.15 * t + 0.4)
            ))
            let envDb = -28.0 + swell * 25.5 // -28.0 .. -2.5 dBFS
            let env = pow(10.0, envDb / 20.0) * fade
            let pan = 0.5 * (1.0 + sin(twoPi * 0.35 * t))
            let panAngle = pan * (0.5 * Double.pi)
            let sample = Double(multitone[n]) * normScale * env
            left[mtOffset + n] = Float(sample * cos(panAngle))
            right[mtOffset + n] = Float(sample * sin(panAngle))
        }

        var peakL: Float = 0.0
        var peakR: Float = 0.0
        vDSP_maxmgv(left, 1, &peakL, vDSP_Length(total))
        vDSP_maxmgv(right, 1, &peakR, vDSP_Length(total))
        let maxPeak = max(peakL, peakR)
        if maxPeak >= 0.95 {
            var clampScale = Float(0.94 / maxPeak)
            vDSP_vsmul(left, 1, &clampScale, &left, 1, vDSP_Length(total))
            vDSP_vsmul(right, 1, &clampScale, &right, 1, vDSP_Length(total))
        }

        return (left, right)
    }
}

/// Atomic local JSON persistence for `SpeakerAcousticProfile` keyed by SHA-256 device-pair fingerprint.
public enum SpeakerAcousticProfileStore: Sendable {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    /// Returns the first 16 lowercase hex chars of `SHA256("singee-acoustic-v1|<out>|<in>")`.
    public static func devicePairFingerprint(outputUID: String, inputUID: String) -> String {
        let payload = "singee-acoustic-v1|\(outputUID)|\(inputUID)"
        let digest = SHA256.hash(data: Data(payload.utf8))
        var chars: [UInt8] = []
        chars.reserveCapacity(16)
        for byte in digest.prefix(8) {
            chars.append(hexDigits[Int(byte >> 4)])
            chars.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: chars, as: UTF8.self)
    }

    /// Returns the profile file URL inside `directoryURL` with `fingerprint` sanitized to 1..64 hex chars.
    public static func profileURL(fingerprint: String, directoryURL: URL) -> URL {
        let sanitized = sanitizeFingerprint(fingerprint)
        return directoryURL.appendingPathComponent("\(sanitized).json", isDirectory: false)
    }

    public static func save(_ profile: SpeakerAcousticProfile, directoryURL: URL) throws {
        let encoder = JSONEncoder()
        let encoded: Data
        do {
            encoded = try encoder.encode(profile)
        } catch {
            throw EchoCancellationError.ioFailure("Failed to encode speaker acoustic profile.")
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            throw EchoCancellationError.ioFailure("Failed to create speaker acoustic profile directory.")
        }

        let targetURL = profileURL(fingerprint: profile.summary.fingerprint, directoryURL: directoryURL)
        let tmpURL = directoryURL.appendingPathComponent(
            ".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        var committed = false
        defer {
            if !committed {
                try? fm.removeItem(at: tmpURL)
            }
        }

        do {
            try encoded.write(to: tmpURL, options: [])
            let handle = try FileHandle(forUpdating: tmpURL)
            do {
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(targetURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: targetURL)
            }
            committed = true
        } catch {
            throw EchoCancellationError.ioFailure("Failed to save speaker acoustic profile.")
        }
    }

    public static func load(fingerprint: String, directoryURL: URL) -> SpeakerAcousticProfile? {
        let url = profileURL(fingerprint: fingerprint, directoryURL: directoryURL)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SpeakerAcousticProfile.self, from: data)
    }

    public static func delete(fingerprint: String, directoryURL: URL) throws {
        let url = profileURL(fingerprint: fingerprint, directoryURL: directoryURL)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        do {
            try fm.removeItem(at: url)
        } catch {
            throw EchoCancellationError.ioFailure("Failed to delete speaker acoustic profile.")
        }
    }

    public static func latestProfile(directoryURL: URL) -> SpeakerAcousticProfile? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let decoder = JSONDecoder()
        let fracStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let plainStyle = Date.ISO8601FormatStyle()

        var best: (profile: SpeakerAcousticProfile, date: Date?, iso: String)?
        for url in entries where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let profile = try? decoder.decode(SpeakerAcousticProfile.self, from: data) else {
                continue
            }
            let iso = profile.summary.createdAtISO8601
            let parsed = (try? fracStyle.parse(iso)) ?? (try? plainStyle.parse(iso))
            guard let current = best else {
                best = (profile, parsed, iso)
                continue
            }
            let isNewer: Bool
            switch (parsed, current.date) {
            case let (lhs?, rhs?) where lhs != rhs:
                isNewer = lhs > rhs
            default:
                if iso != current.iso {
                    isNewer = iso > current.iso
                } else {
                    isNewer = profile.summary.fingerprint > current.profile.summary.fingerprint
                }
            }
            if isNewer {
                best = (profile, parsed, iso)
            }
        }
        return best?.profile
    }

    private static func sanitizeFingerprint(_ fingerprint: String) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(min(64, fingerprint.utf8.count))
        for byte in fingerprint.utf8 {
            if byte >= 0x30 && byte <= 0x39 {
                out.append(byte)
            } else if byte >= 0x61 && byte <= 0x66 {
                out.append(byte)
            } else if byte >= 0x41 && byte <= 0x46 {
                out.append(byte + 32)
            }
            if out.count == 64 { break }
        }
        return out.isEmpty ? "0" : String(decoding: out, as: UTF8.self)
    }
}

/// Offline trainer that fits a 26-basis Hammerstein filter, stationary mic noise floor, and
/// `TinyResidualMLP` from a single recorded calibration sweep.
public enum SpeakerAcousticProfileTrainer: Sendable {
    public static func train(
        micSamples: [Float],
        refLeft: [Float],
        refRight: [Float],
        sampleRateHz: Int = 48_000,
        fingerprint: String,
        silenceSeconds: Double = 2.5,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) throws -> SpeakerAcousticProfile {
        try Task.checkCancellation()
        guard sampleRateHz == OfflineEchoCanceller.sampleRateHz else {
            throw EchoCancellationError.invalidAudio("Calibration requires 48 kHz audio.")
        }
        let minSamples = 6 * OfflineEchoCanceller.sampleRateHz
        guard micSamples.count >= minSamples,
              refLeft.count >= minSamples,
              refLeft.count == refRight.count else {
            throw EchoCancellationError.invalidAudio("Calibration requires at least 6 seconds of matching 48 kHz audio.")
        }

        let sr = OfflineEchoCanceller.sampleRateHz
        let safeSilenceSec = silenceSeconds.isFinite ? max(0.0, silenceSeconds) : 2.5
        let silenceSamples = min(
            Int((safeSilenceSec * Double(sr)).rounded()),
            max(0, min(micSamples.count, refLeft.count) - 3 * sr)
        )

        onProgress?(0.05, "Estimating calibration delay")
        let delay: OfflineEchoCanceller.DelayAndDriftEstimate
        let lag0Full: Double
        if silenceSamples > 0 {
            let micSlice = Array(micSamples[silenceSamples...])
            let refLSlice = Array(refLeft[silenceSamples...])
            let refRSlice = Array(refRight[silenceSamples...])
            let sliceDelay = try OfflineEchoCanceller.estimateDelayAndDrift(
                vocal: micSlice,
                bgmL: refLSlice,
                bgmR: refRSlice,
                options: EchoCancellationOptions()
            )
            lag0Full = sliceDelay.lag0Exact - sliceDelay.driftSlope * Double(silenceSamples)
            delay = OfflineEchoCanceller.DelayAndDriftEstimate(
                detected: sliceDelay.detected,
                lagSamples48: Int(lag0Full.rounded()),
                lag0Exact: lag0Full,
                driftSlope: sliceDelay.driftSlope,
                peakZScore: sliceDelay.peakZScore
            )
        } else {
            delay = try OfflineEchoCanceller.estimateDelayAndDrift(
                vocal: micSamples,
                bgmL: refLeft,
                bgmR: refRight,
                options: EchoCancellationOptions()
            )
            lag0Full = delay.lag0Exact
        }

        guard delay.detected else {
            throw EchoCancellationError.invalidAudio("No speaker calibration bleed detected in microphone recording.")
        }

        try Task.checkCancellation()
        onProgress?(0.14, "Aligning calibration reference")
        let totalCount = micSamples.count
        let alignedL = OfflineEchoCanceller.alignReference(
            src: refLeft,
            count: totalCount,
            lag0: lag0Full,
            driftSlope: delay.driftSlope
        )
        let alignedR = OfflineEchoCanceller.alignReference(
            src: refRight,
            count: totalCount,
            lag0: lag0Full,
            driftSlope: delay.driftSlope
        )

        var xM = [Float](repeating: 0.0, count: totalCount)
        var xS = [Float](repeating: 0.0, count: totalCount)
        alignedL.withUnsafeBufferPointer { lB in
            alignedR.withUnsafeBufferPointer { rB in
                xM.withUnsafeMutableBufferPointer { mB in
                    xS.withUnsafeMutableBufferPointer { sB in
                        guard let lp = lB.baseAddress, let rp = rB.baseAddress,
                              let mp = mB.baseAddress, let sp = sB.baseAddress else { return }
                        for n in 0..<totalCount {
                            let l = lp[n]
                            let r = rp[n]
                            mp[n] = 0.5 * (l + r)
                            sp[n] = 0.5 * (l - r)
                        }
                    }
                }
            }
        }
        let (nlOdd, nlComp) = OfflineEchoCanceller.buildHammersteinChannels(xM: xM, xS: xS)

        // Compute stationary mic noise floor in dBFS from median block RMS in the silence window.
        let micNoiseFloorDbfs = estimateSilenceFloorDbfs(micSamples: micSamples, silenceSamples: silenceSamples, sampleRateHz: sr)

        try Task.checkCancellation()
        onProgress?(0.22, "Computing calibration STFTs")
        let nFft = OfflineEchoCanceller.stftN
        let hop = OfflineEchoCanceller.stftHop
        let numBins = OfflineEchoCanceller.stftBins
        let pad = OfflineEchoCanceller.stftPad
        let numFrames = (pad + totalCount - 1) / hop + 1
        let totalTF = numBins * numFrames
        let winParams = OfflineEchoCanceller.makeSTFTWindowParams()

        guard let setup = vDSP_create_fftsetup(OfflineEchoCanceller.stftLog2N, FFTRadix(kFFTRadix2)) else {
            throw EchoCancellationError.ioFailure("Failed to create 2048-point FFT setup for calibration.")
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var yRe = [Float](repeating: 0.0, count: totalTF)
        var yIm = [Float](repeating: 0.0, count: totalTF)
        var xmRe = [Float](repeating: 0.0, count: totalTF)
        var xmIm = [Float](repeating: 0.0, count: totalTF)
        var xsRe = [Float](repeating: 0.0, count: totalTF)
        var xsIm = [Float](repeating: 0.0, count: totalTF)
        var noRe = [Float](repeating: 0.0, count: totalTF)
        var noIm = [Float](repeating: 0.0, count: totalTF)
        var ncRe = [Float](repeating: 0.0, count: totalTF)
        var ncIm = [Float](repeating: 0.0, count: totalTF)

        OfflineEchoCanceller.forwardSTFTBinMajor(signal: micSamples, window: winParams.window, setup: setup, numFrames: numFrames, fwdScale: winParams.fwdScale, outRe: &yRe, outIm: &yIm)
        OfflineEchoCanceller.forwardSTFTBinMajor(signal: xM, window: winParams.window, setup: setup, numFrames: numFrames, fwdScale: winParams.fwdScale, outRe: &xmRe, outIm: &xmIm)
        OfflineEchoCanceller.forwardSTFTBinMajor(signal: xS, window: winParams.window, setup: setup, numFrames: numFrames, fwdScale: winParams.fwdScale, outRe: &xsRe, outIm: &xsIm)
        OfflineEchoCanceller.forwardSTFTBinMajor(signal: nlOdd, window: winParams.window, setup: setup, numFrames: numFrames, fwdScale: winParams.fwdScale, outRe: &noRe, outIm: &noIm)
        OfflineEchoCanceller.forwardSTFTBinMajor(signal: nlComp, window: winParams.window, setup: setup, numFrames: numFrames, fwdScale: winParams.fwdScale, outRe: &ncRe, outIm: &ncIm)

        // Per-bin mic noise floor (35th percentile inside silence segment; clamped >= 1e-18).
        let silenceEndLimit = silenceSamples + min(0, delay.lagSamples48)
        let firstFullFrame = (pad + hop - 1) / hop
        let lastSilenceFrame = min(numFrames - 1, (silenceEndLimit + pad - nFft) / hop)
        var silenceFrameIndices: [Int] = []
        if lastSilenceFrame >= firstFullFrame {
            silenceFrameIndices = Array(firstFullFrame...lastSilenceFrame)
        } else {
            let fallbackEnd = max(0, min(numFrames - 1, (silenceSamples + pad) / hop))
            silenceFrameIndices = Array(0...fallbackEnd)
        }
        var micNoisePowerBins = [Float](repeating: 1e-18, count: numBins)
        var binScratch = [Double](repeating: 0.0, count: max(1, silenceFrameIndices.count))
        yRe.withUnsafeBufferPointer { yrB in
            yIm.withUnsafeBufferPointer { yiB in
                guard let yr = yrB.baseAddress, let yi = yiB.baseAddress else { return }
                for f in 0..<numBins {
                    let off = f * numFrames
                    for (i, t) in silenceFrameIndices.enumerated() {
                        let a = Double(yr[off + t])
                        let b = (f == 0 || f == numBins - 1) ? 0.0 : Double(yi[off + t])
                        binScratch[i] = a * a + b * b
                    }
                    binScratch.sort()
                    let p35 = OfflineEchoCanceller.percentileSorted(binScratch, 0.35)
                    micNoisePowerBins[f] = Float(max(1e-18, p35.isFinite ? p35 : 1e-18))
                }
            }
        }

        // Frame energies & active calibration frames after the silence window.
        let (eMicFrame, eRefFrame) = OfflineEchoCanceller.computeFrameEnergies(
            yRe: yRe, yIm: yIm,
            xmRe: xmRe, xmIm: xmIm,
            xsRe: xsRe, xsIm: xsIm,
            numBins: numBins, numFrames: numFrames
        )
        let activeStartFrame = max(0, (silenceSamples + pad) / hop)
        let positiveRefs = eRefFrame[activeStartFrame..<numFrames].filter { $0 > 1e-12 }.sorted()
        guard !positiveRefs.isEmpty else {
            throw EchoCancellationError.invalidAudio("Calibration reference contains no active signal after silence.")
        }
        let medRef = positiveRefs[positiveRefs.count / 2]
        let activeThreshold = max(1e-11, 0.005 * medRef)

        var activeIndices: [Int] = []
        var solveIndices: [Int] = []
        activeIndices.reserveCapacity(numFrames - activeStartFrame)
        solveIndices.reserveCapacity(numFrames - activeStartFrame)
        var swInit = [Float](repeating: 0.0, count: numFrames)
        let tailHoldFrames = (SpeakerAcousticProfile.midTaps.max() ?? 19) + 1
        var holdRemaining = 0
        for t in activeStartFrame..<numFrames {
            if eRefFrame[t] > activeThreshold {
                activeIndices.append(t)
                solveIndices.append(t)
                swInit[t] = 1.0
                holdRemaining = tailHoldFrames
            } else if holdRemaining > 0 {
                // Keep post-sweep RIR ring-down frames weighted across all IRLS iterations
                // so late Hammerstein taps remain well-conditioned.
                solveIndices.append(t)
                swInit[t] = 1.0
                holdRemaining -= 1
            }
        }
        guard activeIndices.count >= 8 else {
            throw EchoCancellationError.invalidAudio("Calibration reference has too few active frames.")
        }

        try Task.checkCancellation()
        onProgress?(0.32, "Fitting 26-basis Hammerstein model")
        let solved = OfflineEchoCanceller.solveHammersteinIRLS(
            yRe: yRe, yIm: yIm,
            xmRe: xmRe, xmIm: xmIm,
            xsRe: xsRe, xsIm: xsIm,
            noRe: noRe, noIm: noIm,
            ncRe: ncRe, ncIm: ncIm,
            omRe: nil, omIm: nil,
            osRe: nil, osIm: nil,
            numFrames: numFrames,
            activeIndices: solveIndices,
            alphaIndices: activeIndices,
            swInit: swInit,
            iterations: 2,
            robustMode: .calibrationMild,
            priorProfile: nil,
            priorSubLagSamples: 0.0,
            priorGainScale: 1.0,
            storeWeights: true,
            storeResidualComplex: false
        )

        var sumMic = 0.0
        var sumErr = 0.0
        for t in activeIndices {
            sumMic += eMicFrame[t]
            sumErr += solved.eErrFrame[t]
        }
        let erleLinearNonlinearDb = sumMic > 1e-15
            ? max(-30.0, 10.0 * log10((sumMic + 1e-15) / (sumErr + 1e-15)))
            : 0.0

        try Task.checkCancellation()
        onProgress?(0.74, "Training residual mask MLP")
        let mlp = TinyResidualMLP.trainOnResiduals(
            initial: nil,
            epochs: 90,
            pErr: solved.pErr,
            pYhat: solved.pYhat,
            pRev: solved.pRev,
            pOrig: nil,
            micNoisePowerBins: micNoisePowerBins,
            eRefFrame: eRefFrame,
            trainFrameIndices: activeIndices,
            numBins: numBins,
            numFrames: numFrames
        )

        try Task.checkCancellation()
        onProgress?(0.90, "Evaluating total ERLE")
        var emptyRe: [Float] = []
        var emptyIm: [Float] = []
        let eFinalFrame = OfflineEchoCanceller.applyResidualPostFilter(
            pErr: solved.pErr,
            pYhat: solved.pYhat,
            pRev: solved.pRev,
            pOrig: nil,
            alphaRaw: solved.alphaRaw,
            micNoisePowerBins: micNoisePowerBins,
            eRefFrame: eRefFrame,
            mlp: mlp,
            vocalCount: totalCount,
            numBins: numBins,
            numFrames: numFrames,
            eRe: &emptyRe,
            eIm: &emptyIm,
            applyToComplex: false
        )

        var sumFinal = 0.0
        for t in activeIndices {
            sumFinal += eFinalFrame[t]
        }
        let erleTotalDb = sumMic > 1e-15
            ? max(-30.0, 10.0 * log10((sumMic + 1e-15) / (sumFinal + 1e-15)))
            : 0.0

        let createdAt = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(Date.now)
        let summary = SpeakerAcousticProfileSummary(
            fingerprint: fingerprint,
            createdAtISO8601: createdAt,
            nominalDelayMs: Double(delay.lagSamples48) * 1000.0 / Double(sr),
            nominalLagSamples48: delay.lagSamples48,
            measuredDriftPpm: delay.driftSlope * 1e6,
            micNoiseFloorDbfs: micNoiseFloorDbfs.isFinite ? micNoiseFloorDbfs : -120.0,
            erleLinearNonlinearDb: erleLinearNonlinearDb.isFinite ? erleLinearNonlinearDb : 0.0,
            erleTotalDb: erleTotalDb.isFinite ? erleTotalDb : 0.0
        )

        // Zero out unexcited calibration bins (e.g. < 55 Hz or > 16 kHz, where only sidelobe
        // leakage and mic noise are present) so the saved MAP prior never stores noise weights.
        let kTotal = SpeakerAcousticProfile.basisCount
        let linearCount = SpeakerAcousticProfile.midTaps.count + SpeakerAcousticProfile.sideTaps.count
        var weightsRe = solved.weightsRe
        var weightsIm = solved.weightsIm
        let activeCountD = Double(activeIndices.count)
        let fMinCal = Int((55.0 * Double(nFft) / Double(sr)).rounded(.down))
        let fMaxCal = Int((16_000.0 * Double(nFft) / Double(sr)).rounded(.up))
        xmRe.withUnsafeBufferPointer { mrB in
            xmIm.withUnsafeBufferPointer { miB in
                xsRe.withUnsafeBufferPointer { srB in
                    xsIm.withUnsafeBufferPointer { siB in
                        noRe.withUnsafeBufferPointer { norB in
                            noIm.withUnsafeBufferPointer { noiB in
                                ncRe.withUnsafeBufferPointer { ncrB in
                                    ncIm.withUnsafeBufferPointer { nciB in
                                        guard let mr = mrB.baseAddress, let mi = miB.baseAddress,
                                              let srp = srB.baseAddress, let sip = siB.baseAddress,
                                              let nor = norB.baseAddress, let noi = noiB.baseAddress,
                                              let ncr = ncrB.baseAddress, let nci = nciB.baseAddress else { return }
                                        for f in 0..<numBins {
                                            let wOff = f * kTotal
                                            if f < fMinCal || f > fMaxCal {
                                                for j in 0..<kTotal { weightsRe[wOff + j] = 0.0; weightsIm[wOff + j] = 0.0 }
                                                continue
                                            }
                                            let off = f * numFrames
                                            let isReal = (f == 0 || f == numBins - 1)
                                            var linRefE = 0.0
                                            var nlRefE = 0.0
                                            for t in activeIndices {
                                                let idx = off + t
                                                let a = Double(mr[idx]), b = isReal ? 0.0 : Double(mi[idx])
                                                let c = Double(srp[idx]), d = isReal ? 0.0 : Double(sip[idx])
                                                linRefE += a * a + b * b + c * c + d * d
                                                let e = Double(nor[idx]), g = isReal ? 0.0 : Double(noi[idx])
                                                let p = Double(ncr[idx]), q = isReal ? 0.0 : Double(nci[idx])
                                                nlRefE += e * e + g * g + p * p + q * q
                                            }
                                            let noiseFloorSum = max(1e-10, Double(micNoisePowerBins[f]) * activeCountD)
                                            if linRefE < 10.0 * noiseFloorSum {
                                                for j in 0..<kTotal { weightsRe[wOff + j] = 0.0; weightsIm[wOff + j] = 0.0 }
                                            } else if nlRefE < 10.0 * noiseFloorSum {
                                                for j in linearCount..<kTotal { weightsRe[wOff + j] = 0.0; weightsIm[wOff + j] = 0.0 }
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

        onProgress?(1.0, "Calibration complete")
        return SpeakerAcousticProfile(
            schemaVersion: SpeakerAcousticProfile.currentSchemaVersion,
            summary: summary,
            micNoisePowerBins: micNoisePowerBins,
            weightsRe: weightsRe,
            weightsIm: weightsIm,
            mlp: mlp
        )
    }

    private static func estimateSilenceFloorDbfs(
        micSamples: [Float],
        silenceSamples: Int,
        sampleRateHz: Int
    ) -> Double {
        let start = min(silenceSamples, Int(0.2 * Double(sampleRateHz)))
        let rawEnd = max(Int(0.5 * Double(sampleRateHz)), silenceSamples - Int(0.1 * Double(sampleRateHz)))
        let end = min(silenceSamples, rawEnd)
        guard end > start else {
            let fallbackEnd = max(1, min(micSamples.count, silenceSamples))
            let rms = OfflineEchoCanceller.windowRMS(micSamples, start: 0, count: fallbackEnd)
            return 20.0 * log10(max(rms, 1e-10))
        }
        let blockLen = 960 // 20 ms
        let span = end - start
        if span < blockLen * 3 {
            let rms = OfflineEchoCanceller.windowRMS(micSamples, start: start, count: span)
            return 20.0 * log10(max(rms, 1e-10))
        }
        let blockCount = span / blockLen
        var rmsBlocks = [Double](repeating: 0.0, count: blockCount)
        for b in 0..<blockCount {
            rmsBlocks[b] = OfflineEchoCanceller.windowRMS(micSamples, start: start + b * blockLen, count: blockLen)
        }
        rmsBlocks.sort()
        let medRms = OfflineEchoCanceller.percentileSorted(rmsBlocks, 0.5)
        return 20.0 * log10(max(medRms, 1e-10))
    }
}

/// Deterministic fast xorshift64* PRNG for stimulus generation and `TinyResidualMLP` training.
internal struct XorShift64: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    @inline(__always)
    mutating func nextUInt64() -> UInt64 {
        var x = state
        x ^= x >> 12
        x ^= x << 25
        x ^= x >> 27
        state = x
        return x &* 0x2545_F491_4F6C_DD1D
    }

    /// Uniform in `[0, 1)`.
    @inline(__always)
    mutating func nextUnitFloat() -> Float {
        Float(Double(nextUInt64() >> 11) / Double(1 << 53))
    }

    /// Uniform in `[-1, 1)`.
    @inline(__always)
    mutating func nextSignedFloat() -> Float {
        2.0 * nextUnitFloat() - 1.0
    }
}
