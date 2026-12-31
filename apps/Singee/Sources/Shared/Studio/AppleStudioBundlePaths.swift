// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple
import SingeeCore

extension SingeeCore.ProjectSummary {
    /// Stable bundle-unique identifier distinguishing duplicated `.singee` folders
    /// that share the same internal `project.json` `projectId`.
    var instanceKey: String {
        bundlePath.isEmpty ? projectId : bundlePath
    }
}

/// Canonical `.singee` bundle file paths and active playback track resolution shared by macOS and iOS.
enum AppleStudioBundlePaths: Sendable {
    static let vocalRawFileName = "vocal_raw.wav"
    static let bgmRawFileName = "bgm_raw.wav"
    static let renderCacheDirectoryName = "render_cache"
    static let bgmInstrumentalRelativePath = "render_cache/bgm_inst.wav"
    static let vocalCleanRelativePath = "render_cache/vocal_clean.wav"
    static let vocalPolishedRelativePath = "render_cache/vocal_polished.wav"
    static let bgmRawGluedRelativePath = "render_cache/bgm_raw_glued.wav"
    static let bgmInstGluedRelativePath = "render_cache/bgm_inst_glued.wav"

    static func bundleURL(for project: SingeeCore.ProjectSummary) -> URL {
        URL(fileURLWithPath: project.bundlePath, isDirectory: true)
    }

    static func vocalRawURL(_ bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(vocalRawFileName)
    }

    static func bgmRawURL(_ bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(bgmRawFileName)
    }

    static func renderCacheDirectoryURL(_ bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(renderCacheDirectoryName, isDirectory: true)
    }

    static func bgmInstrumentalURL(_ bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(bgmInstrumentalRelativePath)
    }

    static func vocalCleanURL(_ bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(vocalCleanRelativePath)
    }

    static func vocalPolishedURL(_ bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(vocalPolishedRelativePath)
    }

    static func bgmRawGluedURL(_ bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(bgmRawGluedRelativePath)
    }

    static func bgmInstGluedURL(_ bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(bgmInstGluedRelativePath)
    }

    /// Selects the active vocal track URL (`vocal_polished.wav` -> `vocal_clean.wav` -> `vocal_raw.wav`).
    static func activeVocalTrackURL(
        for project: SingeeCore.ProjectSummary,
        isComparingDryVocal: Bool,
        polishEnabled: Bool,
        useCleanVocal: Bool
    ) -> URL {
        let bundle = bundleURL(for: project)
        if !isComparingDryVocal && polishEnabled && project.hasPolishedVocal {
            return vocalPolishedURL(bundle)
        }
        if useCleanVocal && project.hasCleanVocal {
            return vocalCleanURL(bundle)
        }
        return vocalRawURL(bundle)
    }

    /// Resolves active BGM preview URLs (`bgm_raw_glued.wav` / `bgm_inst_glued.wav` when glued
    /// polish is active and valid on disk, falling back to `bgm_raw.wav` / `bgm_inst.wav`).
    static func activeBgmTrackURLs(
        for project: SingeeCore.ProjectSummary,
        isComparingDryVocal: Bool,
        polishEnabled: Bool,
        mixGlue: Float,
        fileManager: FileManager = .default
    ) -> (bgmURL: URL?, bgmInstURL: URL?, mixGlue: Float) {
        guard project.hasBgm else { return (nil, nil, 0.0) }
        let bundle = bundleURL(for: project)
        let rawURL = bgmRawURL(bundle)
        let instURL: URL? = project.hasBgmInstrumental ? bgmInstrumentalURL(bundle) : nil

        let useGlued = !isComparingDryVocal
            && polishEnabled
            && project.hasPolishedVocal
            && mixGlue > 0.001
        guard useGlued else {
            return (rawURL, instURL, 0.0)
        }

        let gluedRaw = bgmRawGluedURL(bundle)
        let effectiveBgmURL = fileManager.fileExists(atPath: gluedRaw.path(percentEncoded: false))
            ? gluedRaw
            : rawURL
        let effectiveInstURL: URL?
        if let instURL {
            let gluedInst = bgmInstGluedURL(bundle)
            effectiveInstURL = fileManager.fileExists(atPath: gluedInst.path(percentEncoded: false))
                ? gluedInst
                : instURL
        } else {
            effectiveInstURL = nil
        }
        return (effectiveBgmURL, effectiveInstURL, mixGlue)
    }

    /// Resolves the accompaniment audio file and cache tag used for musical key/loudness analysis.
    static func analysisBgmURL(for project: SingeeCore.ProjectSummary) -> (url: URL?, sourceTag: String) {
        let sourceTag = project.hasBgmInstrumental ? "inst" : "raw"
        guard project.hasBgm else { return (nil, sourceTag) }
        let bundle = bundleURL(for: project)
        let url = project.hasBgmInstrumental ? bgmInstrumentalURL(bundle) : bgmRawURL(bundle)
        return (url, sourceTag)
    }
}

