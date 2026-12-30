// SPDX-License-Identifier: Apache-2.0

import Foundation

#if canImport(CoreAI)
import CoreAI
#endif

/// Runtime tensor contract parameters loaded from `voxglue_config.json` for VoxGlue v4/v5.
public struct VoxGlueModelConfig: Codable, Sendable, Equatable {
    public let windowFrames: Int
    public let inputFeatureDim: Int
    public let vocalEqFrames: Int
    public let numGlobalParams: Int
    public let inputTensorName: String
    public let riderOutputName: String
    public let vocalEqOutputName: String
    public let bgmMidCutOutputName: String
    public let globalParamsOutputName: String
    public let functionName: String

    public init(
        windowFrames: Int = 500,
        inputFeatureDim: Int = 171,
        vocalEqFrames: Int = 25,
        numGlobalParams: Int = 10,
        inputTensorName: String = "features",
        riderOutputName: String = "rider_db",
        vocalEqOutputName: String = "vocal_eq_db",
        bgmMidCutOutputName: String = "bgm_mid_cut_db",
        globalParamsOutputName: String = "global_params",
        functionName: String = "main"
    ) {
        self.windowFrames = windowFrames
        self.inputFeatureDim = inputFeatureDim
        self.vocalEqFrames = vocalEqFrames
        self.numGlobalParams = numGlobalParams
        self.inputTensorName = inputTensorName
        self.riderOutputName = riderOutputName
        self.vocalEqOutputName = vocalEqOutputName
        self.bgmMidCutOutputName = bgmMidCutOutputName
        self.globalParamsOutputName = globalParamsOutputName
        self.functionName = functionName
    }

    public static let defaultV4 = VoxGlueModelConfig()
    public static let defaultV5 = VoxGlueModelConfig(numGlobalParams: 13)

    private enum CodingKeys: String, CodingKey {
        case windowFrames
        case inputFeatureDim
        case vocalEqFrames
        case numGlobalParams
        case inputTensorName
        case riderOutputName
        case vocalEqOutputName
        case bgmMidCutOutputName
        case globalParamsOutputName
        case functionName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.windowFrames = try c.decodeIfPresent(Int.self, forKey: .windowFrames) ?? 500
        self.inputFeatureDim = try c.decodeIfPresent(Int.self, forKey: .inputFeatureDim) ?? 171
        self.vocalEqFrames = try c.decodeIfPresent(Int.self, forKey: .vocalEqFrames) ?? 25
        self.numGlobalParams = try c.decodeIfPresent(Int.self, forKey: .numGlobalParams) ?? 10
        self.inputTensorName = try c.decodeIfPresent(String.self, forKey: .inputTensorName) ?? "features"
        self.riderOutputName = try c.decodeIfPresent(String.self, forKey: .riderOutputName) ?? "rider_db"
        self.vocalEqOutputName = try c.decodeIfPresent(String.self, forKey: .vocalEqOutputName) ?? "vocal_eq_db"
        self.bgmMidCutOutputName = try c.decodeIfPresent(String.self, forKey: .bgmMidCutOutputName) ?? "bgm_mid_cut_db"
        self.globalParamsOutputName = try c.decodeIfPresent(String.self, forKey: .globalParamsOutputName) ?? "global_params"
        self.functionName = try c.decodeIfPresent(String.self, forKey: .functionName) ?? "main"
    }

    public static func load(from url: URL) throws -> VoxGlueModelConfig {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VoxGlueError.invalidConfig("Failed to read VoxGlue model config.")
        }
        do {
            return try JSONDecoder().decode(VoxGlueModelConfig.self, from: data)
        } catch {
            throw VoxGlueError.invalidConfig("Failed to decode VoxGlue model config.")
        }
    }
}

/// Errors thrown by `CoreAIVoxGlueEngine`.
public enum VoxGlueError: Error, Sendable, Equatable {
    case unsupportedOnSimulator
    case invalidConfig(String)
    case invalidInput(String)
    case modelLoadFailed(String)
    case inferenceFailed(String)
}

/// Flattened multi-window neural curves returned by `CoreAIVoxGlueEngine`.
public struct VoxGluePredictedBuffers: Sendable, Equatable {
    public let windowCount: Int
    public let riderDbFlat: [Float]
    public let vocalEqDbFlat: [Float]
    public let bgmMidCutDbFlat: [Float]
    public let globalParamsFlat: [Float]
    public let elapsedSeconds: Double

