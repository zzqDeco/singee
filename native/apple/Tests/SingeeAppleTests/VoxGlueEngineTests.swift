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

        XCTAssertEqual(ModelPackCatalog.all.count, 5)
        XCTAssertNotNil(general)
        XCTAssertNotNil(dfnet3)
        XCTAssertNotNil(fcpe)
        XCTAssertEqual(general?.descriptor.version, "0.4.3")
        XCTAssertEqual(dfnet3?.descriptor.version, "0.4.3")
        XCTAssertEqual(general?.descriptor.weightsLicense, "CC BY-NC-SA 4.0")
        XCTAssertEqual(dfnet3?.descriptor.weightsLicense, "CC BY-NC-SA 4.0")
        XCTAssertEqual(general?.descriptor.nonCommercialOnly, true)
        XCTAssertEqual(dfnet3?.descriptor.nonCommercialOnly, true)
        XCTAssertEqual(fcpe?.descriptor.version, "1.0.0")
        XCTAssertEqual(fcpe?.descriptor.weightsLicense, "MIT")
        XCTAssertEqual(fcpe?.descriptor.nonCommercialOnly, false)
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
}
