// SPDX-License-Identifier: Apache-2.0

import Foundation

#if canImport(CoreAI)
import CoreAI
#endif

/// Runtime tensor contract parameters loaded from `fcpe_config.json` for `pitch-fcpe`.
public struct FcpeModelConfig: Codable, Sendable, Equatable {
    public let windowFrames: Int
    public let melBins: Int
    public let outBins: Int
    public let inputTensorName: String
    public let outputTensorName: String
    public let functionName: String

    public init(
        windowFrames: Int = 1000,
        melBins: Int = 128,
        outBins: Int = 360,
        inputTensorName: String = "mel",
        outputTensorName: String = "pitch_probs",
        functionName: String = "main"
    ) {
        self.windowFrames = windowFrames
        self.melBins = melBins
        self.outBins = outBins
        self.inputTensorName = inputTensorName
        self.outputTensorName = outputTensorName
        self.functionName = functionName
    }

    public static let defaultV1 = FcpeModelConfig()

    private enum CodingKeys: String, CodingKey {
        case windowFrames
        case melBins
        case outBins
        case inputTensorName
        case outputTensorName
        case functionName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.windowFrames = try c.decodeIfPresent(Int.self, forKey: .windowFrames) ?? 1000
        self.melBins = try c.decodeIfPresent(Int.self, forKey: .melBins) ?? 128
        self.outBins = try c.decodeIfPresent(Int.self, forKey: .outBins) ?? 360
        self.inputTensorName = try c.decodeIfPresent(String.self, forKey: .inputTensorName) ?? "mel"
        self.outputTensorName = try c.decodeIfPresent(String.self, forKey: .outputTensorName) ?? "pitch_probs"
        self.functionName = try c.decodeIfPresent(String.self, forKey: .functionName) ?? "main"
    }

    public static func load(from url: URL) throws -> FcpeModelConfig {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw FcpeError.invalidConfig("Failed to read FCPE model config.")
        }
        do {
            return try JSONDecoder().decode(FcpeModelConfig.self, from: data)
        } catch {
            throw FcpeError.invalidConfig("Failed to decode FCPE model config.")
        }
    }
}

/// Errors thrown by `CoreAIFcpeEngine`.
public enum FcpeError: Error, Sendable, Equatable {
    case unsupportedOnSimulator
    case invalidConfig(String)
    case invalidInput(String)
    case modelLoadFailed(String)
    case inferenceFailed(String)
}

/// Packed little-endian IEEE-754 `f32` probability windows returned by `CoreAIFcpeEngine`.
public struct FcpePredictedByteBuffers: Sendable, Equatable {
    public let windowCount: Int
    public let probsF32Le: Data
    public let elapsedSeconds: Double

    public init(windowCount: Int, probsF32Le: Data, elapsedSeconds: Double) {
        self.windowCount = windowCount
        self.probsF32Le = probsF32Le
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Thin Apple 27 `CoreAI` neural runner for `pitch-fcpe` (`[1, 1000, 128]` -> `[1, 1000, 360]`).
public actor CoreAIFcpeEngine {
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

    /// Runs `pitch-fcpe` inference across overlapping packed little-endian `f32` Mel windows.
    public func predictProbsBytes(
        melF32Le: Data,
        windowCount: Int,
        modelURL: URL,
        config: FcpeModelConfig = .defaultV1,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> FcpePredictedByteBuffers {
        #if !canImport(CoreAI)
        _ = (melF32Le, windowCount, modelURL, config, onProgress)
        throw FcpeError.unsupportedOnSimulator
        #else
        let startTime = ContinuousClock.now
        let winFrames = config.windowFrames
        let melBins = config.melBins
        let outBins = config.outBins

        guard winFrames > 0, melBins > 0, outBins > 0 else {
            throw FcpeError.invalidConfig("FCPE config dimensions must be positive.")
        }
        guard windowCount > 0 else {
            throw FcpeError.invalidInput("Window count must be positive.")
        }
        let perWindowInput = winFrames * melBins
        let perWindowInputBytes = perWindowInput * MemoryLayout<Float>.size
        guard melF32Le.count == windowCount * perWindowInputBytes else {
            throw FcpeError.invalidInput(
                "Expected \(windowCount * perWindowInputBytes) input bytes, got \(melF32Le.count)."
            )
        }
        try Task.checkCancellation()

        let session = try await loadOrReuseSession(at: modelURL, functionName: config.functionName)
        let fn = session.function

        let perWindowOut = winFrames * outBins
        var probsAll = Data(capacity: windowCount * perWindowOut * MemoryLayout<Float>.size)
        var inputND = NDArray(shape: [1, winFrames, melBins], scalarType: .float32)
        var windowSlice = [Float](repeating: 0.0, count: perWindowInput)
        var probsBuf = [Float](repeating: 0.0, count: perWindowOut)

        for w in 0..<windowCount {
            try Task.checkCancellation()
            onProgress?(Double(w) / Double(windowCount))

            let byteStart = melF32Le.startIndex + w * perWindowInputBytes
            let byteEnd = byteStart + perWindowInputBytes
            windowSlice.withUnsafeMutableBytes { dstRaw in
                _ = melF32Le.copyBytes(to: dstRaw, from: byteStart..<byteEnd)
            }
            #if _endian(big)
            for i in 0..<perWindowInput {
                windowSlice[i] = Float(bitPattern: windowSlice[i].bitPattern.byteSwapped)
            }
            #endif
            try CoreAINDArrayTransfer.copyToFloat32NDArray(
                windowSlice,
                expectedShape: [1, winFrames, melBins],
                into: &inputND
            )

            var outputs: InferenceFunction.Outputs
            do {
                outputs = try await fn.run(inputs: [config.inputTensorName: inputND])
            } catch {
                throw FcpeError.inferenceFailed("CoreAI FCPE inference failed on window \(w + 1).")
            }

            guard let outVal = outputs.remove(config.outputTensorName), let outND = outVal.ndArray else {
                throw FcpeError.inferenceFailed("Missing output tensor '\(config.outputTensorName)'.")
            }
            try CoreAINDArrayTransfer.copyFromNDArray(
                outND,
                expectedShape: [1, winFrames, outBins],
                into: &probsBuf
            )
            Self.appendFloatsLittleEndian(probsBuf, to: &probsAll)
        }

        _ = session.model
        onProgress?(1.0)
        return FcpePredictedByteBuffers(
            windowCount: windowCount,
            probsF32Le: probsAll,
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
                    throw FcpeError.modelLoadFailed("Model function '\(functionName)' not found.")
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
            } catch let err as FcpeError {
                throw err
            } catch {
                lastError = error
                continue
            }
        }
        let detail = lastError.map { " (\($0.localizedDescription))" } ?? ""
        throw FcpeError.modelLoadFailed("Failed to specialize CoreAI FCPE model\(detail).")
    }
    #endif

    private static func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now)
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}
