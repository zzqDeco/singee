// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeAppleML
import SingeeAssets
import XCTest

final class VoxGlueEngineTests: XCTestCase {
    func testCatalogRegistersDualVoxGlueV4PacksWithNonCommercialGovernance() {
        let general = ModelPackCatalog.entry(for: ModelPackCatalog.voxglueGeneralID)
        let dfnet3 = ModelPackCatalog.entry(for: ModelPackCatalog.voxglueDfnet3ID)
        let fcpe = ModelPackCatalog.entry(for: ModelPackCatalog.pitchFcpeID)
        let voxtune = ModelPackCatalog.entry(for: ModelPackCatalog.pitchVoxtuneID)

        XCTAssertEqual(ModelPackCatalog.all.count, 6)
        XCTAssertNotNil(general)
        XCTAssertNotNil(dfnet3)
        XCTAssertNotNil(fcpe)
        XCTAssertNotNil(voxtune)
        XCTAssertEqual(general?.descriptor.version, "0.5.0")
        XCTAssertEqual(dfnet3?.descriptor.version, "0.5.0")
        XCTAssertEqual(general?.descriptor.weightsLicense, "CC BY-NC-SA 4.0")
        XCTAssertEqual(dfnet3?.descriptor.weightsLicense, "CC BY-NC-SA 4.0")
        XCTAssertEqual(general?.descriptor.nonCommercialOnly, true)
        XCTAssertEqual(dfnet3?.descriptor.nonCommercialOnly, true)
        XCTAssertEqual(fcpe?.descriptor.version, "1.0.0")
        XCTAssertEqual(fcpe?.descriptor.weightsLicense, "MIT")
        XCTAssertEqual(fcpe?.descriptor.nonCommercialOnly, false)
        XCTAssertEqual(voxtune?.descriptor.version, "2.3.1")
        XCTAssertEqual(voxtune?.descriptor.weightsLicense, "CC BY-NC-SA 4.0")
        XCTAssertEqual(voxtune?.descriptor.nonCommercialOnly, true)
    }

    func testVoxTuneConfigDecodingAndInvalidInputGuard() async throws {
        let nested = Data("""
        {
          "audio": { "windowFrames": 1000 },
          "features": { "dim": 36, "controlsDim": 4 }
        }
        """.utf8)
        let decodedNested = try JSONDecoder().decode(VoxTuneModelConfig.self, from: nested)
        XCTAssertEqual(decodedNested.windowFrames, 1000)
        XCTAssertEqual(decodedNested.overlapFrames, 200)
        XCTAssertEqual(decodedNested.featureDim, 36)
        XCTAssertEqual(decodedNested.controlsDim, 4)
        XCTAssertEqual(decodedNested.featuresInputName, "features")
        XCTAssertEqual(decodedNested.controlsInputName, "controls")
        XCTAssertEqual(decodedNested.deltaOutputName, "delta_cents")
        XCTAssertEqual(decodedNested.boundaryOutputName, "note_boundary_probs")
        XCTAssertEqual(decodedNested.centerDeltaOutputName, "note_center_delta_cents")
        XCTAssertEqual(decodedNested.functionName, "main")

        let nestedV2 = Data("""
        {
          "audio": { "windowFrames": 4000, "overlapFrames": 800 },
          "features": { "dim": 64, "controlsDim": 4 }
        }
        """.utf8)
        let decodedV2 = try JSONDecoder().decode(VoxTuneModelConfig.self, from: nestedV2)
        XCTAssertEqual(decodedV2.windowFrames, 4000)
        XCTAssertEqual(decodedV2.overlapFrames, 800)
        XCTAssertEqual(decodedV2.featureDim, 64)

        let flat = Data("{\"windowFrames\": 512, \"featureDim\": 36, \"controlsDim\": 4}".utf8)
        let decodedFlat = try JSONDecoder().decode(VoxTuneModelConfig.self, from: flat)
        XCTAssertEqual(decodedFlat.windowFrames, 512)
        XCTAssertEqual(decodedFlat.overlapFrames, 102)

        #if canImport(CoreAI)
        let runner = CoreAIVoxTuneEngine()
        do {
            _ = try await runner.predictPitchBytes(
                featuresF32Le: Data([1, 2, 3, 4]),
                controlsF32Le: Data(repeating: 0, count: 16),
                windowCount: 1,
                modelURL: URL(fileURLWithPath: "/nonexistent/model.aimodel"),
                config: decodedNested
            )
            XCTFail("Expected invalidInput error for mismatched feature buffer size")
        } catch let err as VoxTuneError {
            if case .invalidInput = err {
                // Expected.
            } else {
                XCTFail("Unexpected VoxTuneError: \(err)")
            }
        }
        #endif
    }

