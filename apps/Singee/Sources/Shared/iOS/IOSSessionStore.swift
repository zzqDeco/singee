// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import AVFAudio
import CryptoKit
import Foundation
import Observation
import SingeeApple
import SingeeCore
import UIKit
import UniformTypeIdentifiers

/// Top-level iOS 27 navigation tabs.
enum IOSWorkspaceTab: String, Hashable, CaseIterable, Identifiable, Sendable {
    case record
    case projects
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .record:
            L10n.tr("record.title")
        case .projects:
            L10n.tr("nav.projects")
        case .settings:
            L10n.tr("settings.title")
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

/// Supported offline export audio formats on iOS 27.
enum IOSExportFormat: String, Hashable, CaseIterable, Identifiable, Sendable {
    case m4a
    case wav

    var id: Self { self }

    var shortLabel: String {
        switch self {
        case .m4a:
            "M4A"
        case .wav:
            "WAV"
        }
    }

    var title: String {
        switch self {
        case .m4a:
            L10n.tr("editor.export.format_m4a")
        case .wav:
            L10n.tr("editor.export.format_wav")
        }
    }

    var fileExtension: String { rawValue }
}

/// Audition-only solo state in the iOS project studio (never alters raw recordings).
enum IOSSoloTrack: Equatable, Sendable {
    case none
    case vocal
    case bgm
}

/// Deferred AI task resumed immediately after the user accepts a model pack license.
enum IOSPendingAIAction: Equatable, Sendable {
    case separateSelectedProject
    case separateLoadedFile
    case extractCleanVocalSelectedProject
    case processAllSelectedProject
}

/// Outcome of offline clean-vocal extraction on iOS.
private struct IOSEchoExtractionOutcome: Sendable {
    let result: EchoCancellationResult?
    let didUseMDX: Bool
    let didUseDFNet3: Bool
    let aiFallbackSkipped: Bool
    let denoisedWithoutBleed: Bool
    let vocalOnlyDenoised: Bool
}

/// Main-actor session store coordinating `IOSAudioEngine`, `IOSMixPlayer`, `SingeeCore`,
/// `ModelPackManager`, and offline Apple 27 ML pipelines on iOS 27.
@MainActor
@Observable
final class IOSSessionStore {
    static let internalSampleRateHz: Double = 48_000
    static let minMixGainDb: Double = -24.0
    static let maxMixGainDb: Double = 18.0
    static let minCoreGainDb: Double = -60.0
    static let maxCoreGainDb: Double = 24.0
    static let minAlignmentOffsetMs: Double = -600.0
    static let maxAlignmentOffsetMs: Double = 600.0
    static let minCoreAlignmentOffsetMs: Double = -10_000.0
    static let maxCoreAlignmentOffsetMs: Double = 10_000.0
    static let pitchClassNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    private let engine: IOSAudioEngine
    private let mixPlayer: IOSMixPlayer
    private let projectsDirectoryURL: URL
    private let exportsDirectoryURL: URL
    private let preStagedModelsDirectoryURL: URL
    private let separatedCacheDirectoryURL: URL
    private let importedBgmDirectoryURL: URL
    private let modelPackManager: ModelPackManager
    private let stemSeparator: CoreAIStemSeparator
    private let vocalDenoiser: CoreAIDeepFilterNet3Enhancer
    private let fcpeEngine: CoreAIFcpeEngine
    private let voxtuneEngine: CoreAIVoxTuneEngine
    private let voxglueEngine: CoreAIVoxGlueEngine
    private let echoCanceller: OfflineEchoCanceller
    private let musicAnalyzer: MusicUnderstandingAnalyzer
    private let coreAIGate = AppleCoreAIInferenceGate()
    private let coreSupportsCoreAI: Bool

    let stemPackEntry: ModelPackCatalogEntry
    let denoisePackEntry: ModelPackCatalogEntry
    let fcpePackEntry: ModelPackCatalogEntry
    let voxtunePackEntry: ModelPackCatalogEntry
    let voxglueGeneralPackEntry: ModelPackCatalogEntry
    let voxglueDfnet3PackEntry: ModelPackCatalogEntry
    let coreVersionText: String

    @ObservationIgnored private var activeRecorderSink: AppleRecorderPcmSink?
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var alignmentDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var alignmentPolishRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var mixSaveDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryRetryHandlers: [String: () -> Void] = [:]
    @ObservationIgnored private var stemTask: Task<Void, Never>?
    @ObservationIgnored private var echoTask: Task<Void, Never>?
    @ObservationIgnored private var polishDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var polishTask: Task<Void, Never>?
    @ObservationIgnored private var modelDownloadTask: Task<Void, Never>?
    @ObservationIgnored private var activeStemJobID: UUID?
    @ObservationIgnored private var activeEchoJobID: UUID?
    @ObservationIgnored private var activePolishJobID: UUID?
    @ObservationIgnored private var pendingAutoEchoProjectIDs: Set<String> = []
    @ObservationIgnored private var pendingAutoPolishProjectIDs: Set<String> = []
    @ObservationIgnored private var musicAnalysisCache: [String: MusicTrackAnalysis] = [:]
    @ObservationIgnored private var musicAnalysisSourceTag: [String: String] = [:]
    @ObservationIgnored private var noteEditUndoStack: [[SingeeCore.NoteEdit]] = []
    @ObservationIgnored private var noteEditRedoStack: [[SingeeCore.NoteEdit]] = []
    @ObservationIgnored private var lastSeekAt: ContinuousClock.Instant?
    @ObservationIgnored private var loadedLocalWavURL: URL?
    @ObservationIgnored private var pendingAIAction: IOSPendingAIAction?
    @ObservationIgnored private var hasBootstrapped = false
    @ObservationIgnored private var disableAutoBootstrapForTesting = false
    #if DEBUG
    var previewForceSupportsCoreAI = false
    #endif
    private var isTransitioningAudio = false
    @ObservationIgnored private var healthPollCounter = 0
    @ObservationIgnored private var pendingStartRecordingAfterBroadcast = false
    @ObservationIgnored private var trimSaveDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var vinylExportTask: Task<Void, Never>?
    @ObservationIgnored private let polishGenerationTracker = ApplePolishGenerationTracker()
    private var lastExportSummary: (format: IOSExportFormat, durationMs: UInt64, peakLinear: Float, truePeakLinear: Float)?
    private(set) var isPlayerReady = false

    // MARK: - Navigation & Banners

    private enum FeedbackIssueID {
        static let micPermission = "mic_permission_denied"
        static let screenCapturePermission = "screen_capture_permission_denied"
        static let audioDevice = "audio_device_issue"
        static let modelPackMissing = "model_pack_missing"
        static let exportFailed = "export_failed"
        static let recordingSaveFailed = "recording_save_failed"
        static let generalError = "general_error"
    }

    var activeTab: IOSWorkspaceTab = .record
    var projectEditorPath: [String] = []
    var isAutoAligning = false
    let feedback = SingeeFeedbackCenter()
    var isFinishingRecording = false
    var isLoadingAccompaniment = false
    var lastExportNotice: String?
    var lastExportedFileURL: URL?

    // MARK: - Capabilities & Audio Route

    let availableModes: [IOSAccompanimentMode]
    let supportsLiveVocalMonitoring: Bool
    var selectedMode: IOSAccompanimentMode
    var health: IOSRouteHealthSnapshot
    var telemetry: IOSAudioEngineTelemetry {
        didSet {
            syncRecordingFlags(from: telemetry)
        }
    }
    private(set) var isRecording = false
    private(set) var isMonitoring = false

    // MARK: - Recording & Playback Controls

    var loadedFileName: String?
    var loadedFileDurationSec: Double?
    var loadedFileUsingInstrumental = false
    var isSystemBroadcastActive = false

    var monitorEnabled = false
    var reverbEnabled = false
    var reverbWet: Float = 0.18
    var vocalMonitorGain: Float = 1.0
    var bgmMonitorGain: Float = 1.0

    // MARK: - Projects & Mix Studio

    var projects: [SingeeCore.ProjectSummary] = []
    var selectedProjectID: String?
    var mixVocalGainDb: Double = 0
    var mixBgmGainDb: Double = 0
    var mixAlignmentOffsetMs: Double = 0
    var mixOriginalVocalMix: Double = 1.0
    var mixUseCleanVocal = false
    var mixVocalMuted = false
    var mixBgmMuted = false
    var soloTrack: IOSSoloTrack = .none
    var selectedExportFormat: IOSExportFormat = .m4a
    var isPlaying = false
    var playbackTime: Double = 0
    var playbackDuration: Double = 0
    var mixTrimStartSec: Double = 0
    var mixTrimEndSec: Double? = nil
    var isExportingVinylVideo = false
    var vinylExportProgress: Double = 0
    var lastExportedVinylURL: URL? = nil

    // MARK: - Model Packs & Offline AI

    var stemPackState: ModelPackInstallState = .notInstalled
    var stemPackMetadata: InstalledModelPackMeta?
    var denoisePackState: ModelPackInstallState = .notInstalled
    var denoisePackMetadata: InstalledModelPackMeta?
    var fcpePackState: ModelPackInstallState = .notInstalled
    var fcpePackMetadata: InstalledModelPackMeta?
    var voxtunePackState: ModelPackInstallState = .notInstalled
    var voxtunePackMetadata: InstalledModelPackMeta?
    var voxglueGeneralPackState: ModelPackInstallState = .notInstalled
    var voxglueGeneralPackMetadata: InstalledModelPackMeta?
    var voxglueDfnet3PackState: ModelPackInstallState = .notInstalled
    var voxglueDfnet3PackMetadata: InstalledModelPackMeta?
    var showModelPackSheet = false
    var isImportingModelPack = false
    var importingPackID: String?
    var modelPackErrorMessage: String?

    var separatingProjectID: String?
    var isSeparatingLoadedFile = false
    var stemProgress: Double = 0
    var stemStatusText = ""

    var echoProjectID: String?
    var echoProgress: Double = 0
    var echoStatusText = ""
    var echoUseAIResidualCleanup: Bool
    var lastEchoResults: [String: EchoCancellationResult] = [:]

    var projectsStorageBytes: Int64 = 0
    var modelsStorageBytes: Int64 = 0

    @ObservationIgnored
    private var storageUsageTask: Task<Void, Never>?

    var polishConfig: SingeeCore.VocalPolishConfig
    var isComparingDryVocal = false
    var polishingProjectID: String?
    var lastPolishResults: [String: SingeeCore.VocalPolishResult] = [:]
    var showNoteTuningSheet = false

    var exportingProjectID: String?

