// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import CryptoKit
import Foundation
import Observation
import SingeeApple
import SingeeCore
import UniformTypeIdentifiers

/// Deferred offline AI action triggered immediately after the user accepts a model pack license.
enum PendingAIAction: Equatable, Sendable {
    case separateSelectedProject
    case separateLoadedFile
    case processAllSelectedProject
}

/// Active audition-only solo state in the mix preview view (does not alter exported tracks).
enum SoloTrack: Equatable, Sendable {
    case none
    case vocal
    case bgm
}

/// FIFO async gate serializing CoreAI neural-network passes so two overlapping passes
/// never double ANE/GPU memory, while pure-CPU stages (such as `OfflineEchoCanceller`)
/// continue running in parallel.
private actor CoreAIInferenceGate {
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

/// Outcome of the offline three-stage clean-vocal extraction worker
/// (Stage 1 Hammerstein AEC -> Stage 2 UVR-MDX-NET -> Stage 3 DeepFilterNet3).
private struct EchoExtractionOutcome: Sendable {
    let result: EchoCancellationResult
    let didUseMDX: Bool
    let didUseDFNet3: Bool
    let aiFallbackSkipped: Bool
    let denoisedWithoutBleed: Bool

    var didUseAI: Bool {
        didUseMDX || didUseDFNet3
    }
}

/// Thread-safe monotonic progress gate to avoid flooding the main actor with redundant updates.
private final class ProgressGate: @unchecked Sendable {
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

/// Top-level workspace destinations in the macOS Phase 1 UI.
enum MacWorkspaceTab: String, Hashable, CaseIterable, Identifiable, Sendable {
    case record
    case projects
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .record:
            "录音"
        case .projects:
            "作品"
        case .settings:
            "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .record:
            "mic.fill"
        case .projects:
            "music.note.list"
        case .settings:
            "gearshape.fill"
        }
    }
}

/// Supported offline export audio formats.
enum MacExportFormat: String, Hashable, CaseIterable, Identifiable, Sendable {
    case m4a
    case wav

    var id: Self { self }

    var title: String {
        switch self {
        case .m4a:
            "M4A (AAC · 推荐分享)"
        case .wav:
            "WAV (48 kHz 无损)"
        }
    }

    var shortLabel: String {
        switch self {
        case .m4a:
            "M4A"
        case .wav:
            "WAV"
        }
    }

    var fileExtension: String {
        rawValue
    }

    var contentType: UTType {
        switch self {
        case .m4a:
            UTType(filenameExtension: "m4a") ?? .mpeg4Audio
        case .wav:
            .wav
        }
    }
}

/// Non-RT PCM sink bridging `MacAudioEngine`'s background writer callbacks to `SingeeCore.TakeRecorder`.
///
/// Serializes appends against `finish` / `cancel` using a standard lock (never invoked on real-time
/// audio callbacks inside `SingeeRT`) and tracks write failures without logging paths or audio data.
private final class RecorderPcmSink: MacAudioPcmSink, @unchecked Sendable {
    private let recorder: SingeeCore.TakeRecorder
    private let lock = NSLock()
    private var isClosed = false
    private var writeErrorOccurred = false

    init(recorder: SingeeCore.TakeRecorder) {
        self.recorder = recorder
    }

    var hadWriteError: Bool {
        lock.withLock { writeErrorOccurred }
    }

    func onVocalPcm(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.withLock {
            guard !isClosed else { return }
            do {
                try recorder.appendVocalPcm(samples: samples)
            } catch {
                writeErrorOccurred = true
            }
        }
    }

    func onBgmPcm(_ interleavedStereo: [Float]) {
        guard !interleavedStereo.isEmpty else { return }
        lock.withLock {
            guard !isClosed else { return }
            do {
                try recorder.appendBgmPcm(interleavedStereo: interleavedStereo)
            } catch {
                writeErrorOccurred = true
            }
        }
    }

    func finish(alignmentOffsetMs: Double) throws -> SingeeCore.ProjectSummary {
        try lock.withLock {
            isClosed = true
            return try recorder.finish(alignmentOffsetMs: alignmentOffsetMs)
        }
    }

    func cancel() {
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            recorder.cancel()
        }
    }
}

/// Non-RT in-memory PCM sink used exclusively during the 18-second speaker acoustic calibration.
private final class CalibrationPcmSink: MacAudioPcmSink, @unchecked Sendable {
    private let maxFrames: Int
    private let lock = NSLock()
    private var mic: [Float] = []
    private var refL: [Float] = []
    private var refR: [Float] = []

    init(maxFrames: Int = 22 * 48_000) {
        self.maxFrames = maxFrames
        self.mic.reserveCapacity(19 * 48_000)
        self.refL.reserveCapacity(19 * 48_000)
        self.refR.reserveCapacity(19 * 48_000)
    }

    func onVocalPcm(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.withLock {
            let remaining = maxFrames - mic.count
            if remaining <= 0 { return }
            if samples.count <= remaining {
                mic.append(contentsOf: samples)
            } else {
                mic.append(contentsOf: samples.prefix(remaining))
            }
        }
    }

    func onBgmPcm(_ interleavedStereo: [Float]) {
        let frames = interleavedStereo.count / 2
        guard frames > 0 else { return }
        lock.withLock {
            let remaining = maxFrames - refL.count
            let take = min(frames, remaining)
            guard take > 0 else { return }
            for i in 0..<take {
                refL.append(interleavedStereo[i * 2])
                refR.append(interleavedStereo[i * 2 + 1])
            }
        }
    }

    func snapshot() -> (mic: [Float], refL: [Float], refR: [Float]) {
        lock.withLock { (mic, refL, refR) }
    }
}

/// Main-actor session store coordinating `MacAudioEngine`, `MacMixPlayer`, and `SingeeCore` on macOS.
@MainActor
@Observable
final class SingeeSessionStore {
    static let internalSampleRateHz: Double = 48_000
    static let waveHistoryCapacity = 180
    static let minGainDb: Double = -60.0
    static let maxGainDb: Double = 24.0
    static let minAlignmentOffsetMs: Double = -10_000.0
    static let maxAlignmentOffsetMs: Double = 10_000.0

    private let engine: MacAudioEngine
    private let mixPlayer: MacMixPlayer
    private let projectsDirectoryURL: URL
    private let separatedCacheDirectoryURL: URL
    private let acousticProfilesDirectoryURL: URL
    private let modelPackManager: ModelPackManager
    private let stemSeparator: CoreAIStemSeparator
    private let vocalDenoiser: CoreAIDeepFilterNet3Enhancer
    private let voxglueEngine: CoreAIVoxGlueEngine
    private let echoCanceller: OfflineEchoCanceller
    private let musicAnalyzer: MusicUnderstandingAnalyzer
    private let coreAIGate = CoreAIInferenceGate()
    private let bridge: any UniffiBridge
    private let coreSupportsCoreAI: Bool

    let stemPackEntry: ModelPackCatalogEntry
    let denoisePackEntry: ModelPackCatalogEntry
    let voxglueGeneralPackEntry: ModelPackCatalogEntry
    let voxglueDfnet3PackEntry: ModelPackCatalogEntry

    private var activeRecorderSink: RecorderPcmSink?
    private var telemetryTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var alignmentDebounceTask: Task<Void, Never>?
    private var alignmentPolishRefreshTask: Task<Void, Never>?
    private var mixSaveDebounceTask: Task<Void, Never>?
    private var bannerAutoDismissTask: Task<Void, Never>?
    private var stemTask: Task<Void, Never>?
    private var echoTask: Task<Void, Never>?
    private var polishDebounceTask: Task<Void, Never>?
    private var polishTask: Task<Void, Never>?
    private var calibrationTask: Task<Void, Never>?
    private var activeStemJobID: UUID?
    private var activeEchoJobID: UUID?
    private var activePolishJobID: UUID?
    private var pendingAutoEchoProjectIDs: Set<String> = []
    private var pendingAutoPolishProjectIDs: Set<String> = []
    private var musicAnalysisCache: [String: MusicTrackAnalysis] = [:]
    private var musicAnalysisSourceTag: [String: String] = [:]
    private var noteEditUndoStack: [[SingeeCore.NoteEdit]] = []
    private var noteEditRedoStack: [[SingeeCore.NoteEdit]] = []
    private var lastSeekAt: ContinuousClock.Instant?
    private var loadedOriginalFileURL: URL?
    private var pendingAIAction: PendingAIAction? = nil
    private var hasBootstrapped = false
    private var isTransitioningAudio = false
    private var healthPollCounter = 0
    private var lastOutputWasBluetooth = false

    // MARK: - Navigation & Status

    var activeTab: MacWorkspaceTab = .record
    var bannerMessage: String?
    var bannerIsError = false
    var isFinishingRecording = false
    var lastExportNotice: String?
    var lastExportedURL: URL?

    // MARK: - Capabilities & Devices

    var availableModes: [MacAccompanimentMode]
    var inputDevices: [AudioDeviceInfo] = []
    var outputDevices: [AudioDeviceInfo] = []
    private(set) var preferredNonBluetoothMic: AudioDeviceInfo?
    var selectedInputID: AudioObjectID?
    var selectedOutputID: AudioObjectID?
    var runningApps: [RunningAudioAppInfo] = []
    var tapTarget: TapTargetSelection = .allSystemExcludingSelf
    var health: HardwareHealthSnapshot
    var telemetry: LiveTelemetrySnapshot

    // MARK: - Recording & Monitoring Controls

    var selectedMode: MacAccompanimentMode
    var loadedFileName: String?
    var loadedFileDurationSec: Double?
    var loadedFileUsingInstrumental = false

    var monitorEnabled = true
    var reverbEnabled = false
    var reverbWet: Float = 0.18
    var vocalMonitorGain: Float = 1.0
    var bgmMonitorGain: Float = 1.0

    var vocalPeakHold: Float = 0
    var bgmPeakHold: Float = 0
    var vocalWaveHistory: [Float]
    var bgmWaveHistory: [Float]

    // MARK: - Projects & Mix Preview

    var projects: [SingeeCore.ProjectSummary] = []
    var selectedProjectID: String?
    var mixVocalGainDb: Double = 0
    var mixBgmGainDb: Double = 0
    var mixAlignmentOffsetMs: Double = 0
    var mixOriginalVocalMix: Double = 1.0
    var mixUseCleanVocal: Bool = false
    var mixVocalMuted = false
    var mixBgmMuted = false
    var mixIncludeBgm = true
    var soloTrack: SoloTrack = .none
    var selectedExportFormat: MacExportFormat = .m4a
    var isPlaying = false
    var playbackTime: Double = 0
    var playbackDuration: Double = 0

    // MARK: - Model Packs & Offline AI Processing

    var stemPackState: ModelPackInstallState = .notInstalled
    var stemPackMetadata: InstalledModelPackMeta? = nil
    var denoisePackState: ModelPackInstallState = .notInstalled
    var denoisePackMetadata: InstalledModelPackMeta? = nil
    var voxglueGeneralPackState: ModelPackInstallState = .notInstalled
    var voxglueGeneralPackMetadata: InstalledModelPackMeta? = nil
    var voxglueDfnet3PackState: ModelPackInstallState = .notInstalled
    var voxglueDfnet3PackMetadata: InstalledModelPackMeta? = nil
    var activeModelSheetPackID: String = ModelPackCatalog.stemVocalRemovalID
    var showModelPackSheet = false
    var isImportingModelPack = false
    var modelPackErrorMessage: String? = nil

    var separatingProjectID: String? = nil
    var isSeparatingLoadedFile: Bool = false
    var stemProgress: Double = 0
    var stemStatusText = ""

    var echoProjectID: String? = nil
    var echoProgress: Double = 0
    var echoStatusText = ""
    var echoUseAIResidualCleanup = true
    var lastEchoResults: [String: EchoCancellationResult] = [:]
    var lastEchoUsedAI: [String: Bool] = [:]
    var lastEchoUsedDFNet3: [String: Bool] = [:]

    var polishConfig: SingeeCore.VocalPolishConfig
    var isComparingDryVocal = false
    var polishingProjectID: String? = nil
    var lastPolishResults: [String: SingeeCore.VocalPolishResult] = [:]
    var showNoteTuningSheet = false

    var activeAcousticProfile: SpeakerAcousticProfile? = nil
    var showSpeakerCalibrationSheet = false
    var isCalibratingSpeaker = false
    var speakerCalibrationProgress: Double = 0
    var speakerCalibrationStatusText = ""
    var speakerCalibrationErrorMessage: String? = nil

    var exportingProjectID: String? = nil