    func testModelPackManagerResolvesVoxTuneConfigFilename() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent(
            "singee-voxtune-pack-test-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: tempRoot) }

        let srcPack = tempRoot.appendingPathComponent("src_pack", isDirectory: true)
        let srcModel = srcPack.appendingPathComponent("model.aimodel", isDirectory: true)
        try fm.createDirectory(at: srcModel, withIntermediateDirectories: true)
        try Data("stub-voxtune-aimodel".utf8).write(to: srcModel.appendingPathComponent("weights.bin"))
        let cfgData = Data("{\"audio\": {\"windowFrames\": 1000}, \"features\": {\"dim\": 36, \"controlsDim\": 4}}\n".utf8)
        try cfgData.write(to: srcPack.appendingPathComponent("voxtune_config.json"))

        let manager = ModelPackManager(baseDirectory: tempRoot.appendingPathComponent("store", isDirectory: true))
        let entry = try XCTUnwrap(ModelPackCatalog.entry(for: ModelPackCatalog.pitchVoxtuneID))
        let pending = try await manager.importLocalModel(from: srcPack, for: entry, acceptLicense: false)
        XCTAssertEqual(pending, .installedPendingLicense)

        let ready = try manager.acceptLicense(for: entry.id)
        guard case let .ready(modelURL, configURL) = ready else {
            return XCTFail("Expected ready state, got \(ready)")
        }
        XCTAssertTrue(fm.fileExists(atPath: modelURL.path))
        XCTAssertEqual(configURL?.lastPathComponent, "voxtune_config.json")
    }

    func testFcpeConfigDecodingAndInvalidInputGuard() async throws {
        let partial = Data("{\"windowFrames\": 1000, \"melBins\": 128}".utf8)
        let decoded = try JSONDecoder().decode(FcpeModelConfig.self, from: partial)
        XCTAssertEqual(decoded.windowFrames, 1000)
        XCTAssertEqual(decoded.melBins, 128)
        XCTAssertEqual(decoded.outBins, 360)
        XCTAssertEqual(decoded.inputTensorName, "mel")
        XCTAssertEqual(decoded.outputTensorName, "pitch_probs")
        XCTAssertEqual(decoded.functionName, "main")

        #if canImport(CoreAI)
        let runner = CoreAIFcpeEngine()
        do {
            _ = try await runner.predictProbsBytes(
                melF32Le: Data([1, 2, 3, 4]),
                windowCount: 1,
                modelURL: URL(fileURLWithPath: "/nonexistent/model.aimodel"),
                config: decoded
            )
            XCTFail("Expected invalidInput error for mismatched mel buffer size")
        } catch let err as FcpeError {
            if case .invalidInput = err {
                // Expected.
            } else {
                XCTFail("Unexpected FcpeError: \(err)")
            }
        }
        #endif
    }

    func testVoxGlueConfigDecodesFullAndPartialJSON() throws {
        let partial = Data("{\"windowFrames\": 500, \"inputFeatureDim\": 171}".utf8)
        let decoded = try JSONDecoder().decode(VoxGlueModelConfig.self, from: partial)
        XCTAssertEqual(decoded.windowFrames, 500)
        XCTAssertEqual(decoded.inputFeatureDim, 171)
        XCTAssertEqual(decoded.vocalEqFrames, 25)
        XCTAssertEqual(decoded.numGlobalParams, 10)
        XCTAssertEqual(decoded.inputTensorName, "features")
        XCTAssertEqual(decoded.riderOutputName, "rider_db")
        XCTAssertEqual(decoded.vocalEqOutputName, "vocal_eq_db")
        XCTAssertEqual(decoded.bgmMidCutOutputName, "bgm_mid_cut_db")
        XCTAssertEqual(decoded.globalParamsOutputName, "global_params")
        XCTAssertEqual(decoded.functionName, "main")

        let v5 = Data("{\"windowFrames\": 500, \"inputFeatureDim\": 171, \"numGlobalParams\": 13}".utf8)
        let decodedV5 = try JSONDecoder().decode(VoxGlueModelConfig.self, from: v5)
        XCTAssertEqual(decodedV5.numGlobalParams, 13)
    }