/// Non-RT PCM sink bridging platform capture drain threads to `SingeeCore.TakeRecorder`
/// over the zero-boxing packed little-endian IEEE-754 byte-buffer FFI path.
///
/// Serializes appends against `finish` / `cancel` using a standard lock (never invoked on
/// real-time audio callbacks inside `SingeeRT`) and tracks write failures without logging
/// filesystem paths or raw audio samples.
final class AppleRecorderPcmSink: @unchecked Sendable {
    private let recorder: SingeeCore.TakeRecorder
    private let lock = NSLock()
    private var isClosed = false
    private var isCanceled = false
    private var finishedSummary: SingeeCore.ProjectSummary?
    private var writeErrorOccurred = false

    init(recorder: SingeeCore.TakeRecorder) {
        self.recorder = recorder
    }

    var hadWriteError: Bool {
        lock.withLock { writeErrorOccurred }
    }

    func onVocalPcm(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let pcmBytes = samples.withUnsafeBytes { Data($0) }
        lock.withLock {
            guard !isClosed && !isCanceled else { return }
            do {
                try recorder.appendVocalPcmLeBytes(pcmF32Le: pcmBytes)
            } catch {
                writeErrorOccurred = true
            }
        }
    }

    func onBgmPcm(_ interleavedStereo: [Float]) {
        guard !interleavedStereo.isEmpty else { return }
        let pcmBytes = interleavedStereo.withUnsafeBytes { Data($0) }
        lock.withLock {
            guard !isClosed && !isCanceled else { return }
            do {
                try recorder.appendBgmPcmLeBytes(pcmF32Le: pcmBytes)
            } catch {
                writeErrorOccurred = true
            }
        }
    }

    /// Finalizes the recording synchronously under lock.
    ///
    /// Idempotent after success: if another thread already finished (e.g. `stopRecording`
    /// racing with `shutdown`), waits for that finish to complete and returns the cached summary.
    /// If `recorder.finish` fails, keeps the sink retryable without deleting raw tracks.
    func finish(alignmentOffsetMs: Double) throws -> SingeeCore.ProjectSummary {
        try lock.withLock {
            if let existing = finishedSummary {
                return existing
            }
            guard !isCanceled else {
                throw SingeeCore.BridgeError.InvalidState
            }
            let summary = try recorder.finish(alignmentOffsetMs: alignmentOffsetMs)
            isClosed = true
            finishedSummary = summary
            return summary
        }
    }

    func cancel() {
        lock.withLock {
            guard !isClosed && !isCanceled else { return }
            isCanceled = true
            isClosed = true
            recorder.cancel()
        }
    }
}

#if os(macOS)
extension AppleRecorderPcmSink: MacAudioPcmSink {}
#elseif os(iOS)
extension AppleRecorderPcmSink: IOSPcmCaptureSink {}
#endif

/// Thread-safe monotonic integer-percentage progress gate preventing main-actor UI flooding.
final class AppleProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPercent = -1

    func shouldEmit(progress: Double) -> Bool {
        let clamped = min(max(progress.isFinite ? progress : 0, 0), 1)
        let percent = Int((clamped * 100.0).rounded())
        return lock.withLock {
            if percent > lastPercent || (clamped >= 1.0 && lastPercent < 100) {
                lastPercent = percent
                return true
            }
            return false
        }
    }
}

/// FIFO cancellation-safe async gate serializing CoreAI inference passes so concurrent jobs
/// never double ANE/GPU memory while pure-CPU stages continue running in parallel.
actor AppleCoreAIInferenceGate {
    private var isLocked = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    nonisolated func withLock<T: Sendable>(
        onWait: (@Sendable () -> Void)? = nil,
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire(onWait: onWait)
        do {
            try Task.checkCancellation()
            let result = try await body()
            await release()
            return result
        } catch {
            await release()
            throw error
        }
    }

    private func acquire(onWait: (@Sendable () -> Void)?) async throws {
        if !isLocked {
            try Task.checkCancellation()
            isLocked = true
            return
        }
        try Task.checkCancellation()
        onWait?()
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if !self.isLocked && self.waiters.isEmpty {
                    self.isLocked = true
                    continuation.resume(returning: ())
                    return
                }
                self.waiters.append((id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            // Keep `isLocked = true`; ownership transfers directly to `next`.
            // If `next` was cancelled in flight, its `withLock` catch block releases immediately.
            next.continuation.resume(returning: ())
            return
        }
        isLocked = false
    }
}