    init(bridge: any UniffiBridge = UniffiCoreBridge()) {
        self.bridge = bridge
        let engine = MacAudioEngine()
        self.engine = engine
        self.mixPlayer = MacMixPlayer()

        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        let singeeSupport = appSupport.appendingPathComponent("Singee", isDirectory: true)
        let projectsOverride = ProcessInfo.processInfo.environment["SINGEE_PROJECTS_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let projectsOverride, !projectsOverride.isEmpty {
            let expanded = (projectsOverride as NSString).expandingTildeInPath
            self.projectsDirectoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        } else {
            self.projectsDirectoryURL = singeeSupport
                .appendingPathComponent("Projects", isDirectory: true)
        }
        self.separatedCacheDirectoryURL = singeeSupport
            .appendingPathComponent("SeparatedCache", isDirectory: true)
        self.acousticProfilesDirectoryURL = singeeSupport
            .appendingPathComponent("AcousticProfiles", isDirectory: true)
        self.modelPackManager = ModelPackManager()
        self.stemSeparator = CoreAIStemSeparator()
        self.vocalDenoiser = CoreAIDeepFilterNet3Enhancer()
        self.voxglueEngine = CoreAIVoxGlueEngine()
        self.echoCanceller = OfflineEchoCanceller()
        self.musicAnalyzer = MusicUnderstandingAnalyzer()
        var defaultPolish = SingeeCore.presetDefaultVocalPolishConfig(preset: Self.preferredDefaultPolishPreset())
        defaultPolish.enabled = false
        self.polishConfig = defaultPolish
        if let storedFormat = UserDefaults.standard.string(forKey: SingeePreferenceKeys.macDefaultExportFormat),
           let parsedFormat = MacExportFormat(rawValue: storedFormat)
        {
            self.selectedExportFormat = parsedFormat
        }
        self.stemPackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.stemVocalRemovalID }!
        self.denoisePackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.vocalDenoiseID }!
        self.voxglueGeneralPackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.voxglueGeneralID }!
        self.voxglueDfnet3PackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.voxglueDfnet3ID }!

        let rawCaps = SingeeCore.platformCapabilities(platform: .macOs)
        self.coreSupportsCoreAI = rawCaps.coreAi
        var modes: [MacAccompanimentMode] = []
        if rawCaps.systemPassthrough { modes.append(.systemPassthrough) }
        if rawCaps.systemManagedMix { modes.append(.systemManagedMix) }
        if rawCaps.filePlayback { modes.append(.filePlayback) }
        if modes.isEmpty { modes = [.filePlayback] }
        self.availableModes = modes
        self.selectedMode = modes.contains(.systemPassthrough) ? .systemPassthrough : (modes.first ?? .filePlayback)

        let initialHealth = engine.healthSnapshot()
        self.health = initialHealth
        self.telemetry = engine.telemetry()
        self.lastOutputWasBluetooth = initialHealth.isBluetoothOutput
        let initialMonitor = !(initialHealth.monitoringLockedOff || initialHealth.isBluetoothOutput)
        self.monitorEnabled = initialMonitor
        engine.setMonitorEnabled(initialMonitor)
        self.vocalWaveHistory = Array(repeating: 0, count: Self.waveHistoryCapacity)
        self.bgmWaveHistory = Array(repeating: 0, count: Self.waveHistoryCapacity)
    }

    // MARK: - Derived State

    var isRecording: Bool {
        telemetry.isRecording
    }

    var isMonitoring: Bool {
        telemetry.isMonitoring
    }

    var canToggleAudio: Bool {
        !isTransitioningAudio && !isFinishingRecording
    }

    var currentRecordingState: SingeeCore.RecordingState {
        if telemetry.isRecording { return .recording }
        if telemetry.isMonitoring { return .monitoring }
        return .idle
    }

    var totalDroppedSamples: UInt64 {
        telemetry.vocalDroppedSamples &+ telemetry.bgmDroppedSamples
    }

    var recordedDurationText: String {
        Self.formatStopwatch(frames: telemetry.recordedVocalFrames)
    }

    var tapTargetAppID: AudioObjectID? {
        switch tapTarget {
        case .allSystemExcludingSelf:
            nil
        case let .specificApp(objectID):
            objectID
        }
    }

    var selectedProject: SingeeCore.ProjectSummary? {
        guard let selectedProjectID else { return nil }
        return projects.first { $0.projectId == selectedProjectID }
    }

    var hasUnsavedMixChanges: Bool {
        guard let project = selectedProject else { return false }
        return abs(mixVocalGainDb - project.vocalGainDb) > 0.01
            || abs(mixBgmGainDb - project.bgmGainDb) > 0.01
            || abs(mixAlignmentOffsetMs - project.alignmentOffsetMs) > 0.01
            || abs(mixOriginalVocalMix - project.originalVocalMix) > 0.005
            || mixUseCleanVocal != project.useCleanVocal
    }

    var supportsCoreAI: Bool {
        coreSupportsCoreAI && AppleMLCapabilities.current.supportsCoreAI
    }

    var isSeparatingStem: Bool {
        separatingProjectID != nil || isSeparatingLoadedFile
    }

    var isCancellingEcho: Bool {
        echoProjectID != nil
    }

    var isExporting: Bool {
        exportingProjectID != nil
    }

    var isPolishingSelectedProject: Bool {
        selectedProjectID != nil && polishingProjectID == selectedProjectID
    }

    var selectedProjectPolishResult: SingeeCore.VocalPolishResult? {
        selectedProjectID.flatMap { lastPolishResults[$0] }
    }

    var canUndoNoteEdit: Bool {
        !noteEditUndoStack.isEmpty
    }

    var canRedoNoteEdit: Bool {
        !noteEditRedoStack.isEmpty
    }

    var isBusyProcessingAudio: Bool {
        isSeparatingStem || isCancellingEcho || polishingProjectID != nil || isCalibratingSpeaker || isExporting
    }

    var selectedOutputDeviceName: String {
        if let id = selectedOutputID, let dev = outputDevices.first(where: { $0.id == id }) {
            return dev.name
        }
        return health.outputDevice?.name ?? "默认扬声器"
    }

    var selectedInputDeviceName: String {
        if let id = selectedInputID, let dev = inputDevices.first(where: { $0.id == id }) {
            return dev.name
        }
        return health.inputDevice?.name ?? "默认麦克风"
    }

    func isSeparating(projectID: String) -> Bool {
        separatingProjectID == projectID
    }

    func isCancellingEcho(projectID: String) -> Bool {
        echoProjectID == projectID
    }

    func isPolishing(projectID: String) -> Bool {
        polishingProjectID == projectID
    }

    func isProcessing(projectID: String) -> Bool {
        separatingProjectID == projectID
            || echoProjectID == projectID
            || polishingProjectID == projectID
            || exportingProjectID == projectID
    }

    var isAnyAIBusyForSelectedProject: Bool {
        selectedProjectID.map {
            separatingProjectID == $0 || echoProjectID == $0 || polishingProjectID == $0
        } ?? false
    }

    var selectedProjectEchoResult: EchoCancellationResult? {
        selectedProjectID.flatMap { lastEchoResults[$0] }
    }

    var selectedProjectEchoUsedAI: Bool {
        selectedProjectID.flatMap { lastEchoUsedAI[$0] } ?? false
    }

    var selectedProjectEchoUsedDFNet3: Bool {
        selectedProjectID.flatMap { lastEchoUsedDFNet3[$0] } ?? false
    }

    var activeModelSheetEntry: ModelPackCatalogEntry {
        switch activeModelSheetPackID {
        case denoisePackEntry.id:
            return denoisePackEntry
        case voxglueGeneralPackEntry.id:
            return voxglueGeneralPackEntry
        case voxglueDfnet3PackEntry.id:
            return voxglueDfnet3PackEntry
        default:
            return stemPackEntry
        }
    }

    var activeModelSheetState: ModelPackInstallState {
        switch activeModelSheetPackID {
        case denoisePackEntry.id:
            return denoisePackState
        case voxglueGeneralPackEntry.id:
            return voxglueGeneralPackState
        case voxglueDfnet3PackEntry.id:
            return voxglueDfnet3PackState
        default:
            return stemPackState
        }
    }

    var activeModelSheetMetadata: InstalledModelPackMeta? {
        switch activeModelSheetPackID {
        case denoisePackEntry.id:
            return denoisePackMetadata
        case voxglueGeneralPackEntry.id:
            return voxglueGeneralPackMetadata
        case voxglueDfnet3PackEntry.id:
            return voxglueDfnet3PackMetadata
        default:
            return stemPackMetadata
        }
    }

    private func preferredReadyVoxGluePack(useCleanVocal: Bool) -> (modelURL: URL, configURL: URL?)? {
        guard supportsCoreAI else { return nil }
        let orderedStates = useCleanVocal
            ? [voxglueDfnet3PackState, voxglueGeneralPackState]
            : [voxglueGeneralPackState, voxglueDfnet3PackState]
        for state in orderedStates {
            if case let .ready(modelURL, configURL) = state {
                return (modelURL, configURL)
            }
        }
        return nil
    }

    var shouldShowTapSilentWarning: Bool {
        guard telemetry.tapSilentWarning else { return false }
        guard telemetry.isMonitoring || telemetry.isRecording else { return false }
        switch selectedMode {
        case .systemPassthrough, .systemManagedMix:
            return true
        case .filePlayback:
            return false
        }
    }

    var coreVersionText: String {
        bridge.coreVersion()
    }

    // MARK: - Lifecycle

    func bootstrap() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        ensureProjectsDirectoryExists()
        refreshDevices()
        refreshRunningApps()
        refreshModelPackState()
        reloadProjects(selecting: nil)
    }

    func shutdown() {
        flushPendingMixSaveIfNeeded()
        telemetryTask?.cancel()
        telemetryTask = nil
        playbackTask?.cancel()
        playbackTask = nil
        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil
        alignmentPolishRefreshTask?.cancel()
        alignmentPolishRefreshTask = nil
        mixSaveDebounceTask?.cancel()
        mixSaveDebounceTask = nil
        stemTask?.cancel()
        stemTask = nil
        echoTask?.cancel()
        echoTask = nil
        polishDebounceTask?.cancel()
        polishDebounceTask = nil
        polishTask?.cancel()
        polishTask = nil
        calibrationTask?.cancel()
        calibrationTask = nil
        activeStemJobID = nil
        activeEchoJobID = nil
        activePolishJobID = nil
        separatingProjectID = nil
        isSeparatingLoadedFile = false
        echoProjectID = nil
        polishingProjectID = nil
        isCalibratingSpeaker = false
        stemProgress = 0
        stemStatusText = ""
        echoProgress = 0
        echoStatusText = ""
        hasBootstrapped = false

        if isPlaying {
            mixPlayer.stop()
            isPlaying = false
        }

        if let sink = activeRecorderSink {
            _ = engine.stopRecording()
            sink.cancel()
            activeRecorderSink = nil
        }

        if engine.telemetry().isMonitoring {
            engine.stopMonitoring()
        }
        resetMeters()
        telemetry = engine.telemetry()
    }

    func selectTab(_ tab: MacWorkspaceTab) {
        if activeTab == .projects && tab != .projects {
            flushPendingMixSaveIfNeeded()
            if isPlaying {
                stopPlayback()
            }
        }
        if tab != .record && !isRecording && isMonitoring {
            engine.stopMonitoring()
            stopTelemetryLoop()
            resetMeters()
            telemetry = engine.telemetry()
        }
        if tab == .settings {
            refreshDevices()
            refreshModelPackState()
        }
        activeTab = tab
    }

    var pendingLicensePackCount: Int {
        var count = 0
        if stemPackState == .installedPendingLicense { count += 1 }
        if denoisePackState == .installedPendingLicense { count += 1 }
        return count
    }

    func setDefaultExportFormat(_ format: MacExportFormat) {
        UserDefaults.standard.set(format.rawValue, forKey: SingeePreferenceKeys.macDefaultExportFormat)
        selectedExportFormat = format
    }

    func revealProjectsDirectoryInFinder() {
        ensureProjectsDirectoryExists()
        NSWorkspace.shared.open(projectsDirectoryURL)
    }

    static func preferredDefaultPolishPreset() -> SingeeCore.VocalPolishPreset {
        let raw = UserDefaults.standard.string(forKey: SingeeDefaultPolishPreset.storageKey)
        switch SingeeDefaultPolishPreset(rawValue: raw ?? "") ?? .popKtv {
        case .natural: return .natural
        case .popKtv: return .popKtv
        case .studio: return .studio
        case .warmFolk: return .warmFolk
        case .lightElectro: return .lightElectro
        }
    }

    func dismissBanner() {
        bannerAutoDismissTask?.cancel()
        bannerAutoDismissTask = nil
        bannerMessage = nil
        bannerIsError = false
    }

    // MARK: - Devices & Running Apps

    func refreshDevices() {
        inputDevices = engine.listInputDevices()
        outputDevices = engine.listOutputDevices()
        preferredNonBluetoothMic = Self.resolvePreferredNonBluetoothMic(from: inputDevices)
        let snapshot = engine.healthSnapshot()
        applyHealthSnapshot(snapshot)

        if let currentInput = selectedInputID,
           inputDevices.contains(where: { $0.id == currentInput })
        {
            // Keep existing selection.
        } else {
            selectedInputID = snapshot.inputDevice?.id ?? inputDevices.first?.id
        }

        if let currentOutput = selectedOutputID,
           outputDevices.contains(where: { $0.id == currentOutput })
        {
            // Keep existing selection.
        } else {
            selectedOutputID = snapshot.outputDevice?.id ?? outputDevices.first?.id
        }
        refreshActiveAcousticProfile()
    }

    func refreshRunningApps() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        runningApps = engine.listRunningAudioApps().filter { $0.pid != myPID }

        if case let .specificApp(objectID) = tapTarget,
           !isRecording,
           !runningApps.contains(where: { $0.id == objectID })
        {
            tapTarget = .allSystemExcludingSelf
            if selectedMode == .systemPassthrough || selectedMode == .systemManagedMix {
                try? engine.setMode(selectedMode, target: .allSystemExcludingSelf)
            }
        }
    }

    func switchToPreferredNonBluetoothMic() {
        guard !isRecording else {
            setError("录音中无法切换音频设备，请先停止录制。")
            return
        }
        if inputDevices.isEmpty {
            refreshDevices()
        }
        guard let target = preferredNonBluetoothMic else {
            setError("未检测到可用的内置或有线麦克风。")
            return
        }
        selectInputDevice(target.id)
    }

    func selectInputDevice(_ inputID: AudioObjectID?) {
        guard !isRecording else {
            setError("录音中无法切换音频设备，请先停止录制。")
            return
        }
        guard inputID != selectedInputID else { return }
        do {
            try engine.selectDevices(inputID: inputID, outputID: selectedOutputID)
            selectedInputID = inputID
            applyHealthSnapshot(engine.healthSnapshot())
            telemetry = engine.telemetry()
            refreshActiveAcousticProfile()
            dismissBanner()
        } catch {
            setError(Self.describeEngineError(error))
        }
    }

    func selectOutputDevice(_ outputID: AudioObjectID?) {
        guard !isRecording else {
            setError("录音中无法切换音频设备，请先停止录制。")
            return
        }
        guard outputID != selectedOutputID else { return }
        do {
            try engine.selectDevices(inputID: selectedInputID, outputID: outputID)
            selectedOutputID = outputID
            applyHealthSnapshot(engine.healthSnapshot())
            telemetry = engine.telemetry()
            refreshActiveAcousticProfile()
            dismissBanner()
        } catch {
            setError(Self.describeEngineError(error))
        }
    }

    // MARK: - Accompaniment Mode & Tap Target

    func switchMode(_ mode: MacAccompanimentMode) {
        guard mode != selectedMode else { return }
        guard !isRecording else {
            setError("录音中已锁定模式切换，请先停止录制。")
            return
        }
        guard availableModes.contains(mode) else {
            setError("当前设备不支持该伴奏模式。")
            return
        }
        applyModeAndTarget(mode: mode, target: tapTarget)
    }

    func switchTapTarget(_ target: TapTargetSelection) {
        guard !isRecording else {
            setError("录音中无法更换伴奏来源，请先停止录制。")
            return
        }
        applyModeAndTarget(mode: selectedMode, target: target)
    }

    func switchTapTargetByAppID(_ appID: AudioObjectID?) {
        let target: TapTargetSelection = if let appID {
            .specificApp(appID)
        } else {
            .allSystemExcludingSelf
        }
        switchTapTarget(target)
    }

    private func applyModeAndTarget(mode: MacAccompanimentMode, target: TapTargetSelection) {
        let excludesSelf = targetExcludesSelf(for: target)
        do {
            _ = try SingeeCore.validateModeSwitch(
                platform: .macOs,
                currentMode: selectedMode.coreMode,
                recordingState: currentRecordingState,
                nextMode: mode.coreMode,
                selfProcessExcluded: excludesSelf
            )
        } catch let error as SingeeCore.BridgeError {
            setError(Self.describeBridgeError(error))
            return
        } catch {
            setError("切换模式失败，请稍后重试。")
            return
        }

        do {
            try engine.setMode(mode, target: target)
            selectedMode = mode
            tapTarget = target
            applyHealthSnapshot(engine.healthSnapshot())
            telemetry = engine.telemetry()
            dismissBanner()
        } catch where !isMonitoring && mode == .systemManagedMix
            && error == .tapSafety(.selfProcessObjectUnavailable)
        {
            selectedMode = mode
            tapTarget = target
            setInfo("已选择接管调音；开启监听或录制时将自动启动输出流并校验本进程排除。")
        } catch {
            setError(Self.describeEngineError(error))
        }
    }

    private func targetExcludesSelf(for target: TapTargetSelection) -> Bool {
        switch target {
        case .allSystemExcludingSelf:
            true
        case let .specificApp(objectID):
            runningApps.first(where: { $0.id == objectID })?.pid != ProcessInfo.processInfo.processIdentifier
        }
    }

    func importAccompanimentFile() {
        guard !isRecording else {
            setError("录音中无法更换本地伴奏文件，请先停止录制。")
            return
        }
        guard !isSeparatingLoadedFile else {
            setError("正在进行本地伴奏 AI 去原唱，请等待完成或取消后再更换伴奏文件。")
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择本地伴奏文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let durationSec = try engine.loadAccompanimentFile(url: url)
            loadedOriginalFileURL = url
            loadedFileUsingInstrumental = false
            loadedFileName = url.lastPathComponent
            loadedFileDurationSec = durationSec
            applyModeAndTarget(mode: .filePlayback, target: tapTarget)
            if !bannerIsError {
                setInfo("已载入伴奏文件，时长 \(Self.formatDuration(seconds: durationSec))。")
            }
        } catch {
            setError(Self.describeEngineError(error))
        }
    }

    // MARK: - Monitor Controls

    func setMonitorEnabled(_ enabled: Bool) {
        if enabled && health.monitoringLockedOff {
            monitorEnabled = false
            engine.setMonitorEnabled(false)
            setInfo("当前正在使用内置扬声器，为防止啸叫已锁定关闭耳返。请佩戴耳机后再开启。")
            return
        }
        monitorEnabled = enabled
        engine.setMonitorEnabled(enabled)
    }

    func setReverbEnabled(_ enabled: Bool) {
        reverbEnabled = enabled
        engine.setReverbEnabled(enabled)
    }

    func setReverbWet(_ wet: Float) {
        let clamped = min(max(wet.isFinite ? wet : 0, 0), 0.6)
        let rounded = (clamped * 100).rounded() / 100
        reverbWet = rounded
        engine.setReverbWet(rounded)
    }

    func setVocalMonitorGain(_ gain: Float) {
        let clamped = min(max(gain.isFinite ? gain : 0, 0), 2)
        let rounded = (clamped * 100).rounded() / 100
        vocalMonitorGain = rounded
        engine.setVocalMonitorGain(rounded)
    }

    func setBgmMonitorGain(_ gain: Float) {
        let clamped = min(max(gain.isFinite ? gain : 0, 0), 2)
        let rounded = (clamped * 100).rounded() / 100
        bgmMonitorGain = rounded
        engine.setBgmMonitorGain(rounded)
    }

    func clearEmergencyMute() {
        engine.clearEmergencyMute()
        telemetry = engine.telemetry()
        setInfo("已解除啸叫应急静音，建议适当降低耳返音量或改用有线耳机。")
    }

    func openSystemAudioPrivacySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func applyMonitorSettingsToEngine() {
        let effectiveMonitor = health.monitoringLockedOff ? false : monitorEnabled
        engine.setMonitorEnabled(effectiveMonitor)
        engine.setReverbEnabled(reverbEnabled)
        engine.setReverbWet(reverbWet)
        engine.setVocalMonitorGain(vocalMonitorGain)
        engine.setBgmMonitorGain(bgmMonitorGain)
    }

    // MARK: - Monitoring & Recording

    private func startEngineWithSelectedMode() throws(MacAudioEngineError) {
        try engine.selectDevices(inputID: selectedInputID, outputID: selectedOutputID)
        if selectedMode == .systemManagedMix {
            try engine.setMode(.systemPassthrough, target: tapTarget)
            try engine.startMonitoring()
            do {
                try engine.setMode(.systemManagedMix, target: tapTarget)
            } catch {
                engine.stopMonitoring()
                selectedMode = .systemPassthrough
                throw error
            }
        } else {
            try engine.setMode(selectedMode, target: tapTarget)
            try engine.startMonitoring()
        }
    }

    func toggleMonitoring() async {
        guard canToggleAudio else { return }
        if isMonitoring {
            guard !isRecording else {
                setError("请先停止录制，再关闭监听。")
                return
            }
            engine.stopMonitoring()
            stopTelemetryLoop()
            telemetry = engine.telemetry()
            resetMeters()
            return
        }

        isTransitioningAudio = true
        defer { isTransitioningAudio = false }

        if isPlaying {
            stopPlayback()
        }

        let granted = await engine.requestMicrophoneAccess()
        guard granted else {
            setError("未获得麦克风权限，请在“系统设置 → 隐私与安全性 → 麦克风”中允许 Singee 访问。")
            return
        }

        applyHealthSnapshot(engine.healthSnapshot())
        applyMonitorSettingsToEngine()

        do {
            try startEngineWithSelectedMode()
            applyHealthSnapshot(engine.healthSnapshot())
            applyMonitorSettingsToEngine()
            telemetry = engine.telemetry()
            resetMeters()
            startTelemetryLoop()
            dismissBanner()
        } catch {
            setError(Self.describeEngineError(error))
        }
    }

    func toggleRecording() async {
        guard canToggleAudio else { return }
        if isRecording {
            await stopRecording()
        } else {
            await startRecording()
        }
    }

    private func startRecording() async {
        if selectedMode == .filePlayback && isSeparatingLoadedFile {
            setError("正在进行本地伴奏 AI 去原唱，请等待完成或取消后再开始录制。")
            return
        }
        if selectedMode == .filePlayback && loadedFileName == nil {
            setError("请先选择一个本地伴奏文件，再开始录制。")
            return
        }

        isTransitioningAudio = true
        defer { isTransitioningAudio = false }

        if isPlaying {
            stopPlayback()
        }

        let granted = await engine.requestMicrophoneAccess()
        guard granted else {
            setError("未获得麦克风权限，请在“系统设置 → 隐私与安全性 → 麦克风”中允许 Singee 访问。")
            return
        }

        guard ensureProjectsDirectoryExists() else {
            setError("无法创建作品存储目录，请检查磁盘空间与访问权限。")
            return
        }

        applyHealthSnapshot(engine.healthSnapshot())
        applyMonitorSettingsToEngine()

        let startedMonitoringNow = !engine.telemetry().isMonitoring
        if startedMonitoringNow {
            do {
                try startEngineWithSelectedMode()
                applyHealthSnapshot(engine.healthSnapshot())
                applyMonitorSettingsToEngine()
            } catch {
                setError(Self.describeEngineError(error))
                return
            }
        }

        let projectId = makeUniqueProjectID()
        let createdAt = Self.currentISO8601UTC()
        let parentDir = projectsDirectoryURL.path(percentEncoded: false)
        let recorder: SingeeCore.TakeRecorder
        do {
            recorder = try SingeeCore.TakeRecorder.start(
                parentDir: parentDir,
                projectId: projectId,
                createdAt: createdAt,
                mode: selectedMode.coreMode,
                hasBgm: true
            )
        } catch let error as SingeeCore.BridgeError {
            if startedMonitoringNow { engine.stopMonitoring() }
            setError(Self.describeBridgeError(error))
            return
        } catch {
            if startedMonitoringNow { engine.stopMonitoring() }
            setError("初始化录音文件失败，请检查磁盘空间或重试。")
            return
        }

        let sink = RecorderPcmSink(recorder: recorder)
        do {
            try engine.startRecording(sink: sink)
            activeRecorderSink = sink
            telemetry = engine.telemetry()
            resetWaveforms()
            startTelemetryLoop()
            dismissBanner()
        } catch {
            sink.cancel()
            if startedMonitoringNow { engine.stopMonitoring() }
            telemetry = engine.telemetry()
            setError(Self.describeEngineError(error))
        }
    }

    private func stopRecording() async {
        isFinishingRecording = true
        defer { isFinishingRecording = false }

        let timing = engine.stopRecording()
        let sink = activeRecorderSink
        activeRecorderSink = nil
        engine.stopMonitoring()
        stopTelemetryLoop()
        resetMeters()
        telemetry = engine.telemetry()

        guard let sink else { return }

        let inputs = SingeeCore.AlignmentInputs(
            mode: timing.mode.coreMode,
            inputLatencyMs: timing.inputLatencyMs,
            outputLatencyMs: timing.outputLatencyMs,
            tapToMixLatencyMs: timing.tapToMixLatencyMs,
            streamStartDeltaMs: timing.streamStartDeltaMs
        )
        let offsetMs = SingeeCore.computeAlignmentOffsetMs(inputs: inputs)

        do {
            let summary = try await Task.detached(priority: .userInitiated) {
                try sink.finish(alignmentOffsetMs: offsetMs)
            }.value

            reloadProjects(selecting: summary.projectId)
            activeTab = .projects
            if sink.hadWriteError {
                setError("录音已保存，但写入过程中出现局部错误，请试听确认完整度。")
            } else if !timing.hasBgm {
                setInfo("录制完成，但本次未捕获到伴奏声音（仅保存了人声干声）。")
            } else {
                setInfo("录制完成，已自动保存并估算人声对齐偏移 \(Self.formatSignedMs(summary.alignmentOffsetMs))。")
            }
        } catch let error as SingeeCore.BridgeError {
            setError("保存录音失败：\(Self.describeBridgeError(error))")
        } catch {
            setError("保存录音失败，请检查磁盘空间或权限。")
        }
    }

    private func startTelemetryLoop() {
        telemetryTask?.cancel()
        healthPollCounter = 0
        telemetryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, let self else { break }

                let snapshot = self.engine.telemetry()
                self.telemetry = snapshot
                if !self.isTransitioningAudio && snapshot.activeMode != self.selectedMode
                    && (snapshot.isMonitoring || snapshot.isRecording)
                {
                    self.selectedMode = snapshot.activeMode
                }

                let vocalLevel = min(max(snapshot.vocalPeak, 0), 1)
                let bgmLevel = min(max(snapshot.bgmPeak, 0), 1)

                self.vocalPeakHold = max(vocalLevel, self.vocalPeakHold * 0.94)
                self.bgmPeakHold = max(bgmLevel, self.bgmPeakHold * 0.94)

                self.vocalWaveHistory.append(vocalLevel)
                if self.vocalWaveHistory.count > Self.waveHistoryCapacity {
                    self.vocalWaveHistory.removeFirst(self.vocalWaveHistory.count - Self.waveHistoryCapacity)
                }

                self.bgmWaveHistory.append(bgmLevel)
                if self.bgmWaveHistory.count > Self.waveHistoryCapacity {
                    self.bgmWaveHistory.removeFirst(self.bgmWaveHistory.count - Self.waveHistoryCapacity)
                }

                self.healthPollCounter += 1
                if self.healthPollCounter >= 30 {
                    self.healthPollCounter = 0
                    self.applyHealthSnapshot(self.engine.healthSnapshot())
                }

                if !snapshot.isMonitoring && !snapshot.isRecording {
                    break
                }
            }
            self?.telemetryTask = nil
        }
    }

    private func stopTelemetryLoop() {
        telemetryTask?.cancel()
        telemetryTask = nil
    }

    private func resetMeters() {
        vocalPeakHold = 0
        bgmPeakHold = 0
    }

    private func resetWaveforms() {
        vocalWaveHistory = Array(repeating: 0, count: Self.waveHistoryCapacity)
        bgmWaveHistory = Array(repeating: 0, count: Self.waveHistoryCapacity)
    }

    private func applyHealthSnapshot(_ snapshot: HardwareHealthSnapshot) {
        let switchedToBluetooth = snapshot.isBluetoothOutput && !lastOutputWasBluetooth
        lastOutputWasBluetooth = snapshot.isBluetoothOutput
        health = snapshot
        if (snapshot.monitoringLockedOff || switchedToBluetooth) && monitorEnabled {
            monitorEnabled = false
            engine.setMonitorEnabled(false)
        }
    }

    // MARK: - Projects, Mix Preview & Export

    func reloadProjects(selecting preferredID: String? = nil) {
        guard ensureProjectsDirectoryExists() else {
            projects = []
            selectedProjectID = nil
            return
        }

        let parentDir = projectsDirectoryURL.path(percentEncoded: false)
        do {
            let loaded = try SingeeCore.listProjects(parentDir: parentDir)
            projects = loaded.sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.projectId > rhs.projectId
            }

            let targetID = preferredID ?? selectedProjectID
            if let targetID, projects.contains(where: { $0.projectId == targetID }) {
                selectProject(id: targetID, reloadPlayer: true)
            } else if let first = projects.first {
                selectProject(id: first.projectId, reloadPlayer: true)
            } else {
                selectedProjectID = nil
                stopPlayback()
                playbackTime = 0
                playbackDuration = 0
            }
        } catch let error as SingeeCore.BridgeError {
            setError("读取作品列表失败：\(Self.describeBridgeError(error))")
        } catch {
            setError("读取作品列表失败，请检查存储目录权限。")
        }
    }

    func selectProject(id: String?, reloadPlayer: Bool = true) {
        if !reloadPlayer && id == selectedProjectID { return }
        if id != selectedProjectID {
            flushPendingMixSaveIfNeeded()
        }
        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil
        alignmentPolishRefreshTask?.cancel()
        alignmentPolishRefreshTask = nil
        mixSaveDebounceTask?.cancel()
        mixSaveDebounceTask = nil
        polishDebounceTask?.cancel()
        polishDebounceTask = nil
        isComparingDryVocal = false
        showNoteTuningSheet = false
        noteEditUndoStack.removeAll()
        noteEditRedoStack.removeAll()
        selectedProjectID = id
        lastExportNotice = nil
        lastExportedURL = nil
        mixVocalMuted = false
        mixBgmMuted = false
        soloTrack = .none
        stopPlayback()

        guard let project = selectedProject else {
            mixOriginalVocalMix = 1.0
            mixUseCleanVocal = false
            mixIncludeBgm = false
            var defaultPolish = SingeeCore.presetDefaultVocalPolishConfig(preset: Self.preferredDefaultPolishPreset())
            defaultPolish.enabled = false
            polishConfig = defaultPolish
            playbackTime = 0
            playbackDuration = 0
            return
        }

        mixVocalGainDb = project.vocalGainDb
        mixBgmGainDb = project.bgmGainDb
        mixAlignmentOffsetMs = project.alignmentOffsetMs
        mixOriginalVocalMix = Self.normalizeUnit(project.originalVocalMix, defaultValue: 1.0)
        mixUseCleanVocal = project.useCleanVocal
        mixIncludeBgm = project.hasBgm
        polishConfig = project.polishConfig
        playbackTime = 0
        let fallbackDuration = Double(max(project.vocalDurationMs, project.bgmDurationMs)) / 1_000.0
        playbackDuration = fallbackDuration

        loadSelectedProjectIntoPlayer()
    }

    @discardableResult
    private func loadSelectedProjectIntoPlayer(preservePosition: Bool = false) -> Bool {
        guard let project = selectedProject else { return false }
        let wasPlaying = preservePosition && isPlaying
        let previousTime = preservePosition ? (wasPlaying ? mixPlayer.currentTime : playbackTime) : 0
        playbackTask?.cancel()
        playbackTask = nil

        let vocalURL = activeVocalTrackURL(for: project)
        let bgmTracks = activeBgmTrackURLs(for: project)
        do {
            try mixPlayer.load(
                vocalURL: vocalURL,
                bgmURL: bgmTracks.bgmURL,
                bgmInstURL: bgmTracks.bgmInstURL,
                alignmentOffsetMs: mixAlignmentOffsetMs,
                originalVocalMix: Float(Self.normalizeUnit(mixOriginalVocalMix, defaultValue: 1.0)),
                mixGlue: bgmTracks.mixGlue
            )
            applyMixGainsToPlayer()
            let fallbackDuration = Double(max(project.vocalDurationMs, project.bgmDurationMs)) / 1_000.0
            playbackDuration = mixPlayer.duration > 0 ? mixPlayer.duration : fallbackDuration
            if preservePosition {
                let clampedTime = Self.clamp(previousTime.isFinite ? previousTime : 0, min: 0, max: playbackDuration)
                if clampedTime > 0 {
                    mixPlayer.seek(to: clampedTime)
                }
                playbackTime = clampedTime
                if wasPlaying && clampedTime < playbackDuration {
                    mixPlayer.play()
                    isPlaying = mixPlayer.isPlaying
                    if isPlaying {
                        startPlaybackLoop()
                    }
                } else {
                    isPlaying = false
                }
            } else {
                playbackTime = 0
                isPlaying = false
            }
            return true
        } catch {
            isPlaying = false
            playbackTime = 0
            setError("无法载入该作品的试听音轨，请确认原始音频文件未被移动。")
            return false
        }
    }

    func updateMixVocalGainDb(_ db: Double) {
        let clamped = Self.clamp(db.isFinite ? db : 0, min: Self.minGainDb, max: Self.maxGainDb)
        let rounded = (clamped * 2).rounded() / 2
        mixVocalGainDb = rounded == 0 ? 0 : rounded
        applyMixGainsToPlayer()
        scheduleAutoSaveMix()
    }

    func updateMixBgmGainDb(_ db: Double) {
        let clamped = Self.clamp(db.isFinite ? db : 0, min: Self.minGainDb, max: Self.maxGainDb)
        let rounded = (clamped * 2).rounded() / 2
        mixBgmGainDb = rounded == 0 ? 0 : rounded
        applyMixGainsToPlayer()
        scheduleAutoSaveMix()
    }

    func updateMixAlignmentOffsetMs(_ ms: Double, immediate: Bool = false) {
        let rounded = ms.isFinite ? ms.rounded() : 0
        let clamped = Self.clamp(rounded, min: Self.minAlignmentOffsetMs, max: Self.maxAlignmentOffsetMs)
        let normalized = clamped == 0 ? 0 : clamped
        mixAlignmentOffsetMs = normalized
        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil
        scheduleAutoSaveMix()

        if immediate {
            mixPlayer.setAlignmentOffsetMs(normalized)
            if mixPlayer.duration > 0 {
                playbackDuration = mixPlayer.duration
            }
            scheduleAlignmentPolishRefreshIfNeeded()
            return
        }

        alignmentDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            self.alignmentDebounceTask = nil
            self.mixPlayer.setAlignmentOffsetMs(normalized)
            if self.mixPlayer.duration > 0 {
                self.playbackDuration = self.mixPlayer.duration
            }
            self.scheduleAlignmentPolishRefreshIfNeeded()
        }
    }

    private func scheduleAlignmentPolishRefreshIfNeeded() {
        alignmentPolishRefreshTask?.cancel()
        alignmentPolishRefreshTask = nil
        guard let project = selectedProject,
              project.hasBgm,
              polishConfig.enabled,
              abs(mixAlignmentOffsetMs - project.alignmentOffsetMs) >= 0.5
        else { return }
        let projectID = project.projectId
        alignmentPolishRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.alignmentPolishRefreshTask = nil
            guard self.selectedProjectID == projectID,
                  let currentProject = self.selectedProject,
                  self.polishConfig.enabled,
                  abs(self.mixAlignmentOffsetMs - currentProject.alignmentOffsetMs) >= 0.5
            else { return }
            self.saveSelectedProjectMix(silent: true)
            self.renderVocalPolishForSelectedProject()
        }
    }

    func updateMixIncludeBgm(_ include: Bool) {
        mixIncludeBgm = include
        mixBgmMuted = !include
        applyMixGainsToPlayer()
    }

    func toggleVocalMute() {
        mixVocalMuted.toggle()
        applyMixGainsToPlayer()
    }

    func toggleBgmMute() {
        mixBgmMuted.toggle()
        mixIncludeBgm = !mixBgmMuted
        applyMixGainsToPlayer()
    }

    func toggleSolo(_ track: SoloTrack) {
        soloTrack = (soloTrack == track) ? .none : track
        applyMixGainsToPlayer()
    }

    func updateMixOriginalVocalMix(_ value: Double) {
        let clamped = Self.clamp(value.isFinite ? value : 1.0, min: 0.0, max: 1.0)
        let rounded = (clamped * 100.0).rounded() / 100.0
        mixOriginalVocalMix = rounded == 0 ? 0.0 : rounded
        mixPlayer.setOriginalVocalMix(Float(mixOriginalVocalMix))
        scheduleAutoSaveMix()
    }

    func updateMixUseCleanVocal(_ useClean: Bool) {
        guard let project = selectedProject else { return }
        if useClean && !project.hasCleanVocal { return }
        guard useClean != mixUseCleanVocal else { return }
        let previous = mixUseCleanVocal
        mixUseCleanVocal = useClean
        if polishConfig.enabled && !isComparingDryVocal {
            lastPolishResults.removeValue(forKey: project.projectId)
            if !isProcessing(projectID: project.projectId) {
                saveSelectedProjectMix(silent: true)
            } else {
                scheduleAutoSaveMix()
            }
            renderVocalPolishForSelectedProject()
            return
        }
        if !hotSwapVocalTrack(for: project) {
            mixUseCleanVocal = previous
        } else {
            scheduleAutoSaveMix()
        }
    }

    private func scheduleAutoSaveMix() {
        guard selectedProject != nil else { return }
        mixSaveDebounceTask?.cancel()
        mixSaveDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.mixSaveDebounceTask = nil
            guard let pid = self.selectedProjectID else { return }
            if self.isProcessing(projectID: pid) {
                if self.hasUnsavedMixChanges {
                    self.scheduleAutoSaveMix()
                }
                return
            }
            if self.hasUnsavedMixChanges {
                self.saveSelectedProjectMix(silent: true)
            }
        }
    }

    func flushPendingMixSaveIfNeeded() {
        let hadPending = mixSaveDebounceTask != nil
        mixSaveDebounceTask?.cancel()
        mixSaveDebounceTask = nil
        guard let pid = selectedProjectID, !isProcessing(projectID: pid) else { return }
        if hadPending || hasUnsavedMixChanges {
            saveSelectedProjectMix(silent: true)
        }
    }

    private func applyMixGainsToPlayer() {
        let hasBgm = selectedProject?.hasBgm ?? false
        let vocalAudible: Bool = (soloTrack == .none) ? !mixVocalMuted : (soloTrack == .vocal)
        let bgmAudible: Bool = hasBgm && ((soloTrack == .none) ? !mixBgmMuted : (soloTrack == .bgm))
        let vocalLinear = vocalAudible ? Self.dbToLinear(mixVocalGainDb) : 0
        let bgmLinear = bgmAudible ? Self.dbToLinear(mixBgmGainDb) : 0
        mixPlayer.setGains(vocal: vocalLinear, bgm: bgmLinear)
    }

    func saveSelectedProjectMix(silent: Bool = false) {
        guard let project = selectedProject else { return }
        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil
        mixSaveDebounceTask?.cancel()
        mixSaveDebounceTask = nil
        let vocalGainDb = Self.clamp(mixVocalGainDb, min: Self.minGainDb, max: Self.maxGainDb)
        let bgmGainDb = Self.clamp(mixBgmGainDb, min: Self.minGainDb, max: Self.maxGainDb)
        let alignmentOffsetMs = Self.clamp(
            mixAlignmentOffsetMs,
            min: Self.minAlignmentOffsetMs,
            max: Self.maxAlignmentOffsetMs
        )
        let originalVocalMix = Self.normalizeUnit(mixOriginalVocalMix, defaultValue: 1.0)
        let useCleanVocal = mixUseCleanVocal

        do {
            let updated = try SingeeCore.saveProjectMix(
                bundlePath: project.bundlePath,
                vocalGainDb: vocalGainDb,
                bgmGainDb: bgmGainDb,
                alignmentOffsetMs: alignmentOffsetMs,
                originalVocalMix: originalVocalMix,
                useCleanVocal: useCleanVocal
            )
            if let index = projects.firstIndex(where: { $0.projectId == updated.projectId }) {
                projects[index] = updated
            }
            mixVocalGainDb = updated.vocalGainDb
            mixBgmGainDb = updated.bgmGainDb
            mixAlignmentOffsetMs = updated.alignmentOffsetMs
            mixOriginalVocalMix = Self.normalizeUnit(updated.originalVocalMix, defaultValue: 1.0)
            mixUseCleanVocal = updated.useCleanVocal
            applyMixGainsToPlayer()
            mixPlayer.setOriginalVocalMix(Float(mixOriginalVocalMix))
            mixPlayer.setAlignmentOffsetMs(updated.alignmentOffsetMs)
            if !silent {
                setInfo("混音参数已保存（原始干声与伴奏保持不变）。")
            }
        } catch let error as SingeeCore.BridgeError {
            setError("保存混音参数失败：\(Self.describeBridgeError(error))")
        } catch {
            setError("保存混音参数失败，请稍后重试。")
        }
    }

    func togglePlayback() {
        guard selectedProject != nil else { return }
        if isPlaying {
            mixPlayer.pause()
            isPlaying = false
            playbackTask?.cancel()
            playbackTask = nil
            return
        }
        guard !isRecording else {
            setError("录音中无法试听其他作品，请先停止录制。")
            return
        }
        if isMonitoring {
            engine.stopMonitoring()
            stopTelemetryLoop()
            resetMeters()
            telemetry = engine.telemetry()
        }

        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil
        applyMixGainsToPlayer()
        mixPlayer.setAlignmentOffsetMs(mixAlignmentOffsetMs)
        mixPlayer.play()
        isPlaying = mixPlayer.isPlaying
        playbackDuration = max(mixPlayer.duration, playbackDuration)
        if isPlaying {
            startPlaybackLoop()
        }
    }

    func seekPlayback(to seconds: Double) {
        guard selectedProject != nil else { return }
        let maxDuration = max(mixPlayer.duration, playbackDuration)
        let clamped = seconds.isFinite ? Self.clamp(seconds, min: 0, max: maxDuration) : 0
        mixPlayer.seek(to: clamped)
        playbackTime = clamped
        lastSeekAt = ContinuousClock.now
    }

    func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        lastSeekAt = nil
        mixPlayer.stop()
        isPlaying = false
        playbackTime = 0
    }

    private func startPlaybackLoop() {
        playbackTask?.cancel()
        playbackTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self else { break }

                let withinSeekGrace: Bool = if let lastSeekAt = self.lastSeekAt {
                    (ContinuousClock.now - lastSeekAt) < .milliseconds(100)
                } else {
                    false
                }
                self.isPlaying = self.mixPlayer.isPlaying
                if !withinSeekGrace {
                    self.playbackTime = self.mixPlayer.currentTime
                }
                if self.mixPlayer.duration > 0 {
                    self.playbackDuration = self.mixPlayer.duration
                }
                if !self.isPlaying {
                    if self.playbackTime >= max(self.playbackDuration - 0.1, 0) {
                        self.playbackTime = 0
                    }
                    break
                }
            }
            self?.playbackTask = nil
        }
    }

    func exportSelectedProject(format: MacExportFormat) async {
        guard let project = selectedProject,
              !isProcessing(projectID: project.projectId),
              !isExporting
        else { return }

        flushPendingMixSaveIfNeeded()

        let panel = NSSavePanel()
        panel.title = "导出作品"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let fileStem = Self.safeExportFileStem(Self.projectTitle(project), fallback: project.projectId)
        panel.nameFieldStringValue = "\(fileStem).\(format.fileExtension)"
        panel.allowedContentTypes = [format.contentType]

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        exportingProjectID = project.projectId
        lastExportNotice = nil
        lastExportedURL = nil
        defer {
            if exportingProjectID == project.projectId {
                exportingProjectID = nil
            }
        }

        let bundlePath = project.bundlePath
        let vocalGainDb = mixVocalMuted
            ? Self.minGainDb
            : Self.clamp(mixVocalGainDb, min: Self.minGainDb, max: Self.maxGainDb)
        let bgmGainDb = Self.clamp(mixBgmGainDb, min: Self.minGainDb, max: Self.maxGainDb)
        let alignmentOffsetMs = Self.clamp(
            mixAlignmentOffsetMs,
            min: Self.minAlignmentOffsetMs,
            max: Self.maxAlignmentOffsetMs
        )
        let includeBgm = project.hasBgm && !mixBgmMuted
        let originalVocalMix = Self.normalizeUnit(mixOriginalVocalMix, defaultValue: 1.0)
        let useCleanVocal = mixUseCleanVocal
        let usePolishedVocal = polishConfig.enabled && project.hasPolishedVocal

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let request = SingeeCore.ExportRequest(
                    vocalGainDb: vocalGainDb,
                    bgmGainDb: bgmGainDb,
                    alignmentOffsetMs: alignmentOffsetMs,
                    includeBgm: includeBgm,
                    originalVocalMix: originalVocalMix,
                    useCleanVocal: useCleanVocal,
                    usePolishedVocal: usePolishedVocal
                )
                switch format {
                case .wav:
                    return try SingeeCore.exportMixWav(
                        bundlePath: bundlePath,
                        outputWavPath: destinationURL.path(percentEncoded: false),
                        request: request
                    )
                case .m4a:
                    let fileManager = FileManager()
                    let tempWavURL = fileManager.temporaryDirectory
                        .appendingPathComponent("singee-export-\(UUID().uuidString).wav")
                    defer { try? fileManager.removeItem(at: tempWavURL) }
                    let exportResult = try SingeeCore.exportMixWav(
                        bundlePath: bundlePath,
                        outputWavPath: tempWavURL.path(percentEncoded: false),
                        request: request
                    )
                    if fileManager.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
                        try? fileManager.removeItem(at: destinationURL)
                    }
                    try MacAudioExporter.transcodeWavToM4A(
                        wavURL: tempWavURL,
                        outputURL: destinationURL,
                        bitRate: 256_000
                    )
                    return exportResult
                }
            }.value

            let peakText = Self.formatPeakDbfs(result.peakLinear)
            let durationText = Self.formatDuration(ms: result.durationMs)
            lastExportNotice = "导出完成 · \(format.shortLabel) · \(durationText) · \(result.sampleRateHz / 1_000) kHz · 峰值 \(peakText)"
            lastExportedURL = destinationURL
            setInfo("作品导出成功。")
        } catch let error as SingeeCore.BridgeError {
            setError("导出失败：\(Self.describeBridgeError(error))")
        } catch {
            setError("导出失败，请检查目标目录权限与磁盘空间。")
        }
    }

    func deleteProject(id: String) {
        guard !isProcessing(projectID: id) else {
            setError("该作品正在处理中，请先取消后再删除。")
            return
        }
        guard let project = projects.first(where: { $0.projectId == id }) else { return }

        let wasSelected = (selectedProjectID == id)
        let nextPreferredID: String?
        if wasSelected {
            alignmentDebounceTask?.cancel()
            alignmentDebounceTask = nil
            mixSaveDebounceTask?.cancel()
            mixSaveDebounceTask = nil
            stopPlayback()
            if let index = projects.firstIndex(where: { $0.projectId == id }) {
                if index + 1 < projects.count {
                    nextPreferredID = projects[index + 1].projectId
                } else if index > 0 {
                    nextPreferredID = projects[index - 1].projectId
                } else {
                    nextPreferredID = nil
                }
            } else {
                nextPreferredID = nil
            }
            selectedProjectID = nil
            lastExportNotice = nil
            lastExportedURL = nil
        } else {
            nextPreferredID = selectedProjectID
        }

        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        do {
            try FileManager.default.trashItem(at: bundleURL, resultingItemURL: nil)
            lastEchoResults.removeValue(forKey: id)
            lastPolishResults.removeValue(forKey: id)
            musicAnalysisCache.removeValue(forKey: id)
            musicAnalysisSourceTag.removeValue(forKey: id)
            pendingAutoPolishProjectIDs.remove(id)
            lastEchoUsedAI.removeValue(forKey: id)
            lastEchoUsedDFNet3.removeValue(forKey: id)
            if wasSelected {
                reloadProjects(selecting: nextPreferredID)
            } else {
                projects.removeAll { $0.projectId == id }
            }
            setInfo("已将作品移至废纸篓。")
        } catch {
            if wasSelected {
                reloadProjects(selecting: id)
            }
            setError("无法将作品移至废纸篓，请检查权限（也可在访达中手动删除）。")
        }
    }

    @discardableResult
    func renameProject(id: String, newName: String) -> Bool {
        guard let project = projects.first(where: { $0.projectId == id }) else { return false }
        guard exportingProjectID != id else {
            setError("该作品正在导出，请等待完成后再重命名。")
            return false
        }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            setError("作品名称不能为空。")
            return false
        }
        do {
            let updated = try SingeeCore.renameProject(
                bundlePath: project.bundlePath,
                displayName: trimmed
            )
            if let index = projects.firstIndex(where: { $0.projectId == id }) {
                projects[index] = updated
            }
            setInfo("作品已重命名。")
            return true
        } catch let error as SingeeCore.BridgeError {
            setError("重命名失败：\(Self.describeBridgeError(error))")
            return false
        } catch {
            setError("重命名失败，请稍后重试。")
            return false
        }
    }

    func revealProjectInFinder(id: String) {
        guard let project = projects.first(where: { $0.projectId == id }) else { return }
        let url = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealSelectedProjectInFinder() {
        if let project = selectedProject {
            let url = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            ensureProjectsDirectoryExists()
            NSWorkspace.shared.activateFileViewerSelecting([projectsDirectoryURL])
        }
    }

    func revealLastExportInFinder() {
        guard let url = lastExportedURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Model Packs & Offline AI Processing

    func refreshModelPackState() {
        stemPackState = modelPackManager.status(for: stemPackEntry.id)
        stemPackMetadata = modelPackManager.metadata(for: stemPackEntry.id)
        denoisePackState = modelPackManager.status(for: denoisePackEntry.id)
        denoisePackMetadata = modelPackManager.metadata(for: denoisePackEntry.id)
        voxglueGeneralPackState = modelPackManager.status(for: voxglueGeneralPackEntry.id)
        voxglueGeneralPackMetadata = modelPackManager.metadata(for: voxglueGeneralPackEntry.id)
        voxglueDfnet3PackState = modelPackManager.status(for: voxglueDfnet3PackEntry.id)
        voxglueDfnet3PackMetadata = modelPackManager.metadata(for: voxglueDfnet3PackEntry.id)
    }

    func openModelPackSheet(packID: String? = nil, pendingAction: PendingAIAction? = nil) {
        refreshModelPackState()
        if let packID {
            activeModelSheetPackID = packID
        }
        self.pendingAIAction = pendingAction
        modelPackErrorMessage = nil
        showModelPackSheet = true
    }

    func dismissModelPackSheet() {
        pendingAIAction = nil
        modelPackErrorMessage = nil
        showModelPackSheet = false
    }

    func acceptStemPackLicense() {
        acceptActiveModelPackLicense()
    }

    func acceptActiveModelPackLicense() {
        modelPackErrorMessage = nil
        let targetEntry = activeModelSheetEntry
        do {
            _ = try modelPackManager.acceptLicense(for: targetEntry.id)
            refreshModelPackState()
            let action = pendingAIAction
            pendingAIAction = nil
            if action != nil {
                showModelPackSheet = false
            }
            switch action {
            case .separateSelectedProject:
                requestSeparateSelectedProjectBgm()
            case .separateLoadedFile:
                requestSeparateLoadedFile()
            case .processAllSelectedProject:
                requestProcessAllAIForSelectedProject()
            case nil:
                setInfo("已同意模型许可并启用「\(targetEntry.displayName)」。")
            }
        } catch {
            modelPackErrorMessage = Self.describeModelPackError(error)
        }
    }

    func importLocalStemPack() async {
        await importLocalActiveModelPack()
    }

    func importLocalActiveModelPack() async {
        guard !isImportingModelPack else { return }
        let panel = NSOpenPanel()
        panel.title = "导入本地 .aimodel 模型包"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.item, .folder]

        guard panel.runModal() == .OK, let url = panel.url else { return }

        isImportingModelPack = true
        modelPackErrorMessage = nil
        defer { isImportingModelPack = false }

        let manager = modelPackManager
        let entry = activeModelSheetEntry
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try await manager.importLocalModel(
                    from: url,
                    configURL: nil,
                    for: entry,
                    expectedSHA256: nil,
                    acceptLicense: false
                )
            }.value
            refreshModelPackState()
        } catch {
            refreshModelPackState()
            modelPackErrorMessage = Self.describeModelPackError(error)
        }
    }

    func removeStemPack() {
        removeActiveModelPack()
    }

    func removeActiveModelPack() {
        guard !isBusyProcessingAudio && !isImportingModelPack else {
            modelPackErrorMessage = "当前正在处理音频或导入模型，请稍后再移除。"
            return
        }
        modelPackErrorMessage = nil
        let targetEntry = activeModelSheetEntry
        let targetState = activeModelSheetState
        if targetState.isInstalled {
            let packDir = modelPackManager.packDirectory(for: targetEntry.id)
            let modelURL = packDir.appendingPathComponent("model.aimodel")
            if targetEntry.id == denoisePackEntry.id {
                CoreAIDeepFilterNet3Enhancer.purgeCompiledCache(for: modelURL)
            } else if targetEntry.id == voxglueGeneralPackEntry.id || targetEntry.id == voxglueDfnet3PackEntry.id {
                CoreAIVoxGlueEngine.purgeCompiledCache(for: modelURL)
                let vg = voxglueEngine
                Task { await vg.invalidateCache() }
            } else {
                CoreAIStemSeparator.purgeCompiledCache(for: modelURL)
            }
        }
        do {
            try modelPackManager.removePack(id: targetEntry.id)
            refreshModelPackState()
            setInfo("已移除「\(targetEntry.displayName)」，已保存的作品与原始录音不受影响。")
        } catch {
            modelPackErrorMessage = Self.describeModelPackError(error)
        }
    }

    func requestProcessAllAIForSelectedProject() {
        guard let project = selectedProject, project.hasBgm else { return }
        guard exportingProjectID != project.projectId else { return }
        if supportsCoreAI && !stemPackState.isReady {
            openModelPackSheet(packID: stemPackEntry.id, pendingAction: .processAllSelectedProject)
            return
        }
        if supportsCoreAI && denoisePackState == .installedPendingLicense {
            openModelPackSheet(packID: denoisePackEntry.id, pendingAction: .processAllSelectedProject)
            return
        }
        if supportsCoreAI && voxglueDfnet3PackState == .installedPendingLicense {
            openModelPackSheet(packID: voxglueDfnet3PackEntry.id, pendingAction: .processAllSelectedProject)
            return
        }
        if supportsCoreAI && voxglueGeneralPackState == .installedPendingLicense {
            openModelPackSheet(packID: voxglueGeneralPackEntry.id, pendingAction: .processAllSelectedProject)
            return
        }
        pendingAutoPolishProjectIDs.insert(project.projectId)
        let needsBgmFirst = supportsCoreAI && !isSeparatingStem && !project.hasBgmInstrumental
        var startedAny = false
        if needsBgmFirst {
            // Sequence BGM vocal removal first so OfflineEchoCanceller gets `bgm_inst.wav`
            // for original-singer-aware speaker bleed suppression.
            pendingAutoEchoProjectIDs.insert(project.projectId)
            requestSeparateSelectedProjectBgm()
            startedAny = true
        } else {
            if supportsCoreAI && !isSeparatingStem {
                requestSeparateSelectedProjectBgm()
                startedAny = true
            }
            if !isCancellingEcho {
                extractCleanVocalForSelectedProject()
                startedAny = true
            }
        }
        if !startedAny {
            pendingAutoEchoProjectIDs.remove(project.projectId)
            pendingAutoPolishProjectIDs.remove(project.projectId)
        }
    }

    func cancelAllAIForSelectedProject() {
        guard let projectID = selectedProjectID else { return }
        pendingAutoEchoProjectIDs.remove(projectID)
        pendingAutoPolishProjectIDs.remove(projectID)
        if separatingProjectID == projectID {
            stemTask?.cancel()
        }
        if echoProjectID == projectID {
            echoTask?.cancel()
        }
        if polishingProjectID == projectID {
            polishTask?.cancel()
        }
    }

    func requestSeparateSelectedProjectBgm() {
        guard supportsCoreAI else { return }
        guard case let .ready(modelURL, configURL) = stemPackState else {
            openModelPackSheet(pendingAction: .separateSelectedProject)
            return
        }
        guard let project = selectedProject,
              project.hasBgm,
              !isSeparatingStem,
              exportingProjectID != project.projectId
        else { return }
        if isPlaying {
            stopPlayback()
        }

        let projectID = project.projectId
        let bundlePath = project.bundlePath
        let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let bgmRawURL = bundleURL.appendingPathComponent("bgm_raw.wav")
        let renderCacheURL = bundleURL.appendingPathComponent("render_cache", isDirectory: true)
        let outputURL = renderCacheURL.appendingPathComponent("bgm_inst.wav")
        let separator = stemSeparator
        let inferenceGate = coreAIGate
        let jobID = UUID()
        let gate = ProgressGate()

        separatingProjectID = projectID
        isSeparatingLoadedFile = false
        activeStemJobID = jobID
        stemProgress = 0
        stemStatusText = Self.describeStemProgress(0)

        stemTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.activeStemJobID == jobID {
                    self.separatingProjectID = nil
                    self.activeStemJobID = nil
                    self.stemTask = nil
                    self.stemProgress = 0
                    self.stemStatusText = ""
                    if self.pendingAutoEchoProjectIDs.remove(projectID) != nil,
                       !self.isCancellingEcho,
                       let updated = self.projects.first(where: { $0.projectId == projectID })
                    {
                        self.extractCleanVocal(for: updated)
                    }
                    self.maybeRunPendingAutoPolish(for: projectID)
                }
            }

            let reportProgress: @Sendable (Double, String) -> Void = { [weak self] rawProgress, _ in
                let clamped = min(max(rawProgress.isFinite ? rawProgress : 0, 0), 1)
                guard gate.shouldEmit(progress: clamped) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeStemJobID == jobID else { return }
                    self.stemProgress = clamped
                    self.stemStatusText = Self.describeStemProgress(clamped)
                }
            }

            let onWaitForGate: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeStemJobID == jobID else { return }
                    self.stemStatusText = "等待模型就绪…"
                }
            }

            let onStartInference: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeStemJobID == jobID else { return }
                    self.stemStatusText = Self.describeStemProgress(0)
                }
            }

            let worker = Task.detached(priority: .userInitiated) {
                let fileManager = FileManager()
                try fileManager.createDirectory(at: renderCacheURL, withIntermediateDirectories: true)
                let config = try configURL.map { try StemModelConfig.load(from: $0) } ?? .uvrMdxNetInstHQ3
                return try await inferenceGate.withLock(onWait: onWaitForGate) {
                    onStartInference()
                    return try await separator.separateInstrumental(
                        inputURL: bgmRawURL,
                        outputURL: outputURL,
                        modelURL: modelURL,
                        config: config,
                        outputSampleRateHz: 48_000,
                        onProgress: reportProgress
                    )
                }
            }

            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                guard let self else { return }

                // Reload fresh metadata from disk so a concurrent clean-vocal save is never overwritten.
                let reloaded = try SingeeCore.loadProject(bundlePath: bundlePath)
                if let index = self.projects.firstIndex(where: { $0.projectId == projectID }) {
                    self.projects[index] = reloaded
                }
                let isSelected = (self.selectedProjectID == projectID)
                let hasUnsavedGainOrAlign = isSelected && (
                    abs(self.mixVocalGainDb - reloaded.vocalGainDb) > 0.01
                        || abs(self.mixBgmGainDb - reloaded.bgmGainDb) > 0.01
                        || abs(self.mixAlignmentOffsetMs - reloaded.alignmentOffsetMs) > 0.01
                )
                if !hasUnsavedGainOrAlign,
                   let saved = try? SingeeCore.saveProjectMix(
                       bundlePath: bundlePath,
                       vocalGainDb: reloaded.vocalGainDb,
                       bgmGainDb: reloaded.bgmGainDb,
                       alignmentOffsetMs: reloaded.alignmentOffsetMs,
                       originalVocalMix: 0.0,
                       useCleanVocal: reloaded.useCleanVocal
                   )
                {
                    if let index = self.projects.firstIndex(where: { $0.projectId == projectID }) {
                        self.projects[index] = saved
                    }
                }
                if isSelected {
                    self.mixOriginalVocalMix = 0.0
                    self.loadSelectedProjectIntoPlayer(preservePosition: true)
                }
                self.musicAnalysisCache.removeValue(forKey: projectID)
                self.musicAnalysisSourceTag.removeValue(forKey: projectID)
                self.setInfo(
                    String(
                        format: "AI 去原唱完成（耗时 %.1f 秒），已切换为纯伴奏，原始伴奏始终完整保留。",
                        result.elapsedSeconds
                    )
                )
            } catch is CancellationError {
                self?.pendingAutoEchoProjectIDs.remove(projectID)
                self?.pendingAutoPolishProjectIDs.remove(projectID)
                self?.setInfo("已取消 AI 去原唱。")
            } catch {
                self?.setError("AI 去原唱失败：\(Self.describeStemError(error))")
            }
        }
    }

    func cancelStemSeparation() {
        stemTask?.cancel()
    }

    func clearSelectedProjectStemCache() {
        guard let project = selectedProject, !isProcessing(projectID: project.projectId) else { return }
        stopPlayback()
        let bundlePath = project.bundlePath
        let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let instURL = bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
        do {
            if FileManager.default.fileExists(atPath: instURL.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: instURL)
            }
            mixOriginalVocalMix = 1.0
            let updated: SingeeCore.ProjectSummary
            if project.originalVocalMix < 0.999 {
                updated = try SingeeCore.saveProjectMix(
                    bundlePath: bundlePath,
                    vocalGainDb: project.vocalGainDb,
                    bgmGainDb: project.bgmGainDb,
                    alignmentOffsetMs: project.alignmentOffsetMs,
                    originalVocalMix: 1.0,
                    useCleanVocal: project.useCleanVocal
                )
            } else {
                updated = try SingeeCore.loadProject(bundlePath: bundlePath)
            }
            if let index = projects.firstIndex(where: { $0.projectId == updated.projectId }) {
                projects[index] = updated
            }
            loadSelectedProjectIntoPlayer()
            setInfo("已清除纯伴奏缓存并恢复原曲伴奏。")
        } catch {
            setError("清除纯伴奏缓存失败，请检查文件权限后重试。")
        }
    }

    func requestSeparateLoadedFile() {
        guard supportsCoreAI else { return }
        guard case let .ready(modelURL, configURL) = stemPackState else {
            openModelPackSheet(pendingAction: .separateLoadedFile)
            return
        }
        guard !isRecording, !isSeparatingStem, let sourceURL = loadedOriginalFileURL else { return }

        let cacheURL = makeSeparatedCacheURL(for: sourceURL)
        let cachePath = cacheURL.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: cachePath) {
            do {
                let durationSec = try engine.loadAccompanimentFile(url: cacheURL)
                loadedFileDurationSec = durationSec
                loadedFileUsingInstrumental = true
                setInfo("已切换为缓存的 AI 纯伴奏。")
                return
            } catch {
                try? FileManager.default.removeItem(at: cacheURL)
            }
        }

        let cacheDirURL = separatedCacheDirectoryURL
        let separator = stemSeparator
        let inferenceGate = coreAIGate
        let jobID = UUID()
        let gate = ProgressGate()

        separatingProjectID = nil
        isSeparatingLoadedFile = true
        activeStemJobID = jobID
        stemProgress = 0
        stemStatusText = Self.describeStemProgress(0)

        stemTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.activeStemJobID == jobID {
                    self.isSeparatingLoadedFile = false
                    self.activeStemJobID = nil
                    self.stemTask = nil
                    self.stemProgress = 0
                    self.stemStatusText = ""
                }
            }

            let reportProgress: @Sendable (Double, String) -> Void = { [weak self] rawProgress, _ in
                let clamped = min(max(rawProgress.isFinite ? rawProgress : 0, 0), 1)
                guard gate.shouldEmit(progress: clamped) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeStemJobID == jobID else { return }
                    self.stemProgress = clamped
                    self.stemStatusText = Self.describeStemProgress(clamped)
                }
            }

            let onWaitForGate: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeStemJobID == jobID else { return }
                    self.stemStatusText = "等待模型就绪…"
                }
            }

            let onStartInference: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeStemJobID == jobID else { return }
                    self.stemStatusText = Self.describeStemProgress(0)
                }
            }

            let worker = Task.detached(priority: .userInitiated) {
                let fileManager = FileManager()
                try fileManager.createDirectory(at: cacheDirURL, withIntermediateDirectories: true)
                let config = try configURL.map { try StemModelConfig.load(from: $0) } ?? .uvrMdxNetInstHQ3
                return try await inferenceGate.withLock(onWait: onWaitForGate) {
                    onStartInference()
                    return try await separator.separateInstrumental(
                        inputURL: sourceURL,
                        outputURL: cacheURL,
                        modelURL: modelURL,
                        config: config,
                        outputSampleRateHz: 48_000,
                        onProgress: reportProgress
                    )
                }
            }

            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                guard let self, !self.isRecording, self.loadedOriginalFileURL == sourceURL else { return }

                let durationSec = try self.engine.loadAccompanimentFile(url: cacheURL)
                self.loadedFileDurationSec = durationSec
                self.loadedFileUsingInstrumental = true
                self.setInfo(
                    String(
                        format: "本地伴奏 AI 去原唱完成（耗时 %.1f 秒），可直接开唱。",
                        result.elapsedSeconds
                    )
                )
            } catch is CancellationError {
                self?.setInfo("已取消本地伴奏 AI 去原唱。")
            } catch let error as MacAudioEngineError {
                self?.setError("AI 去原唱完成，但载入纯伴奏失败：\(Self.describeEngineError(error))")
            } catch {
                self?.setError("本地伴奏 AI 去原唱失败：\(Self.describeStemError(error))")
            }
        }
    }

    func restoreOriginalLoadedFile() {
        guard !isRecording, !isSeparatingLoadedFile, let url = loadedOriginalFileURL else { return }
        do {
            let durationSec = try engine.loadAccompanimentFile(url: url)
            loadedFileDurationSec = durationSec
            loadedFileUsingInstrumental = false
            setInfo("已恢复原始伴奏文件。")
        } catch {
            setError(Self.describeEngineError(error))
        }
    }

    func extractCleanVocalForSelectedProject() {
        guard let project = selectedProject else { return }
        extractCleanVocal(for: project)
    }

    private func extractCleanVocal(for project: SingeeCore.ProjectSummary) {
        guard project.hasBgm,
              !isCancellingEcho,
              exportingProjectID != project.projectId
        else { return }
        if isPlaying {
            stopPlayback()
        }

        let readyStemModelURL: URL?
        let readyStemConfigURL: URL?
        if echoUseAIResidualCleanup, supportsCoreAI, case let .ready(modelURL, configURL) = stemPackState {
            readyStemModelURL = modelURL
            readyStemConfigURL = configURL
        } else {
            readyStemModelURL = nil
            readyStemConfigURL = nil
        }

        let readyDenoiseModelURL: URL?
        let readyDenoiseConfigURL: URL?
        if echoUseAIResidualCleanup, supportsCoreAI, case let .ready(modelURL, configURL) = denoisePackState {
            readyDenoiseModelURL = modelURL
            readyDenoiseConfigURL = configURL
        } else {
            readyDenoiseModelURL = nil
            readyDenoiseConfigURL = nil
        }

        let projectID = project.projectId
        let bundlePath = project.bundlePath
        let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let vocalRawURL = bundleURL.appendingPathComponent("vocal_raw.wav")
        let bgmRawURL = bundleURL.appendingPathComponent("bgm_raw.wav")
        let bgmInstURL: URL? = project.hasBgmInstrumental
            ? bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
            : nil
        let renderCacheURL = bundleURL.appendingPathComponent("render_cache", isDirectory: true)
        let vocalCleanURL = renderCacheURL.appendingPathComponent("vocal_clean.wav")
        let tempAecURL = renderCacheURL.appendingPathComponent(".vocal_aec.\(UUID().uuidString).wav")
        let tempMdxURL = renderCacheURL.appendingPathComponent(".vocal_mdx.\(UUID().uuidString).wav")
        let hintDelayMs = -project.alignmentOffsetMs
        let acousticProfile = activeAcousticProfile
            ?? SpeakerAcousticProfileStore.latestProfile(directoryURL: acousticProfilesDirectoryURL)
        let canceller = echoCanceller
        let separator = stemSeparator
        let denoiser = vocalDenoiser
        let inferenceGate = coreAIGate
        let jobID = UUID()
        let gate = ProgressGate()

        echoProjectID = projectID
        activeEchoJobID = jobID
        echoProgress = 0
        echoStatusText = "正在读取人声与伴奏轨…"

        echoTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.activeEchoJobID == jobID {
                    self.echoProjectID = nil
                    self.activeEchoJobID = nil
                    self.echoTask = nil
                    self.echoProgress = 0
                    self.echoStatusText = ""
                    self.maybeRunPendingAutoPolish(for: projectID)
                }
            }

            let hasMDX = readyStemModelURL != nil
            let hasDFNet3 = readyDenoiseModelURL != nil
            let hasAnyNeuralStage = hasMDX || hasDFNet3
            let stage1End: Double = (hasMDX && hasDFNet3) ? 0.45 : (hasAnyNeuralStage ? 0.60 : 1.0)
            let stage2End: Double = hasDFNet3 ? 0.78 : 1.0

            let reportStage1: @Sendable (Double, String) -> Void = { [weak self] rawProgress, _ in
                let stage = min(max(rawProgress.isFinite ? rawProgress : 0, 0), 1)
                let overall = stage * stage1End
                guard gate.shouldEmit(progress: overall) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeEchoJobID == jobID else { return }
                    self.echoProgress = overall
                    self.echoStatusText = Self.describeEchoStage1Progress(stage: stage, overall: overall)
                }
            }

            let reportStage2: @Sendable (Double, String) -> Void = { [weak self] rawProgress, _ in
                let stage = min(max(rawProgress.isFinite ? rawProgress : 0, 0), 1)
                let overall = stage1End + (stage2End - stage1End) * stage
                guard gate.shouldEmit(progress: overall) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeEchoJobID == jobID else { return }
                    self.echoProgress = overall
                    self.echoStatusText = Self.describeEchoStage2Progress(stage: stage, overall: overall)
                }
            }

            let reportStage3: @Sendable (Double, String) -> Void = { [weak self] rawProgress, _ in
                let stage = min(max(rawProgress.isFinite ? rawProgress : 0, 0), 1)
                let base = hasMDX ? stage2End : stage1End
                let overall = base + (1.0 - base) * stage
                guard gate.shouldEmit(progress: overall) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeEchoJobID == jobID else { return }
                    self.echoProgress = overall
                    self.echoStatusText = Self.describeEchoStage3Progress(stage: stage, overall: overall)
                }
            }

            let onWaitNeural: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeEchoJobID == jobID else { return }
                    self.echoStatusText = "等待 CoreAI 模型就绪…"
                }
            }

            let onStartStage2: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeEchoJobID == jobID else { return }
                    self.echoStatusText = Self.describeEchoStage2Progress(stage: 0, overall: stage1End)
                }
            }

            let onStartStage3: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeEchoJobID == jobID else { return }
                    let base = hasMDX ? stage2End : stage1End
                    self.echoStatusText = Self.describeEchoStage3Progress(stage: 0, overall: base)
                }
            }

            let worker = Task.detached(priority: .userInitiated) { () async throws -> EchoExtractionOutcome in
                let fileManager = FileManager()
                try fileManager.createDirectory(at: renderCacheURL, withIntermediateDirectories: true)
                defer {
                    try? fileManager.removeItem(at: tempAecURL)
                    try? fileManager.removeItem(at: tempMdxURL)
                }

                // Stage 1: pure CPU Accelerate Hammerstein AEC. When downstream neural stages run,
                // preserve the distortionless additive residual (zero spectral holes before MDX/DFNet3).
                let stage1Output = hasAnyNeuralStage ? tempAecURL : vocalCleanURL
                let aecResult = try await canceller.cancelEcho(
                    vocalURL: vocalRawURL,
                    bgmURL: bgmRawURL,
                    outputURL: stage1Output,
                    options: EchoCancellationOptions(
                        hintDelayMs: hintDelayMs,
                        bgmInstrumentalURL: bgmInstURL,
                        acousticProfile: acousticProfile,
                        preserveNaturalResidualForNeuralStage: hasAnyNeuralStage
                    ),
                    onProgress: reportStage1
                )

                // Even if no speaker bleed was detected (e.g. headphones), run Stage 3 DeepFilterNet3
                // directly on vocal_raw.wav when installed so ambient mic hiss/room noise is still cleaned.
                if !aecResult.detectedBleed {
                    if let dfModelURL = readyDenoiseModelURL {
                        try Task.checkCancellation()
                        let dfConfig = try readyDenoiseConfigURL.map { try DFNet3ModelConfig.load(from: $0) } ?? .default48k
                        _ = try await inferenceGate.withLock(onWait: onWaitNeural) {
                            onStartStage3()
                            return try await denoiser.enhanceVocal(
                                inputMonoURL: vocalRawURL,
                                outputMonoURL: vocalCleanURL,
                                modelURL: dfModelURL,
                                config: dfConfig,
                                outputSampleRateHz: 48_000,
                                onProgress: reportStage3
                            )
                        }
                        return EchoExtractionOutcome(
                            result: aecResult,
                            didUseMDX: false,
                            didUseDFNet3: true,
                            aiFallbackSkipped: false,
                            denoisedWithoutBleed: true
                        )
                    }
                    return EchoExtractionOutcome(
                        result: aecResult,
                        didUseMDX: false,
                        didUseDFNet3: false,
                        aiFallbackSkipped: false,
                        denoisedWithoutBleed: false
                    )
                }

                if !hasAnyNeuralStage {
                    return EchoExtractionOutcome(
                        result: aecResult,
                        didUseMDX: false,
                        didUseDFNet3: false,
                        aiFallbackSkipped: false,
                        denoisedWithoutBleed: false
                    )
                }

                var currentURL = tempAecURL
                var didUseMDX = false
                var didUseDFNet3 = false
                var aiFallbackSkipped = false

                // Stage 2: CoreAI UVR-MDX-NET removes residual accompaniment instruments.
                if let stemModelURL = readyStemModelURL {
                    let stage2InputURL = currentURL
                    let stage2Dest = hasDFNet3 ? tempMdxURL : vocalCleanURL
                    do {
                        try Task.checkCancellation()
                        let stemConfig = try readyStemConfigURL.map { try StemModelConfig.load(from: $0) } ?? .uvrMdxNetInstHQ3
                        _ = try await inferenceGate.withLock(onWait: onWaitNeural) {
                            onStartStage2()
                            return try await separator.extractVocalRemovingInstrumental(
                                inputMonoOrStereoURL: stage2InputURL,
                                outputMonoURL: stage2Dest,
                                modelURL: stemModelURL,
                                config: stemConfig,
                                outputSampleRateHz: 48_000,
                                onProgress: reportStage2
                            )
                        }
                        currentURL = stage2Dest
                        didUseMDX = true
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        aiFallbackSkipped = true
                    }
                }

                // Stage 3: CoreAI DeepFilterNet3 (48 kHz ERB + 5-tap complex DF) removes mic hiss & room reverb.
                if let dfModelURL = readyDenoiseModelURL {
                    let stage3InputURL = currentURL
                    do {
                        try Task.checkCancellation()
                        let dfConfig = try readyDenoiseConfigURL.map { try DFNet3ModelConfig.load(from: $0) } ?? .default48k
                        _ = try await inferenceGate.withLock(onWait: onWaitNeural) {
                            onStartStage3()
                            return try await denoiser.enhanceVocal(
                                inputMonoURL: stage3InputURL,
                                outputMonoURL: vocalCleanURL,
                                modelURL: dfModelURL,
                                config: dfConfig,
                                outputSampleRateHz: 48_000,
                                onProgress: reportStage3
                            )
                        }
                        currentURL = vocalCleanURL
                        didUseDFNet3 = true
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        aiFallbackSkipped = true
                    }
                }

                if currentURL != vocalCleanURL {
                    if fileManager.fileExists(atPath: vocalCleanURL.path(percentEncoded: false)) {
                        _ = try fileManager.replaceItemAt(vocalCleanURL, withItemAt: currentURL)
                    } else {
                        try fileManager.moveItem(at: currentURL, to: vocalCleanURL)
                    }
                }

                return EchoExtractionOutcome(
                    result: aecResult,
                    didUseMDX: didUseMDX,
                    didUseDFNet3: didUseDFNet3,
                    aiFallbackSkipped: aiFallbackSkipped,
                    denoisedWithoutBleed: false
                )
            }

            do {
                let outcome = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                guard let self else { return }

                let result = outcome.result
                if !result.detectedBleed && !outcome.denoisedWithoutBleed {
                    self.lastEchoResults[projectID] = result
                    self.lastEchoUsedAI[projectID] = false
                    self.lastEchoUsedDFNet3[projectID] = false
                    self.setInfo(
                        String(
                            format: "未检测到明显外放串音（峰值 z=%.1f），可能已佩戴耳机，未修改人声。",
                            result.peakZScore
                        )
                    )
                    return
                }

                // Reload fresh metadata from disk so a concurrent BGM-separation save is never overwritten.
                let reloaded = try SingeeCore.loadProject(bundlePath: bundlePath)
                if let index = self.projects.firstIndex(where: { $0.projectId == projectID }) {
                    self.projects[index] = reloaded
                }
                self.lastEchoResults[projectID] = result
                self.lastEchoUsedAI[projectID] = outcome.didUseAI
                self.lastEchoUsedDFNet3[projectID] = outcome.didUseDFNet3

                let isSelected = (self.selectedProjectID == projectID)
                let hasUnsavedGainOrAlign = isSelected && (
                    abs(self.mixVocalGainDb - reloaded.vocalGainDb) > 0.01
                        || abs(self.mixBgmGainDb - reloaded.bgmGainDb) > 0.01
                        || abs(self.mixAlignmentOffsetMs - reloaded.alignmentOffsetMs) > 0.01
                )
                if !hasUnsavedGainOrAlign,
                   let saved = try? SingeeCore.saveProjectMix(
                       bundlePath: bundlePath,
                       vocalGainDb: reloaded.vocalGainDb,
                       bgmGainDb: reloaded.bgmGainDb,
                       alignmentOffsetMs: reloaded.alignmentOffsetMs,
                       originalVocalMix: Self.normalizeUnit(reloaded.originalVocalMix, defaultValue: 1.0),
                       useCleanVocal: true
                   )
                {
                    if let index = self.projects.firstIndex(where: { $0.projectId == projectID }) {
                        self.projects[index] = saved
                    }
                }
                self.lastPolishResults.removeValue(forKey: projectID)
                let latestSummary = self.projects.first(where: { $0.projectId == projectID }) ?? reloaded
                let shouldRefreshPolish = !self.pendingAutoPolishProjectIDs.contains(projectID)
                    && (isSelected ? self.polishConfig.enabled : latestSummary.usePolishedVocal)
                if isSelected {
                    self.mixUseCleanVocal = true
                    self.loadSelectedProjectIntoPlayer(preservePosition: true)
                }
                if shouldRefreshPolish {
                    let cfg = isSelected ? self.polishConfig : latestSummary.polishConfig
                    self.startVocalPolishRender(
                        project: latestSummary,
                        config: cfg,
                        useCleanVocal: true,
                        autoBalanceIfDefault: false,
                        forceAutoBalance: false
                    )
                }

                if outcome.denoisedWithoutBleed {
                    self.setInfo("未检测到外放串音，已直接完成 DeepFilterNet3 48 kHz 人声净噪。")
                } else {
                    let suffix: String = if outcome.didUseMDX && outcome.didUseDFNet3 {
                        "（三级净声：声学消除 + MDX 去乐器 + DFNet3 48 kHz 净噪）"
                    } else if outcome.didUseDFNet3 {
                        "（含 DeepFilterNet3 48 kHz 净噪）"
                    } else if outcome.didUseMDX {
                        "（含 AI 残留乐器清理）"
                    } else if outcome.aiFallbackSkipped {
                        "（AI 残留清理失败已跳过，已保留基础消除结果）"
                    } else {
                        ""
                    }
                    self.setInfo(
                        String(
                            format: "人声提取完成：串音降低约 %.1f dB，实测外放延迟 %+.1f ms%@",
                            result.erleDb,
                            result.estimatedDelayMs,
                            suffix
                        )
                    )
                }
            } catch is CancellationError {
                Self.cleanupStaleAecTempFiles(in: renderCacheURL)
                self?.pendingAutoPolishProjectIDs.remove(projectID)
                self?.setInfo("已取消外放人声提取。")
            } catch {
                self?.setError("外放人声提取失败：\(Self.describeEchoError(error))")
            }
        }
    }

    func cancelEchoCancellation() {
        echoTask?.cancel()
    }

    func clearSelectedProjectCleanVocalCache() {
        guard let project = selectedProject, !isProcessing(projectID: project.projectId) else { return }
        stopPlayback()
        let projectID = project.projectId
        let bundlePath = project.bundlePath
        let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let cleanURL = bundleURL.appendingPathComponent("render_cache/vocal_clean.wav")
        do {
            if FileManager.default.fileExists(atPath: cleanURL.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: cleanURL)
            }
            mixUseCleanVocal = false
            lastEchoResults.removeValue(forKey: projectID)
            lastEchoUsedAI.removeValue(forKey: projectID)
            lastEchoUsedDFNet3.removeValue(forKey: projectID)
            lastPolishResults.removeValue(forKey: projectID)
            let updated: SingeeCore.ProjectSummary
            if project.useCleanVocal {
                updated = try SingeeCore.saveProjectMix(
                    bundlePath: bundlePath,
                    vocalGainDb: project.vocalGainDb,
                    bgmGainDb: project.bgmGainDb,
                    alignmentOffsetMs: project.alignmentOffsetMs,
                    originalVocalMix: project.originalVocalMix,
                    useCleanVocal: false
                )
            } else {
                updated = try SingeeCore.loadProject(bundlePath: bundlePath)
            }
            if let index = projects.firstIndex(where: { $0.projectId == updated.projectId }) {
                projects[index] = updated
            }
            loadSelectedProjectIntoPlayer()
            setInfo("已清除提取人声缓存并恢复原始干声。")
        } catch {
            setError("清除提取人声缓存失败，请检查文件权限后重试。")
        }
    }

    func applyEstimatedEchoDelayAsAlignment() {
        guard let result = selectedProjectEchoResult, result.detectedBleed else { return }
        updateMixAlignmentOffsetMs(-result.estimatedDelayMs, immediate: true)
        setInfo(String(format: "已按实测外放延迟应用人声对齐偏移（%+.0f ms）。", -result.estimatedDelayMs))
    }

    // MARK: - Speaker Acoustic Calibration (Phase 2.5)

    private func currentDevicePairFingerprint() -> String? {
        let outUID = (selectedOutputID.flatMap { id in outputDevices.first(where: { $0.id == id })?.uid })
            ?? health.outputDevice?.uid
        let inUID = (selectedInputID.flatMap { id in inputDevices.first(where: { $0.id == id })?.uid })
            ?? health.inputDevice?.uid
        guard let outUID, !outUID.isEmpty, let inUID, !inUID.isEmpty else { return nil }
        return SpeakerAcousticProfileStore.devicePairFingerprint(outputUID: outUID, inputUID: inUID)
    }

    func refreshActiveAcousticProfile() {
        guard let fp = currentDevicePairFingerprint() else {
            activeAcousticProfile = nil
            return
        }
        activeAcousticProfile = SpeakerAcousticProfileStore.load(
            fingerprint: fp,
            directoryURL: acousticProfilesDirectoryURL
        )
    }

    func clearActiveSpeakerAcousticProfile() {
        guard !isCalibratingSpeaker, let fp = currentDevicePairFingerprint() else { return }
        try? SpeakerAcousticProfileStore.delete(fingerprint: fp, directoryURL: acousticProfilesDirectoryURL)
        activeAcousticProfile = nil
        speakerCalibrationErrorMessage = nil
        setInfo("已清除当前设备组合的本机声学模型。")
    }

    func cancelSpeakerAcousticCalibration() {
        calibrationTask?.cancel()
    }

    func startSpeakerAcousticCalibration() {
        guard !isRecording, !isBusyProcessingAudio else { return }
        if inputDevices.isEmpty || outputDevices.isEmpty {
            refreshDevices()
        }
        guard let fingerprint = currentDevicePairFingerprint() else {
            speakerCalibrationErrorMessage = "未检测到有效的输出扬声器或麦克风设备。"
            return
        }
        if isPlaying {
            stopPlayback()
        }
        speakerCalibrationErrorMessage = nil
        isCalibratingSpeaker = true
        speakerCalibrationProgress = 0
        speakerCalibrationStatusText = "正在准备 18 秒标定信号…"

        let prevMode = selectedMode
        let prevMonitor = monitorEnabled
        let prevBgmGain = bgmMonitorGain
        let prevTapTarget = tapTarget
        let prevFileURL = loadedOriginalFileURL
        let prevWasMonitoring = engine.telemetry().isMonitoring
        let profilesDir = acousticProfilesDirectoryURL
        let eng = engine

        calibrationTask = Task { @MainActor [weak self] in
            var startedRecording = false
            let tempStimulusURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("singee-calib-\(UUID().uuidString).wav")

            defer {
                if startedRecording {
                    _ = eng.stopRecording()
                }
                if !prevWasMonitoring && eng.telemetry().isMonitoring {
                    eng.stopMonitoring()
                }
                eng.setMonitorEnabled(prevMonitor)
                eng.setBgmMonitorGain(prevBgmGain)
                try? eng.setMode(prevMode, target: prevTapTarget)
                if let prevFileURL {
                    _ = try? eng.loadAccompanimentFile(url: prevFileURL)
                }
                try? FileManager.default.removeItem(at: tempStimulusURL)
                if let self {
                    self.isCalibratingSpeaker = false
                    self.speakerCalibrationProgress = 0
                    self.speakerCalibrationStatusText = ""
                    self.calibrationTask = nil
                    self.telemetry = eng.telemetry()
                }
            }

            do {
                let granted = await eng.requestMicrophoneAccess()
                guard granted else {
                    self?.speakerCalibrationErrorMessage = "未获得麦克风权限，请在系统设置中允许 Singee 访问麦克风。"
                    return
                }
                try Task.checkCancellation()

                try await Task.detached(priority: .userInitiated) {
                    try SpeakerCalibrationStimulus.writeStereo48kWav(to: tempStimulusURL)
                }.value
                try Task.checkCancellation()

                eng.setMonitorEnabled(false)
                eng.setBgmMonitorGain(1.0)
                try eng.setMode(.filePlayback, target: .allSystemExcludingSelf)
                _ = try eng.loadAccompanimentFile(url: tempStimulusURL)

                let sink = CalibrationPcmSink()
                try eng.startRecording(sink: sink)
                startedRecording = true

                let totalSec = SpeakerCalibrationStimulus.durationSeconds + 0.25
                let startClock = ContinuousClock.now
                while !Task.isCancelled {
                    let elapsedDuration = ContinuousClock.now - startClock
                    let elapsed = Double(elapsedDuration.components.seconds)
                        + Double(elapsedDuration.components.attoseconds) / 1e18
                    if elapsed >= totalSec { break }
                    let frac = min(max(elapsed / totalSec, 0), 1)
                    if let self {
                        self.speakerCalibrationProgress = frac * 0.85
                        if elapsed < 2.5 {
                            self.speakerCalibrationStatusText = "正在采集本机麦克风环境底噪（请保持安静）…"
                        } else if elapsed < 10.0 {
                            self.speakerCalibrationStatusText = "正在扫描扬声器频响与桌面房间混响…"
                        } else {
                            self.speakerCalibrationStatusText = "正在采样扬声器大动态非线性特征…"
                        }
                    }
                    try await Task.sleep(for: .milliseconds(80))
                }
                try Task.checkCancellation()

                _ = eng.stopRecording()
                startedRecording = false

                self?.speakerCalibrationProgress = 0.88
                self?.speakerCalibrationStatusText = "正在本地训练双分支去背景声学模型…"

                let captured = sink.snapshot()
                let profile = try await Task.detached(priority: .userInitiated) {
                    let trained = try SpeakerAcousticProfileTrainer.train(
                        micSamples: captured.mic,
                        refLeft: captured.refL,
                        refRight: captured.refR,
                        sampleRateHz: SpeakerCalibrationStimulus.sampleRateHz,
                        fingerprint: fingerprint
                    )
                    try SpeakerAcousticProfileStore.save(trained, directoryURL: profilesDir)
                    return trained
                }.value
                try Task.checkCancellation()

                guard let self else { return }
                self.activeAcousticProfile = profile
                self.speakerCalibrationErrorMessage = nil
                self.setInfo(
                    String(
                        format: "本机外放声学模型训练完成：背景消除 %.1f dB，延迟 %.1f ms，底噪 %.1f dBFS。",
                        profile.summary.erleTotalDb,
                        profile.summary.nominalDelayMs,
                        profile.summary.micNoiseFloorDbfs
                    )
                )
            } catch is CancellationError {
                self?.speakerCalibrationErrorMessage = nil
                self?.setInfo("已取消本机声学采样。")
            } catch let error as EchoCancellationError {
                self?.speakerCalibrationErrorMessage = "采样训练失败：\(Self.describeEchoError(error))（请确认外放音量未静音并保持安静）"
            } catch let error as MacAudioEngineError {
                self?.speakerCalibrationErrorMessage = Self.describeEngineError(error)
            } catch {
                self?.speakerCalibrationErrorMessage = "采样训练失败，请确认扬声器未静音后重试。"
            }
        }
    }

    // MARK: - Vocal Auto-Tune & Studio Polish (Phase 2)

    func activeVocalTrackURL(for project: SingeeCore.ProjectSummary) -> URL {
        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        if !isComparingDryVocal && polishConfig.enabled && project.hasPolishedVocal {
            return bundleURL.appendingPathComponent("render_cache/vocal_polished.wav")
        }
        if mixUseCleanVocal && project.hasCleanVocal {
            return bundleURL.appendingPathComponent("render_cache/vocal_clean.wav")
        }
        return bundleURL.appendingPathComponent("vocal_raw.wav")
    }

    func activeBgmTrackURLs(
        for project: SingeeCore.ProjectSummary
    ) -> (bgmURL: URL?, bgmInstURL: URL?, mixGlue: Float) {
        guard project.hasBgm else { return (nil, nil, 0.0) }
        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        let rawURL = bundleURL.appendingPathComponent("bgm_raw.wav")
        let instURL: URL? = project.hasBgmInstrumental
            ? bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
            : nil

        let useGlued = !isComparingDryVocal
            && polishConfig.enabled
            && project.hasPolishedVocal
            && polishConfig.mixGlue > 0.001
        guard useGlued else {
            return (rawURL, instURL, 0.0)
        }

        let fm = FileManager.default
        let gluedRawURL = bundleURL.appendingPathComponent("render_cache/bgm_raw_glued.wav")
        let effectiveBgmURL = fm.fileExists(atPath: gluedRawURL.path(percentEncoded: false)) ? gluedRawURL : rawURL
        let effectiveInstURL: URL?
        if let instURL {
            let gluedInstURL = bundleURL.appendingPathComponent("render_cache/bgm_inst_glued.wav")
            effectiveInstURL = fm.fileExists(atPath: gluedInstURL.path(percentEncoded: false)) ? gluedInstURL : instURL
        } else {
            effectiveInstURL = nil
        }
        return (effectiveBgmURL, effectiveInstURL, polishConfig.mixGlue)
    }

    @discardableResult
    private func hotSwapVocalTrack(for project: SingeeCore.ProjectSummary) -> Bool {
        let vocalURL = activeVocalTrackURL(for: project)
        let bgmTracks = activeBgmTrackURLs(for: project)
        do {
            try mixPlayer.replaceTracks(
                vocalURL: vocalURL,
                bgmURL: bgmTracks.bgmURL,
                bgmInstURL: bgmTracks.bgmInstURL,
                mixGlue: bgmTracks.mixGlue
            )
            let fallbackDuration = Double(max(project.vocalDurationMs, project.bgmDurationMs)) / 1_000.0
            playbackDuration = mixPlayer.duration > 0 ? mixPlayer.duration : fallbackDuration
            playbackTime = mixPlayer.currentTime
            isPlaying = mixPlayer.isPlaying
            return true
        } catch {
            if loadSelectedProjectIntoPlayer(preservePosition: true) {
                return true
            }
            setError("切换人声音轨失败，请确认音轨文件完整后重试。")
            return false
        }
    }

    func setPolishDisabled() {
        guard let project = selectedProject else { return }
        polishDebounceTask?.cancel()
        polishDebounceTask = nil
        if polishingProjectID == project.projectId {
            polishTask?.cancel()
        }
        var next = polishConfig
        next.enabled = false
        polishConfig = next
        isComparingDryVocal = false
        do {
            let updated = try SingeeCore.saveProjectVocalPolishState(
                bundlePath: project.bundlePath,
                config: next
            )
            if let index = projects.firstIndex(where: { $0.projectId == updated.projectId }) {
                projects[index] = updated
            }
            polishConfig = updated.polishConfig
            hotSwapVocalTrack(for: updated)
        } catch let error as SingeeCore.BridgeError {
            setError("关闭修音失败：\(Self.describeBridgeError(error))")
        } catch {
            setError("关闭修音失败，请稍后重试。")
        }
    }

    func applyPolishPreset(_ preset: SingeeCore.VocalPolishPreset, autoBalanceIfDefault: Bool = false) {
        guard selectedProject != nil else { return }
        var next = SingeeCore.presetDefaultVocalPolishConfig(preset: preset)
        next.enabled = true
        next.keyRoot = polishConfig.keyRoot
        next.scale = polishConfig.scale
        next.keyManual = polishConfig.keyManual
        next.noteEdits = polishConfig.noteEdits
        polishConfig = next
        isComparingDryVocal = false
        renderVocalPolishForSelectedProject(autoBalanceIfDefault: autoBalanceIfDefault)
    }

    func updatePolishKey(root: UInt8?, scale: SingeeCore.MusicalScale, manual: Bool) {
        guard let project = selectedProject else { return }
        var next = polishConfig
        next.keyRoot = root.map { $0 % 12 }
        next.scale = scale
        next.keyManual = manual
        polishConfig = next
        if next.enabled {
            isComparingDryVocal = false
            renderVocalPolishForSelectedProject()
        } else if let updated = try? SingeeCore.saveProjectVocalPolishState(
            bundlePath: project.bundlePath,
            config: next
        ) {
            if let index = projects.firstIndex(where: { $0.projectId == updated.projectId }) {
                projects[index] = updated
            }
            polishConfig = updated.polishConfig
        }
    }

    func updatePolishSliders(
        pitchAmount: Float? = nil,
        pitchSpeed: Float? = nil,
        clarity: Float? = nil,
        reverb: Float? = nil,
        highNoteSupport: Float? = nil,
        roomClarity: Float? = nil,
        mixGlue: Float? = nil
    ) {
        guard selectedProject != nil else { return }
        var next = polishConfig
        if let v = pitchAmount { next.pitchAmount = min(max(v.isFinite ? v : next.pitchAmount, 0), 1) }
        if let v = pitchSpeed { next.pitchSpeed = min(max(v.isFinite ? v : next.pitchSpeed, 0), 1) }
        if let v = clarity { next.clarity = min(max(v.isFinite ? v : next.clarity, 0), 1) }
        if let v = reverb { next.reverb = min(max(v.isFinite ? v : next.reverb, 0), 1) }
        if let v = highNoteSupport { next.highNoteSupport = min(max(v.isFinite ? v : next.highNoteSupport, 0), 1) }
        if let v = roomClarity { next.roomClarity = min(max(v.isFinite ? v : next.roomClarity, 0), 1) }
        if let v = mixGlue { next.mixGlue = min(max(v.isFinite ? v : next.mixGlue, 0), 1) }
        next.preset = .custom
        polishConfig = next
        guard next.enabled else { return }
        scheduleDebouncedPolishRender()
    }

    func setComparingDryVocal(_ comparing: Bool) {
        guard let project = selectedProject else { return }
        guard polishConfig.enabled && project.hasPolishedVocal else {
            isComparingDryVocal = false
            return
        }
        guard isComparingDryVocal != comparing else { return }
        isComparingDryVocal = comparing
        hotSwapVocalTrack(for: project)
    }

    func autoBalanceSelectedProjectLoudness() {
        guard let project = selectedProject else { return }
        if let result = lastPolishResults[project.projectId] {
            applyAutoBalance(result: result, notify: true)
            return
        }
        renderVocalPolishForSelectedProject(autoBalanceIfDefault: false, forceAutoBalance: true)
    }

    private func applyAutoBalance(result: SingeeCore.VocalPolishResult, notify: Bool) {
        updateMixVocalGainDb(result.recommendedVocalGainDb)
        updateMixBgmGainDb(result.recommendedBgmGainDb)
        saveSelectedProjectMix()
        if notify {
            setInfo(
                String(
                    format: "已智能配平音量：人声 %@，伴奏 %@。",
                    Self.formatSignedDb(mixVocalGainDb),
                    Self.formatSignedDb(mixBgmGainDb)
                )
            )
        }
    }

    func openNoteTuningSheet() {
        guard let project = selectedProject else { return }
        showNoteTuningSheet = true
        if lastPolishResults[project.projectId] == nil {
            if !polishConfig.enabled {
                polishConfig.enabled = true
            }
            renderVocalPolishForSelectedProject()
        }
    }

    func updateNoteEdit(noteId: UInt32, semitoneOffset: Int32, mode: SingeeCore.NoteEditMode) {
        guard selectedProject != nil else { return }
        pushNoteEditUndoSnapshot()
        var edits = polishConfig.noteEdits
        let clamped = max(-24, min(24, semitoneOffset))
        edits.removeAll { $0.noteId == noteId }
        if clamped != 0 || mode != .auto {
            edits.append(SingeeCore.NoteEdit(noteId: noteId, semitoneOffset: clamped, mode: mode))
        }
        polishConfig.noteEdits = edits
        polishConfig.enabled = true
        isComparingDryVocal = false
        scheduleDebouncedPolishRender()
    }

    func cycleNoteMode(noteId: UInt32) {
        guard let project = selectedProject else { return }
        let existing = polishConfig.noteEdits.first { $0.noteId == noteId }
        let currentMode = existing?.mode
            ?? lastPolishResults[project.projectId]?.notes.first(where: { $0.noteId == noteId })?.mode
            ?? .auto
        let nextMode: SingeeCore.NoteEditMode = switch currentMode {
        case .auto: .flatten
        case .flatten: .bypass
        case .bypass: .auto
        }
        updateNoteEdit(noteId: noteId, semitoneOffset: existing?.semitoneOffset ?? 0, mode: nextMode)
    }

    func setNotesMode(noteIds: Set<UInt32>, mode: SingeeCore.NoteEditMode) {
        guard selectedProject != nil, !noteIds.isEmpty else { return }
        pushNoteEditUndoSnapshot()
        var byID: [UInt32: SingeeCore.NoteEdit] = Dictionary(
            uniqueKeysWithValues: polishConfig.noteEdits.map { ($0.noteId, $0) }
        )
        for id in noteIds {
            let offset = byID[id]?.semitoneOffset ?? 0
            if offset == 0 && mode == .auto {
                byID.removeValue(forKey: id)
            } else {
                byID[id] = SingeeCore.NoteEdit(noteId: id, semitoneOffset: offset, mode: mode)
            }
        }
        polishConfig.noteEdits = byID.values.sorted { $0.noteId < $1.noteId }
        polishConfig.enabled = true
        isComparingDryVocal = false
        scheduleDebouncedPolishRender()
    }

    func undoNoteEdit() {
        guard let previous = noteEditUndoStack.popLast() else { return }
        noteEditRedoStack.append(polishConfig.noteEdits)
        polishConfig.noteEdits = previous
        if polishConfig.enabled {
            renderVocalPolishForSelectedProject()
        }
    }

    func redoNoteEdit() {
        guard let next = noteEditRedoStack.popLast() else { return }
        noteEditUndoStack.append(polishConfig.noteEdits)
        polishConfig.noteEdits = next
        if polishConfig.enabled {
            renderVocalPolishForSelectedProject()
        }
    }

    func resetAllNoteEdits() {
        guard !polishConfig.noteEdits.isEmpty else { return }
        pushNoteEditUndoSnapshot()
        polishConfig.noteEdits = []
        if polishConfig.enabled {
            renderVocalPolishForSelectedProject()
        }
    }

    func seekAndAudition(at seconds: Double) {
        seekPlayback(to: seconds)
        if !isPlaying {
            togglePlayback()
        }
    }

    private func pushNoteEditUndoSnapshot() {
        noteEditUndoStack.append(polishConfig.noteEdits)
        if noteEditUndoStack.count > 64 {
            noteEditUndoStack.removeFirst()
        }
        noteEditRedoStack.removeAll()
    }

    private func scheduleDebouncedPolishRender() {
        polishDebounceTask?.cancel()
        polishDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            self.polishDebounceTask = nil
            self.renderVocalPolishForSelectedProject()
        }
    }

    private func maybeRunPendingAutoPolish(for projectID: String) {
        guard separatingProjectID != projectID && echoProjectID != projectID else { return }
        guard pendingAutoPolishProjectIDs.remove(projectID) != nil else { return }
        guard let project = projects.first(where: { $0.projectId == projectID }) else { return }
        var config = SingeeCore.presetDefaultVocalPolishConfig(preset: Self.preferredDefaultPolishPreset())
        config.enabled = true
        if selectedProjectID == projectID {
            polishConfig = config
            isComparingDryVocal = false
        }
        let useClean = (selectedProjectID == projectID) ? mixUseCleanVocal : project.useCleanVocal
        startVocalPolishRender(
            project: project,
            config: config,
            useCleanVocal: useClean && project.hasCleanVocal,
            autoBalanceIfDefault: true,
            forceAutoBalance: false
        )
    }

    func renderVocalPolishForSelectedProject(
        autoBalanceIfDefault: Bool = false,
        forceAutoBalance: Bool = false
    ) {
        guard let project = selectedProject else { return }
        polishDebounceTask?.cancel()
        polishDebounceTask = nil
        startVocalPolishRender(
            project: project,
            config: polishConfig,
            useCleanVocal: mixUseCleanVocal && project.hasCleanVocal,
            autoBalanceIfDefault: autoBalanceIfDefault,
            forceAutoBalance: forceAutoBalance
        )
    }

    private func startVocalPolishRender(
        project: SingeeCore.ProjectSummary,
        config: SingeeCore.VocalPolishConfig,
        useCleanVocal: Bool,
        autoBalanceIfDefault: Bool,
        forceAutoBalance: Bool
    ) {
        guard exportingProjectID != project.projectId else { return }
        if polishingProjectID == project.projectId {
            polishTask?.cancel()
        }
        let projectID = project.projectId
        let bundlePath = project.bundlePath
        let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let hasBgm = project.hasBgm
        let bgmSourceTag = project.hasBgmInstrumental ? "inst" : "raw"
        let bgmURL: URL? = if hasBgm {
            project.hasBgmInstrumental
                ? bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
                : bundleURL.appendingPathComponent("bgm_raw.wav")
        } else {
            nil
        }
        let cachedAnalysis: MusicTrackAnalysis? = (musicAnalysisSourceTag[projectID] == bgmSourceTag)
            ? musicAnalysisCache[projectID]
            : nil
        let analyzer = musicAnalyzer
        let voxgluePack: (modelURL: URL, configURL: URL?)? = (hasBgm && config.enabled && config.mixGlue > 0.0001 && project.sampleRateHz == 48_000)
            ? preferredReadyVoxGluePack(useCleanVocal: useCleanVocal)
            : nil
        let voxglueRunner = voxglueEngine
        let inferenceGate = coreAIGate
        let jobID = UUID()

        polishingProjectID = projectID
        activePolishJobID = jobID

        polishTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.activePolishJobID == jobID {
                    self.polishingProjectID = nil
                    self.activePolishJobID = nil
                    self.polishTask = nil
                }
            }

            let worker = Task.detached(priority: .userInitiated) { () async throws -> (SingeeCore.VocalPolishResult, MusicTrackAnalysis?, Bool) in
                var analysis = cachedAnalysis
                if analysis == nil, let bgmURL {
                    analysis = await analyzer.analyze(url: bgmURL)
                }
                try Task.checkCancellation()
                let keyHints: [SingeeCore.KeySegmentInput] = (analysis?.keySegments ?? []).map { seg in
                    SingeeCore.KeySegmentInput(
                        startMs: seg.startMs,
                        endMs: seg.endMs,
                        rootPitchClass: seg.rootPitchClass,
                        scale: seg.isMinor ? .minor : .major
                    )
                }
                if let voxgluePack {
                    do {
                        let prepared = try SingeeCore.prepareProjectVoxglueJob(
                            bundlePath: bundlePath,
                            config: config,
                            keySegments: keyHints,
                            bgmLufsDb: analysis?.integratedLoudnessLUFS,
                            useCleanVocal: useCleanVocal
                        )
                        try Task.checkCancellation()
                        if prepared.windowCount > 0 {
                            let vgConfig = try voxgluePack.configURL.map { try VoxGlueModelConfig.load(from: $0) } ?? .defaultV4
                            let predicted = try await inferenceGate.withLock {
                                try await voxglueRunner.predictCurves(
                                    featuresFlat: prepared.featuresFlat,
                                    windowCount: Int(prepared.windowCount),
                                    modelURL: voxgluePack.modelURL,
                                    config: vgConfig
                                )
                            }
                            try Task.checkCancellation()
                            let curves = SingeeCore.VoxGlueCurveInput(
                                windowCount: UInt32(predicted.windowCount),
                                riderDbFlat: predicted.riderDbFlat,
                                vocalEqDbFlat: predicted.vocalEqDbFlat,
                                bgmMidCutDbFlat: predicted.bgmMidCutDbFlat,
                                globalParamsFlat: predicted.globalParamsFlat
                            )
                            let result = try SingeeCore.renderProjectVoxgluePolish(
                                bundlePath: bundlePath,
                                config: config,
                                keySegments: keyHints,
                                bgmLufsDb: analysis?.integratedLoudnessLUFS,
                                useCleanVocal: useCleanVocal,
                                curves: curves
                            )
                            return (result, analysis, true)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Gracefully fall back to built-in pure-DSP studio vocal chain.
                    }
                }
                let result = try SingeeCore.renderProjectVocalPolish(
                    bundlePath: bundlePath,
                    config: config,
                    keySegments: keyHints,
                    bgmLufsDb: analysis?.integratedLoudnessLUFS,
                    useCleanVocal: useCleanVocal
                )
                return (result, analysis, false)
            }

            do {
                let (result, analysis, usedVoxGlue) = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                guard let self, self.activePolishJobID == jobID else { return }

                if let analysis {
                    self.musicAnalysisCache[projectID] = analysis
                    self.musicAnalysisSourceTag[projectID] = bgmSourceTag
                }
                self.lastPolishResults[projectID] = result
                if let index = self.projects.firstIndex(where: { $0.projectId == projectID }) {
                    self.projects[index] = result.summary
                }
                if self.selectedProjectID == projectID {
                    self.polishConfig = result.summary.polishConfig
                    self.hotSwapVocalTrack(for: result.summary)
                    let gainsAtDefault = abs(self.mixVocalGainDb) < 0.05 && abs(self.mixBgmGainDb) < 0.05
                    if forceAutoBalance || (autoBalanceIfDefault && gainsAtDefault) {
                        self.applyAutoBalance(result: result, notify: false)
                    }
                    let keyText = Self.formatKeyLabel(
                        root: result.detectedKeyRootPitchClass,
                        scale: result.detectedScale
                    )
                    if result.summary.usePolishedVocal {
                        let engineTag = usedVoxGlue ? "VoxGlue v4 · " : ""
                        self.setInfo(
                            String(
                                format: "修音与润色完成（%@%@，音准 %.0f¢ → %.0f¢，耗时 %.2f 秒）。",
                                engineTag,
                                keyText,
                                result.medianAbsCentsBefore,
                                result.medianAbsCentsAfter,
                                Double(result.renderDurationMs) / 1_000.0
                            )
                        )
                    } else if forceAutoBalance {
                        self.setInfo(
                            String(
                                format: "已智能配平音量：人声 %@，伴奏 %@。",
                                Self.formatSignedDb(self.mixVocalGainDb),
                                Self.formatSignedDb(self.mixBgmGainDb)
                            )
                        )
                    }
                } else if autoBalanceIfDefault
                    && abs(result.summary.vocalGainDb) < 0.05
                    && abs(result.summary.bgmGainDb) < 0.05,
                    let saved = try? SingeeCore.saveProjectMix(
                        bundlePath: bundlePath,
                        vocalGainDb: (result.recommendedVocalGainDb * 2).rounded() / 2,
                        bgmGainDb: (result.recommendedBgmGainDb * 2).rounded() / 2,
                        alignmentOffsetMs: result.summary.alignmentOffsetMs,
                        originalVocalMix: Self.normalizeUnit(result.summary.originalVocalMix, defaultValue: 1.0),
                        useCleanVocal: result.summary.useCleanVocal
                    ),
                    let index = self.projects.firstIndex(where: { $0.projectId == projectID })
                {
                    self.projects[index] = saved
                }
            } catch is CancellationError {
                return
            } catch let error as SingeeCore.BridgeError {
                guard let self, self.activePolishJobID == jobID else { return }
                self.setError("修音渲染失败：\(Self.describeBridgeError(error))")
            } catch {
                guard let self, self.activePolishJobID == jobID else { return }
                self.setError("修音渲染失败，请稍后重试。")
            }
        }
    }

    static let pitchClassNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    static func formatKeyLabel(root: UInt8?, scale: SingeeCore.MusicalScale) -> String {
        if scale == .chromatic {
            return "半音阶"
        }
        guard let root else { return "自动识别" }
        let name = pitchClassNames[Int(root) % 12]
        return scale == .minor ? "\(name) 小调" : "\(name) 大调"
    }

    static func formatMidiNoteName(_ midi: Int32) -> String {
        let pc = Int(((midi % 12) + 12) % 12)
        let octave = Int(floor(Double(midi) / 12.0)) - 1
        return "\(pitchClassNames[pc])\(octave)"
    }

    static func scaleDegreeNumber(midi: Int32, root: UInt8, scale: SingeeCore.MusicalScale) -> String? {
        let offset = Int((((midi - Int32(root)) % 12) + 12) % 12)
        switch scale {
        case .major:
            let degrees: [Int: String] = [0: "1", 2: "2", 4: "3", 5: "4", 7: "5", 9: "6", 11: "7"]
            return degrees[offset]
        case .minor:
            let degrees: [Int: String] = [0: "6", 2: "7", 3: "1", 5: "2", 7: "3", 8: "4", 10: "5"]
            return degrees[offset]
        case .chromatic:
            return nil
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func ensureProjectsDirectoryExists() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: projectsDirectoryURL,
                withIntermediateDirectories: true
            )
            return true
        } catch {
            return false
        }
    }

    private func makeUniqueProjectID() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "take-\(formatter.string(from: Date()))"
        let baseURL = projectsDirectoryURL.appendingPathComponent("\(base).singee", isDirectory: true)
        if !projects.contains(where: { $0.projectId == base })
            && !FileManager.default.fileExists(atPath: baseURL.path(percentEncoded: false))
        {
            return base
        }
        let suffix = String(UUID().uuidString.prefix(4)).lowercased()
        return "\(base)-\(suffix)"
    }

    private static func currentISO8601UTC() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }

    private func setInfo(_ message: String) {
        bannerAutoDismissTask?.cancel()
        bannerMessage = message
        bannerIsError = false
        bannerAutoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(4_000))
            guard !Task.isCancelled, let self else { return }
            self.bannerAutoDismissTask = nil
            self.bannerMessage = nil
            self.bannerIsError = false
        }
    }

    private func setError(_ message: String) {
        bannerAutoDismissTask?.cancel()
        bannerAutoDismissTask = nil
        bannerMessage = message
        bannerIsError = true
    }

    private static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(Swift.max(value, lower), upper)
    }

    private static func normalizeUnit(_ value: Double, defaultValue: Double) -> Double {
        let clamped = clamp(value.isFinite ? value : defaultValue, min: 0.0, max: 1.0)
        return clamped == 0 ? 0.0 : clamped
    }

    private func makeSeparatedCacheURL(for sourceURL: URL) -> URL {
        let values = try? sourceURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let fileSize = values?.fileSize ?? 0
        let modTime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let payload = "\(sourceURL.lastPathComponent)\0\(fileSize)\0\(modTime)"
        let digest = SHA256.hash(data: Data(payload.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return separatedCacheDirectoryURL.appendingPathComponent("\(hex).wav")
    }

    private static func resolvePreferredNonBluetoothMic(from devices: [AudioDeviceInfo]) -> AudioDeviceInfo? {
        let candidates = devices.filter { !$0.isBluetooth }
        guard !candidates.isEmpty else { return nil }
        if let builtIn = candidates.first(where: { isBuiltInDevice($0) }) {
            return builtIn
        }
        if let physical = candidates.first(where: { !isVirtualDevice($0) }) {
            return physical
        }
        return candidates.first
    }

    private static func transportType(for deviceID: AudioObjectID) -> UInt32? {
        guard deviceID != AudioObjectID(kAudioObjectUnknown) else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func isBuiltInDevice(_ device: AudioDeviceInfo) -> Bool {
        if let transport = transportType(for: device.id) {
            return transport == kAudioDeviceTransportTypeBuiltIn
        }
        let combined = "\(device.uid) \(device.name)".lowercased()
        return combined.contains("builtin")
            || combined.contains("built-in")
            || combined.contains("macbook")
            || combined.contains("内置")
    }

    private static func isVirtualDevice(_ device: AudioDeviceInfo) -> Bool {
        if let transport = transportType(for: device.id) {
            if transport == kAudioDeviceTransportTypeVirtual
                || transport == kAudioDeviceTransportTypeAggregate
            {
                return true
            }
            if transport != 0 && transport != kAudioDeviceTransportTypeUnknown {
                return false
            }
        }
        let combined = "\(device.uid) \(device.name)".lowercased()
        let virtualTokens = [
            "blackhole", "soundflower", "loopback", "virtual", "aggregate",
            "zoomaudio", "teamsaudio", "krisp",
        ]
        return virtualTokens.contains(where: { combined.contains($0) })
    }

    private static func dbToLinear(_ db: Double) -> Float {
        guard db.isFinite, db > minGainDb else { return 0 }
        return Float(pow(10.0, clamp(db, min: minGainDb, max: maxGainDb) / 20.0))
    }

    private static func cleanupStaleAecTempFiles(in renderCacheURL: URL) {
        let fileManager = FileManager.default
        guard let items = try? fileManager.contentsOfDirectory(
            at: renderCacheURL,
            includingPropertiesForKeys: nil
        ) else { return }
        for item in items {
            let name = item.lastPathComponent
            if (name.hasPrefix(".vocal_aec.") || name.hasPrefix(".vocal_mdx.")) && name.hasSuffix(".wav") {
                try? fileManager.removeItem(at: item)
            }
        }
    }

    static func projectTitle(_ project: SingeeCore.ProjectSummary) -> String {
        if let trimmed = project.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty
        {
            return trimmed
        }
        return project.projectId
    }

    static func safeExportFileStem(_ title: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\0").union(.controlCharacters)
        let sanitized = String(title.unicodeScalars.map { forbidden.contains($0) ? Character("_") : Character($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return sanitized.isEmpty ? fallback : sanitized
    }

    // MARK: - Formatting & Error Copy

    static func formatStopwatch(frames: UInt64) -> String {
        let totalTenths = Int((Double(frames) / internalSampleRateHz * 10.0).rounded(.down))
        let minutes = totalTenths / 600
        let seconds = (totalTenths % 600) / 10
        let tenths = totalTenths % 10
        return String(format: "%02d:%02d.%d", minutes, seconds, tenths)
    }

    static func formatDuration(ms: UInt64) -> String {
        formatDuration(seconds: Double(ms) / 1_000.0)
    }

    static func formatDuration(seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        let minutes = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func formatSignedDb(_ db: Double) -> String {
        if !db.isFinite || db <= minGainDb + 0.05 { return "-∞ dB" }
        if abs(db) < 0.05 { return "0.0 dB" }
        return String(format: "%+.1f dB", db)
    }

    static func formatSignedMs(_ ms: Double) -> String {
        if abs(ms) < 0.5 { return "0 ms" }
        return String(format: "%+.0f ms", ms)
    }

    static func formatPeakDbfs(_ linear: Float) -> String {
        guard linear > 0.00001 else { return "-∞ dBFS" }
        return String(format: "%.1f dBFS", 20.0 * log10(Double(linear)))
    }

    static func formatCreatedAt(_ isoString: String) -> String {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]

        guard let date = withFraction.date(from: isoString) ?? standard.date(from: isoString) else {
            return isoString
        }
        let display = DateFormatter()
        display.locale = Locale(identifier: "zh_CN")
        display.dateFormat = "MM-dd HH:mm:ss"
        return display.string(from: date)
    }

    static func describeEngineError(_ error: MacAudioEngineError) -> String {
        switch error {
        case .noInputDevice:
            return "未检测到可用的麦克风设备，请连接后刷新。"
        case .noOutputDevice:
            return "未检测到可用的耳机或扬声器设备，请连接后刷新。"
        case .modeLockedWhileRecording:
            return "录音中已锁定模式切换，请先停止录制。"
        case .microphonePermissionDenied:
            return "未获得麦克风权限，请在“系统设置 → 隐私与安全性 → 麦克风”中允许 Singee 访问。"
        case let .tapSafety(safety):
            switch safety {
            case .selfProcessObjectUnavailable:
                return "未能安全排除本软件自身音频流，为防止啸叫已拒绝开启接管调音，请保持系统直通模式。"
            case .selfProcessInTargetList:
                return "不能选择 Singee 自身作为伴奏来源，请选择其他播放器或“全部电脑声音”。"
            case .permissionDeniedOrSilent:
                return "未能采集系统音频，请检查系统音频录制权限后重试。"
            }
        case let .coreAudioFailure(status):
            return "系统音频引擎返回错误（代码 \(status)），请尝试刷新或重新选择音频设备。"
        case .invalidState:
            return "当前音频状态不允许此操作，请先停止监听或录制后再试。"
        case .fileLoadFailed:
            return "无法读取该伴奏文件，请确认文件格式受支持且未被损坏。"
        }
    }

    static func describeBridgeError(_ error: SingeeCore.BridgeError) -> String {
        switch error {
        case .InvalidArgument:
            return "参数无效，请检查调整范围后重试。"
        case .InvalidState:
            return "当前录音状态不允许此操作。"
        case .UnsupportedCapability:
            return "当前平台不支持该能力。"
        case .SelfExclusionRequired:
            return "开启接管调音前必须排除本软件自身音频流。"
        case .PermissionDenied:
            return "缺少必要的系统访问权限。"
        case .IoFailure:
            return "文件读写失败，请检查磁盘空间或目录权限。"
        case .SchemaMismatch:
            return "该作品文件格式版本不受当前版本支持。"
        case .LockedWhileRecording:
            return "录音中已锁定模式切换，请先停止录制。"
        }
    }

    private static func describeStemProgress(_ progress: Double) -> String {
        if progress < 0.12 {
            return "正在加载 CoreAI 模型…"
        }
        if progress < 0.92 {
            return "正在离线分离伴奏（\(Int((progress * 100.0).rounded()))%）…"
        }
        return "正在写入纯伴奏缓存…"
    }

    private static func describeEchoStage1Progress(stage: Double, overall: Double) -> String {
        if stage < 0.06 {
            return "正在读取人声与伴奏轨…"
        }
        if stage < 0.16 {
            return "正在检测外放串音延迟…"
        }
        if stage < 0.94 {
            return "正在消除外放伴奏串音（\(Int((overall * 100.0).rounded()))%）…"
        }
        return "正在保存人声提取结果…"
    }

    private static func describeEchoStage2Progress(stage: Double, overall: Double) -> String {
        if stage < 0.12 {
            return "正在加载 CoreAI 伴奏分离模型…"
        }
        if stage < 0.92 {
            return "正在分离残留伴奏乐器（\(Int((overall * 100.0).rounded()))%）…"
        }
        return "正在交接下一净声阶段…"
    }

    private static func describeEchoStage3Progress(stage: Double, overall: Double) -> String {
        if stage < 0.12 {
            return "正在加载 DeepFilterNet3 48 kHz 净噪模型…"
        }
        if stage < 0.92 {
            return "正在进行 48 kHz 神经网络深度净噪（\(Int((overall * 100.0).rounded()))%）…"
        }
        return "正在写入提取人声缓存…"
    }

    private static func describeModelPackError(_ error: Error) -> String {
        guard let packError = error as? ModelPackError else {
            return "模型包操作失败，请确认文件完整且目录可写后重试。"
        }
        switch packError {
        case .unknownPack:
            return "未找到对应的模型包条目。"
        case .invalidArchiveOrBundle:
            return "所选项目不是有效的 .aimodel 模型包，请选择 .aimodel 文件或包含 model.aimodel 的文件夹。"
        case .checksumMismatch:
            return "模型包校验和不匹配，文件可能已损坏或不完整。"
        case .downloadUnavailable:
            return "当前版本暂不支持在线下载模型包，请导入本地 .aimodel。"
        case .downloadFailed:
            return "模型包下载失败，请稍后重试。"
        case .ioFailure:
            return "读写模型包文件失败，请检查磁盘空间与目录权限。"
        }
    }

    private static func describeStemError(_ error: Error) -> String {
        if let stemError = error as? StemSeparationError {
            switch stemError {
            case .unsupportedOnSimulator:
                return "当前运行环境不支持 CoreAI 离线推理。"
            case .modelLoadFailed:
                return "无法加载 CoreAI 模型，请确认模型包完整或尝试重新导入。"
            case .invalidAudio:
                return "无法读取伴奏音频，请确认音频文件完整且格式受支持。"
            case .invalidConfig:
                return "模型配置文件无效，请重新导入模型包。"
            case .inferenceFailed:
                return "CoreAI 推理过程出现异常，请稍后重试。"
            case .ioFailure:
                return "读写纯伴奏缓存失败，请检查磁盘空间与目录权限。"
            }
        }
        if let bridgeError = error as? SingeeCore.BridgeError {
            return describeBridgeError(bridgeError)
        }
        return "离线分离未能完成，请检查磁盘空间或稍后重试。"
    }

    private static func describeEchoError(_ error: Error) -> String {
        if let echoError = error as? EchoCancellationError {
            switch echoError {
            case .invalidAudio:
                return "无法读取人声或伴奏轨，请确认原始音频有效且长度足够。"
            case .ioFailure:
                return "读写人声缓存失败，请检查磁盘空间与目录权限。"
            }
        }
        if let bridgeError = error as? SingeeCore.BridgeError {
            return describeBridgeError(bridgeError)
        }
        return "外放人声提取未能完成，请检查磁盘空间或稍后重试。"
    }
}

extension MacAccompanimentMode {
    var compactSegmentTitle: String {
        switch self {
        case .systemPassthrough:
            "直通"
        case .systemManagedMix:
            "调音"
        case .filePlayback:
            "本地"
        }
    }

    var localizedTitle: String {
        switch self {
        case .systemPassthrough:
            "系统直通"
        case .systemManagedMix:
            "接管调音"
        case .filePlayback:
            "本地伴奏"
        }
    }

    var localizedSummary: String {
        switch self {
        case .systemPassthrough:
            "零额外延迟，伴奏监听请在原播放器调节；录音时仍以推子前原声独立保存。"
        case .systemManagedMix:
            "Singee 接管所选伴奏并自动排除自身，下方伴奏推子实时控制耳机音量，且仍以推子前原声落盘。"
        case .filePlayback:
            "由 Singee 直接播放本地音频文件，支持独立监听音量与精准对齐。"
        }
    }

    var coreMode: SingeeCore.AccompanimentMode {
        switch self {
        case .systemPassthrough:
            .systemPassthrough
        case .systemManagedMix:
            .systemManagedMix
        case .filePlayback:
            .filePlayback
        }
    }
}

extension SingeeCore.AccompanimentMode {
    var localizedShortLabel: String {
        switch self {
        case .systemPassthrough:
            "系统直通"
        case .systemManagedMix:
            "接管调音"
        case .filePlayback:
            "本地伴奏"
        case .replaykitBroadcast:
            "系统内录"
        case .externalMixVocalOnly:
            "仅人声"
        }
    }
}
#endif