    init() {
        let engine = IOSAudioEngine()
        self.engine = engine
        self.mixPlayer = IOSMixPlayer()

        let fm = FileManager.default
        let documentsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let appSupportDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let singeeSupport = appSupportDir.appendingPathComponent("Singee", isDirectory: true)

        self.projectsDirectoryURL = documentsDir.appendingPathComponent("Projects", isDirectory: true)
        self.exportsDirectoryURL = documentsDir.appendingPathComponent("Exports", isDirectory: true)
        self.preStagedModelsDirectoryURL = documentsDir.appendingPathComponent("Models", isDirectory: true)
        self.separatedCacheDirectoryURL = singeeSupport.appendingPathComponent("SeparatedCache", isDirectory: true)
        self.importedBgmDirectoryURL = singeeSupport.appendingPathComponent("ImportedBgm", isDirectory: true)

        self.modelPackManager = ModelPackManager()
        self.stemSeparator = CoreAIStemSeparator()
        self.vocalDenoiser = CoreAIDeepFilterNet3Enhancer()
        self.fcpeEngine = CoreAIFcpeEngine()
        self.voxtuneEngine = CoreAIVoxTuneEngine()
        self.voxglueEngine = CoreAIVoxGlueEngine()
        self.echoCanceller = OfflineEchoCanceller()
        self.musicAnalyzer = MusicUnderstandingAnalyzer()

        self.coreVersionText = SingeeCore.coreVersion()
        var defaultPolish = SingeeCore.presetDefaultVocalPolishConfig(preset: Self.preferredDefaultPolishPreset())
        defaultPolish.enabled = false
        self.polishConfig = defaultPolish
        self.echoUseAIResidualCleanup = UserDefaults.standard.object(
            forKey: SingeePreferenceKeys.echoUseAIResidualCleanup
        ) as? Bool ?? true

        if let storedExport = UserDefaults.standard.string(forKey: SingeePreferenceKeys.iosDefaultExportFormat),
           let parsedFormat = IOSExportFormat(rawValue: storedExport)
        {
            self.selectedExportFormat = parsedFormat
        }

        self.stemPackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.stemVocalRemovalID }!
        self.denoisePackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.vocalDenoiseID }!
        self.fcpePackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.pitchFcpeID }!
        self.voxtunePackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.pitchVoxtuneID }!
        self.voxglueGeneralPackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.voxglueGeneralID }!
        self.voxglueDfnet3PackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.voxglueDfnet3ID }!

        // Authoritative capability query from Rust core for iOS 27.
        let rawCaps = SingeeCore.platformCapabilities(platform: .ios)
        self.coreSupportsCoreAI = rawCaps.coreAi
        self.supportsLiveVocalMonitoring = rawCaps.liveVocalMonitoring
        var modes: [IOSAccompanimentMode] = []
        if rawCaps.replaykitBroadcast { modes.append(.replaykitBroadcast) }
        if rawCaps.filePlayback { modes.append(.filePlayback) }
        if rawCaps.externalMixVocalOnly { modes.append(.externalMixVocalOnly) }
        if modes.isEmpty { modes = [.filePlayback] }
        self.availableModes = modes
        let initialMode = modes.contains(.replaykitBroadcast)
            ? .replaykitBroadcast
            : (modes.first ?? .filePlayback)
        self.selectedMode = initialMode
        try? engine.setMode(initialMode)

        let initialHealth = engine.healthSnapshot()
        self.health = initialHealth
        let initialTelemetry = engine.telemetry()
        self.telemetry = initialTelemetry
        self.isRecording = initialTelemetry.isRecording
        self.isMonitoring = initialTelemetry.isMonitoring
        self.monitorEnabled = false
        self.reverbEnabled = false
        engine.setMonitorEnabled(false)
        engine.setReverbEnabled(false)
    }

    // MARK: - Derived State

    private func syncRecordingFlags(from snapshot: IOSAudioEngineTelemetry) {
        if isRecording != snapshot.isRecording {
            isRecording = snapshot.isRecording
        }
        if isMonitoring != snapshot.isMonitoring {
            isMonitoring = snapshot.isMonitoring
        }
    }

    var canToggleAudio: Bool { !isTransitioningAudio && !isFinishingRecording && !isLoadingAccompaniment }

    var currentRecordingState: SingeeCore.RecordingState {
        if isRecording { return .recording }
        if isMonitoring { return .monitoring }
        return .idle
    }

    var recordedDurationText: String {
        Self.formatStopwatch(frames: telemetry.recordedVocalFrames)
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
        #if DEBUG
        if previewForceSupportsCoreAI { return true }
        #endif
        return coreSupportsCoreAI && AppleMLCapabilities.current.supportsCoreAI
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

    var selectedProjectEchoResult: EchoCancellationResult? {
        selectedProjectID.flatMap { lastEchoResults[$0] }
    }

    var canUndoNoteEdit: Bool { !noteEditUndoStack.isEmpty }
    var canRedoNoteEdit: Bool { !noteEditRedoStack.isEmpty }

    var vinylExportingProjectID: String? = nil

    var isBusyProcessingAudio: Bool {
        isSeparatingStem
            || isCancellingEcho
            || polishingProjectID != nil
            || isExporting
            || vinylExportingProjectID != nil
    }

    func isProcessing(projectID: String) -> Bool {
        separatingProjectID == projectID
            || echoProjectID == projectID
            || polishingProjectID == projectID
            || exportingProjectID == projectID
            || vinylExportingProjectID == projectID
    }

    var isAnyAIBusyForSelectedProject: Bool {
        selectedProjectID.map {
            separatingProjectID == $0 || echoProjectID == $0 || polishingProjectID == $0
        } ?? false
    }

    var selectedProjectAIProgress: Double {
        guard let id = selectedProjectID else { return 0 }
        if separatingProjectID == id { return stemProgress }
        if echoProjectID == id { return echoProgress }
        if polishingProjectID == id { return 0.75 }
        return 0
    }

    var selectedProjectAIStatusText: String {
        guard let id = selectedProjectID else { return "" }
        if separatingProjectID == id {
            return stemStatusText.isEmpty ? L10n.tr("ios.ai.status.separating_bgm") : stemStatusText
        }
        if echoProjectID == id {
            return echoStatusText.isEmpty ? L10n.tr("stage.ai.extracting_clean_vocal") : echoStatusText
        }
        if polishingProjectID == id {
            return L10n.tr("ios.ai.status.polishing_vocal")
        }
        return ""
    }

    var pendingLicensePackCount: Int {
        var count = 0
        if stemPackState == .installedPendingLicense { count += 1 }
        if denoisePackState == .installedPendingLicense { count += 1 }
        if fcpePackState == .installedPendingLicense { count += 1 }
        if voxtunePackState == .installedPendingLicense { count += 1 }
        if voxglueGeneralPackState == .installedPendingLicense { count += 1 }
        if voxglueDfnet3PackState == .installedPendingLicense { count += 1 }
        return count
    }

    func state(for packID: String) -> ModelPackInstallState {
        switch packID {
        case denoisePackEntry.id:
            return denoisePackState
        case fcpePackEntry.id:
            return fcpePackState
        case voxtunePackEntry.id:
            return voxtunePackState
        case voxglueGeneralPackEntry.id:
            return voxglueGeneralPackState
        case voxglueDfnet3PackEntry.id:
            return voxglueDfnet3PackState
        default:
            return stemPackState
        }
    }

    func metadata(for packID: String) -> InstalledModelPackMeta? {
        switch packID {
        case denoisePackEntry.id:
            return denoisePackMetadata
        case fcpePackEntry.id:
            return fcpePackMetadata
        case voxtunePackEntry.id:
            return voxtunePackMetadata
        case voxglueGeneralPackEntry.id:
            return voxglueGeneralPackMetadata
        case voxglueDfnet3PackEntry.id:
            return voxglueDfnet3PackMetadata
        default:
            return stemPackMetadata
        }
    }

    func entry(for packID: String) -> ModelPackCatalogEntry {
        switch packID {
        case denoisePackEntry.id:
            return denoisePackEntry
        case fcpePackEntry.id:
            return fcpePackEntry
        case voxtunePackEntry.id:
            return voxtunePackEntry
        case voxglueGeneralPackEntry.id:
            return voxglueGeneralPackEntry
        case voxglueDfnet3PackEntry.id:
            return voxglueDfnet3PackEntry
        default:
            return stemPackEntry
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

    var voxGluePackIDs: [String] {
        [voxglueGeneralPackEntry.id, voxglueDfnet3PackEntry.id]
    }

    var readyCapabilityCount: Int {
        (stemPackState.isReady ? 1 : 0)
            + (denoisePackState.isReady ? 1 : 0)
            + (fcpePackState.isReady ? 1 : 0)
            + (voxtunePackState.isReady ? 1 : 0)
            + ((voxglueGeneralPackState.isReady && voxglueDfnet3PackState.isReady) ? 1 : 0)
    }

    var hasDownloadableMissingPacks: Bool {
        ModelPackCatalog.all.contains { entry in
            entry.downloadURL != nil && !state(for: entry.id).isInstalled
        }
    }

    var pendingLicensePackEntries: [ModelPackCatalogEntry] {
        ModelPackCatalog.all.filter { state(for: $0.id) == .installedPendingLicense }
    }

    func setEchoUseAIResidualCleanup(_ enabled: Bool) {
        echoUseAIResidualCleanup = enabled
        UserDefaults.standard.set(enabled, forKey: SingeePreferenceKeys.echoUseAIResidualCleanup)
    }

    func refreshStorageUsage() {
        storageUsageTask?.cancel()
        let projectsURL = projectsDirectoryURL
        let modelsURL = modelPackManager.baseDirectory
        storageUsageTask = Task { @MainActor [weak self] in
            let (projBytes, modBytes) = await Task.detached(priority: .utility) {
                (
                    SingeeDiskUsage.directoryAllocatedBytes(at: projectsURL),
                    SingeeDiskUsage.directoryAllocatedBytes(at: modelsURL)
                )
            }.value
            guard !Task.isCancelled, let self else { return }
            self.projectsStorageBytes = projBytes
            self.modelsStorageBytes = modBytes
        }
    }

    // MARK: - Lifecycle & Pre-Staged Model Scan

    func markBootstrappedForTesting() {
        disableAutoBootstrapForTesting = true
        hasBootstrapped = true
    }

    static func localizedOutputRouteName(
        for health: IOSRouteHealthSnapshot,
        detailedBuiltIn: Bool = false
    ) -> String {
        let trimmed = health.outputName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        switch health.routeKind {
        case .builtInSpeaker:
            return L10n.tr(detailedBuiltIn ? "ios.route.builtin_speaker" : "ios.route.speaker")
        case .wiredHeadphones:
            if trimmed.isEmpty || lower == "headphones" || lower == "wired headphones" || lower == "headset" {
                return L10n.tr("ios.route.wired_headphones")
            }
            return trimmed
        case .bluetooth:
            if trimmed.isEmpty || lower == "bluetooth" || lower == "bluetooth headphones" {
                return L10n.tr("ios.route.bluetooth_headphones")
            }
            return trimmed
        }
    }

    func bootstrap() async {
        guard !hasBootstrapped && !disableAutoBootstrapForTesting else { return }
        hasBootstrapped = true
        ensureStorageDirectoriesExist()
        wireEngineCallbacks()
        refreshHealth()
        refreshModelPackState()
        reloadProjects(selecting: nil)
        await scanPreStagedModelPacks()
        refreshStorageUsage()
    }

    func selectTab(_ tab: IOSWorkspaceTab) {
        if activeTab == .projects && tab != .projects {
            flushPendingMixSaveIfNeeded()
            if isPlaying {
                stopPlayback()
            }
            mixPlayer.unload()
            projectEditorPath.removeAll()
        }
        if tab != .record && !isRecording && isMonitoring {
            engine.stopMonitoring()
            if !engine.isSystemBroadcastActive() {
                stopTelemetryLoop()
            }
            telemetry = engine.telemetry()
        }
        activeTab = tab
        if tab == .record || tab == .settings {
            refreshHealth()
        }
        if tab == .settings {
            refreshModelPackState()
            refreshStorageUsage()
        }
        if tab == .record && selectedMode == .replaykitBroadcast && engine.isSystemBroadcastActive() {
            isSystemBroadcastActive = true
            startTelemetryLoop()
            if !isMonitoring && !isRecording {
                Task {
                    await self.ensureLevelMonitoringForSystemBroadcast()
                }
            }
        }
    }

    func setDefaultExportFormat(_ format: IOSExportFormat) {
        UserDefaults.standard.set(format.rawValue, forKey: SingeePreferenceKeys.iosDefaultExportFormat)
        selectedExportFormat = format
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

    func openProjectEditor(id: String) {
        guard projects.contains(where: { $0.projectId == id }) else { return }
        selectProject(id: id, reloadPlayer: true)
        if projectEditorPath != [id] {
            projectEditorPath = [id]
        }
    }

    func handleRecoveryAction(_ action: SingeeRecoveryAction) {
        switch action {
        case .openSettings:
            selectTab(.settings)
        case .openSystemPrivacy:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        case .downloadModelPack:
            feedback.resolve(issueID: FeedbackIssueID.modelPackMissing)
            openModelPackSheet()
        case let .retry(token):
            let handler = recoveryRetryHandlers[token]
            handler?()
        case .reconnectAudioDevice:
            feedback.resolve(issueID: FeedbackIssueID.audioDevice)
            refreshHealth()
            telemetry = engine.telemetry()
        }
    }

    private func registerRetryHandler(_ handler: @escaping () -> Void) -> String {
        let token = UUID().uuidString
        recoveryRetryHandlers[token] = handler
        return token
    }

    /// Re-localizes stored idle UI messages immediately when the user switches display language.
    func refreshLocalizedIdleStrings() {
        if let summary = lastExportSummary, lastExportNotice != nil {
            lastExportNotice = Self.formatExportCompletedNotice(
                format: summary.format,
                durationMs: summary.durationMs,
                peakLinear: summary.peakLinear,
                truePeakLinear: summary.truePeakLinear
            )
        }
    }

    func refreshHealth() {
        let snapshot = engine.healthSnapshot()
        health = snapshot
        if !engine.isMonitorEnabled() && monitorEnabled {
            monitorEnabled = false
        }
    }

    /// Scans `<Documents>/Models/<packID>` for pre-staged packs and imports them in
    /// `.installedPendingLicense` state so the user must explicitly accept license/attribution.
    func scanPreStagedModelPacks() async {
        let fm = FileManager.default
        let modelsRoot = preStagedModelsDirectoryURL
        let manager = modelPackManager
        var importedAny = false

        for packEntry in ModelPackCatalog.all {
            guard manager.status(for: packEntry.id) == .notInstalled else { continue }
            let candidateDir = modelsRoot.appendingPathComponent(packEntry.id, isDirectory: true)
            let candidateModelInside = candidateDir.appendingPathComponent("model.aimodel")
            let candidateSingleFile = modelsRoot.appendingPathComponent("\(packEntry.id).aimodel")

            let sourceURL: URL?
            if fm.fileExists(atPath: candidateModelInside.path) {
                sourceURL = candidateDir
            } else if fm.fileExists(atPath: candidateSingleFile.path) {
                sourceURL = candidateSingleFile
            } else {
                sourceURL = nil
            }
            guard let sourceURL else { continue }

            do {
                _ = try await manager.importLocalModel(
                    from: sourceURL,
                    configURL: nil,
                    for: packEntry,
                    expectedSHA256: nil,
                    acceptLicense: false
                )
                importedAny = true
            } catch {
                // Keep scanning other packs if one directory is incomplete.
            }
        }

        refreshModelPackState()
        if importedAny {
            setInfo(L10n.tr("ios.model_pack.prestaged_detected"))
        }
    }

    private func wireEngineCallbacks() {
        engine.setRouteChangeHandler { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.health = snapshot
                self.monitorEnabled = false
            }
        }
        engine.setSystemBroadcastStateHandler { [weak self] active, errorMessage in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasActive = self.isSystemBroadcastActive
                self.isSystemBroadcastActive = active
                self.telemetry = self.engine.telemetry()
                if active {
                    self.startTelemetryLoop()
                    if self.pendingStartRecordingAfterBroadcast {
                        self.pendingStartRecordingAfterBroadcast = false
                        await self.startRecording()
                        return
                    }
                    if self.selectedMode == .replaykitBroadcast && !self.isMonitoring && !self.isRecording {
                        await self.ensureLevelMonitoringForSystemBroadcast()
                    }
                    if !wasActive {
                        self.setInfo(L10n.tr("ios.broadcast.connected"))
                    }
                } else {
                    self.pendingStartRecordingAfterBroadcast = false
                    if self.isRecording && self.selectedMode == .replaykitBroadcast {
                        await self.stopRecording()
                        self.setInfo(L10n.tr("ios.broadcast.stopped_saved"))
                    } else if let errorMessage, !errorMessage.isEmpty {
                        self.feedback.raise(
                            SingeeIssue(
                                id: FeedbackIssueID.screenCapturePermission,
                                severity: .error,
                                title: L10n.tr("ios.broadcast.failed_or_disconnected"),
                                recovery: .openSystemPrivacy(.screenCapture)
                            )
                        )
                    } else if wasActive {
                        self.setInfo(L10n.tr("ios.broadcast.stopped"))
                    }
                }
            }
        }
        engine.setInterruptionHandlers(
            onBegan: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.isRecording {
                        await self.stopRecording()
                        if self.feedback.fatal == nil {
                            self.feedback.show(
                                SingeeToast(
                                    message: L10n.tr("ios.record.interrupted_saved"),
                                    kind: .info
                                )
                            )
                        }
                    } else {
                        self.stopTelemetryLoop()
                        self.telemetry = self.engine.telemetry()
                    }
                }
            },
            onResumed: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.telemetry = self.engine.telemetry()
                    if self.telemetry.isMonitoring {
                        self.startTelemetryLoop()
                    }
                }
            }
        )
    }

    // MARK: - Accompaniment Mode & File Import

    func switchMode(_ mode: IOSAccompanimentMode) {
        guard mode != selectedMode else { return }
        guard !isRecording else {
            setError(L10n.tr("feedback.issue.mode_locked_recording"))
            return
        }
        guard availableModes.contains(mode) else {
            setError(L10n.tr("ios.error.mode_unsupported"))
            return
        }

        do {
            _ = try SingeeCore.validateModeSwitch(
                platform: .ios,
                currentMode: selectedMode.coreMode,
                recordingState: currentRecordingState,
                nextMode: mode.coreMode,
                selfProcessExcluded: true
            )
        } catch let error as SingeeCore.BridgeError {
            setError(Self.describeBridgeError(error))
            return
        } catch {
            setError(L10n.tr("feedback.issue.mode_switch_failed"))
            return
        }

        do {
            try engine.setMode(mode)
            selectedMode = mode
            isSystemBroadcastActive = engine.isSystemBroadcastActive()
            refreshHealth()
            telemetry = engine.telemetry()
            feedback.resolve(issueID: FeedbackIssueID.audioDevice)
        } catch {
            feedback.raise(
                SingeeIssue(
                    id: FeedbackIssueID.audioDevice,
                    severity: .error,
                    title: Self.describeEngineError(error),
                    recovery: .reconnectAudioDevice
                )
            )
        }
    }

    func startSystemBroadcastPicker() {
        guard !isRecording else {
            setError(L10n.tr("ios.error.broadcast_picker_locked"))
            return
        }
        if selectedMode != .replaykitBroadcast {
            switchMode(.replaykitBroadcast)
        }
        guard selectedMode == .replaykitBroadcast else { return }
        do {
            try engine.presentSystemBroadcastPicker()
            feedback.resolve(issueID: FeedbackIssueID.screenCapturePermission)
        } catch {
            feedback.raise(
                SingeeIssue(
                    id: FeedbackIssueID.screenCapturePermission,
                    severity: .error,
                    title: Self.describeEngineError(error),
                    recovery: .openSystemPrivacy(.screenCapture)
                )
            )
        }
    }

    func stopSystemBroadcast() {
        guard !isRecording else {
            setError(L10n.tr("ios.error.broadcast_stop_locked"))
            return
        }
        engine.stopSystemBroadcastCapture()
        isSystemBroadcastActive = false
        telemetry = engine.telemetry()
    }

    private func ensureLevelMonitoringForSystemBroadcast() async {
        guard !isMonitoring, !isRecording, !isTransitioningAudio else { return }
        let granted = await engine.requestMicrophoneAccess()
        guard granted else { return }
        do {
            try engine.setMode(.replaykitBroadcast)
            applyMonitorSettingsToEngine()
            try engine.startMonitoring()
            refreshHealth()
            telemetry = engine.telemetry()
            startTelemetryLoop()
        } catch {
            // Leave system broadcast active; recording will surface any session error.
        }
    }

    func loadAccompaniment(url: URL) async {
        guard !isRecording else {
            setError(L10n.tr("ios.error.bgm_change_locked"))
            return
        }
        guard !isSeparatingLoadedFile else {
            setError(L10n.tr("ios.error.bgm_change_while_separating"))
            return
        }

        isLoadingAccompaniment = true
        defer { isLoadingAccompaniment = false }

        do {
            let durationSec = try await engine.loadAccompanimentAsset(url: url)
            let cacheWavURL = makeImportedBgmWavURL(for: url)
            let eng = engine
            try await Task.detached(priority: .userInitiated) {
                try eng.writeLoadedAccompanimentWav(to: cacheWavURL)
            }.value

            loadedLocalWavURL = cacheWavURL
            loadedFileName = url.lastPathComponent
            loadedFileDurationSec = durationSec
            loadedFileUsingInstrumental = false
            engine.resetAccompanimentPosition(toSeconds: 0)
            if selectedMode != .filePlayback && availableModes.contains(.filePlayback) {
                switchMode(.filePlayback)
            }
            if feedback.issues.isEmpty {
                setInfo(L10n.fmt("ios.record.bgm_loaded", url.lastPathComponent, Self.formatDuration(seconds: durationSec)))
            }
        } catch let error as IOSAudioEngineError {
            setError(Self.describeEngineError(error))
        } catch {
            setError(L10n.tr("ios.error.bgm_read_failed"))
        }
    }

    func loadDemoAccompaniment() async {
        guard !isRecording else {
            setError(L10n.tr("ios.error.bgm_change_locked"))
            return
        }
        guard !isSeparatingLoadedFile else {
            setError(L10n.tr("ios.error.bgm_change_while_separating"))
            return
        }

        isLoadingAccompaniment = true
        defer { isLoadingAccompaniment = false }

        do {
            let demoURL = try await Task.detached(priority: .userInitiated) {
                try DemoAccompanimentGenerator.ensureDemoTrackURL()
            }.value
            let durationSec = try await engine.loadAccompanimentAsset(url: demoURL)
            let cacheWavURL = makeImportedBgmWavURL(for: demoURL)
            let eng = engine
            try await Task.detached(priority: .userInitiated) {
                try eng.writeLoadedAccompanimentWav(to: cacheWavURL)
            }.value

            loadedLocalWavURL = cacheWavURL
            loadedFileName = DemoAccompanimentGenerator.displayName
            loadedFileDurationSec = durationSec
            loadedFileUsingInstrumental = false
            engine.resetAccompanimentPosition(toSeconds: 0)
            if selectedMode != .filePlayback && availableModes.contains(.filePlayback) {
                switchMode(.filePlayback)
            }
            if feedback.issues.isEmpty {
                setInfo(L10n.fmt("ios.info.demo_loaded", Self.formatDuration(seconds: durationSec)))
            }
        } catch let error as IOSAudioEngineError {
            setError(Self.describeEngineError(error))
        } catch {
            setError(L10n.tr("ios.error.bgm_read_failed"))
        }
    }

    // MARK: - Monitor Controls

    func setMonitorEnabled(_ enabled: Bool) {
        _ = enabled
        monitorEnabled = false
        engine.setMonitorEnabled(false)
    }

    func setReverbEnabled(_ enabled: Bool) {
        _ = enabled
        reverbEnabled = false
        engine.setReverbEnabled(false)
    }

    func setReverbWet(_ wet: Float) {
        let clamped = min(max(wet.isFinite ? wet : 0, 0), 0.6)
        let rounded = (clamped * 100).rounded() / 100
        reverbWet = rounded
        engine.setReverbWet(rounded)
    }

    func setVocalMonitorGain(_ gain: Float) {
        let clamped = min(max(gain.isFinite ? gain : 0, 0), 2.0)
        let rounded = (clamped * 100).rounded() / 100
        vocalMonitorGain = rounded
        engine.setVocalMonitorGain(rounded)
    }

    func setBgmMonitorGain(_ gain: Float) {
        let clamped = min(max(gain.isFinite ? gain : 0, 0), 2.0)
        let rounded = (clamped * 100).rounded() / 100
        bgmMonitorGain = rounded
        engine.setBgmMonitorGain(rounded)
    }

    func clearEmergencyMute() {
        engine.clearEmergencyMute()
        telemetry = engine.telemetry()
    }

    private func applyMonitorSettingsToEngine() {
        monitorEnabled = false
        reverbEnabled = false
        engine.setMonitorEnabled(false)
        engine.setReverbEnabled(false)
        engine.setReverbWet(reverbWet)
        engine.setVocalMonitorGain(vocalMonitorGain)
        engine.setBgmMonitorGain(bgmMonitorGain)
    }

    // MARK: - Monitoring & Recording

    func toggleMonitoring() async {
        guard canToggleAudio else { return }
        if isMonitoring {
            guard !isRecording else {
                setError(L10n.tr("ios.error.stop_recording_before_monitor_off"))
                return
            }
            engine.stopMonitoring()
            stopTelemetryLoop()
            telemetry = engine.telemetry()
            return
        }

        isTransitioningAudio = true
        defer { isTransitioningAudio = false }

        if isPlaying {
            stopPlayback()
        }

        let granted = await engine.requestMicrophoneAccess()
        guard granted else {
            feedback.raise(
                SingeeIssue(
                    id: FeedbackIssueID.micPermission,
                    severity: .error,
                    title: L10n.tr("ios.error.mic_permission_denied"),
                    recovery: .openSystemPrivacy(.microphone)
                )
            )
            return
        }

        do {
            try engine.setMode(selectedMode)
            applyMonitorSettingsToEngine()
            try engine.startMonitoring()
            refreshHealth()
            telemetry = engine.telemetry()
            isSystemBroadcastActive = telemetry.isSystemBroadcastActive
            startTelemetryLoop()
            feedback.resolve(issueID: FeedbackIssueID.micPermission)
            feedback.resolve(issueID: FeedbackIssueID.audioDevice)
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
            setError(L10n.tr("ios.error.record_while_separating"))
            return
        }
        if selectedMode == .filePlayback && loadedFileName == nil {
            setError(L10n.tr("ios.error.import_bgm_before_record"))
            return
        }
        if selectedMode == .replaykitBroadcast && !engine.isSystemBroadcastActive() {
            isSystemBroadcastActive = false
            if isPlaying {
                stopPlayback()
            }
            let granted = await engine.requestMicrophoneAccess()
            guard granted else {
                feedback.raise(
                    SingeeIssue(
                        id: FeedbackIssueID.micPermission,
                        severity: .error,
                        title: L10n.tr("ios.error.mic_permission_denied"),
                        recovery: .openSystemPrivacy(.microphone)
                    )
                )
                return
            }
            pendingStartRecordingAfterBroadcast = true
            do {
                try engine.presentSystemBroadcastPicker()
                feedback.resolve(issueID: FeedbackIssueID.micPermission)
                feedback.resolve(issueID: FeedbackIssueID.screenCapturePermission)
            } catch {
                pendingStartRecordingAfterBroadcast = false
                feedback.raise(
                    SingeeIssue(
                        id: FeedbackIssueID.screenCapturePermission,
                        severity: .error,
                        title: Self.describeEngineError(error),
                        recovery: .openSystemPrivacy(.screenCapture)
                    )
                )
            }
            return
        }

        isTransitioningAudio = true
        defer { isTransitioningAudio = false }

        if isPlaying {
            stopPlayback()
        }

        let granted = await engine.requestMicrophoneAccess()
        guard granted else {
            feedback.raise(
                SingeeIssue(
                    id: FeedbackIssueID.micPermission,
                    severity: .error,
                    title: L10n.tr("ios.error.mic_permission_denied"),
                    recovery: .openSystemPrivacy(.microphone)
                )
            )
            return
        }

        guard ensureStorageDirectoriesExist() else {
            setError(L10n.tr("ios.error.create_projects_dir_failed"))
            return
        }

        let startedMonitoringNow = !engine.telemetry().isMonitoring
        if startedMonitoringNow {
            do {
                try engine.setMode(selectedMode)
                applyMonitorSettingsToEngine()
                try engine.startMonitoring()
                refreshHealth()
            } catch {
                setError(Self.describeEngineError(error))
                return
            }
        }

        let projectId = makeUniqueProjectID()
        let createdAt = Self.currentISO8601UTC()
        let parentDir = projectsDirectoryURL.path(percentEncoded: false)
        let hasBgm = (selectedMode == .filePlayback && loadedFileName != nil)
            || (selectedMode == .replaykitBroadcast)

        let recorder: SingeeCore.TakeRecorder
        do {
            recorder = try SingeeCore.TakeRecorder.start(
                parentDir: parentDir,
                projectId: projectId,
                createdAt: createdAt,
                mode: selectedMode.coreMode,
                hasBgm: hasBgm
            )
        } catch let error as SingeeCore.BridgeError {
            if startedMonitoringNow { engine.stopMonitoring() }
            setError(Self.describeBridgeError(error))
            return
        } catch {
            if startedMonitoringNow { engine.stopMonitoring() }
            setError(L10n.tr("ios.error.init_recorder_failed"))
            return
        }

        let sink = AppleRecorderPcmSink(recorder: recorder)
        do {
            engine.resetAccompanimentPosition(toSeconds: 0)
            try engine.startRecording(sink: sink)
            activeRecorderSink = sink
            telemetry = engine.telemetry()
            startTelemetryLoop()
            feedback.resolve(issueID: FeedbackIssueID.micPermission)
            feedback.resolve(issueID: FeedbackIssueID.audioDevice)
        } catch {
            sink.cancel()
            if startedMonitoringNow { engine.stopMonitoring() }
            telemetry = engine.telemetry()
            setError(Self.describeEngineError(error))
        }
    }

    private func stopRecording() async {
        guard !isFinishingRecording else { return }
        isFinishingRecording = true
        defer { isFinishingRecording = false }

        let metrics = engine.stopRecording()
        let sink = activeRecorderSink
        activeRecorderSink = nil
        engine.stopMonitoring()
        stopTelemetryLoop()
        telemetry = engine.telemetry()
        isSystemBroadcastActive = telemetry.isSystemBroadcastActive

        guard let sink else { return }

        let offsetMs = metrics.alignmentOffsetMs

        do {
            let summary = try await Task.detached(priority: .userInitiated) {
                try sink.finish(alignmentOffsetMs: offsetMs)
            }.value

            reloadProjects(selecting: summary.projectId)
            activeTab = .projects
            projectEditorPath = [summary.projectId]
            if sink.hadWriteError {
                feedback.presentFatal(
                    SingeeFatalAlert(
                        id: "recording_write_error",
                        title: L10n.tr("ios.record.saved_with_write_warning"),
                        message: L10n.tr("feedback.fatal.recording_write_error_detail")
                    )
                )
            } else if !metrics.hasBgm {
                setInfo(L10n.tr("ios.record.saved_dry_vocal"), kind: .success)
            } else {
                setInfo(L10n.fmt("ios.record.saved_split_track", Self.formatSignedMs(summary.alignmentOffsetMs)), kind: .success)
            }
        } catch let error as SingeeCore.BridgeError {
            feedback.presentFatal(
                SingeeFatalAlert(
                    id: FeedbackIssueID.recordingSaveFailed,
                    title: L10n.fmt("feedback.fatal.save_recording_detail", Self.describeBridgeError(error)),
                    message: L10n.tr("feedback.fatal.recording_save_failed_detail")
                )
            )
        } catch {
            feedback.presentFatal(
                SingeeFatalAlert(
                    id: FeedbackIssueID.recordingSaveFailed,
                    title: L10n.tr("ios.error.save_recording_failed"),
                    message: L10n.tr("feedback.fatal.recording_save_failed_detail")
                )
            )
        }
    }

    private func startTelemetryLoop() {
        telemetryTask?.cancel()
        healthPollCounter = 0
        telemetryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, let self else { break }

                let snapshot = self.engine.telemetry()
                self.telemetry = snapshot
                if self.isSystemBroadcastActive != snapshot.isSystemBroadcastActive {
                    self.isSystemBroadcastActive = snapshot.isSystemBroadcastActive
                }

                self.healthPollCounter += 1
                if self.healthPollCounter >= 20 {
                    self.healthPollCounter = 0
                    self.refreshHealth()
                }

                if !snapshot.isMonitoring && !snapshot.isRecording && !snapshot.isSystemBroadcastActive {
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

    // MARK: - Projects, Mix Preview & Export

    func reloadProjects(selecting preferredID: String? = nil) {
        guard ensureStorageDirectoriesExist() else {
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
                mixPlayer.unload()
                playbackTime = 0
                playbackDuration = 0
            }
            refreshStorageUsage()
        } catch let error as SingeeCore.BridgeError {
            setError(L10n.fmt("feedback.issue.load_projects_detail", Self.describeBridgeError(error)))
        } catch {
            setError(L10n.tr("ios.error.load_projects_failed"))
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
        trimSaveDebounceTask?.cancel()
        trimSaveDebounceTask = nil
        polishDebounceTask?.cancel()
        polishDebounceTask = nil
        isComparingDryVocal = false
        showNoteTuningSheet = false
        noteEditUndoStack.removeAll()
        noteEditRedoStack.removeAll()
        selectedProjectID = id
        lastExportNotice = nil
        lastExportSummary = nil
        lastExportedFileURL = nil
        lastExportedVinylURL = nil
        mixVocalMuted = false
        mixBgmMuted = false
        soloTrack = .none
        stopPlayback()

        guard let project = selectedProject else {
            mixPlayer.unload()
            isPlayerReady = false
            mixOriginalVocalMix = 1.0
            mixUseCleanVocal = false
            mixTrimStartSec = 0
            mixTrimEndSec = nil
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
        mixTrimStartSec = max(0, project.trimStartMs / 1_000.0)
        mixTrimEndSec = project.trimEndMs.map { max(0, $0 / 1_000.0) }
        polishConfig = project.polishConfig
        let fallbackDuration = Double(max(project.vocalDurationMs, project.bgmDurationMs)) / 1_000.0
        playbackDuration = fallbackDuration
        playbackTime = min(mixTrimStartSec, fallbackDuration)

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
            isPlayerReady = true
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
            mixPlayer.unload()
            isPlayerReady = false
            isPlaying = false
            playbackTime = 0
            playbackDuration = 0
            setError(L10n.tr("ios.error.load_preview_tracks_failed"))
            return false
        }
    }

    func updateMixVocalGainDb(_ db: Double) {
        let clamped = Self.clamp(db.isFinite ? db : 0, min: Self.minCoreGainDb, max: Self.maxCoreGainDb)
        let rounded = (clamped * 2).rounded() / 2
        mixVocalGainDb = rounded == 0 ? 0 : rounded
        applyMixGainsToPlayer()
        scheduleAutoSaveMix()
    }

    func updateMixBgmGainDb(_ db: Double) {
        let clamped = Self.clamp(db.isFinite ? db : 0, min: Self.minCoreGainDb, max: Self.maxCoreGainDb)
        let rounded = (clamped * 2).rounded() / 2
        mixBgmGainDb = rounded == 0 ? 0 : rounded
        applyMixGainsToPlayer()
        scheduleAutoSaveMix()
    }

    func updateMixAlignmentOffsetMs(_ ms: Double, immediate: Bool = false) {
        let rounded = ms.isFinite ? ms.rounded() : 0
        let clamped = Self.clamp(
            rounded,
            min: Self.minCoreAlignmentOffsetMs,
            max: Self.maxCoreAlignmentOffsetMs
        )
        let normalized = clamped == 0 ? 0 : clamped
        mixAlignmentOffsetMs = normalized
        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil

        if immediate {
            mixPlayer.setAlignmentOffsetMs(normalized)
            if mixPlayer.duration > 0 {
                playbackDuration = mixPlayer.duration
            }
            scheduleAutoSaveMix()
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
        scheduleAutoSaveMix()
    }

    private func scheduleAlignmentPolishRefreshIfNeeded() {
        alignmentPolishRefreshTask?.cancel()
        alignmentPolishRefreshTask = nil
        guard let project = selectedProject,
              project.hasBgm,
              polishConfig.enabled
        else { return }
        let projectID = project.projectId
        alignmentPolishRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.alignmentPolishRefreshTask = nil
            guard self.selectedProjectID == projectID, self.polishConfig.enabled else { return }
            self.flushPendingMixSaveIfNeeded()
            self.renderVocalPolishForSelectedProject()
        }
    }

    /// Estimates vocal-to-BGM alignment offset across `[-600 ms, +600 ms]` using F0 melody
    /// cross-correlation when available, falling back to 10 ms onset-flux envelope correlation.
    func autoAlignSelectedProject() async {
        guard let project = selectedProject,
              project.hasBgm,
              !isAutoAligning,
              !isExporting
        else { return }

        isAutoAligning = true
        defer { isAutoAligning = false }

        let projectID = project.projectId
        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        let useClean = mixUseCleanVocal
        let hasClean = project.hasCleanVocal

        let estimatedMs = await Task.detached(priority: .userInitiated) {
            Self.estimateBestAlignmentOffsetMs(
                bundleURL: bundleURL,
                useCleanVocal: useClean,
                hasCleanVocal: hasClean
            )
        }.value

        guard selectedProjectID == projectID else { return }
        guard let estimatedMs, estimatedMs.isFinite else {
            setError(L10n.tr("ios.error.auto_align_insufficient_signal"))
            return
        }

        updateMixAlignmentOffsetMs(estimatedMs, immediate: true)
        alignmentPolishRefreshTask?.cancel()
        alignmentPolishRefreshTask = nil
        saveSelectedProjectMix(silent: true)
        if polishConfig.enabled {
            renderVocalPolishForSelectedProject()
        }
        setInfo(L10n.fmt("ios.mix.auto_aligned", Self.formatSignedMs(mixAlignmentOffsetMs)))
    }

    nonisolated private static func estimateBestAlignmentOffsetMs(
        bundleURL: URL,
        useCleanVocal: Bool,
        hasCleanVocal: Bool
    ) -> Double? {
        // 1. Prefer octave-invariant F0 contour correlation when pitch caches exist.
        if let f0LagMs = estimateAlignmentFromF0Caches(bundleURL: bundleURL) {
            return f0LagMs
        }
        // 2. Fall back to 10 ms log-energy onset-flux correlation on raw/clean WAV tracks.
        let vocalURL = (useCleanVocal && hasCleanVocal)
            ? bundleURL.appendingPathComponent("render_cache/vocal_clean.wav")
            : bundleURL.appendingPathComponent("vocal_raw.wav")
        let bgmURL = bundleURL.appendingPathComponent("bgm_raw.wav")
        return estimateAlignmentFromOnsetFlux(vocalURL: vocalURL, bgmURL: bgmURL)
    }

    nonisolated private static func estimateAlignmentFromF0Caches(bundleURL: URL) -> Double? {
        struct F0CachePayload: Decodable {
            let frames: [[Double]]
        }
        let cacheDir = bundleURL.appendingPathComponent("render_cache", isDirectory: true)
        let vocalURL = cacheDir.appendingPathComponent("pitch_f0_cache.json")
        let refURL = cacheDir.appendingPathComponent("pitch_ref_f0_cache.json")
        guard let vData = try? Data(contentsOf: vocalURL),
              let rData = try? Data(contentsOf: refURL),
              let vCache = try? JSONDecoder().decode(F0CachePayload.self, from: vData),
              let rCache = try? JSONDecoder().decode(F0CachePayload.self, from: rData),
              !vCache.frames.isEmpty,
              !rCache.frames.isEmpty
        else {
            return nil
        }

        func toMidi(_ frames: [[Double]]) -> [Double?] {
            frames.map { pair in
                let hz = pair.first ?? 0.0
                let conf = pair.count > 1 ? pair[1] : 1.0
                guard hz > 55.0, conf > 0.35 else { return nil }
                return 12.0 * log2(hz / 440.0) + 69.0
            }
        }

        let vocalMidi = toMidi(vCache.frames)
        let refMidi = toMidi(rCache.frames)
        var bestLag: Int?
        var bestErr = Double.infinity

        for lag in -60...60 {
            var sumErr = 0.0
            var overlap = 0
            for t in 0..<refMidi.count {
                let vt = t + lag
                guard vt >= 0, vt < vocalMidi.count,
                      let r = refMidi[t], let v = vocalMidi[vt]
                else { continue }
                var diff = (v - r).truncatingRemainder(dividingBy: 12.0)
                if diff < 0 { diff += 12.0 }
                if diff > 6.0 { diff -= 12.0 }
                sumErr += abs(diff)
                overlap += 1
            }
            guard overlap >= 40 else { continue }
            let meanErr = sumErr / Double(overlap)
            if meanErr < bestErr {
                bestErr = meanErr
                bestLag = lag
            }
        }

        guard let lag = bestLag, bestErr < 3.2 else { return nil }
        return -Double(lag) * 10.0
    }

    nonisolated private static func estimateAlignmentFromOnsetFlux(
        vocalURL: URL,
        bgmURL: URL
    ) -> Double? {
        guard let vFlux = extractOnsetFlux10ms(url: vocalURL),
              let bFlux = extractOnsetFlux10ms(url: bgmURL),
              vFlux.count >= 80,
              bFlux.count >= 80
        else {
            return nil
        }

        var bestLag: Int?
        var bestScore = 0.0
        for lag in -60...60 {
            var dot = 0.0
            var normV = 0.0
            var normB = 0.0
            var count = 0
            for t in 0..<bFlux.count {
                let vt = t + lag
                guard vt >= 0, vt < vFlux.count else { continue }
                let bv = bFlux[t]
                let vv = vFlux[vt]
                dot += bv * vv
                normB += bv * bv
                normV += vv * vv
                count += 1
            }
            guard count >= 60, normB > 1e-9, normV > 1e-9 else { continue }
            let score = dot / sqrt(normB * normV)
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }

        guard let lag = bestLag, bestScore > 0.08 else { return nil }
        return -Double(lag) * 10.0
    }

    nonisolated private static func extractOnsetFlux10ms(url: URL) -> [Double]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let sr = file.processingFormat.sampleRate
        guard sr > 0, file.length > 0 else { return nil }
        let hopFrames = max(1, Int((sr * 0.01).rounded()))
        let maxFrames = min(Int(file.length), Int((sr * 90.0).rounded()))
        let chunkCapacity: AVAudioFrameCount = 16_384
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: chunkCapacity
        ) else {
            return nil
        }

        var logEnergies: [Double] = []
        logEnergies.reserveCapacity(maxFrames / hopFrames + 1)
        var accEnergy = 0.0
        var accCount = 0
        var framesReadTotal = 0

        while framesReadTotal < maxFrames {
            let remaining = maxFrames - framesReadTotal
            let toRead = AVAudioFrameCount(min(Int(chunkCapacity), remaining))
            do {
                try file.read(into: buffer, frameCount: toRead)
            } catch {
                break
            }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            let channels = Int(buffer.format.channelCount)
            guard let floatData = buffer.floatChannelData, channels > 0 else { break }

            for i in 0..<n {
                var mono = 0.0
                for ch in 0..<channels {
                    let s = Double(floatData[ch][i])
                    if s.isFinite { mono += s }
                }
                mono /= Double(channels)
                accEnergy += mono * mono
                accCount += 1
                if accCount >= hopFrames {
                    logEnergies.append(log(1e-6 + accEnergy / Double(accCount)))
                    accEnergy = 0.0
                    accCount = 0
                }
            }
            framesReadTotal += n
        }

        guard logEnergies.count >= 2 else { return nil }
        var flux: [Double] = [0.0]
        flux.reserveCapacity(logEnergies.count)
        for i in 1..<logEnergies.count {
            flux.append(max(0.0, logEnergies[i] - logEnergies[i - 1]))
        }
        return flux
    }

    func toggleVocalMute() {
        mixVocalMuted.toggle()
        applyMixGainsToPlayer()
    }

    func toggleBgmMute() {
        mixBgmMuted.toggle()
        applyMixGainsToPlayer()
    }

    func toggleSolo(_ track: IOSSoloTrack) {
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
            scheduleAutoSaveMix()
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
        let hadPendingMix = mixSaveDebounceTask != nil
        mixSaveDebounceTask?.cancel()
        mixSaveDebounceTask = nil
        let hadPendingTrim = trimSaveDebounceTask != nil
        trimSaveDebounceTask?.cancel()
        trimSaveDebounceTask = nil
        let hadPendingPolish = polishDebounceTask != nil
        polishDebounceTask?.cancel()
        polishDebounceTask = nil
        guard let pid = selectedProjectID, !isProcessing(projectID: pid) else { return }
        if hadPendingMix || hasUnsavedMixChanges {
            saveSelectedProjectMix(silent: true)
        }
        if hadPendingTrim {
            persistSelectedProjectTrim()
        }
        if hadPendingPolish, let project = selectedProject {
            if let updated = try? SingeeCore.saveProjectVocalPolishState(
                bundlePath: project.bundlePath,
                config: polishConfig
            ), let index = projects.firstIndex(where: { $0.projectId == updated.projectId }) {
                projects[index] = updated
            }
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
        alignmentPolishRefreshTask?.cancel()
        alignmentPolishRefreshTask = nil
        mixSaveDebounceTask?.cancel()
        mixSaveDebounceTask = nil
        let vocalGainDb = Self.clamp(mixVocalGainDb, min: Self.minCoreGainDb, max: Self.maxCoreGainDb)
        let bgmGainDb = Self.clamp(mixBgmGainDb, min: Self.minCoreGainDb, max: Self.maxCoreGainDb)
        let alignmentOffsetMs = Self.clamp(
            mixAlignmentOffsetMs,
            min: Self.minCoreAlignmentOffsetMs,
            max: Self.maxCoreAlignmentOffsetMs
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
                setInfo(L10n.tr("ios.mix.saved"))
            }
        } catch let error as SingeeCore.BridgeError {
            setError(L10n.fmt("feedback.issue.save_mix_detail", Self.describeBridgeError(error)))
        } catch {
            setError(L10n.tr("feedback.issue.save_mix_failed"))
        }
    }

    var effectiveTrimEndSec: Double {
        let dur = max(playbackDuration, 0)
        guard let end = mixTrimEndSec, end.isFinite, end > 0 else { return dur }
        return min(max(end, min(mixTrimStartSec + 0.2, dur)), dur)
    }

    var hasActiveTrim: Bool {
        let dur = max(playbackDuration, 0)
        guard dur > 0.25 else { return false }
        return mixTrimStartSec > 0.05 || effectiveTrimEndSec < dur - 0.05
    }

    func updateTrimRange(startSec: Double, endSec: Double?, commit: Bool) {
        guard let project = selectedProject else { return }
        let dur = max(playbackDuration, Double(max(project.vocalDurationMs, project.bgmDurationMs)) / 1_000.0)
        guard dur > 0.2 else { return }
        let minSpan = min(0.25, dur)
        let clampedStart = Self.clamp(startSec.isFinite ? startSec : 0, min: 0, max: max(0, dur - minSpan))
        let clampedEnd: Double? = endSec.map { raw in
            let safe = raw.isFinite ? raw : dur
            return Self.clamp(safe, min: min(dur, clampedStart + minSpan), max: dur)
        }
        let normalizedStart = clampedStart <= 0.01 ? 0.0 : clampedStart
        let normalizedEnd: Double? = if let e = clampedEnd, e < dur - 0.01 { e } else { nil }
        mixTrimStartSec = normalizedStart
        mixTrimEndSec = normalizedEnd

        let effectiveEnd = normalizedEnd ?? dur
        if playbackTime < normalizedStart || playbackTime > effectiveEnd {
            seekPlayback(to: normalizedStart)
        }

        trimSaveDebounceTask?.cancel()
        if commit {
            persistSelectedProjectTrim()
        } else {
            trimSaveDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                self.trimSaveDebounceTask = nil
                self.persistSelectedProjectTrim()
            }
        }
    }

    func resetTrimRange() {
        updateTrimRange(startSec: 0, endSec: nil, commit: true)
    }

    func previewTrimRange() {
        seekPlayback(to: mixTrimStartSec)
        if !isPlaying {
            togglePlayback()
        }
    }

    private func persistSelectedProjectTrim() {
        guard let project = selectedProject else { return }
        let startMs = max(0, (mixTrimStartSec * 1_000.0).rounded())
        let endMs = mixTrimEndSec.map { max(startMs + 200.0, ($0 * 1_000.0).rounded()) }
        do {
            let updated = try SingeeCore.saveProjectTrim(
                bundlePath: project.bundlePath,
                trimStartMs: startMs,
                trimEndMs: endMs
            )
            if let idx = projects.firstIndex(where: { $0.projectId == updated.projectId }) {
                projects[idx] = updated
            }
            mixTrimStartSec = max(0, updated.trimStartMs / 1_000.0)
            mixTrimEndSec = updated.trimEndMs.map { max(0, $0 / 1_000.0) }
        } catch {
            // Non-fatal while user adjusts trim handles.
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
            setError(L10n.tr("ios.error.playback_locked_recording"))
            return
        }
        if isMonitoring {
            engine.stopMonitoring()
            stopTelemetryLoop()
            telemetry = engine.telemetry()
        }

        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil
        if !isPlayerReady || mixPlayer.duration <= 0 {
            guard loadSelectedProjectIntoPlayer() else { return }
        }
        applyMixGainsToPlayer()
        mixPlayer.setAlignmentOffsetMs(mixAlignmentOffsetMs)
        let trimStart = mixTrimStartSec
        let trimEnd = effectiveTrimEndSec
        if hasActiveTrim && (playbackTime < trimStart - 0.02 || playbackTime >= trimEnd - 0.05) {
            mixPlayer.seek(to: trimStart)
            playbackTime = trimStart
            lastSeekAt = ContinuousClock.now
        }
        mixPlayer.play()
        isPlaying = mixPlayer.isPlaying
        playbackDuration = max(mixPlayer.duration, playbackDuration)
        if isPlaying {
            startPlaybackLoop()
        }
    }

    func seekPlayback(to seconds: Double) {
        guard selectedProject != nil, isPlayerReady, mixPlayer.duration > 0 else { return }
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
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, let self else { break }

                let withinSeekGrace: Bool = if let lastSeekAt = self.lastSeekAt {
                    (ContinuousClock.now - lastSeekAt) < .milliseconds(120)
                } else {
                    false
                }
                let nextPlaying = self.mixPlayer.isPlaying
                if self.isPlaying != nextPlaying {
                    self.isPlaying = nextPlaying
                }
                if !withinSeekGrace {
                    self.playbackTime = self.mixPlayer.currentTime
                    if self.hasActiveTrim && self.playbackTime >= self.effectiveTrimEndSec - 0.02 {
                        self.mixPlayer.pause()
                        self.isPlaying = false
                        self.mixPlayer.seek(to: self.mixTrimStartSec)
                        self.playbackTime = self.mixTrimStartSec
                        break
                    }
                }
                let nextDur = self.mixPlayer.duration
                if nextDur > 0, abs(self.playbackDuration - nextDur) > 1e-4 {
                    self.playbackDuration = nextDur
                }
                if !self.isPlaying {
                    if self.playbackTime >= max(self.playbackDuration - 0.1, 0) {
                        self.playbackTime = self.hasActiveTrim ? self.mixTrimStartSec : 0
                    }
                    break
                }
            }
            self?.playbackTask = nil
        }
    }

    func exportSelectedProject(format: IOSExportFormat) async {
        guard let project = selectedProject,
              !isProcessing(projectID: project.projectId),
              !isExporting
        else { return }

        flushPendingMixSaveIfNeeded()

        guard ensureStorageDirectoriesExist() else {
            setError(L10n.tr("ios.error.create_exports_dir_failed"))
            return
        }

        let fileStem = Self.safeExportFileStem(Self.projectTitle(project), fallback: project.projectId)
        let destinationURL = exportsDirectoryURL.appendingPathComponent("\(fileStem).\(format.fileExtension)")

        exportingProjectID = project.projectId
        lastExportNotice = nil
        lastExportSummary = nil
        lastExportedFileURL = nil
        defer {
            if exportingProjectID == project.projectId {
                exportingProjectID = nil
            }
        }

        let bundlePath = project.bundlePath
        let vocalGainDb = mixVocalMuted
            ? Self.minCoreGainDb
            : Self.clamp(mixVocalGainDb, min: Self.minCoreGainDb, max: Self.maxCoreGainDb)
        let bgmGainDb = Self.clamp(mixBgmGainDb, min: Self.minCoreGainDb, max: Self.maxCoreGainDb)
        let alignmentOffsetMs = Self.clamp(
            mixAlignmentOffsetMs,
            min: Self.minCoreAlignmentOffsetMs,
            max: Self.maxCoreAlignmentOffsetMs
        )
        let includeBgm = project.hasBgm && !mixBgmMuted
        let originalVocalMix = Self.normalizeUnit(mixOriginalVocalMix, defaultValue: 1.0)
        let useCleanVocal = mixUseCleanVocal
        let usePolishedVocal = polishConfig.enabled && project.hasPolishedVocal
        let trimStartMs = max(0, (mixTrimStartSec * 1_000.0).rounded())
        let trimEndMs = mixTrimEndSec.map { max(trimStartMs + 200.0, ($0 * 1_000.0).rounded()) }

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let request = SingeeCore.ExportRequest(
                    vocalGainDb: vocalGainDb,
                    bgmGainDb: bgmGainDb,
                    alignmentOffsetMs: alignmentOffsetMs,
                    includeBgm: includeBgm,
                    originalVocalMix: originalVocalMix,
                    useCleanVocal: useCleanVocal,
                    usePolishedVocal: usePolishedVocal,
                    trimStartMs: trimStartMs,
                    trimEndMs: trimEndMs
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
                        .appendingPathComponent("singee-ios-export-\(UUID().uuidString).wav")
                    defer { try? fileManager.removeItem(at: tempWavURL) }
                    let exportResult = try SingeeCore.exportMixWav(
                        bundlePath: bundlePath,
                        outputWavPath: tempWavURL.path(percentEncoded: false),
                        request: request
                    )
                    try IOSAudioExporter.transcodeWavToM4A(
                        wavURL: tempWavURL,
                        outputURL: destinationURL,
                        bitRate: 256_000
                    )
                    return exportResult
                }
            }.value

            lastExportSummary = (
                format: format,
                durationMs: result.durationMs,
                peakLinear: result.peakLinear,
                truePeakLinear: result.truePeakLinear
            )
            lastExportNotice = Self.formatExportCompletedNotice(
                format: format,
                durationMs: result.durationMs,
                peakLinear: result.peakLinear,
                truePeakLinear: result.truePeakLinear
            )
            lastExportedFileURL = destinationURL
            feedback.resolve(issueID: FeedbackIssueID.exportFailed)
            setInfo(L10n.tr("ios.export.completed_banner"), kind: .success)
        } catch let error as SingeeCore.BridgeError {
            let token = registerRetryHandler { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.exportSelectedProject(format: format)
                }
            }
            feedback.raise(
                SingeeIssue(
                    id: FeedbackIssueID.exportFailed,
                    severity: .error,
                    title: L10n.fmt("feedback.issue.export_failed_detail", Self.describeBridgeError(error)),
                    recovery: .retry(token: token)
                )
            )
        } catch {
            let token = registerRetryHandler { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.exportSelectedProject(format: format)
                }
            }
            feedback.raise(
                SingeeIssue(
                    id: FeedbackIssueID.exportFailed,
                    severity: .error,
                    title: L10n.tr("ios.error.export_failed"),
                    recovery: .retry(token: token)
                )
            )
        }
    }

    func cancelVinylVideoExport() {
        vinylExportTask?.cancel()
        vinylExportTask = nil
    }

    @discardableResult
    func exportVinylVideoForSelectedProject(coverImageData: Data?) async -> URL? {
        guard let project = selectedProject,
              !isProcessing(projectID: project.projectId),
              !isExporting,
              !isExportingVinylVideo
        else { return nil }

        flushPendingMixSaveIfNeeded()
        trimSaveDebounceTask?.cancel()
        trimSaveDebounceTask = nil
        persistSelectedProjectTrim()

        guard ensureStorageDirectoriesExist() else {
            setError(L10n.tr("ios.error.create_exports_dir_failed"))
            return nil
        }

        let displayTitle = SingeeProjectTitleFormatter.displayTitle(Self.projectTitle(project))
        let fileStem = Self.safeExportFileStem(Self.projectTitle(project), fallback: project.projectId)
        let destinationURL = exportsDirectoryURL.appendingPathComponent("\(fileStem)-vinyl.mp4")

        isExportingVinylVideo = true
        vinylExportingProjectID = project.projectId
        vinylExportProgress = 0.01
        lastExportedVinylURL = nil
        defer {
            isExportingVinylVideo = false
            vinylExportingProjectID = nil
            vinylExportTask = nil
        }

        let bundlePath = project.bundlePath
        let vocalGainDb = mixVocalMuted
            ? Self.minCoreGainDb
            : Self.clamp(mixVocalGainDb, min: Self.minCoreGainDb, max: Self.maxCoreGainDb)
        let bgmGainDb = Self.clamp(mixBgmGainDb, min: Self.minCoreGainDb, max: Self.maxCoreGainDb)
        let alignmentOffsetMs = Self.clamp(
            mixAlignmentOffsetMs,
            min: Self.minCoreAlignmentOffsetMs,
            max: Self.maxCoreAlignmentOffsetMs
        )
        let includeBgm = project.hasBgm && !mixBgmMuted
        let originalVocalMix = Self.normalizeUnit(mixOriginalVocalMix, defaultValue: 1.0)
        let useCleanVocal = mixUseCleanVocal
        let usePolishedVocal = polishConfig.enabled && project.hasPolishedVocal
        let trimStartMs = max(0, (mixTrimStartSec * 1_000.0).rounded())
        let trimEndMs = mixTrimEndSec.map { max(trimStartMs + 200.0, ($0 * 1_000.0).rounded()) }

        let reportProgress: @Sendable (Double) -> Void = { [weak self] p in
            Task { @MainActor [weak self] in
                guard let self, self.isExportingVinylVideo else { return }
                self.vinylExportProgress = p
            }
        }
        let renderTask = Task.detached(priority: .userInitiated) { () throws -> URL in
            let fm = FileManager()
            let tempWav = fm.temporaryDirectory.appendingPathComponent("singee-ios-vinyl-\(UUID().uuidString).wav")
            defer { try? fm.removeItem(at: tempWav) }

            let request = SingeeCore.ExportRequest(
                vocalGainDb: vocalGainDb,
                bgmGainDb: bgmGainDb,
                alignmentOffsetMs: alignmentOffsetMs,
                includeBgm: includeBgm,
                originalVocalMix: originalVocalMix,
                useCleanVocal: useCleanVocal,
                usePolishedVocal: usePolishedVocal,
                trimStartMs: trimStartMs,
                trimEndMs: trimEndMs
            )
            _ = try SingeeCore.exportMixWav(
                bundlePath: bundlePath,
                outputWavPath: tempWav.path(percentEncoded: false),
                request: request
            )
            try Task.checkCancellation()

            try await AppleVinylVideoExporter.exportVinylVideo(
                audioWavURL: tempWav,
                coverImageData: coverImageData,
                outputMP4URL: destinationURL,
                options: .init(width: 1080, height: 1080, fps: 30, title: displayTitle),
                onProgress: reportProgress
            )
            try Task.checkCancellation()
            return destinationURL
        }
        vinylExportTask = Task {
            await withTaskCancellationHandler {
                _ = try? await renderTask.value
            } onCancel: {
                renderTask.cancel()
            }
        }

        do {
            let url = try await withTaskCancellationHandler {
                try await renderTask.value
            } onCancel: {
                renderTask.cancel()
            }
            guard !Task.isCancelled, !renderTask.isCancelled else {
                try? FileManager.default.removeItem(at: destinationURL)
                return nil
            }
            lastExportedVinylURL = url
            vinylExportProgress = 1.0
            feedback.resolve(issueID: FeedbackIssueID.generalError)
            setInfo(L10n.tr("shared.vinyl.export_done"))
            return url
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: destinationURL)
            return nil
        } catch AppleVinylVideoExporter.ExportError.cancelled {
            try? FileManager.default.removeItem(at: destinationURL)
            return nil
        } catch {
            setError(L10n.tr("shared.vinyl.export_failed"))
            return nil
        }
    }

    func deleteProject(id: String) {
        guard !isProcessing(projectID: id) else {
            setError(L10n.tr("ios.error.delete_while_processing"))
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
            trimSaveDebounceTask?.cancel()
            trimSaveDebounceTask = nil
            vinylExportTask?.cancel()
            vinylExportTask = nil
            stopPlayback()
            mixPlayer.unload()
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
            lastExportSummary = nil
            lastExportedFileURL = nil
        } else {
            nextPreferredID = selectedProjectID
        }

        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        do {
            do {
                try FileManager.default.trashItem(at: bundleURL, resultingItemURL: nil)
            } catch {
                try FileManager.default.removeItem(at: bundleURL)
            }
            lastEchoResults.removeValue(forKey: id)
            lastPolishResults.removeValue(forKey: id)
            musicAnalysisCache.removeValue(forKey: id)
            musicAnalysisSourceTag.removeValue(forKey: id)
            pendingAutoEchoProjectIDs.remove(id)
            pendingAutoPolishProjectIDs.remove(id)
            projectEditorPath.removeAll { $0 == id }
            if wasSelected {
                reloadProjects(selecting: nextPreferredID)
            } else {
                projects.removeAll { $0.projectId == id }
            }
            setInfo(L10n.tr("ios.projects.deleted"))
        } catch {
            if wasSelected {
                reloadProjects(selecting: id)
            }
            setError(L10n.tr("ios.error.delete_failed"))
        }
    }

    @discardableResult
    func renameProject(id: String, newName: String) -> Bool {
        guard let project = projects.first(where: { $0.projectId == id }) else { return false }
        guard exportingProjectID != id else {
            setError(L10n.tr("ios.error.rename_while_exporting"))
            return false
        }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            setError(L10n.tr("feedback.issue.rename_empty"))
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
            setInfo(L10n.tr("feedback.toast.project_renamed"))
            return true
        } catch let error as SingeeCore.BridgeError {
            setError(L10n.fmt("feedback.issue.rename_failed_detail", Self.describeBridgeError(error)))
            return false
        } catch {
            setError(L10n.tr("ios.error.rename_failed"))
            return false
        }
    }

    // MARK: - Model Pack Management

    func refreshModelPackState() {
        stemPackState = modelPackManager.status(for: stemPackEntry.id)
        stemPackMetadata = modelPackManager.metadata(for: stemPackEntry.id)
        denoisePackState = modelPackManager.status(for: denoisePackEntry.id)
        denoisePackMetadata = modelPackManager.metadata(for: denoisePackEntry.id)
        fcpePackState = modelPackManager.status(for: fcpePackEntry.id)
        fcpePackMetadata = modelPackManager.metadata(for: fcpePackEntry.id)
        voxtunePackState = modelPackManager.status(for: voxtunePackEntry.id)
        voxtunePackMetadata = modelPackManager.metadata(for: voxtunePackEntry.id)
        voxglueGeneralPackState = modelPackManager.status(for: voxglueGeneralPackEntry.id)
        voxglueGeneralPackMetadata = modelPackManager.metadata(for: voxglueGeneralPackEntry.id)
        voxglueDfnet3PackState = modelPackManager.status(for: voxglueDfnet3PackEntry.id)
        voxglueDfnet3PackMetadata = modelPackManager.metadata(for: voxglueDfnet3PackEntry.id)
        refreshStorageUsage()
    }

    func openModelPackSheet(pendingAction: IOSPendingAIAction? = nil) {
        feedback.resolve(issueID: FeedbackIssueID.modelPackMissing)
        refreshModelPackState()
        self.pendingAIAction = pendingAction
        modelPackErrorMessage = nil
        showModelPackSheet = true
    }

    func dismissModelPackSheet() {
        pendingAIAction = nil
        modelPackErrorMessage = nil
        showModelPackSheet = false
    }

    func acceptLicense(packID: String) {
        acceptModelPackLicenses(ids: [packID])
    }

    func acceptVoxGlueBundleLicense() {
        acceptModelPackLicenses(ids: voxGluePackIDs)
    }

    func acceptAllPendingModelPackLicenses() {
        acceptModelPackLicenses(ids: pendingLicensePackEntries.map(\.id))
    }

    func acceptModelPackLicenses(ids: [String]) {
        modelPackErrorMessage = nil
        let pendingIDs = ids.filter { state(for: $0) == .installedPendingLicense }
        guard !pendingIDs.isEmpty else { return }
        do {
            for id in pendingIDs {
                _ = try modelPackManager.acceptLicense(for: id)
            }
            refreshModelPackState()
            let action = pendingAIAction
            pendingAIAction = nil
            if action != nil {
                showModelPackSheet = false
            }
            switch action {
            case .separateSelectedProject:
                separateSelectedProjectBgm()
            case .separateLoadedFile:
                requestSeparateLoadedFile()
            case .extractCleanVocalSelectedProject:
                extractCleanVocalForSelectedProject()
            case .processAllSelectedProject:
                processAllAIForSelectedProject()
            case nil:
                let label: String
                if pendingIDs.count == 1, let single = pendingIDs.first {
                    label = entry(for: single).displayName
                } else if Set(pendingIDs).isSubset(of: Set(voxGluePackIDs)) {
                    label = L10n.tr("shared.models.voxglue_bundle.name")
                } else {
                    label = L10n.tr("settings.section.offline_ai")
                }
                setInfo(L10n.fmt("feedback.toast.model_license_accepted", label))
            }
        } catch {
            modelPackErrorMessage = Self.describeModelPackError(error)
        }
    }

    private func setModelPackState(_ newState: ModelPackInstallState, for packID: String) {
        switch packID {
        case denoisePackEntry.id:
            denoisePackState = newState
        case fcpePackEntry.id:
            fcpePackState = newState
        case voxtunePackEntry.id:
            voxtunePackState = newState
        case voxglueGeneralPackEntry.id:
            voxglueGeneralPackState = newState
        case voxglueDfnet3PackEntry.id:
            voxglueDfnet3PackState = newState
        default:
            stemPackState = newState
        }
    }

    func downloadModelPack(packID: String) {
        downloadModelPacks(ids: [packID])
    }

    func downloadVoxGlueBundle() {
        downloadModelPacks(ids: voxGluePackIDs)
    }

    func downloadAllMissingModelPacks() {
        downloadModelPacks(ids: ModelPackCatalog.all.map(\.id))
    }

    func downloadModelPacks(ids: [String]) {
        guard !isImportingModelPack else { return }
        let targets = ids.compactMap { id -> ModelPackCatalogEntry? in
            let candidate = entry(for: id)
            guard !state(for: candidate.id).isInstalled else { return nil }
            return candidate
        }
        guard !targets.isEmpty else { return }
        let downloadable = targets.filter { $0.downloadURL != nil }
        guard !downloadable.isEmpty else {
            modelPackErrorMessage = Self.describeModelPackError(ModelPackError.downloadUnavailable)
            return
        }

        isImportingModelPack = true
        modelPackErrorMessage = nil
        if let first = downloadable.first {
            importingPackID = first.id
            setModelPackState(.downloading(progress: 0.02), for: first.id)
        }

        let manager = modelPackManager
        modelDownloadTask?.cancel()
        modelDownloadTask = Task { @MainActor [weak self] in
            defer {
                self?.isImportingModelPack = false
                self?.importingPackID = nil
                self?.modelDownloadTask = nil
            }
            do {
                for targetEntry in downloadable {
                    try Task.checkCancellation()
                    let packID = targetEntry.id
                    self?.importingPackID = packID
                    self?.setModelPackState(.downloading(progress: 0.02), for: packID)
                    _ = try await manager.downloadModelPack(
                        for: targetEntry,
                        acceptLicense: false
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.isImportingModelPack else { return }
                            self.setModelPackState(.downloading(progress: progress), for: packID)
                        }
                    }
                    self?.refreshModelPackState()
                }
                self?.setInfo(L10n.tr("ios.model_pack.imported_pending_license"))
            } catch is CancellationError {
                self?.refreshModelPackState()
            } catch {
                self?.refreshModelPackState()
                self?.modelPackErrorMessage = Self.describeModelPackError(error)
            }
        }
    }

    func cancelModelPackDownload() {
        modelDownloadTask?.cancel()
        modelDownloadTask = nil
        isImportingModelPack = false
        importingPackID = nil
        refreshModelPackState()
    }

    func importModelPack(packID: String, from url: URL) async {
        guard !isImportingModelPack else { return }
        isImportingModelPack = true
        importingPackID = packID
        modelPackErrorMessage = nil
        defer {
            isImportingModelPack = false
            importingPackID = nil
        }

        let manager = modelPackManager
        let targetEntry = entry(for: packID)
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            _ = try await manager.importLocalModel(
                from: url,
                configURL: nil,
                for: targetEntry,
                expectedSHA256: nil,
                acceptLicense: false
            )
            refreshModelPackState()
            setInfo(L10n.tr("ios.model_pack.imported_pending_license"))
        } catch {
            refreshModelPackState()
            modelPackErrorMessage = Self.describeModelPackError(error)
        }
    }

    func removeModelPack(packID: String) {
        removeModelPacks(ids: [packID])
    }

    func removeVoxGlueBundle() {
        removeModelPacks(ids: voxGluePackIDs)
    }

    func removeModelPacks(ids: [String]) {
        guard !isBusyProcessingAudio && !isImportingModelPack else {
            modelPackErrorMessage = L10n.tr("ios.model_pack.remove_busy")
            return
        }
        modelPackErrorMessage = nil
        var removedCount = 0
        var invalidatedVoxTune = false
        var invalidatedVoxGlue = false
        do {
            for packID in ids {
                let targetEntry = entry(for: packID)
                let targetState = state(for: packID)
                if targetState.isInstalled {
                    let packDir = modelPackManager.packDirectory(for: targetEntry.id)
                    let modelURL = packDir.appendingPathComponent("model.aimodel")
                    if targetEntry.id == denoisePackEntry.id {
                        CoreAIDeepFilterNet3Enhancer.purgeCompiledCache(for: modelURL)
                    } else if targetEntry.id == fcpePackEntry.id {
                        CoreAIFcpeEngine.purgeCompiledCache(for: modelURL)
                    } else if targetEntry.id == voxtunePackEntry.id {
                        CoreAIVoxTuneEngine.purgeCompiledCache(for: modelURL)
                        invalidatedVoxTune = true
                    } else if targetEntry.id == voxglueGeneralPackEntry.id || targetEntry.id == voxglueDfnet3PackEntry.id {
                        CoreAIVoxGlueEngine.purgeCompiledCache(for: modelURL)
                        invalidatedVoxGlue = true
                    } else {
                        CoreAIStemSeparator.purgeCompiledCache(for: modelURL)
                    }
                    try modelPackManager.removePack(id: targetEntry.id)
                    removedCount += 1
                } else if case .failed = targetState {
                    try? modelPackManager.removePack(id: targetEntry.id)
                    removedCount += 1
                }
            }
            if invalidatedVoxTune {
                let vt = voxtuneEngine
                Task { await vt.invalidateCache() }
            }
            if invalidatedVoxGlue {
                let vg = voxglueEngine
                Task { await vg.invalidateCache() }
            }
            refreshModelPackState()
            if removedCount > 0 {
                let label: String
                if ids.count == 1, let single = ids.first {
                    label = entry(for: single).displayName
                } else if Set(ids) == Set(voxGluePackIDs) {
                    label = L10n.tr("shared.models.voxglue_bundle.name")
                } else {
                    label = L10n.tr("settings.section.offline_ai")
                }
                setInfo(L10n.fmt("ios.model_pack.removed", label))
            }
        } catch {
            modelPackErrorMessage = Self.describeModelPackError(error)
        }
    }

    // MARK: - One-Tap & Individual AI Post-Processing

    func processAllAIForSelectedProject() {
        guard !isRecording else { return }
        guard let project = selectedProject else { return }
        guard exportingProjectID != project.projectId, vinylExportingProjectID != project.projectId else { return }

        if supportsCoreAI {
            if project.hasBgm && stemPackState == .installedPendingLicense {
                openModelPackSheet(pendingAction: .processAllSelectedProject)
                return
            }
            if denoisePackState == .installedPendingLicense
                || fcpePackState == .installedPendingLicense
                || voxtunePackState == .installedPendingLicense
                || voxglueGeneralPackState == .installedPendingLicense
                || voxglueDfnet3PackState == .installedPendingLicense
            {
                openModelPackSheet(pendingAction: .processAllSelectedProject)
                return
            }
        }

        pendingAutoPolishProjectIDs.insert(project.projectId)

        if project.hasBgm {
            let needsBgmFirst = supportsCoreAI
                && stemPackState.isReady
                && !isSeparatingStem
                && !project.hasBgmInstrumental
            if needsBgmFirst {
                pendingAutoEchoProjectIDs.insert(project.projectId)
                separateSelectedProjectBgm()
            } else if !isCancellingEcho {
                extractCleanVocal(for: project)
            } else {
                pendingAutoPolishProjectIDs.remove(project.projectId)
            }
        } else {
            if supportsCoreAI && denoisePackState.isReady && !isCancellingEcho {
                extractCleanVocal(for: project)
            } else {
                maybeRunPendingAutoPolish(for: project.projectId)
            }
        }
    }

    func cancelAllAIForSelectedProject() {
        guard let project = selectedProject else { return }
        let projectID = project.projectId
        pendingAutoEchoProjectIDs.remove(projectID)
        pendingAutoPolishProjectIDs.remove(projectID)
        if separatingProjectID == projectID {
            stemTask?.cancel()
        }
        if echoProjectID == projectID {
            echoTask?.cancel()
        }
        if polishingProjectID == projectID || activePolishJobID != nil {
            polishGenerationTracker.bump(bundlePath: project.bundlePath)
            polishTask?.cancel()
        }
    }

    func separateSelectedProjectBgm() {
        guard !isRecording else { return }
        guard supportsCoreAI else {
            setInfo(L10n.tr("ios.ai.coreai_device_only"))
            return
        }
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
        let gate = AppleProgressGate()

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
                    } else {
                        self.maybeRunPendingAutoPolish(for: projectID)
                    }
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
                    self.stemStatusText = L10n.tr("stage.ai.waiting_coreai")
                }
            }

            let worker = Task.detached(priority: .userInitiated) {
                let fileManager = FileManager()
                try fileManager.createDirectory(at: renderCacheURL, withIntermediateDirectories: true)
                let config = try configURL.map { try StemModelConfig.load(from: $0) } ?? .uvrMdxNetInstHQ3
                return try await inferenceGate.withLock(onWait: onWaitForGate) {
                    try await separator.separateInstrumental(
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
                if !hasUnsavedGainOrAlign {
                    do {
                        let saved = try SingeeCore.saveProjectMix(
                            bundlePath: bundlePath,
                            vocalGainDb: reloaded.vocalGainDb,
                            bgmGainDb: reloaded.bgmGainDb,
                            alignmentOffsetMs: reloaded.alignmentOffsetMs,
                            originalVocalMix: 0.0,
                            useCleanVocal: reloaded.useCleanVocal
                        )
                        if let index = self.projects.firstIndex(where: { $0.projectId == projectID }) {
                            self.projects[index] = saved
                        }
                    } catch let error as SingeeCore.BridgeError {
                        self.setError(L10n.fmt("feedback.issue.save_mix_detail", Self.describeBridgeError(error)))
                    } catch {
                        self.setError(L10n.tr("feedback.issue.save_mix_failed"))
                    }
                }
                if isSelected {
                    self.mixOriginalVocalMix = 0.0
                    self.loadSelectedProjectIntoPlayer(preservePosition: true)
                }
                self.musicAnalysisCache.removeValue(forKey: projectID)
                self.musicAnalysisSourceTag.removeValue(forKey: projectID)
                self.setInfo(
                    L10n.fmt("ios.ai.stem.completed_project", String(format: "%.1f", result.elapsedSeconds))
                )
            } catch is CancellationError {
                self?.pendingAutoEchoProjectIDs.remove(projectID)
                self?.pendingAutoPolishProjectIDs.remove(projectID)
                self?.setInfo(L10n.tr("feedback.toast.stem_cancelled"))
            } catch {
                self?.pendingAutoEchoProjectIDs.remove(projectID)
                self?.setError(L10n.fmt("feedback.issue.stem_failed", Self.describeStemError(error)))
            }
        }
    }

    func requestSeparateLoadedFile() {
        guard supportsCoreAI else {
            setInfo(L10n.tr("ios.ai.coreai_device_only"))
            return
        }
        guard case let .ready(modelURL, configURL) = stemPackState else {
            openModelPackSheet(pendingAction: .separateLoadedFile)
            return
        }
        guard !isRecording, !isSeparatingStem, let sourceURL = loadedLocalWavURL else { return }

        let cacheURL = makeSeparatedCacheURL(for: sourceURL)
        if FileManager.default.fileExists(atPath: cacheURL.path) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let durationSec = try await self.engine.loadAccompanimentAsset(url: cacheURL)
                    self.loadedFileDurationSec = durationSec
                    self.loadedFileUsingInstrumental = true
                    self.setInfo(L10n.tr("feedback.toast.switched_cached_instrumental"))
                } catch {
                    try? FileManager.default.removeItem(at: cacheURL)
                }
            }
            return
        }

        let cacheDirURL = separatedCacheDirectoryURL
        let separator = stemSeparator
        let inferenceGate = coreAIGate
        let jobID = UUID()
        let gate = AppleProgressGate()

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

            let worker = Task.detached(priority: .userInitiated) {
                let fileManager = FileManager()
                try fileManager.createDirectory(at: cacheDirURL, withIntermediateDirectories: true)
                let config = try configURL.map { try StemModelConfig.load(from: $0) } ?? .uvrMdxNetInstHQ3
                return try await inferenceGate.withLock {
                    try await separator.separateInstrumental(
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
                guard let self, !self.isRecording, self.loadedLocalWavURL == sourceURL else { return }

                let durationSec = try await self.engine.loadAccompanimentAsset(url: cacheURL)
                self.loadedFileDurationSec = durationSec
                self.loadedFileUsingInstrumental = true
                self.setInfo(
                    L10n.fmt("ios.ai.stem.completed_loaded_file", String(format: "%.1f", result.elapsedSeconds))
                )
            } catch is CancellationError {
                self?.setInfo(L10n.tr("ios.ai.stem.cancelled_loaded_file"))
            } catch let error as IOSAudioEngineError {
                self?.setError(L10n.fmt("ios.ai.stem.loaded_file_reload_failed", Self.describeEngineError(error)))
            } catch {
                self?.setError(L10n.fmt("ios.ai.stem.failed_loaded_file", Self.describeStemError(error)))
            }
        }
    }

    func restoreOriginalLoadedFile() async {
        guard !isRecording, !isSeparatingLoadedFile, let url = loadedLocalWavURL else { return }
        do {
            let durationSec = try await engine.loadAccompanimentAsset(url: url)
            loadedFileDurationSec = durationSec
            loadedFileUsingInstrumental = false
            setInfo(L10n.tr("ios.record.restored_original_bgm"))
        } catch {
            setError(Self.describeEngineError(error))
        }
    }

    func cancelStemSeparation() {
        stemTask?.cancel()
    }

    func extractCleanVocalForSelectedProject() {
        guard !isRecording else { return }
        guard let project = selectedProject else { return }
        if !project.hasBgm {
            if !supportsCoreAI {
                setInfo(L10n.tr("ios.ai.echo.dry_denoise_device_only"))
                return
            }
            if !denoisePackState.isReady {
                openModelPackSheet(pendingAction: .extractCleanVocalSelectedProject)
                return
            }
        }
        extractCleanVocal(for: project)
    }

    private func extractCleanVocal(for project: SingeeCore.ProjectSummary) {
        guard !isCancellingEcho, exportingProjectID != project.projectId else { return }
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
        let allowDenoise = !project.hasBgm || echoUseAIResidualCleanup
        if allowDenoise, supportsCoreAI, case let .ready(modelURL, configURL) = denoisePackState {
            readyDenoiseModelURL = modelURL
            readyDenoiseConfigURL = configURL
        } else {
            readyDenoiseModelURL = nil
            readyDenoiseConfigURL = nil
        }

        if !project.hasBgm && readyDenoiseModelURL == nil {
            maybeRunPendingAutoPolish(for: project.projectId)
            return
        }

        let projectID = project.projectId
        let bundlePath = project.bundlePath
        let hasBgm = project.hasBgm
        let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let vocalRawURL = bundleURL.appendingPathComponent("vocal_raw.wav")
        let bgmRawURL = bundleURL.appendingPathComponent("bgm_raw.wav")
        let bgmInstURL: URL? = (hasBgm && project.hasBgmInstrumental)
            ? bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
            : nil
        let renderCacheURL = bundleURL.appendingPathComponent("render_cache", isDirectory: true)
        let vocalCleanURL = renderCacheURL.appendingPathComponent("vocal_clean.wav")
        let tempAecURL = renderCacheURL.appendingPathComponent(".vocal_aec.\(UUID().uuidString).wav")
        let tempMdxURL = renderCacheURL.appendingPathComponent(".vocal_mdx.\(UUID().uuidString).wav")
        let hintDelayMs = -project.alignmentOffsetMs
        let canceller = echoCanceller
        let separator = stemSeparator
        let denoiser = vocalDenoiser
        let inferenceGate = coreAIGate
        let jobID = UUID()
        let gate = AppleProgressGate()

        echoProjectID = projectID
        activeEchoJobID = jobID
        echoProgress = 0
        echoStatusText = hasBgm
            ? L10n.tr("ios.ai.echo.analyzing_bleed")
            : L10n.tr("ios.ai.echo.starting_dfnet3")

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

            let hasMDX = hasBgm && (readyStemModelURL != nil)
            let hasDFNet3 = readyDenoiseModelURL != nil
            let hasAnyNeuralStage = hasMDX || hasDFNet3
            let stage1End: Double = (hasMDX && hasDFNet3) ? 0.45 : (hasAnyNeuralStage ? 0.60 : 1.0)
            let stage2End: Double = hasDFNet3 ? 0.78 : 1.0

            let reportStage1: @Sendable (Double, String) -> Void = { [weak self] raw, _ in
                let stage = min(max(raw.isFinite ? raw : 0, 0), 1)
                let overall = stage * stage1End
                guard gate.shouldEmit(progress: overall) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeEchoJobID == jobID else { return }
                    self.echoProgress = overall
                    self.echoStatusText = L10n.fmt("ios.ai.echo.stage_aec", Int((overall * 100).rounded()))
                }
            }

            let reportStage2: @Sendable (Double, String) -> Void = { [weak self] raw, _ in
                let stage = min(max(raw.isFinite ? raw : 0, 0), 1)
                let overall = stage1End + (stage2End - stage1End) * stage
                guard gate.shouldEmit(progress: overall) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeEchoJobID == jobID else { return }
                    self.echoProgress = overall
                    self.echoStatusText = L10n.fmt("stage.ai.removing_residual", Int((overall * 100).rounded()))
                }
            }

            let reportStage3: @Sendable (Double, String) -> Void = { [weak self] raw, _ in
                let stage = min(max(raw.isFinite ? raw : 0, 0), 1)
                let base: Double = if !hasBgm { 0.0 } else if hasMDX { stage2End } else { stage1End }
                let overall = base + (1.0 - base) * stage
                guard gate.shouldEmit(progress: overall) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeEchoJobID == jobID else { return }
                    self.echoProgress = overall
                    self.echoStatusText = L10n.fmt("ios.ai.echo.stage_dfnet3", Int((overall * 100).rounded()))
                }
            }

            let worker = Task.detached(priority: .userInitiated) { () async throws -> IOSEchoExtractionOutcome in
                let fileManager = FileManager()
                try fileManager.createDirectory(at: renderCacheURL, withIntermediateDirectories: true)
                defer {
                    try? fileManager.removeItem(at: tempAecURL)
                    try? fileManager.removeItem(at: tempMdxURL)
                }

                // Vocal-only take: direct DeepFilterNet3 enhancement on vocal_raw.wav.
                if !hasBgm {
                    guard let dfModelURL = readyDenoiseModelURL else {
                        return IOSEchoExtractionOutcome(
                            result: nil,
                            didUseMDX: false,
                            didUseDFNet3: false,
                            aiFallbackSkipped: false,
                            denoisedWithoutBleed: false,
                            vocalOnlyDenoised: false
                        )
                    }
                    let dfConfig = try readyDenoiseConfigURL.map { try DFNet3ModelConfig.load(from: $0) } ?? .default48k
                    _ = try await inferenceGate.withLock {
                        try await denoiser.enhanceVocal(
                            inputMonoURL: vocalRawURL,
                            outputMonoURL: vocalCleanURL,
                            modelURL: dfModelURL,
                            config: dfConfig,
                            outputSampleRateHz: 48_000,
                            onProgress: reportStage3
                        )
                    }
                    return IOSEchoExtractionOutcome(
                        result: nil,
                        didUseMDX: false,
                        didUseDFNet3: true,
                        aiFallbackSkipped: false,
                        denoisedWithoutBleed: false,
                        vocalOnlyDenoised: true
                    )
                }

                // Stage 1: pure CPU Accelerate Hammerstein AEC.
                let stage1Output = hasAnyNeuralStage ? tempAecURL : vocalCleanURL
                let aecResult = try await canceller.cancelEcho(
                    vocalURL: vocalRawURL,
                    bgmURL: bgmRawURL,
                    outputURL: stage1Output,
                    options: EchoCancellationOptions(
                        hintDelayMs: hintDelayMs,
                        bgmInstrumentalURL: bgmInstURL,
                        acousticProfile: nil,
                        preserveNaturalResidualForNeuralStage: hasAnyNeuralStage
                    ),
                    onProgress: reportStage1
                )

                if !aecResult.detectedBleed {
                    if let dfModelURL = readyDenoiseModelURL {
                        try Task.checkCancellation()
                        let dfConfig = try readyDenoiseConfigURL.map { try DFNet3ModelConfig.load(from: $0) } ?? .default48k
                        _ = try await inferenceGate.withLock {
                            try await denoiser.enhanceVocal(
                                inputMonoURL: vocalRawURL,
                                outputMonoURL: vocalCleanURL,
                                modelURL: dfModelURL,
                                config: dfConfig,
                                outputSampleRateHz: 48_000,
                                onProgress: reportStage3
                            )
                        }
                        return IOSEchoExtractionOutcome(
                            result: aecResult,
                            didUseMDX: false,
                            didUseDFNet3: true,
                            aiFallbackSkipped: false,
                            denoisedWithoutBleed: true,
                            vocalOnlyDenoised: false
                        )
                    }
                    return IOSEchoExtractionOutcome(
                        result: aecResult,
                        didUseMDX: false,
                        didUseDFNet3: false,
                        aiFallbackSkipped: false,
                        denoisedWithoutBleed: false,
                        vocalOnlyDenoised: false
                    )
                }

                if !hasAnyNeuralStage {
                    return IOSEchoExtractionOutcome(
                        result: aecResult,
                        didUseMDX: false,
                        didUseDFNet3: false,
                        aiFallbackSkipped: false,
                        denoisedWithoutBleed: false,
                        vocalOnlyDenoised: false
                    )
                }

                var currentURL = tempAecURL
                var didUseMDX = false
                var didUseDFNet3 = false
                var aiFallbackSkipped = false

                // Stage 2: CoreAI MDX-Net removes residual accompaniment instruments.
                if let stemModelURL = readyStemModelURL {
                    let stage2InputURL = currentURL
                    let stage2Dest = hasDFNet3 ? tempMdxURL : vocalCleanURL
                    do {
                        try Task.checkCancellation()
                        let stemConfig = try readyStemConfigURL.map { try StemModelConfig.load(from: $0) } ?? .uvrMdxNetInstHQ3
                        _ = try await inferenceGate.withLock {
                            try await separator.extractVocalRemovingInstrumental(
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

                // Stage 3: CoreAI DeepFilterNet3 48 kHz denoise.
                if let dfModelURL = readyDenoiseModelURL {
                    let stage3InputURL = currentURL
                    do {
                        try Task.checkCancellation()
                        let dfConfig = try readyDenoiseConfigURL.map { try DFNet3ModelConfig.load(from: $0) } ?? .default48k
                        _ = try await inferenceGate.withLock {
                            try await denoiser.enhanceVocal(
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
                    if fileManager.fileExists(atPath: vocalCleanURL.path) {
                        _ = try fileManager.replaceItemAt(vocalCleanURL, withItemAt: currentURL)
                    } else {
                        try fileManager.moveItem(at: currentURL, to: vocalCleanURL)
                    }
                }

                return IOSEchoExtractionOutcome(
                    result: aecResult,
                    didUseMDX: didUseMDX,
                    didUseDFNet3: didUseDFNet3,
                    aiFallbackSkipped: aiFallbackSkipped,
                    denoisedWithoutBleed: false,
                    vocalOnlyDenoised: false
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

                if let res = outcome.result {
                    self.lastEchoResults[projectID] = res
                    if !res.detectedBleed && !outcome.denoisedWithoutBleed {
                        self.setInfo(
                            L10n.fmt("ios.ai.echo.no_bleed_detected", String(format: "%.1f", res.peakZScore))
                        )
                        return
                    }
                }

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
                if !hasUnsavedGainOrAlign {
                    do {
                        let saved = try SingeeCore.saveProjectMix(
                            bundlePath: bundlePath,
                            vocalGainDb: reloaded.vocalGainDb,
                            bgmGainDb: reloaded.bgmGainDb,
                            alignmentOffsetMs: reloaded.alignmentOffsetMs,
                            originalVocalMix: Self.normalizeUnit(reloaded.originalVocalMix, defaultValue: 1.0),
                            useCleanVocal: true
                        )
                        if let index = self.projects.firstIndex(where: { $0.projectId == projectID }) {
                            self.projects[index] = saved
                        }
                    } catch let error as SingeeCore.BridgeError {
                        self.setError(L10n.fmt("feedback.issue.save_mix_detail", Self.describeBridgeError(error)))
                    } catch {
                        self.setError(L10n.tr("feedback.issue.save_mix_failed"))
                    }
                }
                self.lastPolishResults.removeValue(forKey: projectID)
                let latest = self.projects.first(where: { $0.projectId == projectID }) ?? reloaded
                let shouldRefreshPolish = !self.pendingAutoPolishProjectIDs.contains(projectID)
                    && (isSelected ? self.polishConfig.enabled : latest.usePolishedVocal)
                if isSelected {
                    self.mixUseCleanVocal = true
                    self.loadSelectedProjectIntoPlayer(preservePosition: true)
                }
                if shouldRefreshPolish {
                    let cfg = isSelected ? self.polishConfig : latest.polishConfig
                    self.startVocalPolishRender(
                        project: latest,
                        config: cfg,
                        useCleanVocal: true,
                        autoBalanceIfDefault: false,
                        forceAutoBalance: false
                    )
                }

                if outcome.vocalOnlyDenoised {
                    self.setInfo(L10n.tr("ios.ai.echo.completed_vocal_only"))
                } else if outcome.denoisedWithoutBleed {
                    self.setInfo(L10n.tr("ios.ai.echo.completed_no_bleed_denoised"))
                } else if let res = outcome.result {
                    self.setInfo(
                        L10n.fmt("ios.ai.echo.completed_bleed_reduced", String(format: "%.1f", res.erleDb))
                    )
                }
            } catch is CancellationError {
                Self.cleanupStaleAecTempFiles(in: renderCacheURL)
                self?.pendingAutoPolishProjectIDs.remove(projectID)
                self?.setInfo(L10n.tr("feedback.toast.clean_vocal_cancelled"))
            } catch {
                self?.setError(L10n.fmt("feedback.issue.clean_vocal_failed", Self.describeEchoError(error)))
            }
        }
    }

    // MARK: - Vocal Auto-Tune & Studio Polish

    func activeVocalTrackURL(for project: SingeeCore.ProjectSummary) -> URL {
        AppleStudioBundlePaths.activeVocalTrackURL(
            for: project,
            isComparingDryVocal: isComparingDryVocal,
            polishEnabled: polishConfig.enabled,
            useCleanVocal: mixUseCleanVocal
        )
    }

    func activeBgmTrackURLs(
        for project: SingeeCore.ProjectSummary
    ) -> (bgmURL: URL?, bgmInstURL: URL?, mixGlue: Float) {
        AppleStudioBundlePaths.activeBgmTrackURLs(
            for: project,
            isComparingDryVocal: isComparingDryVocal,
            polishEnabled: polishConfig.enabled,
            mixGlue: polishConfig.mixGlue
        )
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
            setError(L10n.tr("ios.error.switch_vocal_track_failed"))
            return false
        }
    }

    func setPolishDisabled() {
        guard let project = selectedProject else { return }
        polishDebounceTask?.cancel()
        polishDebounceTask = nil
        polishGenerationTracker.bump(bundlePath: project.bundlePath)
        if polishingProjectID == project.projectId || activePolishJobID != nil {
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
            setError(L10n.fmt("feedback.issue.disable_polish_detail", Self.describeBridgeError(error)))
        } catch {
            setError(L10n.tr("feedback.issue.disable_polish_failed"))
        }
    }

    func applyPolishPreset(_ preset: SingeeCore.VocalPolishPreset, autoBalanceIfDefault: Bool = false) {
        guard let project = selectedProject else { return }
        polishGenerationTracker.bump(bundlePath: project.bundlePath)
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
        polishGenerationTracker.bump(bundlePath: project.bundlePath)
        var next = polishConfig
        next.keyRoot = root.map { $0 % 12 }
        next.scale = scale
        next.keyManual = manual
        polishConfig = next
        if next.enabled {
            isComparingDryVocal = false
            renderVocalPolishForSelectedProject()
        } else {
            do {
                let updated = try SingeeCore.saveProjectVocalPolishState(
                    bundlePath: project.bundlePath,
                    config: next
                )
                if let index = projects.firstIndex(where: { $0.projectId == updated.projectId }) {
                    projects[index] = updated
                }
                polishConfig = updated.polishConfig
            } catch let error as SingeeCore.BridgeError {
                setError(L10n.fmt("feedback.issue.save_mix_detail", Self.describeBridgeError(error)))
            } catch {
                setError(L10n.tr("feedback.issue.save_mix_failed"))
            }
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
                L10n.fmt(
                    "ios.mix.auto_balanced",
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
        guard !isRecording else { return }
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
        let hasBgm = project.hasBgm
        let (bgmURL, bgmSourceTag) = AppleStudioBundlePaths.analysisBgmURL(for: project)
        let cachedAnalysis: MusicTrackAnalysis? = (musicAnalysisSourceTag[projectID] == bgmSourceTag)
            ? musicAnalysisCache[projectID]
            : nil
        let analyzer = musicAnalyzer
        let fcpePack: (modelURL: URL, configURL: URL?)? = (supportsCoreAI && config.enabled)
            ? {
                if case let .ready(modelURL, configURL) = fcpePackState { return (modelURL, configURL) }
                return nil
            }()
            : nil
        let fcpeRunner = fcpeEngine
        let voxtunePack: (modelURL: URL, configURL: URL?)? = (supportsCoreAI && config.enabled)
            ? {
                if case let .ready(modelURL, configURL) = voxtunePackState { return (modelURL, configURL) }
                return nil
            }()
            : nil
        let voxtuneRunner = voxtuneEngine
        let voxgluePack: (modelURL: URL, configURL: URL?)? = (hasBgm && config.enabled && config.mixGlue > 0.0001 && project.sampleRateHz == 48_000)
            ? preferredReadyVoxGluePack(useCleanVocal: useCleanVocal)
            : nil
        let voxglueRunner = voxglueEngine
        let inferenceGate = coreAIGate
        let jobID = UUID()
        let generationTracker = polishGenerationTracker
        let jobGeneration = generationTracker.bump(bundlePath: bundlePath)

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

            do {
                let output = try await AppleVocalPolishCoordinator.render(
                    bundlePath: bundlePath,
                    config: config,
                    useCleanVocal: useCleanVocal,
                    bgmURL: bgmURL,
                    cachedAnalysis: cachedAnalysis,
                    analyzer: analyzer,
                    fcpePack: fcpePack,
                    fcpeRunner: fcpeRunner,
                    voxtunePack: voxtunePack,
                    voxtuneRunner: voxtuneRunner,
                    voxgluePack: voxgluePack,
                    voxglueRunner: voxglueRunner,
                    inferenceGate: inferenceGate,
                    isStale: {
                        generationTracker.current(bundlePath: bundlePath) != jobGeneration
                    }
                )
                let result = output.result
                let analysis = output.analysis
                let usedVoxGlue = output.usedVoxGlue
                try Task.checkCancellation()
                guard let self,
                      self.activePolishJobID == jobID,
                      self.polishGenerationTracker.current(bundlePath: bundlePath) == jobGeneration
                else { return }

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
                        let beforeCents = String(format: "%.0f", result.medianAbsCentsBefore)
                        let afterCents = String(format: "%.0f", result.medianAbsCentsAfter)
                        if usedVoxGlue {
                            self.setInfo(
                                L10n.fmt("ios.ai.polish.completed_voxglue", keyText, beforeCents, afterCents)
                            )
                        } else {
                            self.setInfo(
                                L10n.fmt("ios.ai.polish.completed", keyText, beforeCents, afterCents)
                            )
                        }
                    } else if forceAutoBalance {
                        self.setInfo(
                            L10n.fmt(
                                "ios.mix.auto_balanced",
                                Self.formatSignedDb(self.mixVocalGainDb),
                                Self.formatSignedDb(self.mixBgmGainDb)
                            )
                        )
                    }
                }
            } catch is CancellationError {
                return
            } catch let error as SingeeCore.BridgeError {
                guard let self,
                      self.activePolishJobID == jobID,
                      self.polishGenerationTracker.current(bundlePath: bundlePath) == jobGeneration
                else { return }
                self.setError(L10n.fmt("feedback.issue.polish_render_detail", Self.describeBridgeError(error)))
            } catch {
                guard let self,
                      self.activePolishJobID == jobID,
                      self.polishGenerationTracker.current(bundlePath: bundlePath) == jobGeneration
                else { return }
                self.setError(L10n.tr("feedback.issue.polish_render_failed"))
            }
        }
    }

    // MARK: - Helpers & Formatting

    @discardableResult
    private func ensureStorageDirectoriesExist() -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: projectsDirectoryURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: exportsDirectoryURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: preStagedModelsDirectoryURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: importedBgmDirectoryURL, withIntermediateDirectories: true)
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

    private func makeImportedBgmWavURL(for sourceURL: URL) -> URL {
        let values = try? sourceURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? 0
        let mod = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let digest = SHA256.hash(data: Data("\(sourceURL.lastPathComponent)\0\(size)\0\(mod)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return importedBgmDirectoryURL.appendingPathComponent("\(hex).wav")
    }

    private func makeSeparatedCacheURL(for sourceURL: URL) -> URL {
        let values = try? sourceURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? 0
        let mod = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let digest = SHA256.hash(data: Data("sep\0\(sourceURL.lastPathComponent)\0\(size)\0\(mod)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return separatedCacheDirectoryURL.appendingPathComponent("\(hex).wav")
    }

    private static func currentISO8601UTC() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }

    private func setInfo(_ message: String, kind: SingeeToast.Kind = .info) {
        feedback.show(SingeeToast(message: message, kind: kind))
    }

    private func setError(_ message: String) {
        feedback.raise(
            SingeeIssue(
                id: FeedbackIssueID.generalError,
                severity: .error,
                title: message
            )
        )
    }

    private static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(Swift.max(value, lower), upper)
    }

    private static func normalizeUnit(_ value: Double, defaultValue: Double) -> Double {
        let clamped = clamp(value.isFinite ? value : defaultValue, min: 0.0, max: 1.0)
        return clamped == 0 ? 0.0 : clamped
    }

    private static func dbToLinear(_ db: Double) -> Float {
        guard db.isFinite, db > minCoreGainDb else { return 0 }
        return Float(pow(10.0, clamp(db, min: minCoreGainDb, max: maxCoreGainDb) / 20.0))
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

    static func formatExportCompletedNotice(
        format: IOSExportFormat,
        durationMs: UInt64,
        peakLinear: Float,
        truePeakLinear: Float? = nil
    ) -> String {
        let peakText: String = if let truePeakLinear {
            "\(formatPeakDbfs(peakLinear)) / \(formatTruePeakDbtp(truePeakLinear))"
        } else {
            formatPeakDbfs(peakLinear)
        }
        let durationText = formatDuration(ms: durationMs)
        return L10n.fmt("ios.export.completed_notice", format.shortLabel, durationText, peakText)
    }

    static func formatKeyLabel(root: UInt8?, scale: SingeeCore.MusicalScale) -> String {
        if scale == .chromatic { return L10n.tr("editor.scale.chromatic") }
        guard let root else { return L10n.tr("editor.key.auto_label") }
        let name = pitchClassNames[Int(root) % 12]
        return scale == .minor
            ? L10n.fmt("editor.key.minor_item", name)
            : L10n.fmt("editor.key.major_item", name)
    }

    static func formatMidiNoteName(_ midi: Int32) -> String {
        let pc = Int(((midi % 12) + 12) % 12)
        let octave = Int(floor(Double(midi) / 12.0)) - 1
        return "\(pitchClassNames[pc])\(octave)"
    }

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
        if !db.isFinite || db <= minCoreGainDb + 0.05 { return "-∞ dB" }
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

    static func formatTruePeakDbtp(_ linear: Float) -> String {
        guard linear > 0.00001 else { return "-∞ dBTP" }
        return String(format: "%.1f dBTP", 20.0 * log10(Double(linear)))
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

    @MainActor
    private static let isoFormatterWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    @MainActor
    private static let isoFormatterStandard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    @MainActor
    private static let createdAtDisplayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    static func formatCreatedAt(_ isoString: String) -> String {
        guard let date = isoFormatterWithFraction.date(from: isoString)
            ?? isoFormatterStandard.date(from: isoString)
        else {
            return isoString
        }
        let activeLocale = SingeeL10n.activeLocale
        if createdAtDisplayFormatter.locale != activeLocale {
            createdAtDisplayFormatter.locale = activeLocale
        }
        return createdAtDisplayFormatter.string(from: date)
    }

    static func describeEngineError(_ error: IOSAudioEngineError) -> String {
        switch error {
        case .microphonePermissionDenied:
            return L10n.tr("ios.error.mic_permission_denied")
        case .modeLockedWhileRecording:
            return L10n.tr("feedback.issue.mode_locked_recording")
        case .audioSessionFailure:
            return L10n.tr("ios.error.engine.audio_session")
        case let .remoteIOFailure(status):
            return L10n.fmt("ios.error.engine.remote_io", status)
        case .invalidState:
            return L10n.tr("ios.error.engine.invalid_state")
        case .fileLoadFailed:
            return L10n.tr("ios.error.engine.file_load_failed")
        case .systemAudioCaptureNotReady:
            return L10n.tr("ios.error.engine.system_capture_not_ready")
        case .systemAudioCaptureFailed:
            return L10n.tr("ios.error.engine.system_capture_failed")
        }
    }

    static func describeBridgeError(_ error: SingeeCore.BridgeError) -> String {
        switch error {
        case .InvalidArgument:
            return L10n.tr("ios.error.bridge.invalid_argument")
        case .InvalidState:
            return L10n.tr("ios.error.bridge.invalid_state")
        case .UnsupportedCapability:
            return L10n.tr("feedback.error.unsupported_capability")
        case .SelfExclusionRequired:
            return L10n.tr("ios.error.bridge.self_exclusion_required")
        case .PermissionDenied:
            return L10n.tr("ios.error.bridge.permission_denied")
        case .IoFailure:
            return L10n.tr("ios.error.bridge.io_failure")
        case .SchemaMismatch:
            return L10n.tr("ios.error.bridge.schema_mismatch")
        case .LockedWhileRecording:
            return L10n.tr("feedback.issue.mode_locked_recording")
        }
    }

    private static func describeStemProgress(_ progress: Double) -> String {
        if progress < 0.12 { return L10n.tr("stage.ai.loading_coreai") }
        if progress < 0.92 {
            return L10n.fmt("stage.ai.separating_progress", Int((progress * 100).rounded()))
        }
        return L10n.tr("stage.ai.writing_cache")
    }

    private static func describeModelPackError(_ error: Error) -> String {
        guard let packError = error as? ModelPackError else {
            return L10n.tr("ios.error.model_pack.generic")
        }
        switch packError {
        case .unknownPack:
            return L10n.tr("ios.error.model_pack.unknown_pack")
        case .invalidArchiveOrBundle:
            return L10n.tr("ios.error.model_pack.invalid_bundle")
        case .checksumMismatch:
            return L10n.tr("ios.error.model_pack.checksum_mismatch")
        case .downloadUnavailable:
            return L10n.tr("ios.error.model_pack.download_unavailable")
        case .downloadFailed:
            return L10n.tr("ios.error.model_pack.download_failed")
        case .ioFailure:
            return L10n.tr("ios.error.model_pack.io_failure")
        }
    }

    private static func describeStemError(_ error: Error) -> String {
        if let stemError = error as? StemSeparationError {
            switch stemError {
            case .unsupportedOnSimulator:
                return L10n.tr("ios.error.stem.simulator_unsupported")
            case .modelLoadFailed:
                return L10n.tr("ios.error.stem.model_load_failed")
            case .invalidAudio:
                return L10n.tr("ios.error.stem.invalid_audio")
            case .invalidConfig:
                return L10n.tr("ios.error.stem.invalid_config")
            case .inferenceFailed:
                return L10n.tr("feedback.issue.stem_inference_failed")
            case .ioFailure:
                return L10n.tr("ios.error.stem.io_failure")
            }
        }
        if let bridgeError = error as? SingeeCore.BridgeError {
            return describeBridgeError(bridgeError)
        }
        return L10n.tr("ios.error.stem.generic")
    }

    private static func describeEchoError(_ error: Error) -> String {
        if let echoError = error as? EchoCancellationError {
            switch echoError {
            case .invalidAudio:
                return L10n.tr("ios.error.echo.invalid_audio")
            case .ioFailure:
                return L10n.tr("ios.error.echo.io_failure")
            }
        }
        if let denoiseError = error as? VocalDenoiseError {
            switch denoiseError {
            case .unsupportedOnSimulator:
                return L10n.tr("ios.error.stem.simulator_unsupported")
            case .modelLoadFailed:
                return L10n.tr("ios.error.denoise.model_load_failed")
            case .invalidAudio:
                return L10n.tr("ios.error.denoise.invalid_audio")
            case .invalidConfig:
                return L10n.tr("ios.error.denoise.invalid_config")
            case .inferenceFailed:
                return L10n.tr("ios.error.denoise.inference_failed")
            case .ioFailure:
                return L10n.tr("ios.error.echo.io_failure")
            }
        }
        if let stemError = error as? StemSeparationError {
            return describeStemError(stemError)
        }
        if let bridgeError = error as? SingeeCore.BridgeError {
            return describeBridgeError(bridgeError)
        }
        return L10n.tr("ios.error.echo.generic")
    }
}

extension IOSAccompanimentMode {
    var localizedTitle: String {
        switch self {
        case .filePlayback:
            L10n.tr("ios.mode.title.file_playback")
        case .replaykitBroadcast:
            L10n.tr("ios.mode.title.replaykit_broadcast")
        case .externalMixVocalOnly:
            L10n.tr("ios.mode.title.external_mix_vocal_only")
        }
    }

    var shortSegmentTitle: String {
        switch self {
        case .filePlayback:
            L10n.tr("ios.mode.short.file_playback")
        case .replaykitBroadcast:
            L10n.tr("ios.mode.system_capture_short")
        case .externalMixVocalOnly:
            L10n.tr("record.mode.vocal_only_short")
        }
    }

    var coreMode: SingeeCore.AccompanimentMode {
        switch self {
        case .filePlayback:
            .filePlayback
        case .replaykitBroadcast:
            .replaykitBroadcast
        case .externalMixVocalOnly:
            .externalMixVocalOnly
        }
    }
}

extension SingeeCore.AccompanimentMode {
    var iosShortLabel: String {
        switch self {
        case .filePlayback:
            L10n.tr("ios.mode.badge.file_playback")
        case .replaykitBroadcast:
            L10n.tr("ios.mode.system_capture_short")
        case .externalMixVocalOnly:
            L10n.tr("record.mode.vocal_only_short")
        case .systemPassthrough:
            L10n.tr("record.mode.system_passthrough")
        case .systemManagedMix:
            L10n.tr("record.mode.managed_mix_short")
        }
    }
}
#endif
