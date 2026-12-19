// SPDX-License-Identifier: Apache-2.0

import Accelerate
import Foundation
@testable import SingeeAppleML
import XCTest

private struct ProfileTestRNG {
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

final class SpeakerAcousticProfileTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("singee-p25-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func convolveStereoRIR(
        left: [Float],
        right: [Float],
        hL: [Float],
        hR: [Float]
    ) -> [Float] {
        let count = left.count
        let rirLen = hL.count
        let padFront = rirLen - 1
        var paddedL = [Float](repeating: 0.0, count: padFront + count)
        var paddedR = [Float](repeating: 0.0, count: padFront + count)
        paddedL.replaceSubrange(padFront..<(padFront + count), with: left)
        paddedR.replaceSubrange(padFront..<(padFront + count), with: right)

        var convL = [Float](repeating: 0.0, count: count)
        var convR = [Float](repeating: 0.0, count: count)
        vDSP_conv(paddedL, 1, Array(hL.reversed()), 1, &convL, 1, vDSP_Length(count), vDSP_Length(rirLen))
        vDSP_conv(paddedR, 1, Array(hR.reversed()), 1, &convR, 1, vDSP_Length(count), vDSP_Length(rirLen))

        var sum = [Float](repeating: 0.0, count: count)
        vDSP_vadd(convL, 1, convR, 1, &sum, 1, vDSP_Length(count))
        return sum
    }

    private func sampleCatmullRom(_ src: [Float], at pos: Double) -> Float {
        let n = src.count
        let i1 = Int(floor(pos))
        if i1 < -1 || i1 > n { return 0.0 }
        let t = Float(pos - Double(i1))
        let t2 = t * t
        let t3 = t2 * t
        func at(_ idx: Int) -> Float { (idx >= 0 && idx < n) ? src[idx] : 0.0 }
        let p0 = at(i1 - 1)
        let p1 = at(i1)
        let p2 = at(i1 + 1)
        let p3 = at(i1 + 2)
        return 0.5 * (
            (2.0 * p1)
            + (-p0 + p2) * t
            + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
            + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
        )
    }

