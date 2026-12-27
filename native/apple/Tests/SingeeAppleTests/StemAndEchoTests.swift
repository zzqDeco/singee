// SPDX-License-Identifier: Apache-2.0

import Accelerate
import CryptoKit
import Foundation
@testable import SingeeAppleML
@testable import SingeeAssets
import XCTest

#if canImport(CoreAI)
import CoreAI
#endif

#if os(macOS)
@testable import SingeeAudioMac
#endif

private struct DeterministicRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextUnitFloat() -> Float {
        // Uniform in [-1, 1]
        let u = Double(nextUInt64() >> 11) / Double(1 << 53)
        return Float(2.0 * u - 1.0)
    }
}

final class StemAndEchoTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("singee-p15-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testMDXSTFTRoundTripAndDirectDFTParity() throws {
        // Part 1: Direct slow DFT parity (sign of imaginary part + exact 1.0 scaling + reflect padding + DC/Nyquist).
        let nFft = 256
        let hop = 64
        let dimF = nFft / 2 + 1 // Include Nyquist bin 128
        let dimT = 4
        let frameCount = hop * (dimT - 1) // 192
        let pad = nFft / 2 // 128

        var rng = DeterministicRNG(seed: 0x1234_5678_9ABC_DEF0)
        var left = [Float](repeating: 0, count: frameCount)
        var right = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            left[i] = 0.25 + 0.5 * rng.nextUnitFloat()
            right[i] = -0.15 + 0.5 * rng.nextUnitFloat()
        }

        let smallStft = try MDXSTFTProcessor(nFft: nFft, hopLength: hop, dimF: dimF)
        var spec: [Float] = []
        smallStft.forward(left: left, right: right, frameCount: frameCount, dimT: dimT, into: &spec)

        var window = [Double](repeating: 0, count: nFft)
        for i in 0..<nFft {
            window[i] = 0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / Double(nFft)))
        }

        func reflect(_ src: [Float], _ idx: Int) -> Double {
            if idx < 0 { return Double(src[-idx]) }
            if idx >= src.count { return Double(src[2 * (src.count - 1) - idx]) }
            return Double(src[idx])
        }

        let strideC = dimF * dimT
        var maxErr: Double = 0
        for (ch, src) in [left, right].enumerated() {
            for t in 0..<dimT {
                let start = t * hop - pad
                for k in 0..<dimF {
                    var refRe: Double = 0
                    var refIm: Double = 0
                    let freq = -2.0 * Double.pi * Double(k) / Double(nFft)
                    for n in 0..<nFft {
                        let sample = reflect(src, start + n) * window[n]
                        let angle = freq * Double(n)
                        refRe += sample * cos(angle)
                        refIm += sample * sin(angle)
                    }
                    let gotRe = Double(spec[(ch * 2) * strideC + k * dimT + t])
                    let gotIm = Double(spec[(ch * 2 + 1) * strideC + k * dimT + t])
                    maxErr = max(maxErr, abs(gotRe - refRe), abs(gotIm - refIm))
                }
            }
        }
        XCTAssertLessThan(maxErr, 1e-4, "vDSP_DFT_zrop must match direct e^{-j 2 pi k n / N} DFT with 1.0 scaling")

        let (recSmallL, recSmallR) = smallStft.inverse(spec: spec, dimT: dimT, frameCount: frameCount)
        var smallSqErr: Double = 0
        for i in 0..<frameCount {
            let dl = Double(recSmallL[i] - left[i])
            let dr = Double(recSmallR[i] - right[i])
            smallSqErr += dl * dl + dr * dr
        }
        XCTAssertLessThan(sqrt(smallSqErr / Double(frameCount * 2)), 1e-5)

        // Part 2: Non-power-of-two MDX-Net size nFft = 6144 = 3 * 2048, dimF = 3072, dimT = 16, hop = 1024.
        let mdxN = 6144
        let mdxHop = 1024
        let mdxDimF = 3072
        let mdxDimT = 16
        let mdxFrames = mdxHop * (mdxDimT - 1) // 15,360

        var mdxL = [Float](repeating: 0, count: mdxFrames)
        var mdxR = [Float](repeating: 0, count: mdxFrames)
        for i in 0..<mdxFrames {
            let t = Double(i) / 44_100.0
            mdxL[i] = Float(0.4 * sin(2.0 * .pi * 220.0 * t) + 0.25 * cos(2.0 * .pi * 1_760.0 * t) + 0.1 * sin(2.0 * .pi * 6_500.0 * t))
            mdxR[i] = Float(0.3 * cos(2.0 * .pi * 330.0 * t) - 0.2 * sin(2.0 * .pi * 2_400.0 * t) + 0.15 * cos(2.0 * .pi * 9_000.0 * t))
        }

        let mdxStft = try MDXSTFTProcessor(nFft: mdxN, hopLength: mdxHop, dimF: mdxDimF)
        var mdxSpec: [Float] = []
        mdxStft.forward(left: mdxL, right: mdxR, frameCount: mdxFrames, dimT: mdxDimT, into: &mdxSpec)
        let (recL, recR) = mdxStft.inverse(spec: mdxSpec, dimT: mdxDimT, frameCount: mdxFrames)

        var sqErr: Double = 0
        for i in 0..<mdxFrames {
            let dl = Double(recL[i] - mdxL[i])
            let dr = Double(recR[i] - mdxR[i])
            sqErr += dl * dl + dr * dr
        }
        let rmsErr = sqrt(sqErr / Double(mdxFrames * 2))
        XCTAssertLessThan(rmsErr, 1e-4, "6144-point MDX STFT/iSTFT round-trip RMS error was \(rmsErr)")
    }

    func testClampPredictedInstrumentalSpectrumEliminatesSilentAndUltrasonicBiasHissPreservingInBand() throws {
        // Part 1: Digital silence input must clamp constant model bias output to exact 0.0.
        let silentDimF = 16
        let silentDimT = 8
        let silentCount = 4 * silentDimF * silentDimT
        let silentInput = [Float](repeating: 0.0, count: silentCount)
        var silentOutput = [Float](repeating: 0.05, count: silentCount)
        CoreAIStemSeparator.clampPredictedInstrumentalSpectrum(
            inputSpec: silentInput,
            outputSpec: &silentOutput,
            dimF: silentDimF,
            dimT: silentDimT,
            compensate: 1.022
        )
        for (idx, value) in silentOutput.enumerated() {
            XCTAssertEqual(value, 0.0, "Expected exact 0.0 at index \(idx) for silent input, got \(value)")
        }

        // Part 2: In-band stereo instrumental tones + ultrasonic bias hiss injection.
        let nFft = 1_024
        let hop = 256
        let dimF = 512
        let dimT = 32
        let frameCount = hop * (dimT - 1) // 7,936
        let sr = 44_100.0
        let compensate: Float = 1.022
        let fadeFrames = 1_024

        var left = [Float](repeating: 0, count: frameCount)
        var right = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            let env: Double
            if i < fadeFrames {
                env = 0.5 * (1.0 - cos(Double.pi * Double(i) / Double(fadeFrames)))
            } else if i >= frameCount - fadeFrames {
                env = 0.5 * (1.0 - cos(Double.pi * Double(frameCount - 1 - i) / Double(fadeFrames)))
            } else {
                env = 1.0
            }
            let t = Double(i) / sr
            left[i] = Float(env * (0.25 * sin(2.0 * .pi * 440.0 * t) + 0.25 * sin(2.0 * .pi * 2_200.0 * t)))
            right[i] = Float(env * (0.25 * cos(2.0 * .pi * 440.0 * t) - 0.25 * cos(2.0 * .pi * 2_200.0 * t)))
        }

        let stft = try MDXSTFTProcessor(nFft: nFft, hopLength: hop, dimF: dimF)
        var inputSpec: [Float] = []
        stft.forward(left: left, right: right, frameCount: frameCount, dimT: dimT, into: &inputSpec)

        let strideC = dimF * dimT
        var outputSpec = inputSpec.map { $0 / compensate }
        for ch in 0..<2 {
            let reBase = (ch * 2) * strideC
            let imBase = reBase + strideC
            for f in 250..<dimF {
                let rowOff = f * dimT
                for t in 0..<dimT {
                    outputSpec[reBase + rowOff + t] += 0.2
                    outputSpec[imBase + rowOff + t] -= 0.2
                }
            }
        }

        CoreAIStemSeparator.clampPredictedInstrumentalSpectrum(
            inputSpec: inputSpec,
            outputSpec: &outputSpec,
            dimF: dimF,
            dimT: dimT,
            compensate: compensate
        )

        var maxHfMag: Float = 0.0
        for ch in 0..<2 {
            let reBase = (ch * 2) * strideC
            let imBase = reBase + strideC
            for f in 260..<dimF {
                let rowOff = f * dimT
                for t in 0..<dimT {
                    let re = outputSpec[reBase + rowOff + t]
                    let im = outputSpec[imBase + rowOff + t]
                    XCTAssertTrue(re.isFinite && im.isFinite, "Non-finite clamped bin at ch=\(ch) f=\(f) t=\(t)")
                    let mag = hypotf(re, im)
                    if mag > maxHfMag {
                        maxHfMag = mag
                    }
                }
            }
        }
        XCTAssertLessThan(maxHfMag, 1e-5, "Ultrasonic bias hiss above 11.2 kHz was not suppressed: maxMag=\(maxHfMag)")

        let (recL, recR) = stft.inverse(spec: outputSpec, dimT: dimT, frameCount: frameCount)
        let cropStart = fadeFrames
        let cropEnd = frameCount - fadeFrames
        var sqErr: Double = 0.0
        for i in cropStart..<cropEnd {
            let dl = Double(recL[i] * compensate - left[i])
            let dr = Double(recR[i] * compensate - right[i])
            sqErr += dl * dl + dr * dr
        }
        let rmsErr = sqrt(sqErr / Double((cropEnd - cropStart) * 2))
        XCTAssertLessThan(rmsErr, 1e-4, "Interior stereo RMS error after spectrum clamping was \(rmsErr)")
    }

    func testAudioResamplerZeroShift48k44k48k() throws {
        let totalFrames = 48_000
        let center = 24_000
        let halfWidth = 240
        var input = [Float](repeating: 0, count: totalFrames)
        for i in -halfWidth...halfWidth {
            let w = 0.5 * (1.0 + cos(Double.pi * Double(i) / Double(halfWidth)))
            let carrier = cos(2.0 * Double.pi * 1_000.0 * Double(i) / 48_000.0)
            input[center + i] = Float(0.8 * w * carrier)
        }

        let mid = try OfflineAudioIO.resampleMono(input, fromRate: 48_000, toRate: 44_100)
        XCTAssertEqual(mid.count, 44_100)

        let roundTrip = try OfflineAudioIO.resampleMono(
            mid,
            fromRate: 44_100,
            toRate: 48_000,
            targetFrames: totalFrames
        )
        XCTAssertEqual(roundTrip.count, totalFrames)

        // Cross-correlate around lag 0 to measure exact round-trip sample shift.
        var bestLag = 0
        var bestCorr = -Double.infinity
        for lag in -200...200 {
            var corr = 0.0
            for i in (center - 500)...(center + 500) {
                corr += Double(input[i]) * Double(roundTrip[i + lag])
            }
            if corr > bestCorr {
                bestCorr = corr
                bestLag = lag
            }
        }
        XCTAssertLessThanOrEqual(abs(bestLag), 2, "48k -> 44.1k -> 48k shifted by \(bestLag) samples")
        XCTAssertGreaterThan(bestCorr, 0.5, "Round-trip signal energy should be preserved")
    }

    func testWavFloat32WriterRoundTrip() throws {
        let dir = try makeTempDir("wav")
        defer { try? FileManager.default.removeItem(at: dir) }

        func readU16LE(_ data: Data, _ offset: Int) -> UInt16 {
            UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }
        func readU32LE(_ data: Data, _ offset: Int) -> UInt32 {
            UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }

        // Mono round-trip (also verifies non-finite sanitization).
        let monoURL = dir.appendingPathComponent("mono.wav")
        let monoIn: [Float] = [0.25, -0.5, .nan, .infinity, -.infinity, 0.75]
        try WavFloat32Writer.writeMono(monoIn, sampleRateHz: 48_000, to: monoURL)
        let monoBytes = try Data(contentsOf: monoURL)
        XCTAssertEqual(monoBytes.count, 44 + monoIn.count * 4)
        XCTAssertEqual(String(data: monoBytes.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(readU32LE(monoBytes, 4), UInt32(36 + monoIn.count * 4))
        XCTAssertEqual(String(data: monoBytes.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: monoBytes.subdata(in: 12..<16), encoding: .ascii), "fmt ")
        XCTAssertEqual(readU32LE(monoBytes, 16), 16)
        XCTAssertEqual(readU16LE(monoBytes, 20), 3) // WAVE_FORMAT_IEEE_FLOAT
        XCTAssertEqual(readU16LE(monoBytes, 22), 1)
        XCTAssertEqual(readU32LE(monoBytes, 24), 48_000)
        XCTAssertEqual(readU32LE(monoBytes, 28), 48_000 * 4)
        XCTAssertEqual(readU16LE(monoBytes, 32), 4)
        XCTAssertEqual(readU16LE(monoBytes, 34), 32)
        XCTAssertEqual(String(data: monoBytes.subdata(in: 36..<40), encoding: .ascii), "data")
        XCTAssertEqual(readU32LE(monoBytes, 40), UInt32(monoIn.count * 4))

        let monoLoaded = try OfflineAudioIO.readMonoNative(from: monoURL)
        XCTAssertEqual(monoLoaded.sourceSampleRateHz, 48_000, accuracy: 1e-6)
        XCTAssertEqual(monoLoaded.samples, [0.25, -0.5, 0.0, 0.0, 0.0, 0.75])

        // Stereo round-trip.
        let stereoURL = dir.appendingPathComponent("stereo.wav")
        let leftIn: [Float] = [0.1, -0.2, 0.3, -0.4]
        let rightIn: [Float] = [-0.15, 0.25, -0.35, 0.45]
        try WavFloat32Writer.writeStereo(left: leftIn, right: rightIn, sampleRateHz: 48_000, to: stereoURL)
        let stereoBytes = try Data(contentsOf: stereoURL)
        XCTAssertEqual(stereoBytes.count, 44 + leftIn.count * 8)
        XCTAssertEqual(readU16LE(stereoBytes, 20), 3)
        XCTAssertEqual(readU16LE(stereoBytes, 22), 2)
        XCTAssertEqual(readU32LE(stereoBytes, 24), 48_000)
        XCTAssertEqual(readU16LE(stereoBytes, 32), 8)
        XCTAssertEqual(readU32LE(stereoBytes, 40), UInt32(leftIn.count * 8))

        let stereoLoaded = try OfflineAudioIO.readStereoNative(from: stereoURL)
        XCTAssertEqual(stereoLoaded.left, leftIn)
        XCTAssertEqual(stereoLoaded.right, rightIn)
    }

    func testOfflineEchoCancellerSyntheticRIRAndNoBleed() async throws {
        let dir = try makeTempDir("aec")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sr = 48_000
        let totalFrames = 6 * sr // 288,000 frames (6.0 s)
        let delaySamples = 2_016 // +42.0 ms
        let rirLen = 2_880       // 60.0 ms

        var rng = DeterministicRNG(seed: 0xCAFE_BABE_1337_0001)
        // Generate lightly colored stereo music-like noise (one-pole low-pass for realistic tilt).
        var bgmL = [Float](repeating: 0, count: totalFrames)
        var bgmR = [Float](repeating: 0, count: totalFrames)
        var lpL: Float = 0
        var lpR: Float = 0
        for i in 0..<totalFrames {
            let wL = rng.nextUnitFloat()
            let wR = rng.nextUnitFloat()
            lpL = 0.65 * lpL + 0.35 * wL
            lpR = 0.65 * lpR + 0.35 * wR
            bgmL[i] = lpL * 0.5
            bgmR[i] = lpR * 0.5
        }

        // Asymmetric dense decaying 60 ms (2,880-tap) stereo RIR with negative direct-path polarity.
        var hL = [Float](repeating: 0, count: rirLen)
        var hR = [Float](repeating: 0, count: rirLen)
        hL[0] = -0.35
        hR[0] = -0.22
        for k in 1..<rirLen {
            let envL = exp(-Double(k) / 420.0)
            let envR = exp(-Double(k) / 510.0)
            hL[k] = Float(-0.025 * envL * Double(rng.nextUnitFloat()))
            hR[k] = Float(-0.022 * envR * Double(rng.nextUnitFloat()))
        }

        // Clean mono singing burst at t = 2.5..4.5 s (120,000..216,000).
        let singStart = 120_000
        let singEnd = 216_000
        var cleanVocal = [Float](repeating: 0, count: totalFrames)
        for i in singStart..<singEnd {
            let pos = i - singStart
            let len = singEnd - singStart
            let ramp = min(1.0, Double(min(pos, len - 1 - pos)) / 2_400.0)
            let t = Double(i) / Double(sr)
            cleanVocal[i] = Float(ramp * (0.28 * sin(2.0 * .pi * 440.0 * t) + 0.14 * sin(2.0 * .pi * 880.0 * t)))
        }

        // Convolve stereo BGM with the dense 60 ms RIR and delay by +42 ms (2,016 samples).
        let padFront = rirLen - 1
        var paddedL = [Float](repeating: 0, count: padFront + totalFrames)
        var paddedR = [Float](repeating: 0, count: padFront + totalFrames)
        paddedL.replaceSubrange(padFront..<(padFront + totalFrames), with: bgmL)
        paddedR.replaceSubrange(padFront..<(padFront + totalFrames), with: bgmR)

        let hLRev = Array(hL.reversed())
        let hRRev = Array(hR.reversed())
        var convL = [Float](repeating: 0, count: totalFrames)
        var convR = [Float](repeating: 0, count: totalFrames)
        vDSP_conv(paddedL, 1, hLRev, 1, &convL, 1, vDSP_Length(totalFrames), vDSP_Length(rirLen))
        vDSP_conv(paddedR, 1, hRRev, 1, &convR, 1, vDSP_Length(totalFrames), vDSP_Length(rirLen))

        var echo = [Float](repeating: 0, count: totalFrames)
        for i in delaySamples..<totalFrames {
            echo[i] = convL[i - delaySamples] + convR[i - delaySamples]
        }

        var mic = [Float](repeating: 0, count: totalFrames)
        for i in 0..<totalFrames {
            mic[i] = cleanVocal[i] + echo[i]
        }

        let vocalURL = dir.appendingPathComponent("vocal_raw.wav")
        let bgmURL = dir.appendingPathComponent("bgm_raw.wav")
        let outURL = dir.appendingPathComponent("vocal_clean.wav")
        try WavFloat32Writer.writeMono(mic, sampleRateHz: sr, to: vocalURL)
        try WavFloat32Writer.writeStereo(left: bgmL, right: bgmR, sampleRateHz: sr, to: bgmURL)

        let canceller = OfflineEchoCanceller()
        let result = try await canceller.cancelEcho(vocalURL: vocalURL, bgmURL: bgmURL, outputURL: outURL)

        XCTAssertTrue(result.detectedBleed, "Expected bleed detection, peakZ=\(result.peakZScore)")
        XCTAssertEqual(result.estimatedDelayMs, 42.0, accuracy: 1.0)
        XCTAssertGreaterThanOrEqual(result.erleDb, 10.0, "ERLE was \(result.erleDb) dB")
        XCTAssertEqual(result.outputFrameCount, totalFrames)
        XCTAssertEqual(result.outputURL, outURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))

        let cleaned = try OfflineAudioIO.readMonoNative(from: outURL)
        XCTAssertEqual(cleaned.sourceFrameCount, totalFrames)
        XCTAssertEqual(cleaned.sourceSampleRateHz, Double(sr), accuracy: 1e-6)

        // Check singing burst preservation (t = 2.6..4.4 s).
        let checkStart = 124_800
        let checkEnd = 211_200
        var cleanEnergy = 0.0
        var outEnergy = 0.0
        for i in checkStart..<checkEnd {
            let c = Double(cleanVocal[i])
            let o = Double(cleaned.samples[i])
            cleanEnergy += c * c
            outEnergy += o * o
        }
        let cleanRMS = sqrt(cleanEnergy / Double(checkEnd - checkStart))
        let outRMS = sqrt(outEnergy / Double(checkEnd - checkStart))
        XCTAssertGreaterThanOrEqual(outRMS, 0.7 * cleanRMS, "Singing RMS dropped from \(cleanRMS) to \(outRMS)")
        XCTAssertLessThanOrEqual(outRMS, 1.3 * cleanRMS, "Singing RMS inflated from \(cleanRMS) to \(outRMS)")

        // Uncorrelated signal: must report no bleed and must not write outputURL.
        var uncorrRng = DeterministicRNG(seed: 0xDEAD_BEEF_9999_8888)
        var uncorrVocal = [Float](repeating: 0, count: totalFrames)
        for i in 0..<totalFrames {
            uncorrVocal[i] = 0.2 * uncorrRng.nextUnitFloat()
        }
        let uncorrURL = dir.appendingPathComponent("vocal_uncorr.wav")
        let noBleedOutURL = dir.appendingPathComponent("vocal_nobl.wav")
        try WavFloat32Writer.writeMono(uncorrVocal, sampleRateHz: sr, to: uncorrURL)

        let noBleed = try await canceller.cancelEcho(vocalURL: uncorrURL, bgmURL: bgmURL, outputURL: noBleedOutURL)
        XCTAssertFalse(noBleed.detectedBleed, "False positive bleed detection, peakZ=\(noBleed.peakZScore)")
        XCTAssertNil(noBleed.outputURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: noBleedOutURL.path))
    }

    func testOfflineEchoCancellerCollinearStereoAndQuietIntroNeverDiverges() async throws {
        let dir = try makeTempDir("aec-collinear")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sr = 48_000
        let totalFrames = 24 * sr // 1,152,000 frames (24.0 s)
        let introFrames = 4 * sr  // 0..4 s near-silent intro
        let delaySamples = 2_304  // +48.0 ms
        let rirLen = 2_400        // 50.0 ms

        var rng = DeterministicRNG(seed: 0x0B00_B135_2107_0242)
        var bgmL = [Float](repeating: 0, count: totalFrames)
        var bgmR = [Float](repeating: 0, count: totalFrames)
        // Two-pole cascaded low-pass approximates band-limited streaming audio (near-zero above ~15 kHz).
        var lpM1 = 0.0
        var lpM2 = 0.0
        var lpS1 = 0.0
        var lpS2 = 0.0
        let twoPi = 2.0 * Double.pi
        for i in 0..<totalFrames {
            if i < introFrames {
                bgmL[i] = 1e-5 * rng.nextUnitFloat()
                bgmR[i] = 1e-5 * rng.nextUnitFloat()
                continue
            }
            let t = Double(i) / Double(sr)
            let wM = Double(rng.nextUnitFloat())
            let wS = Double(rng.nextUnitFloat())
            lpM1 = 0.55 * lpM1 + 0.45 * wM
            lpM2 = 0.55 * lpM2 + 0.45 * lpM1
            lpS1 = 0.55 * lpS1 + 0.45 * wS
            lpS2 = 0.55 * lpS2 + 0.45 * lpS1
            let tonal = 0.032 * sin(twoPi * 421.8 * t) + 0.016 * cos(twoPi * 843.6 * t)
            let mid = tonal + 0.045 * lpM2
            // Tiny side component keeps L/R correlation > 0.99 (near-singular stereo reference).
            let side = 0.002 * lpS2
            bgmL[i] = Float(mid + side)
            bgmR[i] = Float(mid - side)
        }

        // Verify test signal itself is indeed highly collinear after the intro.
        var sumLL = 0.0, sumRR = 0.0, sumLR = 0.0
        for i in introFrames..<totalFrames {
            let l = Double(bgmL[i]), r = Double(bgmR[i])
            sumLL += l * l; sumRR += r * r; sumLR += l * r
        }
        let lrCorr = sumLR / sqrt(sumLL * sumRR)
        XCTAssertGreaterThan(lrCorr, 0.99)

        // Stereo RIR with > 1.0 speaker-to-ref acoustic gain (+6 dB class) so |W| > 1 is exercised.
        var hL = [Float](repeating: 0, count: rirLen)
        var hR = [Float](repeating: 0, count: rirLen)
        hL[0] = 1.4
        hR[0] = 1.1
        for k in 1..<rirLen {
            let envL = exp(-Double(k) / 360.0)
            let envR = exp(-Double(k) / 410.0)
            hL[k] = Float(0.05 * envL * Double(rng.nextUnitFloat()))
            hR[k] = Float(0.045 * envR * Double(rng.nextUnitFloat()))
        }

        let padFront = rirLen - 1
        var paddedL = [Float](repeating: 0, count: padFront + totalFrames)
        var paddedR = [Float](repeating: 0, count: padFront + totalFrames)
        paddedL.replaceSubrange(padFront..<(padFront + totalFrames), with: bgmL)
        paddedR.replaceSubrange(padFront..<(padFront + totalFrames), with: bgmR)
        var convL = [Float](repeating: 0, count: totalFrames)
        var convR = [Float](repeating: 0, count: totalFrames)
        vDSP_conv(paddedL, 1, Array(hL.reversed()), 1, &convL, 1, vDSP_Length(totalFrames), vDSP_Length(rirLen))
        vDSP_conv(paddedR, 1, Array(hR.reversed()), 1, &convR, 1, vDSP_Length(totalFrames), vDSP_Length(rirLen))

        let singStart = 12 * sr
        let singEnd = 18 * sr
        var cleanVocal = [Float](repeating: 0, count: totalFrames)
        for i in singStart..<singEnd {
            let pos = i - singStart
            let len = singEnd - singStart
            let ramp = min(1.0, Double(min(pos, len - 1 - pos)) / 2_400.0)
            let t = Double(i) / Double(sr)
            cleanVocal[i] = Float(ramp * (0.24 * sin(twoPi * 330.0 * t) + 0.12 * sin(twoPi * 660.0 * t)))
        }

        var mic = [Float](repeating: 0, count: totalFrames)
        var micPeak: Float = 0
        for i in 0..<totalFrames {
            let echo = i >= delaySamples ? (convL[i - delaySamples] + convR[i - delaySamples]) : 0
            let sample = cleanVocal[i] + echo
            mic[i] = sample
            let a = abs(sample)
            if a > micPeak { micPeak = a }
        }

        let vocalURL = dir.appendingPathComponent("vocal_raw.wav")
        let bgmURL = dir.appendingPathComponent("bgm_raw.wav")
        let outURL = dir.appendingPathComponent("vocal_clean.wav")
        try WavFloat32Writer.writeMono(mic, sampleRateHz: sr, to: vocalURL)
        try WavFloat32Writer.writeStereo(left: bgmL, right: bgmR, sampleRateHz: sr, to: bgmURL)

        let result = try await OfflineEchoCanceller().cancelEcho(
            vocalURL: vocalURL,
            bgmURL: bgmURL,
            outputURL: outURL
        )

        XCTAssertTrue(result.detectedBleed, "Expected bleed detection, peakZ=\(result.peakZScore)")
        XCTAssertEqual(result.estimatedDelayMs, 48.0, accuracy: 1.5)
        XCTAssertGreaterThanOrEqual(result.erleDb, 8.0, "ERLE was \(result.erleDb) dB")
        XCTAssertEqual(result.outputFrameCount, totalFrames)

        let cleaned = try OfflineAudioIO.readMonoNative(from: outURL)
        var outPeak: Float = 0
        for s in cleaned.samples {
            XCTAssertTrue(s.isFinite, "Output contained non-finite sample")
            let a = abs(s)
            if a > outPeak { outPeak = a }
        }
        XCTAssertLessThanOrEqual(outPeak, 1.15 * micPeak, "Output peak \(outPeak) exceeded 1.15 * micPeak \(micPeak)")

        let checkStart = singStart + 2_400
        let checkEnd = singEnd - 2_400
        var cleanEnergy = 0.0
        var outEnergy = 0.0
        for i in checkStart..<checkEnd {
            let c = Double(cleanVocal[i])
            let o = Double(cleaned.samples[i])
            cleanEnergy += c * c
            outEnergy += o * o
        }
        let cleanRMS = sqrt(cleanEnergy / Double(checkEnd - checkStart))
        let outRMS = sqrt(outEnergy / Double(checkEnd - checkStart))
        XCTAssertGreaterThanOrEqual(outRMS, 0.7 * cleanRMS, "Singing RMS dropped from \(cleanRMS) to \(outRMS)")
        XCTAssertLessThanOrEqual(outRMS, 1.3 * cleanRMS, "Singing RMS inflated from \(cleanRMS) to \(outRMS)")
    }

    func testOfflineEchoCancellerSuppressesOriginalSingerAndBgmWithNonlinearSpeakerAndDoubleTalk() async throws {
        let dir = try makeTempDir("aec-doubletalk-nl")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sr = 48_000
        let totalFrames = 12 * sr // 576,000 frames (12.0 s)
        let delaySamples = 2_160  // +45.0 ms
        let rirLen = 2_400        // 50.0 ms
        let twoPi = 2.0 * Double.pi

        var rng = DeterministicRNG(seed: 0x2207_16AA_55BB_CCDD)
        var bgmL = [Float](repeating: 0, count: totalFrames)
        var bgmR = [Float](repeating: 0, count: totalFrames)
        var lpL = 0.0
        var lpR = 0.0
        for i in 0..<totalFrames {
            let t = Double(i) / Double(sr)
            lpL = 0.70 * lpL + 0.30 * Double(rng.nextUnitFloat())
            lpR = 0.70 * lpR + 0.30 * Double(rng.nextUnitFloat())
            var origSinger = 0.0
            if i >= 2 * sr && i < 11 * sr {
                // Centered original singer harmonic complex (523.25 Hz C5 + harmonics)
                let env = 0.5 + 0.5 * sin(twoPi * 2.5 * t)
                origSinger = env * (
                    0.22 * sin(twoPi * 523.25 * t)
                    + 0.14 * sin(twoPi * 1_046.50 * t)
                    + 0.08 * sin(twoPi * 1_569.75 * t)
                    + 0.04 * sin(twoPi * 2_093.00 * t)
                )
            }
            bgmL[i] = Float(0.32 * lpL + origSinger)
            bgmR[i] = Float(0.32 * lpR + origSinger)
        }

        // Asymmetric 50 ms stereo RIR
        var hL = [Float](repeating: 0, count: rirLen)
        var hR = [Float](repeating: 0, count: rirLen)
        hL[0] = 0.48
        hR[0] = 0.36
        for k in 1..<rirLen {
            let envL = exp(-Double(k) / 340.0)
            let envR = exp(-Double(k) / 420.0)
            hL[k] = Float(0.03 * envL * Double(rng.nextUnitFloat()))
            hR[k] = Float(0.028 * envR * Double(rng.nextUnitFloat()))
        }

        let padFront = rirLen - 1
        var paddedL = [Float](repeating: 0, count: padFront + totalFrames)
        var paddedR = [Float](repeating: 0, count: padFront + totalFrames)
        paddedL.replaceSubrange(padFront..<(padFront + totalFrames), with: bgmL)
        paddedR.replaceSubrange(padFront..<(padFront + totalFrames), with: bgmR)
        var convL = [Float](repeating: 0, count: totalFrames)
        var convR = [Float](repeating: 0, count: totalFrames)
        vDSP_conv(paddedL, 1, Array(hL.reversed()), 1, &convL, 1, vDSP_Length(totalFrames), vDSP_Length(rirLen))
        vDSP_conv(paddedR, 1, Array(hR.reversed()), 1, &convR, 1, vDSP_Length(totalFrames), vDSP_Length(rirLen))

        // User singing burst (329.63 Hz E4 + harmonics) at 5..9 s
        let singStart = 5 * sr
        let singEnd = 9 * sr
        var cleanVocal = [Float](repeating: 0, count: totalFrames)
        for i in singStart..<singEnd {
            let pos = i - singStart
            let len = singEnd - singStart
            let ramp = min(1.0, Double(min(pos, len - 1 - pos)) / 2_400.0)
            let t = Double(i) / Double(sr)
            cleanVocal[i] = Float(ramp * (
                0.26 * sin(twoPi * 329.63 * t)
                + 0.13 * sin(twoPi * 659.25 * t)
                + 0.06 * sin(twoPi * 988.88 * t)
            ))
        }

        var mic = [Float](repeating: 0, count: totalFrames)
        for i in 0..<totalFrames {
            let linEcho = i >= delaySamples ? Double(convL[i - delaySamples] + convR[i - delaySamples]) : 0.0
            // Mild cubic speaker nonlinearity (models laptop micro-speaker THD)
            let nlEcho = linEcho - 0.06 * linEcho * linEcho * linEcho
            mic[i] = Float(Double(cleanVocal[i]) + nlEcho)
        }

        let vocalURL = dir.appendingPathComponent("vocal_raw.wav")
        let bgmURL = dir.appendingPathComponent("bgm_raw.wav")
        let outURL = dir.appendingPathComponent("vocal_clean.wav")
        try WavFloat32Writer.writeMono(mic, sampleRateHz: sr, to: vocalURL)
        try WavFloat32Writer.writeStereo(left: bgmL, right: bgmR, sampleRateHz: sr, to: bgmURL)

        let result = try await OfflineEchoCanceller().cancelEcho(
            vocalURL: vocalURL,
            bgmURL: bgmURL,
            outputURL: outURL
        )
        XCTAssertTrue(result.detectedBleed, "Expected bleed detection, peakZ=\(result.peakZScore)")
        XCTAssertEqual(result.estimatedDelayMs, 45.0, accuracy: 1.5)
        XCTAssertGreaterThanOrEqual(result.erleDb, 15.0, "ERLE was \(result.erleDb) dB")

        let cleaned = try OfflineAudioIO.readMonoNative(from: outURL)
        // Bleed-only original singer + BGM segment (2.5..4.5 s)
        let bStart = Int(2.5 * Double(sr))
        let bEnd = Int(4.5 * Double(sr))
        var rawBleedE = 0.0
        var outBleedE = 0.0
        for i in bStart..<bEnd {
            let m = Double(mic[i])
            let o = Double(cleaned.samples[i])
            rawBleedE += m * m
            outBleedE += o * o
        }
        let bleedDropDb = 10.0 * log10((rawBleedE + 1e-15) / (outBleedE + 1e-15))
        XCTAssertGreaterThanOrEqual(bleedDropDb, 15.0, "Bleed-only original-singer+BGM drop was \(bleedDropDb) dB")

        // User singing preservation (5.5..8.5 s) via projection onto cleanVocal
        let sStart = Int(5.5 * Double(sr))
        let sEnd = Int(8.5 * Double(sr))
        var cleanE = 0.0
        var dot = 0.0
        for i in sStart..<sEnd {
            let c = Double(cleanVocal[i])
            let o = Double(cleaned.samples[i])
            cleanE += c * c
            dot += c * o
        }
        let projectionRatio = dot / (cleanE + 1e-15)
        XCTAssertGreaterThanOrEqual(projectionRatio, 0.75, "User vocal projection ratio dropped to \(projectionRatio)")
        XCTAssertLessThanOrEqual(projectionRatio, 1.25, "User vocal projection ratio inflated to \(projectionRatio)")
    }

    func testModelPackManagerLifecycleAndCanonicalSHA256() async throws {
        let dir = try makeTempDir("models")
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeDir = dir.appendingPathComponent("store", isDirectory: true)
        let manager = ModelPackManager(baseDirectory: storeDir)
        let entry = try XCTUnwrap(ModelPackCatalog.entry(for: ModelPackCatalog.stemVocalRemovalID))
        XCTAssertEqual(entry.descriptor.format, .aimodel)
        XCTAssertTrue(entry.descriptor.nonCommercialOnly)
        XCTAssertEqual(
            entry.downloadURL?.lastPathComponent,
            "stem-mdx-inst-hq-3-1.1.0-coreai.tar.gz"
        )

        let initialState = manager.status(for: entry.id)
        XCTAssertEqual(initialState, .notInstalled)
        XCTAssertFalse(initialState.isInstalled)
        XCTAssertFalse(initialState.isReady)

        // Create a dummy .aimodel package with nested files and a .DS_Store to skip.
        let srcModel = dir.appendingPathComponent("dummy.aimodel", isDirectory: true)
        let subDir = srcModel.appendingPathComponent("weights", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let fileAData = Data([0x01, 0x02, 0x03, 0x04, 0x05])
        let fileBData = Data("hello-coreai".utf8)
        try fileAData.write(to: subDir.appendingPathComponent("a.bin"))
        try fileBData.write(to: srcModel.appendingPathComponent("b.txt"))
        try Data("ignored".utf8).write(to: srcModel.appendingPathComponent(".DS_Store"))

        // Independently verify canonical SHA-256 wire format: "b.txt\012\n<bytes>" then "weights/a.bin\05\n<bytes>".
        var refHasher = SHA256()
        for (rel, payload) in [("b.txt", fileBData), ("weights/a.bin", fileAData)] {
            refHasher.update(data: Data(rel.utf8))
            refHasher.update(data: Data([0]))
            refHasher.update(data: Data("\(payload.count)\n".utf8))
            refHasher.update(data: payload)
        }
        let expectedHex = refHasher.finalize().map { String(format: "%02x", $0) }.joined()
        let (actualHex, totalSize) = try ModelPackManager.canonicalSHA256AndSize(at: srcModel)
        XCTAssertEqual(actualHex, expectedHex)
        XCTAssertEqual(totalSize, Int64(fileAData.count + fileBData.count))

        // Regular file hash sanity check.
        let singleFile = dir.appendingPathComponent("single.bin")
        try fileBData.write(to: singleFile)
        let (fileHex, fileSize) = try ModelPackManager.canonicalSHA256AndSize(at: singleFile)
        XCTAssertEqual(fileHex, SHA256.hash(data: fileBData).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(fileSize, Int64(fileBData.count))

        // Checksum mismatch must fail and leave store untouched.
        let wrongHex = String(repeating: "f", count: 64)
        do {
            _ = try await manager.importLocalModel(from: srcModel, for: entry, expectedSHA256: wrongHex)
            XCTFail("Expected checksumMismatch")
        } catch let error as ModelPackError {
            XCTAssertEqual(error, .checksumMismatch(expected: wrongHex, actual: expectedHex))
        }
        XCTAssertEqual(manager.status(for: entry.id), .notInstalled)

        // Import matching checksum (uppercase) without accepting license -> pending license.
        let imported = try await manager.importLocalModel(
            from: srcModel,
            for: entry,
            expectedSHA256: expectedHex.uppercased(),
            acceptLicense: false
        )
        XCTAssertEqual(imported, .installedPendingLicense)
        XCTAssertTrue(imported.isInstalled)
        XCTAssertFalse(imported.isReady)

        // Accept license -> ready.
        let ready = try manager.acceptLicense(for: entry.id)
        XCTAssertTrue(ready.isReady)
        XCTAssertTrue(ready.isInstalled)
        if case .ready(let modelURL, let configURL) = ready {
            XCTAssertTrue(FileManager.default.fileExists(atPath: modelURL.path))
            XCTAssertNil(configURL)
        } else {
            XCTFail("Expected .ready state")
        }
        let meta = try XCTUnwrap(manager.metadata(for: entry.id))
        XCTAssertEqual(meta.sha256, expectedHex)
        XCTAssertEqual(meta.sizeBytes, totalSize)
        XCTAssertTrue(meta.licenseAccepted)
        XCTAssertNotNil(meta.acceptedAt)

        // Import from container directory holding model.aimodel + stem_config.json with acceptLicense: true.
        let bundleDir = dir.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: srcModel, to: bundleDir.appendingPathComponent("model.aimodel"))
        let cfgData = try JSONEncoder().encode(StemModelConfig.uvrMdxNetInstHQ3)
        try cfgData.write(to: bundleDir.appendingPathComponent("stem_config.json"))

        let reimported = try await manager.importLocalModel(
            from: bundleDir,
            for: entry,
            acceptLicense: true
        )
        if case .ready(_, let configURL) = reimported {
            let loadedCfg = try StemModelConfig.load(from: XCTUnwrap(configURL))
            XCTAssertEqual(loadedCfg, .uvrMdxNetInstHQ3)
        } else {
            XCTFail("Expected .ready state with configURL")
        }

        // Remove pack -> notInstalled; repeated removal is a no-op.
        try manager.removePack(id: entry.id)
        XCTAssertEqual(manager.status(for: entry.id), .notInstalled)
        try manager.removePack(id: entry.id)
    }

    #if os(macOS)
    func testMacMixPlayerBgmInstBlendAndVocalSwap() throws {
        let dir = try makeTempDir("player")
        defer { try? FileManager.default.removeItem(at: dir) }

        let frames = 24_000 // 0.5 s @ 48 kHz
        let monoSamples = (0..<frames).map { Float(0.2 * sin(2.0 * .pi * 440.0 * Double($0) / 48_000.0)) }
        let stereoSamples = (0..<frames).map { Float(0.15 * cos(2.0 * .pi * 220.0 * Double($0) / 48_000.0)) }

        let vocalRawURL = dir.appendingPathComponent("vocal_raw.wav")
        let vocalCleanURL = dir.appendingPathComponent("vocal_clean.wav")
        let bgmRawURL = dir.appendingPathComponent("bgm_raw.wav")
        let bgmInstURL = dir.appendingPathComponent("bgm_inst.wav")

        try WavFloat32Writer.writeMono(monoSamples, sampleRateHz: 48_000, to: vocalRawURL)
        try WavFloat32Writer.writeMono(monoSamples.map { $0 * 0.5 }, sampleRateHz: 48_000, to: vocalCleanURL)
        try WavFloat32Writer.writeStereo(left: stereoSamples, right: stereoSamples, sampleRateHz: 48_000, to: bgmRawURL)
        try WavFloat32Writer.writeStereo(left: stereoSamples.map { -$0 }, right: stereoSamples, sampleRateHz: 48_000, to: bgmInstURL)

        let player = MacMixPlayer()
        defer { player.stop() }

        try player.load(
            vocalURL: vocalRawURL,
            bgmURL: bgmRawURL,
            bgmInstURL: bgmInstURL,
            alignmentOffsetMs: 0.0,
            originalVocalMix: 1.0
        )
        player.setGains(vocal: 1.0, bgm: 0.8)
        XCTAssertEqual(player.appliedBgmSplitGains.raw, 0.8, accuracy: 1e-5)
        XCTAssertEqual(player.appliedBgmSplitGains.inst, 0.0, accuracy: 1e-5)

        player.setOriginalVocalMix(0.25)
        XCTAssertEqual(player.appliedBgmSplitGains.raw, 0.20, accuracy: 1e-5)
        XCTAssertEqual(player.appliedBgmSplitGains.inst, 0.60, accuracy: 1e-5)

        player.setOriginalVocalMix(0.0)
        XCTAssertEqual(player.appliedBgmSplitGains.raw, 0.0, accuracy: 1e-5)
        XCTAssertEqual(player.appliedBgmSplitGains.inst, 0.8, accuracy: 1e-5)

        // Clamping out-of-range mix values.
        player.setOriginalVocalMix(-0.5)
        XCTAssertEqual(player.appliedBgmSplitGains.raw, 0.0, accuracy: 1e-5)
        XCTAssertEqual(player.appliedBgmSplitGains.inst, 0.8, accuracy: 1e-5)
        player.setOriginalVocalMix(2.0)
        XCTAssertEqual(player.appliedBgmSplitGains.raw, 0.8, accuracy: 1e-5)
        XCTAssertEqual(player.appliedBgmSplitGains.inst, 0.0, accuracy: 1e-5)

        // Position-preserving vocal swap while paused.
        player.seek(to: 0.2)
        XCTAssertEqual(player.currentTime, 0.2, accuracy: 1e-6)
        try player.replaceVocalTrack(url: vocalCleanURL)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTime, 0.2, accuracy: 1e-6)
        XCTAssertEqual(player.appliedGains.vocal, 1.0, accuracy: 1e-5)
    }
    #endif

    #if canImport(CoreAI)
    func testCoreAINDArrayCopySpectrogramAndElementStrides() throws {
        let dimF = 3
        let dimT = 2
        let count = 4 * dimF * dimT
        let values = (0..<count).map { Float($0) * 0.25 - 1.5 }
        let nd = NDArray(scalars: values, shape: [1, 4, dimF, dimT])
        XCTAssertEqual(nd.shape, [1, 4, dimF, dimT])
        XCTAssertEqual(nd.strides, [count, dimF * dimT, dimT, 1])

        var copied: [Float] = []
        try CoreAIStemSeparator.copySpectrogram(from: nd, dimF: dimF, dimT: dimT, into: &copied)
        XCTAssertEqual(copied, values)

        var reusable = NDArray(shape: [1, 4, dimF, dimT], scalarType: .float32)
        for iter in 1...2 {
            let iterValues = (0..<count).map { Float($0 + iter * 100) * 0.5 }
            try CoreAIStemSeparator.copySpectrogram(iterValues, dimF: dimF, dimT: dimT, into: &reusable)
            let wrapped: [String: NDArray] = ["spectrogram": reusable]
            let readND = try XCTUnwrap(wrapped["spectrogram"])
            var roundTripped: [Float] = []
            try CoreAIStemSeparator.copySpectrogram(from: readND, dimF: dimF, dimT: dimT, into: &roundTripped)
            XCTAssertEqual(roundTripped, iterValues, "Mismatch on reusable NDArray iteration \(iter)")
        }
    }
    #endif
}
