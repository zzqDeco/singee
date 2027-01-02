// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple
import SingeeCore

/// Output from an off-main-actor vocal polish render (with optional VoxGlue v4 neural mixing).
struct AppleVocalPolishJobOutput: Sendable {
    let result: SingeeCore.VocalPolishResult
    let analysis: MusicTrackAnalysis?
    let usedVoxGlue: Bool
}

/// Thread-safe per-bundle generation tracker ensuring stale background vocal-polish tasks
/// cannot commit outdated results after newer user edits, preset changes, or disable actions (SG-011).
final class ApplePolishGenerationTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var generations: [String: UInt64] = [:]

    private static func normalize(_ bundlePath: String) -> String {
        URL(fileURLWithPath: bundlePath).standardizedFileURL.resolvingSymlinksInPath().path
    }

    @discardableResult
    func bump(bundlePath: String) -> UInt64 {
        let key = Self.normalize(bundlePath)
        lock.lock()
        defer { lock.unlock() }
        let next = (generations[key] ?? 0) &+ 1
        generations[key] = next
        return next
    }

    func current(bundlePath: String) -> UInt64 {
        let key = Self.normalize(bundlePath)
        lock.lock()
        defer { lock.unlock() }
        return generations[key] ?? 0
    }
}

/// Shared off-main-actor coordinator executing musical key/loudness analysis, optional
/// zero-boxing VoxGlue v4 CoreAI neural mixing, and pure-DSP fallback rendering.
enum AppleVocalPolishCoordinator {
    static func render(
        bundlePath: String,
        config: SingeeCore.VocalPolishConfig,
        useCleanVocal: Bool,
        bgmURL: URL?,
        cachedAnalysis: MusicTrackAnalysis?,
        analyzer: MusicUnderstandingAnalyzer,
        fcpePack: (modelURL: URL, configURL: URL?)? = nil,
        fcpeRunner: CoreAIFcpeEngine? = nil,
        voxtunePack: (modelURL: URL, configURL: URL?)? = nil,
        voxtuneRunner: CoreAIVoxTuneEngine? = nil,
        voxgluePack: (modelURL: URL, configURL: URL?)?,
        voxglueRunner: CoreAIVoxGlueEngine,
        inferenceGate: AppleCoreAIInferenceGate,
        isStale: @escaping @Sendable () -> Bool = { false }
    ) async throws -> AppleVocalPolishJobOutput {
        let worker = Task.detached(priority: .userInitiated) { () async throws -> AppleVocalPolishJobOutput in
            func checkActive() throws {
                try Task.checkCancellation()
                if isStale() {
                    throw CancellationError()
                }
            }

            try checkActive()
            if config.enabled, let fcpePack, let fcpeRunner {
                do {
                    try checkActive()
                    let job = try SingeeCore.prepareProjectFcpeJobBytes(
                        bundlePath: bundlePath,
                        useCleanVocal: useCleanVocal
                    )
                    try checkActive()
                    if job.vocalWindowCount > 0 || job.refWindowCount > 0 {
                        let fcpeCfg = try fcpePack.configURL.map { try FcpeModelConfig.load(from: $0) } ?? .defaultV1
                        var vocalProbs = Data()
                        var refProbs = Data()
                        if job.vocalWindowCount > 0 {
                            let pred = try await inferenceGate.withLock {
                                try await fcpeRunner.predictProbsBytes(
                                    melF32Le: job.vocalMelF32Le,
                                    windowCount: Int(job.vocalWindowCount),
                                    modelURL: fcpePack.modelURL,
                                    config: fcpeCfg
                                )
                            }
                            vocalProbs = pred.probsF32Le
                        }
                        try checkActive()
                        if job.refWindowCount > 0 {
                            let pred = try await inferenceGate.withLock {
                                try await fcpeRunner.predictProbsBytes(
                                    melF32Le: job.refMelF32Le,
                                    windowCount: Int(job.refWindowCount),
                                    modelURL: fcpePack.modelURL,
                                    config: fcpeCfg
                                )
                            }
                            refProbs = pred.probsF32Le
                        }
                        try checkActive()
                        try SingeeCore.commitProjectFcpeF0Bytes(
                            bundlePath: bundlePath,
                            useCleanVocal: useCleanVocal,
                            vocalWindowCount: job.vocalWindowCount,
                            vocalProbsF32Le: vocalProbs,
                            refWindowCount: job.refWindowCount,
                            refProbsF32Le: refProbs
                        )
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Gracefully fall back to built-in YIN-Viterbi F0 tracking.
                }
            }
            var analysis = cachedAnalysis
            if analysis == nil, let bgmURL {
                analysis = await analyzer.analyze(url: bgmURL)
            }
            try checkActive()
            let keyHints: [SingeeCore.KeySegmentInput] = (analysis?.keySegments ?? []).map { seg in
                SingeeCore.KeySegmentInput(
                    startMs: seg.startMs,
                    endMs: seg.endMs,
                    rootPitchClass: seg.rootPitchClass,
                    scale: seg.isMinor ? .minor : .major
                )
            }
            if config.enabled, let voxtunePack, let voxtuneRunner {
                do {
                    try checkActive()
                    let vtCfg = try voxtunePack.configURL.map { try VoxTuneModelConfig.load(from: $0) } ?? .defaultV1
                    let vtJob = try SingeeCore.prepareProjectVoxtuneJobBytesV2(
                        bundlePath: bundlePath,
                        config: config,
                        keySegments: keyHints,
                        useCleanVocal: useCleanVocal,
                        requestedFeatureDim: UInt32(vtCfg.featureDim),
                        requestedWindowFrames: UInt32(vtCfg.windowFrames),
                        requestedOverlapFrames: UInt32(vtCfg.overlapFrames)
                    )
                    try checkActive()
                    if vtJob.windowCount > 0 {
                        let vtPred = try await inferenceGate.withLock {
                            try await voxtuneRunner.predictPitchBytes(
                                featuresF32Le: vtJob.featuresF32Le,
                                controlsF32Le: vtJob.controlsF32Le,
                                windowCount: Int(vtJob.windowCount),
                                modelURL: voxtunePack.modelURL,
                                config: vtCfg
                            )
                        }
                        try checkActive()
                        let vtCurves = SingeeCore.VoxTuneCurveInputBytes(
                            windowCount: UInt32(vtPred.windowCount),
                            deltaCentsF32Le: vtPred.deltaCentsF32Le,
                            noteBoundaryProbsF32Le: vtPred.noteBoundaryProbsF32Le,
                            noteCenterDeltaCentsF32Le: vtPred.noteCenterDeltaCentsF32Le
                        )
                        try SingeeCore.commitProjectVoxtuneCurveBytes(
                            bundlePath: bundlePath,
                            config: config,
                            keySegments: keyHints,
                            useCleanVocal: useCleanVocal,
                            curves: vtCurves
                        )
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Gracefully fall back to built-in pure-DSP pitch curve planner.
                }
            }
            if let voxgluePack {
                do {
                    try checkActive()
                    let prepared = try SingeeCore.prepareProjectVoxglueJobBytes(
                        bundlePath: bundlePath,
                        config: config,
                        keySegments: keyHints,
                        bgmLufsDb: analysis?.integratedLoudnessLUFS,
                        useCleanVocal: useCleanVocal
                    )
                    try checkActive()
                    if prepared.windowCount > 0 {
                        let vgConfig = try voxgluePack.configURL.map { try VoxGlueModelConfig.load(from: $0) } ?? .defaultV5
                        let predicted = try await inferenceGate.withLock {
                            try await voxglueRunner.predictCurvesBytes(
                                featuresF32Le: prepared.featuresF32Le,
                                windowCount: Int(prepared.windowCount),
                                modelURL: voxgluePack.modelURL,
                                config: vgConfig
                            )
                        }
                        try checkActive()
                        let curves = SingeeCore.VoxGlueCurveInputBytes(
                            windowCount: UInt32(predicted.windowCount),
                            riderDbF32Le: predicted.riderDbF32Le,
                            vocalEqDbF32Le: predicted.vocalEqDbF32Le,
                            bgmMidCutDbF32Le: predicted.bgmMidCutDbF32Le,
                            globalParamsF32Le: predicted.globalParamsF32Le
                        )
                        let result = try SingeeCore.renderProjectVoxgluePolishBytes(
                            bundlePath: bundlePath,
                            config: config,
                            keySegments: keyHints,
                            bgmLufsDb: analysis?.integratedLoudnessLUFS,
                            useCleanVocal: useCleanVocal,
                            curves: curves
                        )
                        try checkActive()
                        return AppleVocalPolishJobOutput(
                            result: result,
                            analysis: analysis,
                            usedVoxGlue: true
                        )
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Gracefully fall back to built-in pure-DSP studio vocal chain.
                }
            }
            try checkActive()
            let result = try SingeeCore.renderProjectVocalPolish(
                bundlePath: bundlePath,
                config: config,
                keySegments: keyHints,
                bgmLufsDb: analysis?.integratedLoudnessLUFS,
                useCleanVocal: useCleanVocal
            )
            try checkActive()
            return AppleVocalPolishJobOutput(
                result: result,
                analysis: analysis,
                usedVoxGlue: false
            )
        }

        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
