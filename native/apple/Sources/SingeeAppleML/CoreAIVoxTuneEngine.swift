// SPDX-License-Identifier: Apache-2.0

import Foundation

#if canImport(CoreAI)
import CoreAI
#endif

/// Runtime tensor contract parameters loaded from `voxtune_config.json` for `pitch-voxtune` (`VoxTune v1.1 / v1.2 / v2.0`).
///
/// Accepts both the nested schema exported by `voxtune/scripts/export_coreai.py`
/// (`audio.windowFrames`, `audio.overlapFrames`, `features.dim`, `features.controlsDim`)
/// and flat override keys.
public struct VoxTuneModelConfig: Codable, Sendable, Equatable {
    public let windowFrames: Int
    public let overlapFrames: Int
    public let featureDim: Int
    public let controlsDim: Int
    public let featuresInputName: String
    public let controlsInputName: String
    public let deltaOutputName: String
    public let boundaryOutputName: String
    public let centerDeltaOutputName: String
    public let functionName: String

    public init(
        windowFrames: Int = 1000,
        overlapFrames: Int? = nil,
        featureDim: Int = 36,
        controlsDim: Int = 4,
        featuresInputName: String = "features",
        controlsInputName: String = "controls",
        deltaOutputName: String = "delta_cents",
        boundaryOutputName: String = "note_boundary_probs",
        centerDeltaOutputName: String = "note_center_delta_cents",
        functionName: String = "main"
    ) {
        self.windowFrames = windowFrames
        self.overlapFrames = overlapFrames ?? max(1, windowFrames / 5)
        self.featureDim = featureDim
        self.controlsDim = controlsDim
        self.featuresInputName = featuresInputName
        self.controlsInputName = controlsInputName
        self.deltaOutputName = deltaOutputName
        self.boundaryOutputName = boundaryOutputName
        self.centerDeltaOutputName = centerDeltaOutputName
        self.functionName = functionName
    }

    public static let defaultV1 = VoxTuneModelConfig()

    private struct NestedAudio: Decodable {
        let windowFrames: Int?
        let overlapFrames: Int?
    }

    private struct NestedFeatures: Decodable {
        let dim: Int?
        let controlsDim: Int?
    }

    private enum CodingKeys: String, CodingKey {
        case windowFrames
        case overlapFrames
        case featureDim
        case controlsDim
        case featuresInputName
        case controlsInputName
        case deltaOutputName
        case boundaryOutputName
        case centerDeltaOutputName
        case functionName
        case audio
        case features
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let nestedAudio = try? c.decodeIfPresent(NestedAudio.self, forKey: .audio)
        let nestedFeatures = try? c.decodeIfPresent(NestedFeatures.self, forKey: .features)

        let winFrames = try c.decodeIfPresent(Int.self, forKey: .windowFrames)
            ?? nestedAudio?.windowFrames
            ?? 1000
        self.windowFrames = winFrames
        self.overlapFrames = try c.decodeIfPresent(Int.self, forKey: .overlapFrames)
            ?? nestedAudio?.overlapFrames
            ?? max(1, winFrames / 5)
        self.featureDim = try c.decodeIfPresent(Int.self, forKey: .featureDim)
            ?? nestedFeatures?.dim
            ?? 36
        self.controlsDim = try c.decodeIfPresent(Int.self, forKey: .controlsDim)
            ?? nestedFeatures?.controlsDim
            ?? 4
        self.featuresInputName = try c.decodeIfPresent(String.self, forKey: .featuresInputName) ?? "features"
        self.controlsInputName = try c.decodeIfPresent(String.self, forKey: .controlsInputName) ?? "controls"
        self.deltaOutputName = try c.decodeIfPresent(String.self, forKey: .deltaOutputName) ?? "delta_cents"
        self.boundaryOutputName = try c.decodeIfPresent(String.self, forKey: .boundaryOutputName) ?? "note_boundary_probs"
        self.centerDeltaOutputName = try c.decodeIfPresent(String.self, forKey: .centerDeltaOutputName) ?? "note_center_delta_cents"
        self.functionName = try c.decodeIfPresent(String.self, forKey: .functionName) ?? "main"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(windowFrames, forKey: .windowFrames)
        try c.encode(overlapFrames, forKey: .overlapFrames)
        try c.encode(featureDim, forKey: .featureDim)
        try c.encode(controlsDim, forKey: .controlsDim)
        try c.encode(featuresInputName, forKey: .featuresInputName)
        try c.encode(controlsInputName, forKey: .controlsInputName)
        try c.encode(deltaOutputName, forKey: .deltaOutputName)
        try c.encode(boundaryOutputName, forKey: .boundaryOutputName)
        try c.encode(centerDeltaOutputName, forKey: .centerDeltaOutputName)
        try c.encode(functionName, forKey: .functionName)
    }