    func testCalibrationStimulusAndTrainerSuppressNonlinearSmartAmpSpeakerAndPersistProfile() async throws {
        let dir = try makeTempDir("profile-train")
        defer { try? FileManager.default.removeItem(at: dir) }

        let (refL, refR) = SpeakerCalibrationStimulus.generateStereo48k()
        let sr = 48_000
        let totalFrames = 864_000
        let silenceFrames = 120_000 // 2.5 s

        XCTAssertEqual(refL.count, totalFrames)
        XCTAssertEqual(refR.count, totalFrames)
        for i in 0..<silenceFrames {
            XCTAssertEqual(refL[i], 0.0, "Expected exact silence in left channel at \(i)")
            XCTAssertEqual(refR[i], 0.0, "Expected exact silence in right channel at \(i)")
        }
        var peakL: Float = 0.0
        var peakR: Float = 0.0
        vDSP_maxmgv(refL, 1, &peakL, vDSP_Length(totalFrames))
        vDSP_maxmgv(refR, 1, &peakR, vDSP_Length(totalFrames))
        XCTAssertLessThan(peakL, 1.0)
        XCTAssertLessThan(peakR, 1.0)
        XCTAssertGreaterThan(peakL, 0.3)
        XCTAssertGreaterThan(peakR, 0.3)

        // Realistic 160 ms (7,680-tap) asymmetric decaying stereo RIR + +46 ms (2,208-sample) delay.
        let rirLen = 7_680
        let delaySamples = 2_208
        var rng = ProfileTestRNG(seed: 0x514E_67EE_2026_1600)
        var hL = [Float](repeating: 0.0, count: rirLen)
        var hR = [Float](repeating: 0.0, count: rirLen)
        hL[0] = 0.52
        hR[0] = 0.41
        for k in 1..<rirLen {
            let envL = exp(-Double(k) / 1_150.0)
            let envR = exp(-Double(k) / 1_320.0)
            hL[k] = Float(0.018 * envL * Double(rng.nextSignedFloat()))
            hR[k] = Float(0.016 * envR * Double(rng.nextSignedFloat()))
        }

        let conv = convolveStereoRIR(left: refL, right: refR, hL: hL, hR: hR)

        // Smart-Amp dynamic gain compression (35 ms envelope) + cubic THD + -54 dBFS white mic noise.
        // Uniform(-1, 1) has RMS 1 / sqrt(3), so scale by sqrt(3) * 10^(-54/20).
        let noiseAmp = sqrt(3.0) * pow(10.0, -54.0 / 20.0)
        let envAlpha = exp(-1.0 / (0.035 * Double(sr)))
        let envOneMinus = 1.0 - envAlpha
        var envSq = 0.0
        var mic = [Float](repeating: 0.0, count: totalFrames)
        for i in 0..<totalFrames {
            let lin: Double
            if i >= delaySamples {
                let srcIdx = i - delaySamples
                let xm = 0.5 * Double(refL[srcIdx] + refR[srcIdx])
                let xs = 0.5 * Double(refL[srcIdx] - refR[srcIdx])
                envSq = envAlpha * envSq + envOneMinus * 0.5 * (xm * xm + xs * xs)
                lin = Double(conv[srcIdx])
            } else {
                envSq *= envAlpha
                lin = 0.0
            }
            let compressed = lin / (1.0 + 2.5 * sqrt(max(0.0, envSq)))
            let nonlinear = compressed - 0.12 * compressed * compressed * compressed
            let noise = noiseAmp * Double(rng.nextSignedFloat())
            mic[i] = Float(nonlinear + noise)
        }

        // Fingerprint determinism, format, and privacy (must not embed raw device UIDs).
        let outUID = "BuiltInSpeakerDevice-SecretSerial-998877"
        let inUID = "BuiltInMicrophoneDevice-SecretSerial-112233"
        let fp = SpeakerAcousticProfileStore.devicePairFingerprint(outputUID: outUID, inputUID: inUID)
        XCTAssertEqual(fp.count, 16)
        XCTAssertEqual(fp, SpeakerAcousticProfileStore.devicePairFingerprint(outputUID: outUID, inputUID: inUID))
        XCTAssertTrue(fp.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") })
        XCTAssertFalse(fp.contains("Secret"))
        XCTAssertFalse(fp.contains("998877"))
        XCTAssertFalse(fp.contains("112233"))

        let profile = try SpeakerAcousticProfileTrainer.train(
            micSamples: mic,
            refLeft: refL,
            refRight: refR,
            sampleRateHz: sr,
            fingerprint: fp,
            silenceSeconds: 2.5
        )

        XCTAssertEqual(profile.schemaVersion, SpeakerAcousticProfile.currentSchemaVersion)
        XCTAssertEqual(profile.micNoisePowerBins.count, SpeakerAcousticProfile.stftBins)
        XCTAssertEqual(profile.weightsRe.count, SpeakerAcousticProfile.stftBins * SpeakerAcousticProfile.basisCount)
        XCTAssertEqual(profile.weightsIm.count, SpeakerAcousticProfile.stftBins * SpeakerAcousticProfile.basisCount)
        XCTAssertEqual(profile.summary.nominalDelayMs, 46.0, accuracy: 1.5)
        XCTAssertGreaterThanOrEqual(
            profile.summary.erleTotalDb,
            20.0,
            "erleTotalDb=\(profile.summary.erleTotalDb) erleLinNl=\(profile.summary.erleLinearNonlinearDb) delayMs=\(profile.summary.nominalDelayMs) lag=\(profile.summary.nominalLagSamples48) driftPpm=\(profile.summary.measuredDriftPpm) floorDbfs=\(profile.summary.micNoiseFloorDbfs)"
        )
        XCTAssertLessThan(profile.summary.micNoiseFloorDbfs, -45.0, "micNoiseFloorDbfs=\(profile.summary.micNoiseFloorDbfs)")

        // Verify TinyResidualMLP scalar/pointer/batch inference parity and [0, 1] clamping.
        let sampleFeats: [Float] = [-5.0, 1.2, 0.8, 2.5, 1.5, 0.6, -2.0, -9.0]
        let pScalar = profile.mlp.predict8(
            sampleFeats[0], sampleFeats[1], sampleFeats[2], sampleFeats[3],
            sampleFeats[4], sampleFeats[5], sampleFeats[6], sampleFeats[7]
        )
        let pPtr = sampleFeats.withUnsafeBufferPointer { profile.mlp.predict(features: $0.baseAddress!) }
        XCTAssertEqual(pScalar, pPtr, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(pScalar, 0.0)
        XCTAssertLessThanOrEqual(pScalar, 1.0)
        var ws = try XCTUnwrap(TinyResidualMLP.BatchWorkspace(mlp: profile.mlp, maxCount: 1))
        for d in 0..<TinyResidualMLP.inputDim {
            ws.xNorm[d] = TinyResidualMLP.clampFeature((sampleFeats[d] - ws.mean[d]) * ws.invStd[d])
        }
        var batchOut = [Float](repeating: -1.0, count: 1)
        ws.predictStandardized(count: 1, into: &batchOut)
        XCTAssertEqual(batchOut[0], pScalar, accuracy: 1e-5)

        // Atomic save / load / size / latestProfile / delete round-trip.
        try SpeakerAcousticProfileStore.save(profile, directoryURL: dir)
        let savedURL = SpeakerAcousticProfileStore.profileURL(fingerprint: fp, directoryURL: dir)
        let attrs = try FileManager.default.attributesOfItem(atPath: savedURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? Int.max
        XCTAssertLessThan(fileSize, 400_000, "Encoded profile size was \(fileSize) bytes")

        let loaded = try XCTUnwrap(SpeakerAcousticProfileStore.load(fingerprint: fp, directoryURL: dir))
        XCTAssertEqual(loaded, profile)

        // Path traversal sanitization.
        let unsafeURL = SpeakerAcousticProfileStore.profileURL(fingerprint: "../../etc/passwd!", directoryURL: dir)
        XCTAssertEqual(unsafeURL.deletingLastPathComponent().standardizedFileURL, dir.standardizedFileURL)
        XCTAssertTrue(unsafeURL.lastPathComponent.hasSuffix(".json"))

        // latestProfile chooses newest timestamp and ignores corrupt JSON.
        try Data("not-valid-json".utf8).write(to: dir.appendingPathComponent("corrupt.json"))
        let newerSummary = SpeakerAcousticProfileSummary(
            fingerprint: "deadbeef01234567",
            createdAtISO8601: "2099-01-01T00:00:00.000Z",
            nominalDelayMs: profile.summary.nominalDelayMs,
            nominalLagSamples48: profile.summary.nominalLagSamples48,
            measuredDriftPpm: profile.summary.measuredDriftPpm,
            micNoiseFloorDbfs: profile.summary.micNoiseFloorDbfs,
            erleLinearNonlinearDb: profile.summary.erleLinearNonlinearDb,
            erleTotalDb: profile.summary.erleTotalDb
        )
        let newerProfile = SpeakerAcousticProfile(
            summary: newerSummary,
            micNoisePowerBins: profile.micNoisePowerBins,
            weightsRe: profile.weightsRe,
            weightsIm: profile.weightsIm,
            mlp: profile.mlp
        )
        try SpeakerAcousticProfileStore.save(newerProfile, directoryURL: dir)
        XCTAssertEqual(SpeakerAcousticProfileStore.latestProfile(directoryURL: dir), newerProfile)

        try SpeakerAcousticProfileStore.delete(fingerprint: newerSummary.fingerprint, directoryURL: dir)
        XCTAssertNil(SpeakerAcousticProfileStore.load(fingerprint: newerSummary.fingerprint, directoryURL: dir))
        XCTAssertEqual(SpeakerAcousticProfileStore.latestProfile(directoryURL: dir), profile)

        try SpeakerAcousticProfileStore.delete(fingerprint: fp, directoryURL: dir)
        XCTAssertNil(SpeakerAcousticProfileStore.load(fingerprint: fp, directoryURL: dir))

        // Invalid sample rate / too-short audio throw invalidAudio.
        XCTAssertThrowsError(try SpeakerAcousticProfileTrainer.train(
            micSamples: Array(mic.prefix(48_000)),
            refLeft: Array(refL.prefix(48_000)),
            refRight: Array(refR.prefix(48_000)),
            sampleRateHz: sr,
            fingerprint: fp
        )) { error in
            if case EchoCancellationError.invalidAudio = error { } else {
                XCTFail("Expected invalidAudio, got \(error)")
            }
        }
        XCTAssertThrowsError(try SpeakerAcousticProfileTrainer.train(
            micSamples: mic,
            refLeft: refL,
            refRight: refR,
            sampleRateHz: 44_100,
            fingerprint: fp
        )) { error in
            if case EchoCancellationError.invalidAudio = error { } else {
                XCTFail("Expected invalidAudio, got \(error)")
            }
        }

        // Verify delay-matched profile is accepted & applied in OfflineEchoCanceller on the same speaker model.
        let takeFrames = 6 * sr
        var takeBgmL = [Float](repeating: 0.0, count: takeFrames)
        var takeBgmR = [Float](repeating: 0.0, count: takeFrames)
        for i in 0..<takeFrames {
            let m = 0.22 * Double(rng.nextSignedFloat())
            let s = 0.10 * Double(rng.nextSignedFloat())
            takeBgmL[i] = Float(m + s)
            takeBgmR[i] = Float(m - s)
        }
        let takeConv = convolveStereoRIR(left: takeBgmL, right: takeBgmR, hL: hL, hR: hR)
        var takeEnvSq = 0.0
        var takeMic = [Float](repeating: 0.0, count: takeFrames)
        for i in 0..<takeFrames {
            let lin: Double
            if i >= delaySamples {
                let srcIdx = i - delaySamples
                let xm = 0.5 * Double(takeBgmL[srcIdx] + takeBgmR[srcIdx])
                let xs = 0.5 * Double(takeBgmL[srcIdx] - takeBgmR[srcIdx])
                takeEnvSq = envAlpha * takeEnvSq + envOneMinus * 0.5 * (xm * xm + xs * xs)
                lin = Double(takeConv[srcIdx])
            } else {
                takeEnvSq *= envAlpha
                lin = 0.0
            }
            let comp = lin / (1.0 + 2.5 * sqrt(max(0.0, takeEnvSq)))
            let nl = comp - 0.12 * comp * comp * comp
            takeMic[i] = Float(nl + noiseAmp * Double(rng.nextSignedFloat()))
        }
        let vocalURL = dir.appendingPathComponent("take_vocal.wav")
        let bgmURL = dir.appendingPathComponent("take_bgm.wav")
        let outURL = dir.appendingPathComponent("take_clean.wav")
        try WavFloat32Writer.writeMono(takeMic, sampleRateHz: sr, to: vocalURL)
        try WavFloat32Writer.writeStereo(left: takeBgmL, right: takeBgmR, sampleRateHz: sr, to: bgmURL)

        let aecRes = try await OfflineEchoCanceller().cancelEcho(
            vocalURL: vocalURL,
            bgmURL: bgmURL,
            outputURL: outURL,
            options: EchoCancellationOptions(acousticProfile: loaded)
        )
        XCTAssertTrue(aecRes.detectedBleed)
        XCTAssertTrue(aecRes.usedAcousticProfile)
        XCTAssertGreaterThanOrEqual(aecRes.erleDb, 20.0, "profile-assisted erleDb=\(aecRes.erleDb)")
    }

    func testOfflineEchoCancellerCompensatesClockDriftAndUsesOriginalSingerReference() async throws {
        let dir = try makeTempDir("drift-orig")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sr = 48_000
        let totalFrames = 16 * sr // 768,000 frames (16.0 s)
        let rirLen = 2_400        // 50.0 ms
        let lag0 = 2_160.0        // +45.0 ms
        let driftSlope = 40e-6    // +40 ppm
        let twoPi = 2.0 * Double.pi

        var rng = ProfileTestRNG(seed: 0x0D1F_7400_2026_1600)
        var instL = [Float](repeating: 0.0, count: totalFrames)
        var instR = [Float](repeating: 0.0, count: totalFrames)
        var bgmL = [Float](repeating: 0.0, count: totalFrames)
        var bgmR = [Float](repeating: 0.0, count: totalFrames)
        var lpL = 0.0
        var lpR = 0.0

        for i in 0..<totalFrames {
            let t = Double(i) / Double(sr)
            lpL = 0.65 * lpL + 0.35 * Double(rng.nextSignedFloat())
            lpR = 0.65 * lpR + 0.35 * Double(rng.nextSignedFloat())
            let iL = 0.28 * lpL
            let iR = 0.28 * lpR
            instL[i] = Float(iL)
            instR[i] = Float(iR)

            var origSinger = 0.0
            if i >= sr && i < 15 * sr {
                let env = 0.55 + 0.45 * sin(twoPi * 2.2 * t)
                origSinger = env * (
                    0.24 * sin(twoPi * 523.25 * t)
                    + 0.14 * sin(twoPi * 1_046.50 * t)
                    + 0.08 * sin(twoPi * 1_569.75 * t)
                    + 0.04 * sin(twoPi * 2_093.00 * t)
                )
            }
            bgmL[i] = Float(iL + origSinger)
            bgmR[i] = Float(iR + origSinger)
        }

        // Asymmetric 50 ms stereo RIR.
        var hL = [Float](repeating: 0.0, count: rirLen)
        var hR = [Float](repeating: 0.0, count: rirLen)
        hL[0] = 0.48
        hR[0] = 0.36
        for k in 1..<rirLen {
            let envL = exp(-Double(k) / 340.0)
            let envR = exp(-Double(k) / 420.0)
            hL[k] = Float(0.028 * envL * Double(rng.nextSignedFloat()))
            hR[k] = Float(0.025 * envR * Double(rng.nextSignedFloat()))
        }

        let convEcho = convolveStereoRIR(left: bgmL, right: bgmR, hL: hL, hR: hR)

        // Apply +40 ppm clock skew + 2,160-sample nominal delay via cubic interpolation.
        let singStart = 6 * sr
        let singEnd = 10 * sr
        var cleanVocal = [Float](repeating: 0.0, count: totalFrames)
        for i in singStart..<singEnd {
            let pos = i - singStart
            let len = singEnd - singStart
            let ramp = min(1.0, Double(min(pos, len - 1 - pos)) / 2_400.0)
            let t = Double(i) / Double(sr)
            cleanVocal[i] = Float(ramp * (
                0.28 * sin(twoPi * 329.63 * t)
                + 0.14 * sin(twoPi * 659.25 * t)
                + 0.07 * sin(twoPi * 988.88 * t)
            ))
        }

        var mic = [Float](repeating: 0.0, count: totalFrames)
        for n in 0..<totalFrames {
            let srcPos = Double(n) - (lag0 + driftSlope * Double(n))
            let skewedEcho = Double(sampleCatmullRom(convEcho, at: srcPos))
            mic[n] = Float(Double(cleanVocal[n]) + skewedEcho)
        }

        let vocalURL = dir.appendingPathComponent("vocal_raw.wav")
        let bgmURL = dir.appendingPathComponent("bgm_raw.wav")
        let instURL = dir.appendingPathComponent("bgm_inst.wav")
        let outURL = dir.appendingPathComponent("vocal_clean.wav")
        try WavFloat32Writer.writeMono(mic, sampleRateHz: sr, to: vocalURL)
        try WavFloat32Writer.writeStereo(left: bgmL, right: bgmR, sampleRateHz: sr, to: bgmURL)
        try WavFloat32Writer.writeStereo(left: instL, right: instR, sampleRateHz: sr, to: instURL)

        let result = try await OfflineEchoCanceller().cancelEcho(
            vocalURL: vocalURL,
            bgmURL: bgmURL,
            outputURL: outURL,
            options: EchoCancellationOptions(bgmInstrumentalURL: instURL)
        )

        XCTAssertTrue(result.detectedBleed, "Expected bleed detection, peakZ=\(result.peakZScore)")
        XCTAssertEqual(result.measuredDriftPpm, 40.0, accuracy: 10.0, "measuredDriftPpm=\(result.measuredDriftPpm)")
        XCTAssertGreaterThanOrEqual(result.erleDb, 14.0, "erleDb=\(result.erleDb)")
        XCTAssertEqual(result.outputFrameCount, totalFrames)
        XCTAssertEqual(result.outputURL, outURL)
        XCTAssertFalse(result.usedAcousticProfile)

        let cleaned = try OfflineAudioIO.readMonoNative(from: outURL)
        XCTAssertEqual(cleaned.sourceFrameCount, totalFrames)

        // Original-singer-only pause segment (2..5 s) must drop by >= 18 dB.
        let pStart = 2 * sr
        let pEnd = 5 * sr
        var rawPauseE = 0.0
        var outPauseE = 0.0
        for i in pStart..<pEnd {
            let m = Double(mic[i])
            let o = Double(cleaned.samples[i])
            rawPauseE += m * m
            outPauseE += o * o
        }
        let pauseDropDb = 10.0 * log10((rawPauseE + 1e-15) / (outPauseE + 1e-15))
        XCTAssertGreaterThanOrEqual(pauseDropDb, 18.0, "Original-singer-only pause drop was \(pauseDropDb) dB")

        // User singing RMS (6.2..9.8 s) preserved within [0.7, 1.3]x.
        let sStart = Int(6.2 * Double(sr))
        let sEnd = Int(9.8 * Double(sr))
        var cleanE = 0.0
        var outE = 0.0
        for i in sStart..<sEnd {
            let c = Double(cleanVocal[i])
            let o = Double(cleaned.samples[i])
            cleanE += c * c
            outE += o * o
        }
        let cleanRMS = sqrt(cleanE / Double(sEnd - sStart))
        let outRMS = sqrt(outE / Double(sEnd - sStart))
        XCTAssertGreaterThanOrEqual(outRMS, 0.7 * cleanRMS, "Singing RMS dropped from \(cleanRMS) to \(outRMS)")
        XCTAssertLessThanOrEqual(outRMS, 1.3 * cleanRMS, "Singing RMS inflated from \(cleanRMS) to \(outRMS)")
    }

    func testZeroDriftStereoPanningDoesNotTriggerFalseClockDriftAndSuppressesInterWordOriginalSinger() async throws {
        let dir = try makeTempDir("zero-drift-panning")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sr = 48_000
        let totalFrames = 28 * sr // >= 24 s so 16 s local linear refinement runs
        let rirLen = 2_400        // 50 ms
        let lagL = 2_289          // ~47.69 ms (left speaker)
        let lagR = 2_302          // ~47.96 ms (right speaker, +13 samples like asymmetric laptop array)
        let twoPi = 2.0 * Double.pi

        var rng = ProfileTestRNG(seed: 0x2289_2302_2026_2800)
        var instL = [Float](repeating: 0.0, count: totalFrames)
        var instR = [Float](repeating: 0.0, count: totalFrames)
        var bgmL = [Float](repeating: 0.0, count: totalFrames)
        var bgmR = [Float](repeating: 0.0, count: totalFrames)
        var lpM = 0.0
        var lpS = 0.0

        for i in 0..<totalFrames {
            let t = Double(i) / Double(sr)
            lpM = 0.60 * lpM + 0.40 * Double(rng.nextSignedFloat())
            lpS = 0.60 * lpS + 0.40 * Double(rng.nextSignedFloat())
            // Alternating left/right panned instrumental every 4 s; louder chorus in 14..28 s.
            let isChorus = i >= 14 * sr
            let level = isChorus ? 0.34 : 0.16
            let pan = 0.5 + 0.5 * sin(twoPi * 0.125 * t) // 0..1
            let iL = level * ((0.55 + 0.45 * (1.0 - pan)) * lpM + 0.30 * lpS)
            let iR = level * ((0.55 + 0.45 * pan) * lpM - 0.30 * lpS)
            instL[i] = Float(iL)
            instR[i] = Float(iR)

            var origSinger = 0.0
            if i >= sr && i < 27 * sr {
                let env = (isChorus ? 1.25 : 0.65) * (0.60 + 0.40 * sin(twoPi * 1.8 * t))
                origSinger = env * (
                    0.20 * sin(twoPi * 523.25 * t)
                    + 0.12 * sin(twoPi * 1_046.50 * t)
                    + 0.07 * sin(twoPi * 1_569.75 * t)
                    + 0.04 * sin(twoPi * 2_093.00 * t)
                )
            }
            bgmL[i] = Float(iL + origSinger)
            bgmR[i] = Float(iR + origSinger)
        }

        // Asymmetric 50 ms stereo RIRs (shifted independently by lagL vs lagR).
        var hL = [Float](repeating: 0.0, count: rirLen)
        var hR = [Float](repeating: 0.0, count: rirLen)
        hL[0] = 0.50
        hR[0] = 0.42
        for k in 1..<rirLen {
            let envL = exp(-Double(k) / 360.0)
            let envR = exp(-Double(k) / 410.0)
            hL[k] = Float(0.025 * envL * Double(rng.nextSignedFloat()))
            hR[k] = Float(0.022 * envR * Double(rng.nextSignedFloat()))
        }
        let zeroH = [Float](repeating: 0.0, count: rirLen)
        let convL = convolveStereoRIR(left: bgmL, right: bgmR, hL: hL, hR: zeroH)
        let convR = convolveStereoRIR(left: bgmL, right: bgmR, hL: zeroH, hR: hR)

        // Two user singing phrases separated by a 0.30 s (18.0..18.30 s) inter-word breath gap.
        var cleanVocal = [Float](repeating: 0.0, count: totalFrames)
        let phrases: [(Int, Int)] = [
            (Int(16.0 * Double(sr)), Int(18.0 * Double(sr))),
            (Int(18.30 * Double(sr)), Int(20.30 * Double(sr))),
        ]
        for (pStart, pEnd) in phrases {
            let len = pEnd - pStart
            for i in pStart..<pEnd {
                let pos = i - pStart
                let ramp = min(1.0, Double(min(pos, len - 1 - pos)) / 960.0) // 20 ms fade
                let t = Double(i) / Double(sr)
                cleanVocal[i] = Float(ramp * (
                    0.28 * sin(twoPi * 330.0 * t)
                    + 0.14 * sin(twoPi * 660.0 * t)
                    + 0.07 * sin(twoPi * 990.0 * t)
                ))
            }
        }

        // Apply Smart-Amp dynamic gain compression shift in chorus (14..28 s), exact 0.0 ppm drift.
        var mic = [Float](repeating: 0.0, count: totalFrames)
        var envSq = 0.0
        let envAlpha = exp(-1.0 / (0.035 * Double(sr)))
        for i in 0..<totalFrames {
            let eL = i >= lagL ? Double(convL[i - lagL]) : 0.0
            let eR = i >= lagR ? Double(convR[i - lagR]) : 0.0
            let lin = eL + eR
            envSq = envAlpha * envSq + (1.0 - envAlpha) * lin * lin
            let comp = lin / (1.0 + (i >= 14 * sr ? 1.1 : 0.35) * sqrt(max(0.0, envSq)))
            mic[i] = Float(Double(cleanVocal[i]) + comp)
        }

        let vocalURL = dir.appendingPathComponent("vocal_raw.wav")
        let bgmURL = dir.appendingPathComponent("bgm_raw.wav")
        let instURL = dir.appendingPathComponent("bgm_inst.wav")
        let outURL = dir.appendingPathComponent("vocal_clean.wav")
        try WavFloat32Writer.writeMono(mic, sampleRateHz: sr, to: vocalURL)
        try WavFloat32Writer.writeStereo(left: bgmL, right: bgmR, sampleRateHz: sr, to: bgmURL)
        try WavFloat32Writer.writeStereo(left: instL, right: instR, sampleRateHz: sr, to: instURL)

        let result = try await OfflineEchoCanceller().cancelEcho(
            vocalURL: vocalURL,
            bgmURL: bgmURL,
            outputURL: outURL,
            options: EchoCancellationOptions(bgmInstrumentalURL: instURL)
        )

        XCTAssertTrue(result.detectedBleed, "Expected bleed detection, peakZ=\(result.peakZScore)")
        XCTAssertEqual(result.measuredDriftPpm, 0.0, accuracy: 0.01, "False drift triggered: \(result.measuredDriftPpm) ppm")
        XCTAssertEqual(Double(result.estimatedDelaySamples), 2_289.0, accuracy: 16.0, "delaySamples=\(result.estimatedDelaySamples)")

        let cleaned = try OfflineAudioIO.readMonoNative(from: outURL)
        XCTAssertEqual(cleaned.sourceFrameCount, totalFrames)

        func dropDb(startSec: Double, endSec: Double) -> Double {
            let s = Int(startSec * Double(sr))
            let e = Int(endSec * Double(sr))
            var rawE = 0.0
            var outE = 0.0
            for i in s..<e {
                let m = Double(mic[i])
                let o = Double(cleaned.samples[i])
                rawE += m * m
                outE += o * o
            }
            return 10.0 * log10((rawE + 1e-15) / (outE + 1e-15))
        }

        let chorusDrop = dropDb(startSec: 22.0, endSec: 25.0)
        XCTAssertGreaterThanOrEqual(chorusDrop, 22.0, "Chorus pause drop was \(chorusDrop) dB")

        let gapDrop = dropDb(startSec: 18.05, endSec: 18.25)
        XCTAssertGreaterThanOrEqual(gapDrop, 18.0, "Short 0.30 s inter-word gap drop was \(gapDrop) dB")

        let sStart = Int(16.2 * Double(sr))
        let sEnd = Int(17.8 * Double(sr))
        var cleanE = 0.0
        var dot = 0.0
        for i in sStart..<sEnd {
            let c = Double(cleanVocal[i])
            let o = Double(cleaned.samples[i])
            cleanE += c * c
            dot += c * o
        }
        let proj = dot / (cleanE + 1e-15)
        XCTAssertGreaterThanOrEqual(proj, 0.78, "Active singing projection ratio dropped to \(proj)")
        XCTAssertLessThanOrEqual(proj, 1.22, "Active singing projection ratio inflated to \(proj)")
    }

    func testCrossModeProfileLagOffsetAndNeuralHandoffEliminatesPhantomEchoAndPreservesSingingSpectrum() async throws {
        let dir = try makeTempDir("cross-mode-neural-handoff")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sr = 48_000
        let (calRefL, calRefR) = SpeakerCalibrationStimulus.generateStereo48k()
        let calFrames = calRefL.count
        let rirLen = 2_400 // 50 ms
        let calLag = 2_194 // simulates .filePlayback calibration lag
        let takeLag = 2_257 // +63 samples cross-mode shift (.systemPassthrough)

        var rng = ProfileTestRNG(seed: 0x2194_2257_2026_2600)
        var hL = [Float](repeating: 0.0, count: rirLen)
        var hR = [Float](repeating: 0.0, count: rirLen)
        hL[0] = 0.45
        hR[0] = 0.38
        for k in 1..<rirLen {
            let envL = exp(-Double(k) / 380.0)
            let envR = exp(-Double(k) / 420.0)
            hL[k] = Float(0.022 * envL * Double(rng.nextSignedFloat()))
            hR[k] = Float(0.020 * envR * Double(rng.nextSignedFloat()))
        }

        let calConv = convolveStereoRIR(left: calRefL, right: calRefR, hL: hL, hR: hR)
        let calNoiseAmp = sqrt(3.0) * pow(10.0, -56.0 / 20.0)
        var calMic = [Float](repeating: 0.0, count: calFrames)
        for i in 0..<calFrames {
            let e = i >= calLag ? Double(calConv[i - calLag]) : 0.0
            calMic[i] = Float(e + calNoiseAmp * Double(rng.nextSignedFloat()))
        }

        let profile = try SpeakerAcousticProfileTrainer.train(
            micSamples: calMic,
            refLeft: calRefL,
            refRight: calRefR,
            sampleRateHz: sr,
            fingerprint: "0123456789abcdef",
            silenceSeconds: 2.5
        )
        XCTAssertEqual(profile.summary.nominalLagSamples48, calLag, accuracy: 2)

        // Synthesize a 10 s recording at takeLag = calLag + 63 with 1.25x speaker gain and
        // rich active singing spanning 330..5280 Hz (including 2.5..6 kHz presence harmonics).
        let takeFrames = 10 * sr
        var bgmL = [Float](repeating: 0.0, count: takeFrames)
        var bgmR = [Float](repeating: 0.0, count: takeFrames)
        var lpL = 0.0
        var lpR = 0.0
        for i in 0..<takeFrames {
            lpL = 0.65 * lpL + 0.35 * Double(rng.nextSignedFloat())
            lpR = 0.65 * lpR + 0.35 * Double(rng.nextSignedFloat())
            bgmL[i] = Float(0.20 * lpL)
            bgmR[i] = Float(0.20 * lpR)
        }
        let takeConv = convolveStereoRIR(left: bgmL, right: bgmR, hL: hL, hR: hR)

        let singStart = 4 * sr
        let singEnd = 8 * sr
        let twoPi = 2.0 * Double.pi
        var cleanVocal = [Float](repeating: 0.0, count: takeFrames)
        var highHarmonicOnly = [Float](repeating: 0.0, count: takeFrames)
        for i in singStart..<singEnd {
            let pos = i - singStart
            let len = singEnd - singStart
            let ramp = min(1.0, Double(min(pos, len - 1 - pos)) / 2_400.0)
            let t = Double(i) / Double(sr)
            let lowMid = 0.22 * sin(twoPi * 330.0 * t)
                + 0.14 * sin(twoPi * 660.0 * t)
                + 0.09 * sin(twoPi * 1_320.0 * t)
            let highPres = 0.07 * sin(twoPi * 2_970.0 * t)
                + 0.05 * sin(twoPi * 4_290.0 * t)
                + 0.03 * sin(twoPi * 5_280.0 * t)
            cleanVocal[i] = Float(ramp * (lowMid + highPres))
            highHarmonicOnly[i] = Float(ramp * highPres)
        }

        var takeMic = [Float](repeating: 0.0, count: takeFrames)
        for i in 0..<takeFrames {
            let echo = i >= takeLag ? (1.25 * Double(takeConv[i - takeLag])) : 0.0
            takeMic[i] = Float(Double(cleanVocal[i]) + echo + calNoiseAmp * Double(rng.nextSignedFloat()))
        }

        let vocalURL = dir.appendingPathComponent("vocal_raw.wav")
        let bgmURL = dir.appendingPathComponent("bgm_raw.wav")
        let outURL = dir.appendingPathComponent("vocal_aec_neural.wav")
        try WavFloat32Writer.writeMono(takeMic, sampleRateHz: sr, to: vocalURL)
        try WavFloat32Writer.writeStereo(left: bgmL, right: bgmR, sampleRateHz: sr, to: bgmURL)

        let result = try await OfflineEchoCanceller().cancelEcho(
            vocalURL: vocalURL,
            bgmURL: bgmURL,
            outputURL: outURL,
            options: EchoCancellationOptions(
                acousticProfile: profile,
                preserveNaturalResidualForNeuralStage: true
            )
        )

        XCTAssertTrue(result.detectedBleed)
        XCTAssertTrue(result.usedAcousticProfile, "Cross-mode profile within 100 ms must be accepted")
        XCTAssertEqual(result.estimatedDelaySamples, takeLag, accuracy: 3)
        XCTAssertGreaterThanOrEqual(result.erleDb, 16.0, "Stage 1 additive ERLE was \(result.erleDb) dB")

        let cleaned = try OfflineAudioIO.readMonoNative(from: outURL)
        XCTAssertEqual(cleaned.sourceFrameCount, takeFrames)

        // Verify zero phantom echo injection at calibration lag (2194) during non-singing 1..3 s.
        func lagCorrAbs(_ sig: [Float], lag: Int, start: Int, end: Int) -> Double {
            var acc = 0.0
            var refE = 0.0
            for i in start..<end where i >= lag {
                let ref = 0.5 * Double(bgmL[i - lag] + bgmR[i - lag])
                acc += Double(sig[i]) * ref
                refE += ref * ref
            }
            return abs(acc) / (sqrt(refE) + 1e-12)
        }
        let rawAtTrueLag = lagCorrAbs(takeMic, lag: takeLag, start: sr, end: 3 * sr)
        let cleanAtPhantomLag = lagCorrAbs(cleaned.samples, lag: calLag, start: sr, end: 3 * sr)
        XCTAssertLessThan(
            cleanAtPhantomLag,
            0.08 * rawAtTrueLag,
            "Phantom echo detected at calibration lag \(calLag): \(cleanAtPhantomLag) vs raw \(rawAtTrueLag)"
        )

        // Verify active singing projection (both broadband and 2.5..6 kHz presence harmonics) is distortionless.
        let s0 = Int(4.3 * Double(sr))
        let s1 = Int(7.7 * Double(sr))
        var cleanE = 0.0
        var dot = 0.0
        var hiE = 0.0
        var hiDot = 0.0
        for i in s0..<s1 {
            let c = Double(cleanVocal[i])
            let h = Double(highHarmonicOnly[i])
            let o = Double(cleaned.samples[i])
            cleanE += c * c
            dot += c * o
            hiE += h * h
            hiDot += h * o
        }
        let broadbandProj = dot / (cleanE + 1e-15)
        let highBandProj = hiDot / (hiE + 1e-15)
        XCTAssertGreaterThanOrEqual(broadbandProj, 0.90, "Broadband singing projection dropped to \(broadbandProj)")
        XCTAssertLessThanOrEqual(broadbandProj, 1.10, "Broadband singing projection inflated to \(broadbandProj)")
        XCTAssertGreaterThanOrEqual(highBandProj, 0.85, "2.5-6 kHz harmonic presence dropped to \(highBandProj)")
        XCTAssertLessThanOrEqual(highBandProj, 1.15, "2.5-6 kHz harmonic presence inflated to \(highBandProj)")
    }
}