    public init(
        windowCount: Int,
        riderDbFlat: [Float],
        vocalEqDbFlat: [Float],
        bgmMidCutDbFlat: [Float],
        globalParamsFlat: [Float],
        elapsedSeconds: Double
    ) {
        self.windowCount = windowCount
        self.riderDbFlat = riderDbFlat
        self.vocalEqDbFlat = vocalEqDbFlat
        self.bgmMidCutDbFlat = bgmMidCutDbFlat
        self.globalParamsFlat = globalParamsFlat
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Packed little-endian IEEE-754 `f32` multi-window neural curves returned by `CoreAIVoxGlueEngine`.
public struct VoxGluePredictedByteBuffers: Sendable, Equatable {
    public let windowCount: Int
    public let riderDbF32Le: Data
    public let vocalEqDbF32Le: Data
    public let bgmMidCutDbF32Le: Data
    public let globalParamsF32Le: Data
    public let elapsedSeconds: Double

    public init(
        windowCount: Int,
        riderDbF32Le: Data,
        vocalEqDbF32Le: Data,
        bgmMidCutDbF32Le: Data,
        globalParamsF32Le: Data,
        elapsedSeconds: Double
    ) {
        self.windowCount = windowCount
        self.riderDbF32Le = riderDbF32Le
        self.vocalEqDbF32Le = vocalEqDbF32Le
        self.bgmMidCutDbF32Le = bgmMidCutDbF32Le
        self.globalParamsF32Le = globalParamsF32Le
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Thin Apple 27 `CoreAI` neural runner for VoxGlue v4 (`[1, 500, 171]` -> 4 bounded console curves).
///
/// Caches the specialized `AIModel` + `InferenceFunction` in-memory across renders for the active
/// model URL so repeated slider tweaks run in milliseconds on Apple Neural Engine / GPU.
public actor CoreAIVoxGlueEngine {
    #if canImport(CoreAI)
    private struct LoadedSession {
        let modelURL: URL
        let functionName: String
        let model: AIModel
        let function: InferenceFunction
    }

    private var cachedSession: LoadedSession?
    #endif

    public init() {}

    public func invalidateCache() {
        #if canImport(CoreAI)
        cachedSession = nil
        #endif
    }

    public static func purgeCompiledCache(for modelURL: URL) {
        #if canImport(CoreAI)
        try? AIModelCache.default.deleteEntries(for: modelURL)
        #else
        _ = modelURL
        #endif
    }

    public func predictCurves(
        featuresFlat: [Float],
        windowCount: Int,
        modelURL: URL,
        config: VoxGlueModelConfig = .defaultV4,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> VoxGluePredictedBuffers {
        #if !canImport(CoreAI)
        _ = (featuresFlat, windowCount, modelURL, config, onProgress)
        throw VoxGlueError.unsupportedOnSimulator
        #else
        let startTime = ContinuousClock.now
        let winFrames = config.windowFrames
        let featDim = config.inputFeatureDim
        let eqFrames = config.vocalEqFrames
        let eqBands = 12
        let cutBands = 8
        var globalCount = config.numGlobalParams

        guard winFrames > 0, featDim > 0, eqFrames > 0 else {
            throw VoxGlueError.invalidConfig("VoxGlue config dimensions must be positive.")
        }
        guard globalCount == 10 || globalCount == 13 else {
            throw VoxGlueError.invalidConfig("VoxGlue numGlobalParams must be 10 (v4) or 13 (v5).")
        }
        guard windowCount > 0 else {
            throw VoxGlueError.invalidInput("Window count must be positive.")
        }
        let perWindowInput = winFrames * featDim
        guard featuresFlat.count == windowCount * perWindowInput else {
            throw VoxGlueError.invalidInput(
                "Expected \(windowCount * perWindowInput) input floats, got \(featuresFlat.count)."
            )
        }
        try Task.checkCancellation()

        let session = try await loadOrReuseSession(at: modelURL, functionName: config.functionName)
        let fn = session.function

        var riderAll = [Float](repeating: 0.0, count: windowCount * winFrames)
        var eqAll = [Float](repeating: 0.0, count: windowCount * eqFrames * eqBands)
        var cutAll = [Float](repeating: 0.0, count: windowCount * winFrames * cutBands)
        var globalAll: [Float] = []

        var inputND = NDArray(shape: [1, winFrames, featDim], scalarType: .float32)
        var windowSlice = [Float](repeating: 0.0, count: perWindowInput)
        var riderBuf = [Float](repeating: 0.0, count: winFrames)
        var eqBuf = [Float](repeating: 0.0, count: eqFrames * eqBands)
        var cutBuf = [Float](repeating: 0.0, count: winFrames * cutBands)
        var globalBuf = [Float](repeating: 0.0, count: globalCount)

        for w in 0..<windowCount {
            try Task.checkCancellation()
            onProgress?(Double(w) / Double(windowCount))

            let srcBase = w * perWindowInput
            windowSlice.withUnsafeMutableBufferPointer { dst in
                featuresFlat.withUnsafeBufferPointer { src in
                    guard let d = dst.baseAddress, let s = src.baseAddress else { return }
                    d.update(from: s.advanced(by: srcBase), count: perWindowInput)
                }
            }
            try Self.copyToNDArray(windowSlice, expectedShape: [1, winFrames, featDim], into: &inputND)

            var outputs: InferenceFunction.Outputs
            do {
                outputs = try await fn.run(inputs: [config.inputTensorName: inputND])
            } catch {
                throw VoxGlueError.inferenceFailed("CoreAI VoxGlue inference failed on window \(w + 1).")
            }

            guard let riderVal = outputs.remove(config.riderOutputName), let riderND = riderVal.ndArray else {
                throw VoxGlueError.inferenceFailed("Missing output tensor '\(config.riderOutputName)'.")
            }
            guard let eqVal = outputs.remove(config.vocalEqOutputName), let eqND = eqVal.ndArray else {
                throw VoxGlueError.inferenceFailed("Missing output tensor '\(config.vocalEqOutputName)'.")
            }
            guard let cutVal = outputs.remove(config.bgmMidCutOutputName), let cutND = cutVal.ndArray else {
                throw VoxGlueError.inferenceFailed("Missing output tensor '\(config.bgmMidCutOutputName)'.")
            }
            guard let globVal = outputs.remove(config.globalParamsOutputName), let globND = globVal.ndArray else {
                throw VoxGlueError.inferenceFailed("Missing output tensor '\(config.globalParamsOutputName)'.")
            }

            if w == 0 {
                if let inferred = globND.shape.last, inferred == 10 || inferred == 13 {
                    globalCount = inferred
                }
                globalAll = [Float](repeating: 0.0, count: windowCount * globalCount)
                globalBuf = [Float](repeating: 0.0, count: globalCount)
            }

            try Self.copyFromNDArray(riderND, expectedShape: [1, winFrames, 1], into: &riderBuf)
            try Self.copyFromNDArray(eqND, expectedShape: [1, eqFrames, eqBands], into: &eqBuf)
            try Self.copyFromNDArray(cutND, expectedShape: [1, winFrames, cutBands], into: &cutBuf)
            try Self.copyFromNDArray(globND, expectedShape: [1, globalCount], into: &globalBuf)

            riderAll.replaceSubrange((w * winFrames)..<((w + 1) * winFrames), with: riderBuf)
            eqAll.replaceSubrange((w * eqFrames * eqBands)..<((w + 1) * eqFrames * eqBands), with: eqBuf)
            cutAll.replaceSubrange((w * winFrames * cutBands)..<((w + 1) * winFrames * cutBands), with: cutBuf)
            globalAll.replaceSubrange((w * globalCount)..<((w + 1) * globalCount), with: globalBuf)
        }

        _ = session.model
        onProgress?(1.0)
        return VoxGluePredictedBuffers(
            windowCount: windowCount,
            riderDbFlat: riderAll,
            vocalEqDbFlat: eqAll,
            bgmMidCutDbFlat: cutAll,
            globalParamsFlat: globalAll,
            elapsedSeconds: Self.elapsedSeconds(since: startTime)
        )
        #endif
    }

    /// Zero-boxing byte-buffer inference path consuming packed little-endian IEEE-754 `f32`
    /// features and returning packed little-endian IEEE-754 `f32` curves.
    public func predictCurvesBytes(
        featuresF32Le: Data,
        windowCount: Int,
        modelURL: URL,
        config: VoxGlueModelConfig = .defaultV4,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> VoxGluePredictedByteBuffers {
        #if !canImport(CoreAI)
        _ = (featuresF32Le, windowCount, modelURL, config, onProgress)
        throw VoxGlueError.unsupportedOnSimulator
        #else
        let startTime = ContinuousClock.now
        let winFrames = config.windowFrames
        let featDim = config.inputFeatureDim
        let eqFrames = config.vocalEqFrames
        let eqBands = 12
        let cutBands = 8
        var globalCount = config.numGlobalParams

        guard winFrames > 0, featDim > 0, eqFrames > 0 else {
            throw VoxGlueError.invalidConfig("VoxGlue config dimensions must be positive.")
        }
        guard globalCount == 10 || globalCount == 13 else {
            throw VoxGlueError.invalidConfig("VoxGlue numGlobalParams must be 10 (v4) or 13 (v5).")
        }
        guard windowCount > 0 else {
            throw VoxGlueError.invalidInput("Window count must be positive.")
        }
        let perWindowInput = winFrames * featDim
        let perWindowBytes = perWindowInput * MemoryLayout<Float>.size
        guard featuresF32Le.count == windowCount * perWindowBytes else {
            throw VoxGlueError.invalidInput(
                "Expected \(windowCount * perWindowBytes) input bytes, got \(featuresF32Le.count)."
            )
        }
        try Task.checkCancellation()

        let session = try await loadOrReuseSession(at: modelURL, functionName: config.functionName)
        let fn = session.function

        var riderAll = Data(capacity: windowCount * winFrames * MemoryLayout<Float>.size)
        var eqAll = Data(capacity: windowCount * eqFrames * eqBands * MemoryLayout<Float>.size)
        var cutAll = Data(capacity: windowCount * winFrames * cutBands * MemoryLayout<Float>.size)
        var globalAll = Data()

        var inputND = NDArray(shape: [1, winFrames, featDim], scalarType: .float32)
        var windowSlice = [Float](repeating: 0.0, count: perWindowInput)
        var riderBuf = [Float](repeating: 0.0, count: winFrames)
        var eqBuf = [Float](repeating: 0.0, count: eqFrames * eqBands)
        var cutBuf = [Float](repeating: 0.0, count: winFrames * cutBands)
        var globalBuf = [Float](repeating: 0.0, count: globalCount)

        for w in 0..<windowCount {
            try Task.checkCancellation()
            onProgress?(Double(w) / Double(windowCount))

            let byteStart = featuresF32Le.startIndex + w * perWindowBytes
            let byteEnd = byteStart + perWindowBytes
            windowSlice.withUnsafeMutableBytes { dstRaw in
                _ = featuresF32Le.copyBytes(to: dstRaw, from: byteStart..<byteEnd)
            }
            #if _endian(big)
            for i in 0..<perWindowInput {
                windowSlice[i] = Float(bitPattern: windowSlice[i].bitPattern.byteSwapped)
            }
            #endif
            try Self.copyToNDArray(windowSlice, expectedShape: [1, winFrames, featDim], into: &inputND)

            var outputs: InferenceFunction.Outputs
            do {
                outputs = try await fn.run(inputs: [config.inputTensorName: inputND])
            } catch {
                throw VoxGlueError.inferenceFailed("CoreAI VoxGlue inference failed on window \(w + 1).")
            }

            guard let riderVal = outputs.remove(config.riderOutputName), let riderND = riderVal.ndArray else {
                throw VoxGlueError.inferenceFailed("Missing output tensor '\(config.riderOutputName)'.")
            }
            guard let eqVal = outputs.remove(config.vocalEqOutputName), let eqND = eqVal.ndArray else {
                throw VoxGlueError.inferenceFailed("Missing output tensor '\(config.vocalEqOutputName)'.")
            }
            guard let cutVal = outputs.remove(config.bgmMidCutOutputName), let cutND = cutVal.ndArray else {
                throw VoxGlueError.inferenceFailed("Missing output tensor '\(config.bgmMidCutOutputName)'.")
            }
            guard let globVal = outputs.remove(config.globalParamsOutputName), let globND = globVal.ndArray else {
                throw VoxGlueError.inferenceFailed("Missing output tensor '\(config.globalParamsOutputName)'.")
            }

            if w == 0 {
                if let inferred = globND.shape.last, inferred == 10 || inferred == 13 {
                    globalCount = inferred
                }
                globalAll.reserveCapacity(windowCount * globalCount * MemoryLayout<Float>.size)
                globalBuf = [Float](repeating: 0.0, count: globalCount)
            }

            try Self.copyFromNDArray(riderND, expectedShape: [1, winFrames, 1], into: &riderBuf)
            try Self.copyFromNDArray(eqND, expectedShape: [1, eqFrames, eqBands], into: &eqBuf)
            try Self.copyFromNDArray(cutND, expectedShape: [1, winFrames, cutBands], into: &cutBuf)
            try Self.copyFromNDArray(globND, expectedShape: [1, globalCount], into: &globalBuf)

            Self.appendFloatsLittleEndian(riderBuf, to: &riderAll)
            Self.appendFloatsLittleEndian(eqBuf, to: &eqAll)
            Self.appendFloatsLittleEndian(cutBuf, to: &cutAll)
            Self.appendFloatsLittleEndian(globalBuf, to: &globalAll)
        }

        _ = session.model
        onProgress?(1.0)
        return VoxGluePredictedByteBuffers(
            windowCount: windowCount,
            riderDbF32Le: riderAll,
            vocalEqDbF32Le: eqAll,
            bgmMidCutDbF32Le: cutAll,
            globalParamsF32Le: globalAll,
            elapsedSeconds: Self.elapsedSeconds(since: startTime)
        )
        #endif
    }

    private static func appendFloatsLittleEndian(_ samples: [Float], to data: inout Data) {
        #if _endian(big)
        for sample in samples {
            var le = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        #else
        samples.withUnsafeBytes { raw in
            data.append(contentsOf: raw)
        }
        #endif
    }

    #if canImport(CoreAI)
    private func loadOrReuseSession(at modelURL: URL, functionName: String) async throws -> LoadedSession {
        let stdURL = modelURL.standardizedFileURL
        if let existing = cachedSession,
           existing.modelURL == stdURL,
           existing.functionName == functionName
        {
            return existing
        }

        let candidates: [SpecializationOptions] = [
            SpecializationOptions(preferredComputeUnitKind: .neuralEngine),
            SpecializationOptions(preferredComputeUnitKind: .gpu),
            .default,
        ]
        var lastError: Error?
        for options in candidates {
            try Task.checkCancellation()
            do {
                let model = try await AIModel.specialize(
                    contentsOf: stdURL,
                    options: options,
                    cache: .default,
                    cachePolicy: .persistent
                )
                guard let loaded = try model.loadFunction(named: functionName) else {
                    throw VoxGlueError.modelLoadFailed("Model function '\(functionName)' not found.")
                }
                let session = LoadedSession(
                    modelURL: stdURL,
                    functionName: functionName,
                    model: model,
                    function: loaded
                )
                cachedSession = session
                return session
            } catch is CancellationError {
                throw CancellationError()
            } catch let err as VoxGlueError {
                throw err
            } catch {
                lastError = error
                continue
            }
        }
        let detail = lastError.map { " (\($0.localizedDescription))" } ?? ""
        throw VoxGlueError.modelLoadFailed("Failed to specialize CoreAI VoxGlue model\(detail).")
    }

    private static func copyToNDArray(
        _ source: [Float],
        expectedShape: [Int],
        into destND: inout NDArray
    ) throws {
        do {
            try CoreAINDArrayTransfer.copyToFloat32NDArray(source, expectedShape: expectedShape, into: &destND)
        } catch let err as CoreAINDArrayTransferError {
            throw VoxGlueError.inferenceFailed(err.message)
        }
    }

    private static func copyFromNDArray(
        _ outND: NDArray,
        expectedShape: [Int],
        into dest: inout [Float]
    ) throws {
        do {
            try CoreAINDArrayTransfer.copyFromNDArray(outND, expectedShape: expectedShape, into: &dest)
        } catch let err as CoreAINDArrayTransferError {
            throw VoxGlueError.inferenceFailed(err.message)
        }
    }
    #endif

    private static func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
    }
}
