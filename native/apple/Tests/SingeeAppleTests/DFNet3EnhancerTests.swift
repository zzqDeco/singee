// SPDX-License-Identifier: Apache-2.0

import Accelerate
import Foundation
@testable import SingeeAppleML
@testable import SingeeAssets
import XCTest

private struct DFNet3TestRNG {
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

    mutating func nextSignedFloat() -> Float {
        let u = Double(nextUInt64() >> 11) / Double(1 << 53)
        return Float(2.0 * u - 1.0)
    }
}

final class DFNet3EnhancerTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("singee-p26-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testDFNet3VorbisSTFTPerfectReconstructionAndLatencyTrim() throws {
        let dsp = try DFNet3DSPProcessor(config: .default48k)
        XCTAssertEqual(dsp.fftSize, 960)
        XCTAssertEqual(dsp.hopSize, 480)
        XCTAssertEqual(dsp.freqBins, 481)

        // Verify Princen-Bradley power-complementarity: w[n]^2 + w[n + 480]^2 == 1.0.
        for i in 0..<480 {
            let sumSq = dsp.window[i] * dsp.window[i] + dsp.window[i + 480] * dsp.window[i + 480]
            XCTAssertEqual(sumSq, 1.0, accuracy: 1e-5, "Vorbis window COLA violated at \(i)")
        }

        // Non-hop-aligned length (51,237 samples) containing multi-tone + impulse transient.
        let count = 51_237
        let sr = 48_000.0
        var rng = DFNet3TestRNG(seed: 0xDF30_4800_0960_0001)
        var input = [Float](repeating: 0.0, count: count)
        for i in 0..<count {
            let t = Double(i) / sr
            input[i] = Float(
                0.35 * sin(2.0 * .pi * 261.63 * t)
                + 0.20 * cos(2.0 * .pi * 1_850.0 * t)
                + 0.12 * sin(2.0 * .pi * 7_400.0 * t)
                + 0.05 * Double(rng.nextSignedFloat())
            )
        }
        input[12_345] += 0.45

        let (specRe, specIm, numFrames) = dsp.analyzeWithLatencyPad(input)
        let reconstructed = dsp.synthesizeAndTrim(
            specRe: specRe,
            specIm: specIm,
            numFrames: numFrames,
            origFrameCount: count
        )
        XCTAssertEqual(reconstructed.count, count)

        var sumSqErr = 0.0
        var maxAbsErr: Double = 0.0
        for i in 0..<count {
            let diff = abs(Double(reconstructed[i] - input[i]))
            sumSqErr += diff * diff
            if diff > maxAbsErr { maxAbsErr = diff }
        }
        let rmsErr = sqrt(sumSqErr / Double(count))
        XCTAssertLessThan(rmsErr, 1e-5, "Vorbis 960/480 round-trip RMS error was \(rmsErr)")
        XCTAssertLessThan(maxAbsErr, 5e-5, "Vorbis 960/480 round-trip max error was \(maxAbsErr)")

        // Confirm 0-sample lag around the impulse at index 12,345.
        var bestLag = 0
        var bestVal = -Double.infinity
        for lag in -20...20 {
            var corr = 0.0
            for i in 12_200...12_500 {
                corr += Double(input[i]) * Double(reconstructed[i + lag])
            }
            if corr > bestVal {
                bestVal = corr
                bestLag = lag
            }
        }
        XCTAssertEqual(bestLag, 0, "Expected 0-sample STFT latency after trim, got \(bestLag)")
    }

    func testDFNet3CausalNormAnd5TapDeepFiltering() throws {
        let cfg = DFNet3ModelConfig.default48k
        let dsp = try DFNet3DSPProcessor(config: cfg)

        let count = 9_600 // 0.2 s @ 48 kHz
        var input = [Float](repeating: 0.0, count: count)
        for i in 0..<count {
            let t = Double(i) / 48_000.0
            input[i] = Float(0.3 * sin(2.0 * .pi * 440.0 * t) + 0.15 * cos(2.0 * .pi * 6_200.0 * t))
        }
        let (specRe, specIm, numFrames) = dsp.analyzeWithLatencyPad(input)
        let (featErb, featSpecRe, featSpecIm) = dsp.extractShiftedFeatures(
            specRe: specRe,
            specIm: specIm,
            numFrames: numFrames
        )

        XCTAssertEqual(featErb.count, numFrames * cfg.nbErb)
        XCTAssertEqual(featSpecRe.count, numFrames * cfg.nbDf)
        XCTAssertEqual(featSpecIm.count, numFrames * cfg.nbDf)
        XCTAssertTrue(featErb.allSatisfy(\.isFinite))
        XCTAssertTrue(featSpecRe.allSatisfy(\.isFinite))
        XCTAssertTrue(featSpecIm.allSatisfy(\.isFinite))

        // Lookahead left-shift by convLookahead = 2 must zero the final 2 frames.
        for t in (numFrames - cfg.convLookahead)..<numFrames {
            for b in 0..<cfg.nbErb {
                XCTAssertEqual(featErb[t * cfg.nbErb + b], 0.0)
            }
            for f in 0..<cfg.nbDf {
                XCTAssertEqual(featSpecRe[t * cfg.nbDf + f], 0.0)
                XCTAssertEqual(featSpecIm[t * cfg.nbDf + f], 0.0)
            }
        }

        // Identity enhancement: ERB mask = 1.0, DF center tap (o = 2) = (1, 0), other taps = (0, 0).
        let onesMask = [Float](repeating: 1.0, count: numFrames * cfg.nbErb)
        let coefStrideF = cfg.dfOrder * 2
        var identityCoefs = [Float](repeating: 0.0, count: numFrames * cfg.nbDf * coefStrideF)
        for t in 0..<numFrames {
            for f in 0..<cfg.nbDf {
                let cBase = (t * cfg.nbDf + f) * coefStrideF
                identityCoefs[cBase + 2 * 2] = 1.0 // o=2 real = 1.0
            }
        }
        let (outRe, outIm) = dsp.applyEnhancement(
            specRe: specRe,
            specIm: specIm,
            erbMasks: onesMask,
            dfCoefs: identityCoefs,
            numFrames: numFrames
        )
        for i in 0..<specRe.count {
            XCTAssertEqual(outRe[i], specRe[i], accuracy: 1e-6)
            XCTAssertEqual(outIm[i], specIm[i], accuracy: 1e-6)
        }

        // Complex 90-degree rotation on o = 1 (t - 1) tap: (sr + j*si) * (0 + j*1) = (-si + j*sr).
        var rotCoefs = [Float](repeating: 0.0, count: numFrames * cfg.nbDf * coefStrideF)
        for t in 0..<numFrames {
            for f in 0..<cfg.nbDf {
                let cBase = (t * cfg.nbDf + f) * coefStrideF
                rotCoefs[cBase + 1 * 2 + 1] = 1.0 // o=1 imag = +1.0
            }
        }
        let (rotRe, rotIm) = dsp.applyEnhancement(
            specRe: specRe,
            specIm: specIm,
            erbMasks: [Float](repeating: 0.5, count: numFrames * cfg.nbErb),
            dfCoefs: rotCoefs,
            numFrames: numFrames
        )
        for t in 1..<numFrames {
            for f in 0..<cfg.nbDf {
                let prevIdx = (t - 1) * dsp.freqBins + f
                let curIdx = t * dsp.freqBins + f
                XCTAssertEqual(rotRe[curIdx], -specIm[prevIdx], accuracy: 1e-6)
                XCTAssertEqual(rotIm[curIdx], specRe[prevIdx], accuracy: 1e-6)
            }
            for f in cfg.nbDf..<dsp.freqBins {
                let curIdx = t * dsp.freqBins + f
                XCTAssertEqual(rotRe[curIdx], 0.5 * specRe[curIdx], accuracy: 1e-6)
                XCTAssertEqual(rotIm[curIdx], 0.5 * specIm[curIdx], accuracy: 1e-6)
            }
        }
    }

    func testModelPackCatalogIncludesDenoiseDFNet3WithConfigFilename() async throws {
        let dir = try makeTempDir("dfnet3-pack")
        defer { try? FileManager.default.removeItem(at: dir) }

        let entry = try XCTUnwrap(ModelPackCatalog.entry(for: ModelPackCatalog.vocalDenoiseID))
        XCTAssertEqual(entry.id, "denoise-dfnet3")
        XCTAssertEqual(entry.descriptor.format, .aimodel)
        XCTAssertEqual(entry.descriptor.weightsLicense, "MIT OR Apache-2.0")
        XCTAssertFalse(entry.descriptor.nonCommercialOnly)

        let bundleDir = dir.appendingPathComponent("src-pack", isDirectory: true)
        let dummyModel = bundleDir.appendingPathComponent("model.aimodel", isDirectory: true)
        try FileManager.default.createDirectory(at: dummyModel, withIntermediateDirectories: true)
        try Data("dfnet3-dummy".utf8).write(to: dummyModel.appendingPathComponent("graph.bin"))
        let cfgData = try JSONEncoder().encode(DFNet3ModelConfig.default48k)
        try cfgData.write(to: bundleDir.appendingPathComponent("dfnet3_config.json"))

        let manager = ModelPackManager(baseDirectory: dir.appendingPathComponent("store", isDirectory: true))
        let state = try await manager.importLocalModel(from: bundleDir, for: entry, acceptLicense: true)
        guard case let .ready(modelURL, configURL) = state else {
            XCTFail("Expected .ready state for denoise-dfnet3, got \(state)")
            return
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: modelURL.path))
        let resolvedCfgURL = try XCTUnwrap(configURL)
        XCTAssertEqual(resolvedCfgURL.lastPathComponent, "dfnet3_config.json")
        let decoded = try DFNet3ModelConfig.load(from: resolvedCfgURL)
        XCTAssertEqual(decoded, .default48k)
    }

    func testCoreAIDeepFilterNet3EnhancerRealModelDenoises48kVocalIfInstalled() async throws {
        #if !canImport(CoreAI)
        throw XCTSkip("CoreAI not available in this build target.")
        #else
        let manager = ModelPackManager()
        guard case let .ready(modelURL, configURL) = manager.status(for: ModelPackCatalog.vocalDenoiseID) else {
            throw XCTSkip("Optional model pack denoise-dfnet3 is not installed locally.")
        }

        let dir = try makeTempDir("dfnet3-live")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sr = 48_000
        let totalFrames = 3 * sr // 3.0 s
        let twoPi = 2.0 * Double.pi
        var rng = DFNet3TestRNG(seed: 0xDF30_514E_67EE_2026)

        // Quiet laptop-mic level (~0.08 peak = -22 dBFS) 3-note articulated formant vocal phrase
        // (D4 -> E4 -> G4, 1.00..2.48 s) + steady -50 dBFS broadband mic hiss so both DeepFilterNet3
        // denoising and unity-restored operating-level normalization are exercised end-to-end.
        let noiseAmp = sqrt(3.0) * pow(10.0, -50.0 / 20.0)
        var clean = [Float](repeating: 0.0, count: totalFrames)
        var noisy = [Float](repeating: 0.0, count: totalFrames)
        let notes: [(start: Double, end: Double, f0: Double)] = [
            (1.00, 1.42, 293.66), // D4
            (1.50, 1.92, 329.63), // E4
            (2.00, 2.48, 392.00), // G4
        ]
        var phase = 0.0
        for i in 0..<totalFrames {
            let t = Double(i) / Double(sr)
            var v = 0.0
            for note in notes {
                if t >= note.start && t < note.end {
                    let u = (t - note.start) / (note.end - note.start)
                    let attackRelease: Double
                    if u < 0.12 {
                        attackRelease = sin(0.5 * Double.pi * min(1.0, u / 0.12))
                    } else if u > 0.85 {
                        attackRelease = sin(0.5 * Double.pi * max(0.0, (1.0 - u) / 0.15))
                    } else {
                        attackRelease = 1.0
                    }
                    let env = attackRelease * (0.75 + 0.25 * sin(Double.pi * u))
                    let f0 = note.f0 * (1.0 + 0.012 * sin(twoPi * 5.4 * t))
                    phase += twoPi * f0 / Double(sr)
                    var harmonics = 0.0
                    for k in 1...15 {
                        let fk = Double(k) * f0
                        let f1 = exp(-0.5 * pow((fk - 700.0) / 350.0, 2.0))
                        let f2 = 0.45 * exp(-0.5 * pow((fk - 2_400.0) / 600.0, 2.0))
                        let formant = f1 + f2 + 0.25 / Double(k)
                        harmonics += (formant / pow(Double(k), 0.6)) * sin(Double(k) * phase)
                    }
                    v = 0.025 * env * harmonics
                    break
                }
            }
            clean[i] = Float(v)
            noisy[i] = Float(v + noiseAmp * Double(rng.nextSignedFloat()))
        }

        let inURL = dir.appendingPathComponent("noisy_vocal.wav")
        let outURL = dir.appendingPathComponent("denoised_vocal.wav")
        try WavFloat32Writer.writeMono(noisy, sampleRateHz: sr, to: inURL)

        let cfg = try configURL.map { try DFNet3ModelConfig.load(from: $0) } ?? .default48k
        let result = try await CoreAIDeepFilterNet3Enhancer().enhanceVocal(
            inputMonoURL: inURL,
            outputMonoURL: outURL,
            modelURL: modelURL,
            config: cfg,
            outputSampleRateHz: sr
        )
        XCTAssertEqual(result.frameCount, totalFrames)
        XCTAssertEqual(result.sampleRateHz, sr)

        let denoised = try OfflineAudioIO.readMonoNative(from: outURL)
        XCTAssertEqual(denoised.sourceFrameCount, totalFrames)
        XCTAssertTrue(denoised.samples.allSatisfy(\.isFinite))

        // Pause hiss (0.25..0.85 s) must drop by >= 15 dB.
        let p0 = Int(0.25 * Double(sr))
        let p1 = Int(0.85 * Double(sr))
        var rawPauseE = 0.0
        var outPauseE = 0.0
        for i in p0..<p1 {
            rawPauseE += Double(noisy[i]) * Double(noisy[i])
            outPauseE += Double(denoised.samples[i]) * Double(denoised.samples[i])
        }
        let pauseDropDb = 10.0 * log10((rawPauseE + 1e-15) / (outPauseE + 1e-15))
        XCTAssertGreaterThanOrEqual(pauseDropDb, 15.0, "DeepFilterNet3 pause hiss drop was only \(pauseDropDb) dB")

        // Articulated quiet-mic vocal phrase (1.00..2.48 s) must preserve unity gain & waveform fidelity.
        let s0 = Int(1.00 * Double(sr))
        let s1 = Int(2.48 * Double(sr))
        var cleanE = 0.0
        var dot = 0.0
        for i in s0..<s1 {
            let c = Double(clean[i])
            let o = Double(denoised.samples[i])
            cleanE += c * c
            dot += c * o
        }
        let proj = dot / (cleanE + 1e-15)
        XCTAssertGreaterThanOrEqual(proj, 0.80, "DeepFilterNet3 vocal projection dropped to \(proj)")
        XCTAssertLessThanOrEqual(proj, 1.20, "DeepFilterNet3 vocal projection inflated to \(proj)")
        #endif
    }
}