    public static func load(from url: URL) throws -> VoxTuneModelConfig {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VoxTuneError.invalidConfig("Failed to read VoxTune model config.")
        }
        do {
            return try JSONDecoder().decode(VoxTuneModelConfig.self, from: data)
        } catch {
            throw VoxTuneError.invalidConfig("Failed to decode VoxTune model config.")
        }
    }
}

/// Errors thrown by `CoreAIVoxTuneEngine`.
public enum VoxTuneError: Error, Sendable, Equatable {
    case unsupportedOnSimulator
    case invalidConfig(String)
    case invalidInput(String)
    case modelLoadFailed(String)
    case inferenceFailed(String)
}

/// Packed little-endian IEEE-754 `f32` `[W, T_win]` pitch curves returned by `CoreAIVoxTuneEngine`.
public struct VoxTunePredictedByteBuffers: Sendable, Equatable {
    public let windowCount: Int
    public let deltaCentsF32Le: Data
    public let noteBoundaryProbsF32Le: Data
    public let noteCenterDeltaCentsF32Le: Data
    public let elapsedSeconds: Double

    public init(
        windowCount: Int,
        deltaCentsF32Le: Data,
        noteBoundaryProbsF32Le: Data,
        noteCenterDeltaCentsF32Le: Data,
        elapsedSeconds: Double
    ) {
        self.windowCount = windowCount
        self.deltaCentsF32Le = deltaCentsF32Le
        self.noteBoundaryProbsF32Le = noteBoundaryProbsF32Le
        self.noteCenterDeltaCentsF32Le = noteCenterDeltaCentsF32Le
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Thin Apple 27 `CoreAI` neural runner for `pitch-voxtune` (`VoxTune v1.1 / v1.2 / v2.0`):
/// `([1, T_win, D], [1, 4])` -> `([1, T_win], [1, T_win], [1, T_win])`.
public actor CoreAIVoxTuneEngine {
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

    /// Runs `pitch-voxtune` inference across overlapping packed little-endian `f32` feature windows.
    public func predictPitchBytes(
        featuresF32Le: Data,
        controlsF32Le: Data,
        windowCount: Int,
        modelURL: URL,
        config: VoxTuneModelConfig = .defaultV1,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> VoxTunePredictedByteBuffers {
        #if !canImport(CoreAI)
        _ = (featuresF32Le, controlsF32Le, windowCount, modelURL, config, onProgress)
        throw VoxTuneError.unsupportedOnSimulator
        #else
        let startTime = ContinuousClock.now
        let winFrames = config.windowFrames
        let featureDim = config.featureDim
        let controlsDim = config.controlsDim

        guard winFrames > 0, featureDim > 0, controlsDim > 0 else {
            throw VoxTuneError.invalidConfig("VoxTune config dimensions must be positive.")
        }
        guard windowCount > 0 else {
            throw VoxTuneError.invalidInput("Window count must be positive.")
        }
        let perWindowInput = winFrames * featureDim
        let perWindowInputBytes = perWindowInput * MemoryLayout<Float>.size
        guard featuresF32Le.count == windowCount * perWindowInputBytes else {
            throw VoxTuneError.invalidInput(
                "Expected \(windowCount * perWindowInputBytes) feature bytes, got \(featuresF32Le.count)."
            )
        }
        let controlsBytes = controlsDim * MemoryLayout<Float>.size
        guard controlsF32Le.count == controlsBytes else {
            throw VoxTuneError.invalidInput(
                "Expected \(controlsBytes) controls bytes, got \(controlsF32Le.count)."
            )
        }
        try Task.checkCancellation()

        let session = try await loadOrReuseSession(at: modelURL, functionName: config.functionName)
        let fn = session.function

        var controlsSlice = [Float](repeating: 0.0, count: controlsDim)
        controlsSlice.withUnsafeMutableBytes { dstRaw in
            _ = controlsF32Le.copyBytes(to: dstRaw, from: controlsF32Le.startIndex..<controlsF32Le.endIndex)
        }
        #if _endian(big)
        for i in 0..<controlsDim {
            controlsSlice[i] = Float(bitPattern: controlsSlice[i].bitPattern.byteSwapped)
        }
        #endif
        var controlsND = NDArray(shape: [1, controlsDim], scalarType: .float32)
        try CoreAINDArrayTransfer.copyToFloat32NDArray(
            controlsSlice,
            expectedShape: [1, controlsDim],
            into: &controlsND
        )

        let perWindowOutBytes = winFrames * MemoryLayout<Float>.size
        var deltaAll = Data(capacity: windowCount * perWindowOutBytes)
        var boundaryAll = Data(capacity: windowCount * perWindowOutBytes)
        var centerAll = Data(capacity: windowCount * perWindowOutBytes)

        var featuresND = NDArray(shape: [1, winFrames, featureDim], scalarType: .float32)
        var windowSlice = [Float](repeating: 0.0, count: perWindowInput)
        var deltaBuf = [Float](repeating: 0.0, count: winFrames)
        var boundaryBuf = [Float](repeating: 0.0, count: winFrames)
        var centerBuf = [Float](repeating: 0.0, count: winFrames)

        for w in 0..<windowCount {
            try Task.checkCancellation()
            onProgress?(Double(w) / Double(windowCount))

            let byteStart = featuresF32Le.startIndex + w * perWindowInputBytes
            let byteEnd = byteStart + perWindowInputBytes
            windowSlice.withUnsafeMutableBytes { dstRaw in
                _ = featuresF32Le.copyBytes(to: dstRaw, from: byteStart..<byteEnd)
            }
            #if _endian(big)
            for i in 0..<perWindowInput {
                windowSlice[i] = Float(bitPattern: windowSlice[i].bitPattern.byteSwapped)
            }
            #endif
            try CoreAINDArrayTransfer.copyToFloat32NDArray(
                windowSlice,
                expectedShape: [1, winFrames, featureDim],
                into: &featuresND
            )

            var outputs: InferenceFunction.Outputs
            do {
                outputs = try await fn.run(inputs: [
                    config.featuresInputName: featuresND,
                    config.controlsInputName: controlsND,
                ])
            } catch {
                throw VoxTuneError.inferenceFailed("CoreAI VoxTune inference failed on window \(w + 1).")
            }

            guard let deltaVal = outputs.remove(config.deltaOutputName), let deltaND = deltaVal.ndArray else {
                throw VoxTuneError.inferenceFailed("Missing output tensor '\(config.deltaOutputName)'.")
            }
            guard let bndVal = outputs.remove(config.boundaryOutputName), let bndND = bndVal.ndArray else {
                throw VoxTuneError.inferenceFailed("Missing output tensor '\(config.boundaryOutputName)'.")
            }
            guard let centerVal = outputs.remove(config.centerDeltaOutputName), let centerND = centerVal.ndArray else {
                throw VoxTuneError.inferenceFailed("Missing output tensor '\(config.centerDeltaOutputName)'.")
            }

            try CoreAINDArrayTransfer.copyFromNDArray(deltaND, expectedShape: [1, winFrames], into: &deltaBuf)
            try CoreAINDArrayTransfer.copyFromNDArray(bndND, expectedShape: [1, winFrames], into: &boundaryBuf)
            try CoreAINDArrayTransfer.copyFromNDArray(centerND, expectedShape: [1, winFrames], into: &centerBuf)

            Self.appendFloatsLittleEndian(deltaBuf, to: &deltaAll)
            Self.appendFloatsLittleEndian(boundaryBuf, to: &boundaryAll)
            Self.appendFloatsLittleEndian(centerBuf, to: &centerAll)
        }

        _ = session.model
        onProgress?(1.0)
        return VoxTunePredictedByteBuffers(
            windowCount: windowCount,
            deltaCentsF32Le: deltaAll,
            noteBoundaryProbsF32Le: boundaryAll,
            noteCenterDeltaCentsF32Le: centerAll,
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

        cachedSession = nil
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
                    throw VoxTuneError.modelLoadFailed("Model function '\(functionName)' not found.")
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
            } catch let err as VoxTuneError {
                throw err
            } catch {
                lastError = error
                continue
            }
        }
        let detail = lastError.map { " (\($0.localizedDescription))" } ?? ""
        throw VoxTuneError.modelLoadFailed("Failed to specialize CoreAI VoxTune model\(detail).")
    }
    #endif

    private static func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now)
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}