    func testModelPackManagerResolvesVoxGlueConfigFilename() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent(
            "singee-voxglue-pack-test-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: tempRoot) }

        let srcPack = tempRoot.appendingPathComponent("src_pack", isDirectory: true)
        let srcModel = srcPack.appendingPathComponent("model.aimodel", isDirectory: true)
        try fm.createDirectory(at: srcModel, withIntermediateDirectories: true)
        try Data("stub-aimodel-payload".utf8).write(to: srcModel.appendingPathComponent("weights.bin"))
        let cfgData = Data("{\"windowFrames\": 500, \"inputFeatureDim\": 171}\n".utf8)
        try cfgData.write(to: srcPack.appendingPathComponent("voxglue_config.json"))

        let manager = ModelPackManager(baseDirectory: tempRoot.appendingPathComponent("store", isDirectory: true))
        let entry = try XCTUnwrap(ModelPackCatalog.entry(for: ModelPackCatalog.voxglueGeneralID))
        let pending = try await manager.importLocalModel(from: srcPack, for: entry, acceptLicense: false)
        XCTAssertEqual(pending, .installedPendingLicense)

        let ready = try manager.acceptLicense(for: entry.id)
        guard case let .ready(modelURL, configURL) = ready else {
            return XCTFail("Expected ready state, got \(ready)")
        }
        XCTAssertTrue(fm.fileExists(atPath: modelURL.path))
        XCTAssertEqual(configURL?.lastPathComponent, "voxglue_config.json")
    }

    func testCoreAIVoxGlueEngineRejectsMismatchedInputCount() async {
        let engine = CoreAIVoxGlueEngine()
        do {
            _ = try await engine.predictCurves(
                featuresFlat: [Float](repeating: 0.0, count: 16),
                windowCount: 1,
                modelURL: URL(fileURLWithPath: "/nonexistent/model.aimodel"),
                config: .defaultV4
            )
            XCTFail("Expected invalidInput or unsupportedOnSimulator error")
        } catch let error as VoxGlueError {
            #if canImport(CoreAI)
            if case .invalidInput = error {
                // expected
            } else {
                XCTFail("Expected invalidInput error, got \(error)")
            }
            #else
            XCTAssertEqual(error, .unsupportedOnSimulator)
            #endif
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testCoreAIVoxGlueEngineRealAimodelInferenceWhenPresent() async throws {
        #if canImport(CoreAI)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SingeeAppleTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // native
            .deletingLastPathComponent() // singee

        let packIDs = [ModelPackCatalog.voxglueGeneralID, ModelPackCatalog.voxglueDfnet3ID]
        let fm = FileManager.default
        let engine = CoreAIVoxGlueEngine()
        var testedAny = false

        for packID in packIDs {
            let packDir = repoRoot
                .appendingPathComponent(".runtime/models", isDirectory: true)
                .appendingPathComponent(packID, isDirectory: true)
            let modelURL = packDir.appendingPathComponent("model.aimodel")
            guard fm.fileExists(atPath: modelURL.path) else { continue }
            testedAny = true

            let configURL = packDir.appendingPathComponent("voxglue_config.json")
            let config = fm.fileExists(atPath: configURL.path)
                ? try VoxGlueModelConfig.load(from: configURL)
                : .defaultV4

            let perWin = config.windowFrames * config.inputFeatureDim
            var features = [Float](repeating: 0.0, count: perWin)
            for i in 0..<perWin {
                features[i] = sin(Float(i) * 0.013) * 0.4
            }

            let out = try await engine.predictCurves(
                featuresFlat: features,
                windowCount: 1,
                modelURL: modelURL,
                config: config
            )
            XCTAssertEqual(out.windowCount, 1)
            XCTAssertEqual(out.riderDbFlat.count, 500)
            XCTAssertEqual(out.vocalEqDbFlat.count, 25 * 12)
            XCTAssertEqual(out.bgmMidCutDbFlat.count, 500 * 8)
            XCTAssertEqual(out.globalParamsFlat.count, 13)
            XCTAssertEqual(out.globalParamsFlat.count, config.numGlobalParams)
            XCTAssertTrue(out.riderDbFlat.allSatisfy { $0.isFinite && abs($0) <= 6.2 })
            XCTAssertTrue(out.vocalEqDbFlat.allSatisfy { $0.isFinite && abs($0) <= 8.2 })
            XCTAssertTrue(out.bgmMidCutDbFlat.allSatisfy { $0.isFinite && $0 >= -0.1 && $0 <= 4.7 })
            XCTAssertTrue(out.globalParamsFlat.allSatisfy { $0.isFinite && $0 >= -0.05 && $0 <= 1.05 })
        }

        if !testedAny {
            throw XCTSkip("Converted .runtime/models/mix-voxglue-v4/model.aimodel not present on disk.")
        }
        #else
        throw XCTSkip("CoreAI not available in this build target.")
        #endif
    }

    func testCoreAIVoxTuneEngineRealAimodelInferenceWhenPresent() async throws {
        #if canImport(CoreAI)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SingeeAppleTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .deletingLastPathComponent() // native
            .deletingLastPathComponent() // singee

        let packDir = repoRoot
            .appendingPathComponent(".runtime/models", isDirectory: true)
            .appendingPathComponent(ModelPackCatalog.pitchVoxtuneID, isDirectory: true)
        let modelURL = packDir.appendingPathComponent("model.aimodel")
        let fm = FileManager.default
        guard fm.fileExists(atPath: modelURL.path) else {
            throw XCTSkip("Staged .runtime/models/pitch-voxtune/model.aimodel not present on disk.")
        }

        let configURL = packDir.appendingPathComponent("voxtune_config.json")
        let config = fm.fileExists(atPath: configURL.path)
            ? try VoxTuneModelConfig.load(from: configURL)
            : .defaultV1

        func encodeFloatsLE(_ values: [Float]) -> Data {
            values.withUnsafeBytes { Data($0) }
        }
        func decodeFloatsLE(_ data: Data) -> [Float] {
            var out = [Float](repeating: 0.0, count: data.count / MemoryLayout<Float>.size)
            out.withUnsafeMutableBytes { dst in
                _ = data.copyBytes(to: dst)
            }
            return out
        }

        func makeFeatures(midi: Float, activeFrames: Int) -> Data {
            let T = config.windowFrames
            let D = config.featureDim
            var feat = [Float](repeating: 0.0, count: T * D)
            let tau = 2.0 * Double.pi
            let offsets = [-5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6]
            func sampleChroma(base: Int, b: Int, pitch: Double, offset: Double) -> Float {
                let q = (pitch + offset).truncatingRemainder(dividingBy: 12.0)
                let qPos = q < 0 ? q + 12.0 : q
                let i0 = Int(floor(qPos)) % 12
                let i1 = (i0 + 1) % 12
                let frac = Float(qPos - floor(qPos))
                return (1.0 - frac) * feat[b + base + i0] + frac * feat[b + base + i1]
            }
            for t in 0..<activeFrames {
                let b = t * D
                if D >= 64 {
                    // VoxTune v2.x 64-dim layout matching `extract_voxtune_feature_windows_v2`
                    feat[b + 0] = (midi - 60.0) / 12.0
                    feat[b + 1] = 0.0
                    feat[b + 2] = 1.0
                    feat[b + 3] = 0.95
                    feat[b + 4] = 0.05
                    feat[b + 8] = Float(sin(tau * Double(midi)))
                    feat[b + 9] = Float(cos(tau * Double(midi)))
                    feat[b + 10] = 0.5
                    feat[b + 13] = 0.5
                    // A-major triad in both bass (14..25) and harmony (26..37) chroma
                    feat[b + 14 + 9] = 0.85
                    feat[b + 14 + 1] = 0.35
                    feat[b + 14 + 4] = 0.39
                    feat[b + 26 + 9] = 0.85
                    feat[b + 26 + 1] = 0.35
                    feat[b + 26 + 4] = 0.39
                    // Singer-relative harmony chroma (38..49)
                    for (k, off) in offsets.enumerated() {
                        feat[b + 38 + k] = sampleChroma(base: 26, b: b, pitch: Double(midi), offset: Double(off))
                    }
                    let bU = sampleChroma(base: 14, b: b, pitch: Double(midi), offset: 0.0)
                    let b5 = sampleChroma(base: 14, b: b, pitch: Double(midi), offset: -7.0)
                    let bMaj3 = sampleChroma(base: 14, b: b, pitch: Double(midi), offset: -4.0)
                    let bMin3 = sampleChroma(base: 14, b: b, pitch: Double(midi), offset: -3.0)
                    let bMin7 = sampleChroma(base: 14, b: b, pitch: Double(midi), offset: -10.0)
                    feat[b + 50] = max(bU, 0.85 * b5)
                    feat[b + 51] = max(bMaj3, max(bMin3, 0.80 * bMin7))
                    feat[b + 52] = 0.85
                } else {
                    // Legacy VoxTune v1.x 36-dim layout
                    feat[b + 0] = (midi - 60.0) / 12.0
                    feat[b + 1] = 0.0
                    feat[b + 2] = 1.0
                    feat[b + 3] = 0.95
                    feat[b + 6] = Float(sin(tau * Double(midi)))
                    feat[b + 7] = Float(cos(tau * Double(midi)))
                    feat[b + 8] = 0.5
                    // A-major triad chroma peaking at A (pc 9), C# (pc 1), E (pc 4)
                    feat[b + 10 + 9] = 0.85
                    feat[b + 10 + 1] = 0.35
                    feat[b + 10 + 4] = 0.39
                    // Singer-relative chroma sampled linearly across offsets [-5..+6]
                    for (k, off) in offsets.enumerated() {
                        feat[b + 22 + k] = sampleChroma(base: 10, b: b, pitch: Double(midi), offset: Double(off))
                    }
                }
            }
            return encodeFloatsLE(feat)
        }

        let controls = encodeFloatsLE([1.0, 0.35, 0.5, 1.0])
        let engine = CoreAIVoxTuneEngine()

        // 1) In-tune A4 (69.00) must incur near-zero harm (< 2.5c interior mean abs delta).
        let intuneOut = try await engine.predictPitchBytes(
            featuresF32Le: makeFeatures(midi: 69.0, activeFrames: 200),
            controlsF32Le: controls,
            windowCount: 1,
            modelURL: modelURL,
            config: config
        )
        let intuneDelta = decodeFloatsLE(intuneOut.deltaCentsF32Le)
        let intuneBnd = decodeFloatsLE(intuneOut.noteBoundaryProbsF32Le)
        let intuneCenter = decodeFloatsLE(intuneOut.noteCenterDeltaCentsF32Le)
        XCTAssertEqual(intuneDelta.count, config.windowFrames)
        XCTAssertEqual(intuneBnd.count, config.windowFrames)
        XCTAssertEqual(intuneCenter.count, config.windowFrames)
        XCTAssertTrue(intuneDelta.allSatisfy { $0.isFinite && abs($0) <= 305.0 })
        XCTAssertTrue(intuneBnd.allSatisfy { $0.isFinite && $0 >= -0.05 && $0 <= 1.05 })
        let intuneInterior = intuneDelta[30..<170].map { abs($0) }.reduce(0, +) / 140.0
        XCTAssertLessThan(
            intuneInterior,
            2.5,
            "Expected minimal in-tune harm on CoreAI VoxTune, got \(intuneInterior)c"
        )

        // 2) -35c flat A4 (68.65) must produce strong positive upward pull-in toward A4.
        let flatOut = try await engine.predictPitchBytes(
            featuresF32Le: makeFeatures(midi: 68.65, activeFrames: 200),
            controlsF32Le: controls,
            windowCount: 1,
            modelURL: modelURL,
            config: config
        )
        let flatDelta = decodeFloatsLE(flatOut.deltaCentsF32Le)
        let flatInteriorMean = flatDelta[30..<170].reduce(0, +) / 140.0
        XCTAssertGreaterThan(
            flatInteriorMean,
            15.0,
            "Expected strong positive pull-in for -35c flat A4 on CoreAI VoxTune, got \(flatInteriorMean)c"
        )
        #else
        throw XCTSkip("CoreAI not available in this build target.")
        #endif
    }
}
