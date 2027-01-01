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

/// Outcome of the offline three-stage clean-vocal extraction worker
/// (Stage 1 Hammerstein AEC -> Stage 2 UVR-MDX-NET -> Stage 3 DeepFilterNet3).
private struct EchoExtractionOutcome: Sendable {
    let result: EchoCancellationResult?
    let didUseMDX: Bool
    let didUseDFNet3: Bool
    let aiFallbackSkipped: Bool
    let denoisedWithoutBleed: Bool
    let vocalOnlyDenoised: Bool

    var didUseAI: Bool {
        didUseMDX || didUseDFNet3
    }
}

/// Top-level workspace destinations in the macOS studio window.
enum MacWorkspaceTab: String, Hashable, CaseIterable, Identifiable, Sendable {
    case record
    case projects

    var id: Self { self }

    var title: String {
        switch self {
        case .record:
            L10n.tr("record.title")
        case .projects:
            L10n.tr("nav.projects")
        }
    }

    var systemImage: String {
        switch self {
        case .record:
            "mic.fill"
        case .projects:
            "music.note.list"
        }
    }
}

/// Supported offline export audio formats.
enum MacExportFormat: String, Hashable, CaseIterable, Identifiable, Sendable {
    static let defaultFormat: MacExportFormat = .m4a

    case m4a
    case wav

    var id: Self { self }

    var title: String {
        switch self {
        case .m4a:
            L10n.tr("editor.export.format_m4a")
        case .wav:
            L10n.tr("editor.export.format_wav")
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

    internal let engine: MacAudioEngine
    internal let mixPlayer: MacMixPlayer
    private let projectsDirectoryURL: URL
    private let separatedCacheDirectoryURL: URL
    private let acousticProfilesDirectoryURL: URL
    private let modelPackManager: ModelPackManager
    private let stemSeparator: CoreAIStemSeparator
    private let vocalDenoiser: CoreAIDeepFilterNet3Enhancer
    private let fcpeEngine: CoreAIFcpeEngine
    private let voxtuneEngine: CoreAIVoxTuneEngine
    private let voxglueEngine: CoreAIVoxGlueEngine
    private let echoCanceller: OfflineEchoCanceller
    private let musicAnalyzer: MusicUnderstandingAnalyzer
    private let coreAIGate = AppleCoreAIInferenceGate()
    private let bridge: any UniffiBridge
    private let coreSupportsCoreAI: Bool

    let stemPackEntry: ModelPackCatalogEntry
    let denoisePackEntry: ModelPackCatalogEntry
    let fcpePackEntry: ModelPackCatalogEntry
    let voxtunePackEntry: ModelPackCatalogEntry
    let voxglueGeneralPackEntry: ModelPackCatalogEntry
    let voxglueDfnet3PackEntry: ModelPackCatalogEntry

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
    @ObservationIgnored private var calibrationTask: Task<Void, Never>?
    @ObservationIgnored private var modelDownloadTask: Task<Void, Never>?
    @ObservationIgnored private var storageUsageTask: Task<Void, Never>?
    @ObservationIgnored private var demoLoadTask: Task<Void, Never>?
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
    @ObservationIgnored private var loadedOriginalFileURL: URL?
    @ObservationIgnored private var loadedActiveEngineFileURL: URL?
    @ObservationIgnored private let polishGenerationTracker = ApplePolishGenerationTracker()
    @ObservationIgnored private var pendingAIAction: PendingAIAction? = nil
    @ObservationIgnored private var hasBootstrapped = false
    @ObservationIgnored private var disableAutoBootstrapForTesting = false
    private var isTransitioningAudio = false
    @ObservationIgnored private var healthPollCounter = 0
    @ObservationIgnored private var lastOutputWasBluetooth = false
    @ObservationIgnored private var lastRouteHadBluetooth = false
    @ObservationIgnored private var userExplicitlyChoseBluetoothInput = false
    @ObservationIgnored private var lastObservedSystemDefaultInputID: AudioObjectID?
    @ObservationIgnored private var lastObservedSystemDefaultOutputID: AudioObjectID?
    @ObservationIgnored private var preferredHeadphoneMonitorEnabled = true
    @ObservationIgnored private var pendingDeviceRefreshAfterRecording = false
    @ObservationIgnored private var appActiveObserver: NSObjectProtocol?
    @ObservationIgnored private var trimSaveDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var vinylExportTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightRecordingFinalize: (sink: AppleRecorderPcmSink, offsetMs: Double)?
    @ObservationIgnored var runningAppsProvider: (() -> [RunningAudioAppInfo])?
    @ObservationIgnored var inputDevicesProvider: (() -> [AudioDeviceInfo])?
    @ObservationIgnored var outputDevicesProvider: (() -> [AudioDeviceInfo])?
    @ObservationIgnored var defaultInputDeviceIDProvider: (() -> AudioObjectID?)?
    @ObservationIgnored var defaultOutputDeviceIDProvider: (() -> AudioObjectID?)?
    @ObservationIgnored var healthSnapshotProvider: ((AudioObjectID?, AudioObjectID?, MacAccompanimentMode) -> HardwareHealthSnapshot)?

    // MARK: - Navigation & Status

    private struct LastExportRecord: Sendable {
        let format: MacExportFormat
        let durationMs: UInt64
        let sampleRateHz: UInt32
        let peakLinear: Float
        let truePeakLinear: Float
    }

    private enum FeedbackIssueID {
        static let micPermission = "mic_permission_denied"
        static let audioDevice = "audio_device_issue"
        static let modeSwitch = "mode_switch_failed"
        static let tapTargetMissing = "tap_target_missing"
        static let modelPackMissing = "model_pack_missing"
        static let exportFailed = "export_failed"
        static let recordingSaveFailed = "recording_save_failed"
        static let generalError = "general_error"
    }

    var activeTab: MacWorkspaceTab = .record
    let feedback = SingeeFeedbackCenter()
    var isFinishingRecording = false
    private var lastExportRecord: LastExportRecord?
    var lastExportedURL: URL?

    var lastExportNotice: String? {
        guard let record = lastExportRecord else { return nil }
        return L10n.fmt(
            "mac.export.notice_summary",
            record.format.shortLabel,
            Self.formatDuration(ms: record.durationMs),
            String(record.sampleRateHz / 1_000),
            Self.formatExportPeakSummary(
                samplePeakLinear: record.peakLinear,
                truePeakLinear: record.truePeakLinear
            )
        )
    }

    // MARK: - Capabilities & Devices

    var availableModes: [MacAccompanimentMode]
    var inputDevices: [AudioDeviceInfo] = []
    var outputDevices: [AudioDeviceInfo] = []
    private(set) var preferredNonBluetoothMic: AudioDeviceInfo?
    var selectedInputID: AudioObjectID?
    var selectedOutputID: AudioObjectID?
    private(set) var followsSystemDefaultInput: Bool = true
    private(set) var followsSystemDefaultOutput: Bool = true
    var runningApps: [RunningAudioAppInfo] = []
    var tapTarget: TapTargetSelection = .allSystemExcludingSelf
    private(set) var selectedSpecificAppName: String?
    var health: HardwareHealthSnapshot
    var telemetry: LiveTelemetrySnapshot {
        didSet {
            syncRecordingFlags(from: telemetry)
        }
    }
    private(set) var isRecording = false
    private(set) var isMonitoring = false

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
    var selectedExportFormat: MacExportFormat = .defaultFormat
    private(set) var isPlayerReady = false
    var isPlaying = false
    var playbackTime: Double = 0
    var playbackDuration: Double = 0
    var mixTrimStartSec: Double = 0
    var mixTrimEndSec: Double? = nil
    var isExportingVinylVideo = false
    var vinylExportProgress: Double = 0
    var lastExportedVinylURL: URL? = nil

    // MARK: - Model Packs & Offline AI Processing

    var stemPackState: ModelPackInstallState = .notInstalled
    var stemPackMetadata: InstalledModelPackMeta? = nil
    var denoisePackState: ModelPackInstallState = .notInstalled
    var denoisePackMetadata: InstalledModelPackMeta? = nil
    var fcpePackState: ModelPackInstallState = .notInstalled
    var fcpePackMetadata: InstalledModelPackMeta? = nil
    var voxtunePackState: ModelPackInstallState = .notInstalled
    var voxtunePackMetadata: InstalledModelPackMeta? = nil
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
    var echoUseAIResidualCleanup: Bool
    var lastEchoResults: [String: EchoCancellationResult] = [:]
    var lastEchoUsedAI: [String: Bool] = [:]
    var lastEchoUsedDFNet3: [String: Bool] = [:]

    var projectsStorageBytes: Int64 = 0
    var modelsStorageBytes: Int64 = 0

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
        self.fcpeEngine = CoreAIFcpeEngine()
        self.voxtuneEngine = CoreAIVoxTuneEngine()
        self.voxglueEngine = CoreAIVoxGlueEngine()
        self.echoCanceller = OfflineEchoCanceller()
        self.musicAnalyzer = MusicUnderstandingAnalyzer()
        var defaultPolish = SingeeCore.presetDefaultVocalPolishConfig(preset: Self.preferredDefaultPolishPreset())
        defaultPolish.enabled = false
        self.polishConfig = defaultPolish
        self.echoUseAIResidualCleanup = UserDefaults.standard.object(
            forKey: SingeePreferenceKeys.echoUseAIResidualCleanup
        ) as? Bool ?? true
        if let storedFormat = UserDefaults.standard.string(forKey: SingeePreferenceKeys.macDefaultExportFormat),
           let parsedFormat = MacExportFormat(rawValue: storedFormat)
        {
            self.selectedExportFormat = parsedFormat
        }
        self.stemPackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.stemVocalRemovalID }!
        self.denoisePackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.vocalDenoiseID }!
        self.fcpePackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.pitchFcpeID }!
        self.voxtunePackEntry = ModelPackCatalog.all.first { $0.id == ModelPackCatalog.pitchVoxtuneID }!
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
        let initialTelemetry = engine.telemetry()
        self.telemetry = initialTelemetry
        self.isRecording = initialTelemetry.isRecording
        self.isMonitoring = initialTelemetry.isMonitoring
        self.lastOutputWasBluetooth = initialHealth.isBluetoothOutput
        self.lastRouteHadBluetooth = initialHealth.isBluetoothOutput || initialHealth.isBluetoothInput
        let initialMonitor = !(initialHealth.monitoringLockedOff || initialHealth.isBluetoothOutput || initialHealth.isBluetoothInput)
        self.monitorEnabled = initialMonitor
        engine.setMonitorEnabled(initialMonitor)
        self.vocalWaveHistory = Array(repeating: 0, count: Self.waveHistoryCapacity)
        self.bgmWaveHistory = Array(repeating: 0, count: Self.waveHistoryCapacity)

        installEngineCallbacks()
    }

    private func installEngineCallbacks() {
        engine.setDeviceListChangeHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isRecording {
                    self.pendingDeviceRefreshAfterRecording = true
                    return
                }
                self.refreshDevices()
                self.refreshRunningApps()
            }
        }
        if appActiveObserver == nil {
            appActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.isRecording else { return }
                    self.refreshDevices()
                    self.refreshRunningApps()
                }
            }
        }
    }

    // MARK: - Derived State

    private func syncRecordingFlags(from snapshot: LiveTelemetrySnapshot) {
        if isRecording != snapshot.isRecording {
            isRecording = snapshot.isRecording
        }
        if isMonitoring != snapshot.isMonitoring {
            isMonitoring = snapshot.isMonitoring
        }
    }

    var canToggleAudio: Bool {
        !isTransitioningAudio && !isFinishingRecording
    }

    var currentRecordingState: SingeeCore.RecordingState {
        if isRecording { return .recording }
        if isMonitoring { return .monitoring }
        return .idle
    }

    var vocalDroppedFrames: UInt64 {
        telemetry.vocalDroppedSamples
    }

    var bgmDroppedFrames: UInt64 {
        telemetry.bgmDroppedSamples / 2
    }

    var totalDroppedFrames: UInt64 {
        vocalDroppedFrames &+ bgmDroppedFrames
    }

    var totalDroppedSamples: UInt64 {
        totalDroppedFrames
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

    var isSelectedTapTargetMissing: Bool {
        guard case let .specificApp(objectID) = tapTarget else { return false }
        return !runningApps.contains(where: { $0.id == objectID })
    }

    func resolveProject(matching keyOrID: String?) -> SingeeCore.ProjectSummary? {
        guard let keyOrID else { return nil }
        if let exact = projects.first(where: { $0.instanceKey == keyOrID }) {
            return exact
        }
        return projects.first(where: { $0.projectId == keyOrID })
    }

    func isProjectSelected(_ project: SingeeCore.ProjectSummary) -> Bool {
        guard let selectedProjectID else { return false }
        if selectedProjectID == project.instanceKey {
            return true
        }
        if selectedProjectID == project.projectId {
            return projects.first(where: { $0.projectId == project.projectId })?.instanceKey == project.instanceKey
        }
        return false
    }

    var selectedProject: SingeeCore.ProjectSummary? {
        resolveProject(matching: selectedProjectID)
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
        guard let key = selectedProject?.instanceKey else { return false }
        return polishingProjectID == key || polishingProjectID == selectedProject?.projectId
    }

    var selectedProjectPolishResult: SingeeCore.VocalPolishResult? {
        guard let project = selectedProject else { return nil }
        return lastPolishResults[project.instanceKey] ?? lastPolishResults[project.projectId]
    }

    var canUndoNoteEdit: Bool {
        !noteEditUndoStack.isEmpty
    }

    var canRedoNoteEdit: Bool {
        !noteEditRedoStack.isEmpty
    }

    var vinylExportingProjectID: String? = nil

    var isBusyProcessingAudio: Bool {
        isSeparatingStem
            || isCancellingEcho
            || polishingProjectID != nil
            || isCalibratingSpeaker
            || isExporting
            || vinylExportingProjectID != nil
    }

    var selectedOutputDeviceName: String {
        if let id = selectedOutputID, let dev = outputDevices.first(where: { $0.id == id }) {
            return dev.name
        }
        return health.outputDevice?.name ?? L10n.tr("mac.device.default_speaker")
    }

    var selectedInputDeviceName: String {
        if let id = selectedInputID, let dev = inputDevices.first(where: { $0.id == id }) {
            return dev.name
        }
        return health.inputDevice?.name ?? L10n.tr("mac.device.default_mic")
    }

    var systemDefaultInputDeviceName: String {
        let defID = defaultInputDeviceIDProvider?() ?? engine.defaultInputDeviceID()
        if let defID, let dev = inputDevices.first(where: { $0.id == defID }) {
            return dev.name
        }
        return inputDevices.first?.name ?? L10n.tr("mac.device.default_mic")
    }

    var systemDefaultOutputDeviceName: String {
        let defID = defaultOutputDeviceIDProvider?() ?? engine.defaultOutputDeviceID()
        if let defID, let dev = outputDevices.first(where: { $0.id == defID }) {
            return dev.name
        }
        return outputDevices.first?.name ?? L10n.tr("mac.device.default_speaker")
    }

    private func matchesProjectKey(_ storedKey: String?, against projectIDOrKey: String) -> Bool {
        guard let storedKey else { return false }
        if storedKey == projectIDOrKey { return true }
        if let resolved = resolveProject(matching: projectIDOrKey) {
            return storedKey == resolved.instanceKey || storedKey == resolved.projectId
        }
        return false
    }

    func isSeparating(projectID: String) -> Bool {
        matchesProjectKey(separatingProjectID, against: projectID)
    }

    func isCancellingEcho(projectID: String) -> Bool {
        matchesProjectKey(echoProjectID, against: projectID)
    }

    func isPolishing(projectID: String) -> Bool {
        matchesProjectKey(polishingProjectID, against: projectID)
    }

    func isProcessing(projectID: String) -> Bool {
        isSeparating(projectID: projectID)
            || isCancellingEcho(projectID: projectID)
            || isPolishing(projectID: projectID)
            || matchesProjectKey(exportingProjectID, against: projectID)
            || matchesProjectKey(vinylExportingProjectID, against: projectID)
    }

    var isAnyAIBusyForSelectedProject: Bool {
        guard let project = selectedProject else { return false }
        return isSeparating(projectID: project.instanceKey)
            || isCancellingEcho(projectID: project.instanceKey)
            || isPolishing(projectID: project.instanceKey)
    }

    var selectedProjectEchoResult: EchoCancellationResult? {
        guard let project = selectedProject else { return nil }
        return lastEchoResults[project.instanceKey] ?? lastEchoResults[project.projectId]
    }

    var selectedProjectEchoUsedAI: Bool {
        guard let project = selectedProject else { return false }
        return lastEchoUsedAI[project.instanceKey] ?? lastEchoUsedAI[project.projectId] ?? false
    }

    var selectedProjectEchoUsedDFNet3: Bool {
        guard let project = selectedProject else { return false }
        return lastEchoUsedDFNet3[project.instanceKey] ?? lastEchoUsedDFNet3[project.projectId] ?? false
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

    var activeModelSheetEntry: ModelPackCatalogEntry {
        switch activeModelSheetPackID {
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

    var activeModelSheetState: ModelPackInstallState {
        switch activeModelSheetPackID {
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

    var activeModelSheetMetadata: InstalledModelPackMeta? {
        switch activeModelSheetPackID {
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
        guard !hasBootstrapped && !disableAutoBootstrapForTesting else { return }
        hasBootstrapped = true
        installEngineCallbacks()
        ensureProjectsDirectoryExists()
        refreshDevices()
        refreshRunningApps()
        refreshModelPackState()
        reloadProjects(selecting: nil)
        refreshStorageUsage()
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
        trimSaveDebounceTask?.cancel()
        trimSaveDebounceTask = nil
        vinylExportTask?.cancel()
        vinylExportTask = nil
        vinylExportingProjectID = nil
        isExportingVinylVideo = false
        modelDownloadTask?.cancel()
        modelDownloadTask = nil
        engine.setDeviceListChangeHandler(nil)
        if let observer = appActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            appActiveObserver = nil
        }
        pendingDeviceRefreshAfterRecording = false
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
        storageUsageTask?.cancel()
        storageUsageTask = nil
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

        mixPlayer.unload()
        isPlaying = false

        // SG-001: Preserve active or in-flight recordings on window close / app quit.
        // Never call sink.cancel() on shutdown; finalize synchronously or wait for in-flight finish.
        if let sink = activeRecorderSink {
            activeRecorderSink = nil
            let timing = engine.stopRecording()
            let inputs = SingeeCore.AlignmentInputs(
                mode: timing.mode.coreMode,
                inputLatencyMs: timing.inputLatencyMs,
                outputLatencyMs: timing.outputLatencyMs,
                tapToMixLatencyMs: timing.tapToMixLatencyMs,
                streamStartDeltaMs: timing.streamStartDeltaMs
            )
            let offsetMs = SingeeCore.computeAlignmentOffsetMs(inputs: inputs)
            _ = try? sink.finish(alignmentOffsetMs: offsetMs)
        } else if let pending = inFlightRecordingFinalize {
            inFlightRecordingFinalize = nil
            _ = try? pending.sink.finish(alignmentOffsetMs: pending.offsetMs)
        }

        if engine.telemetry().isMonitoring {
            engine.stopMonitoring()
        }
        telemetry = engine.telemetry()
    }

    /// Test hook allowing screenshot/UI tests to render `MacMainView` with synthetic fixtures
    /// without `onAppear { store.bootstrap() }` reading real user recordings from Application Support.
    internal func markBootstrappedForTesting() {
        hasBootstrapped = true
        disableAutoBootstrapForTesting = true
    }

    /// Test hook allowing unit tests to attach an active recording sink without opening hardware audio units.
    func attachActiveRecordingForTesting(sink: AppleRecorderPcmSink) {
        activeRecorderSink = sink
    }

    /// Test hook allowing unit tests to attach an in-flight finalizing recording sink (mid-save shutdown test).
    func attachInFlightFinalizeForTesting(sink: AppleRecorderPcmSink, offsetMs: Double = 0.0) {
        inFlightRecordingFinalize = (sink: sink, offsetMs: offsetMs)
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
            telemetry = engine.telemetry()
        }
        activeTab = tab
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

    func setEchoUseAIResidualCleanup(_ enabled: Bool) {
        echoUseAIResidualCleanup = enabled
        UserDefaults.standard.set(enabled, forKey: SingeePreferenceKeys.echoUseAIResidualCleanup)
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

    func handleRecoveryAction(_ action: SingeeRecoveryAction) {
        switch action {
        case .openSettings:
            break
        case let .openSystemPrivacy(pane):
            let urlString: String = switch pane {
            case .microphone:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            case .screenCapture:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            case .audioCapture:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
            }
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        case let .downloadModelPack(id):
            feedback.resolve(issueID: FeedbackIssueID.modelPackMissing)
            openModelPackSheet(packID: id)
        case let .retry(token):
            let handler = recoveryRetryHandlers[token]
            handler?()
        case .reconnectAudioDevice:
            feedback.resolve(issueID: FeedbackIssueID.audioDevice)
            refreshDevices()
            applyHealthSnapshot(engine.healthSnapshot())
        }
    }

    private func registerRetryHandler(_ handler: @escaping () -> Void) -> String {
        let token = UUID().uuidString
        recoveryRetryHandlers[token] = handler
        return token
    }

    private func clearActiveIssues() {
        recoveryRetryHandlers.removeAll()
        for issue in feedback.issues {
            feedback.resolve(issueID: issue.id)
        }
    }

    func refreshLocalizedIdleStrings() {
        if !isSeparatingStem {
            stemStatusText = ""
        }
        if !isCancellingEcho {
            echoStatusText = ""
        }
        if !isCalibratingSpeaker {
            speakerCalibrationStatusText = ""
        }
        if !feedback.issues.isEmpty {
            clearActiveIssues()
        }
    }

    // MARK: - Devices & Running Apps

    /// Auto-pairs Bluetooth headphone output with a 48 kHz non-Bluetooth microphone whenever
    /// available (matching iOS A2DP behavior) so macOS `bluetoothaudiod` does not downgrade
    /// the headphone output and system BGM capture into 16/24 kHz HFP call mode.
    static func resolvedInputDeviceIDForRoute(
        currentInputID: AudioObjectID?,
        currentOutput: AudioDeviceInfo?,
        inputDevices: [AudioDeviceInfo],
        preferredNonBluetoothMic: AudioDeviceInfo?,
        defaultInputID: AudioObjectID?,
        userExplicitlyChoseBluetoothInput: Bool
    ) -> AudioObjectID? {
        let validCurrent = currentInputID.flatMap { id in
            inputDevices.first(where: { $0.id == id })
        }
        let fallback = validCurrent
            ?? defaultInputID.flatMap { id in inputDevices.first(where: { $0.id == id }) }
            ?? inputDevices.first

        if let out = currentOutput,
           out.isBluetooth,
           !userExplicitlyChoseBluetoothInput,
           let nonBtMic = preferredNonBluetoothMic,
           fallback?.isBluetooth ?? true
        {
            return nonBtMic.id
        }
        return fallback?.id
    }

    private func currentHealthSnapshot(
        inputID: AudioObjectID? = nil,
        outputID: AudioObjectID? = nil
    ) -> HardwareHealthSnapshot {
        if let provider = healthSnapshotProvider {
            return provider(inputID ?? selectedInputID, outputID ?? selectedOutputID, selectedMode)
        }
        return engine.healthSnapshot()
    }

    func refreshDevices() {
        inputDevices = inputDevicesProvider?() ?? engine.listInputDevices()
        outputDevices = outputDevicesProvider?() ?? engine.listOutputDevices()
        preferredNonBluetoothMic = Self.resolvePreferredNonBluetoothMic(from: inputDevices)

        let sysDefaultInID = defaultInputDeviceIDProvider?() ?? engine.defaultInputDeviceID()
        let sysDefaultOutID = defaultOutputDeviceIDProvider?() ?? engine.defaultOutputDeviceID()

        let osDefaultOutChanged = lastObservedSystemDefaultOutputID != nil
            && sysDefaultOutID != nil
            && sysDefaultOutID != lastObservedSystemDefaultOutputID
        let osDefaultInChanged = lastObservedSystemDefaultInputID != nil
            && sysDefaultInID != nil
            && sysDefaultInID != lastObservedSystemDefaultInputID

        lastObservedSystemDefaultOutputID = sysDefaultOutID
        lastObservedSystemDefaultInputID = sysDefaultInID

        if osDefaultOutChanged {
            followsSystemDefaultOutput = true
        }
        if osDefaultInChanged {
            followsSystemDefaultInput = true
            userExplicitlyChoseBluetoothInput = false
        }

        let preSnapshot = currentHealthSnapshot()
        let previousOutputID = selectedOutputID
        let previousInputID = selectedInputID

        let desiredOutputID: AudioObjectID?
        if followsSystemDefaultOutput {
            desiredOutputID = sysDefaultOutID.flatMap { id in
                outputDevices.first(where: { $0.id == id })?.id
            } ?? outputDevices.first?.id
        } else if let currentOutput = selectedOutputID,
                  outputDevices.contains(where: { $0.id == currentOutput })
        {
            desiredOutputID = currentOutput
        } else {
            followsSystemDefaultOutput = true
            desiredOutputID = sysDefaultOutID.flatMap { id in
                outputDevices.first(where: { $0.id == id })?.id
            } ?? outputDevices.first?.id
        }
        selectedOutputID = desiredOutputID

        let resolvedOutDevice = desiredOutputID.flatMap { id in
            outputDevices.first(where: { $0.id == id })
        } ?? preSnapshot.outputDevice

        if !followsSystemDefaultInput,
           let currentInput = selectedInputID,
           !inputDevices.contains(where: { $0.id == currentInput })
        {
            followsSystemDefaultInput = true
            userExplicitlyChoseBluetoothInput = false
        }

        let desiredInputID = Self.resolvedInputDeviceIDForRoute(
            currentInputID: followsSystemDefaultInput ? nil : selectedInputID,
            currentOutput: resolvedOutDevice,
            inputDevices: inputDevices,
            preferredNonBluetoothMic: preferredNonBluetoothMic,
            defaultInputID: sysDefaultInID ?? preSnapshot.inputDevice?.id,
            userExplicitlyChoseBluetoothInput: userExplicitlyChoseBluetoothInput
        )
        selectedInputID = desiredInputID

        let inputChanged = desiredInputID != previousInputID || desiredInputID != preSnapshot.inputDevice?.id
        let outputChanged = desiredOutputID != previousOutputID || desiredOutputID != preSnapshot.outputDevice?.id
        let outputTraitsChanged = resolvedOutDevice?.isBuiltInSpeaker != preSnapshot.isBuiltInSpeakerOutput
            || resolvedOutDevice?.isBluetooth != preSnapshot.isBluetoothOutput
            || (resolvedOutDevice?.nominalSampleRate ?? 0) != (preSnapshot.outputDevice?.nominalSampleRate ?? 0)

        if !isRecording && (inputChanged || outputChanged || outputTraitsChanged) {
            if healthSnapshotProvider == nil {
                try? engine.selectDevices(inputID: selectedInputID, outputID: selectedOutputID)
            }
        }
        applyHealthSnapshot(currentHealthSnapshot(inputID: selectedInputID, outputID: selectedOutputID))
        refreshActiveAcousticProfile()
    }

    func refreshRunningApps() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let rawApps = runningAppsProvider?() ?? engine.listRunningAudioApps()
        runningApps = rawApps.filter { $0.pid != myPID }

        if case let .specificApp(objectID) = tapTarget {
            if let matched = runningApps.first(where: { $0.id == objectID }) {
                selectedSpecificAppName = matched.name
                feedback.resolve(issueID: FeedbackIssueID.tapTargetMissing)
                if !isRecording && isMonitoring
                    && (selectedMode == .systemPassthrough || selectedMode == .systemManagedMix)
                {
                    try? engine.setMode(selectedMode, target: .specificApp(objectID))
                }
            } else if !isRecording {
                // SG-004: Keep the user's `.specificApp` selection; NEVER silently widen to all system audio.
                if selectedMode == .systemPassthrough || selectedMode == .systemManagedMix {
                    if isMonitoring {
                        engine.stopMonitoring()
                        stopTelemetryLoop()
                        telemetry = engine.telemetry()
                    }
                    feedback.raise(
                        SingeeIssue(
                            id: FeedbackIssueID.tapTargetMissing,
                            severity: .warning,
                            title: L10n.tr("mac.err.tap_target_missing")
                        )
                    )
                }
            }
        } else {
            selectedSpecificAppName = nil
            feedback.resolve(issueID: FeedbackIssueID.tapTargetMissing)
        }
    }

    func switchToPreferredNonBluetoothMic() {
        guard !isRecording else {
            setError(L10n.tr("mac.err.device_locked_while_recording"))
            return
        }
        if inputDevices.isEmpty {
            refreshDevices()
        }
        guard let target = preferredNonBluetoothMic else {
            setError(L10n.tr("mac.err.no_non_bt_mic"))
            return
        }
        selectInputDevice(target.id)
    }

    func selectSystemDefaultInput() {
        guard !isRecording else {
            setError(L10n.tr("mac.err.device_locked_while_recording"))
            return
        }
        followsSystemDefaultInput = true
        userExplicitlyChoseBluetoothInput = false
        refreshDevices()
        telemetry = engine.telemetry()
        feedback.resolve(issueID: FeedbackIssueID.audioDevice)
    }

    func selectSystemDefaultOutput() {
        guard !isRecording else {
            setError(L10n.tr("mac.err.device_locked_while_recording"))
            return
        }
        followsSystemDefaultOutput = true
        refreshDevices()
        telemetry = engine.telemetry()
        feedback.resolve(issueID: FeedbackIssueID.audioDevice)
    }

    func selectInputDevice(_ inputID: AudioObjectID?) {
        guard !isRecording else {
            setError(L10n.tr("mac.err.device_locked_while_recording"))
            return
        }
        guard let inputID else {
            selectSystemDefaultInput()
            return
        }
        let chosenIsBluetooth = inputDevices.first(where: { $0.id == inputID })?.isBluetooth ?? false
        if inputID == selectedInputID && !followsSystemDefaultInput { return }
        do {
            if healthSnapshotProvider == nil {
                try engine.selectDevices(inputID: inputID, outputID: selectedOutputID)
            }
            followsSystemDefaultInput = false
            selectedInputID = inputID
            userExplicitlyChoseBluetoothInput = chosenIsBluetooth
            applyHealthSnapshot(currentHealthSnapshot(inputID: inputID, outputID: selectedOutputID))
            telemetry = engine.telemetry()
            refreshActiveAcousticProfile()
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

    func selectOutputDevice(_ outputID: AudioObjectID?) {
        guard !isRecording else {
            setError(L10n.tr("mac.err.device_locked_while_recording"))
            return
        }
        guard let outputID else {
            selectSystemDefaultOutput()
            return
        }
        if outputID == selectedOutputID && !followsSystemDefaultOutput { return }
        let chosenOut = outputDevices.first(where: { $0.id == outputID })
        let effectiveInputID = Self.resolvedInputDeviceIDForRoute(
            currentInputID: followsSystemDefaultInput ? nil : selectedInputID,
            currentOutput: chosenOut,
            inputDevices: inputDevices,
            preferredNonBluetoothMic: preferredNonBluetoothMic,
            defaultInputID: defaultInputDeviceIDProvider?() ?? engine.defaultInputDeviceID() ?? selectedInputID,
            userExplicitlyChoseBluetoothInput: userExplicitlyChoseBluetoothInput
        )
        do {
            if healthSnapshotProvider == nil {
                try engine.selectDevices(inputID: effectiveInputID, outputID: outputID)
            }
            followsSystemDefaultOutput = false
            selectedInputID = effectiveInputID
            selectedOutputID = outputID
            applyHealthSnapshot(currentHealthSnapshot(inputID: effectiveInputID, outputID: outputID))
            telemetry = engine.telemetry()
            refreshActiveAcousticProfile()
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

    // MARK: - Accompaniment Mode & Tap Target

    func switchMode(_ mode: MacAccompanimentMode) {
        guard mode != selectedMode else { return }
        guard !isRecording else {
            setError(L10n.tr("feedback.issue.mode_locked_recording"))
            return
        }
        guard availableModes.contains(mode) else {
            setError(L10n.tr("mac.err.mode_unsupported"))
            return
        }
        applyModeAndTarget(mode: mode, target: tapTarget)
    }

    func switchTapTarget(_ target: TapTargetSelection) {
        guard !isRecording else {
            setError(L10n.tr("mac.err.tap_target_locked_while_recording"))
            return
        }
        applyModeAndTarget(mode: selectedMode, target: target)
    }

    func switchTapTargetByAppID(_ appID: AudioObjectID?) {
        let target: TapTargetSelection
        if let appID {
            target = .specificApp(appID)
            if let matched = runningApps.first(where: { $0.id == appID }) {
                selectedSpecificAppName = matched.name
            }
        } else {
            target = .allSystemExcludingSelf
            selectedSpecificAppName = nil
            feedback.resolve(issueID: FeedbackIssueID.tapTargetMissing)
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
            setError(L10n.tr("feedback.issue.mode_switch_failed"))
            return
        }

        do {
            try engine.setMode(mode, target: target)
            selectedMode = mode
            tapTarget = target
            if case let .specificApp(appID) = target,
               let matched = runningApps.first(where: { $0.id == appID })
            {
                selectedSpecificAppName = matched.name
                feedback.resolve(issueID: FeedbackIssueID.tapTargetMissing)
            } else if case .allSystemExcludingSelf = target {
                selectedSpecificAppName = nil
                feedback.resolve(issueID: FeedbackIssueID.tapTargetMissing)
            }
            applyHealthSnapshot(engine.healthSnapshot())
            telemetry = engine.telemetry()
            feedback.resolve(issueID: FeedbackIssueID.modeSwitch)
        } catch where !isMonitoring && mode == .systemManagedMix
            && error == .tapSafety(.selfProcessObjectUnavailable)
        {
            selectedMode = mode
            tapTarget = target
            if case let .specificApp(appID) = target,
               let matched = runningApps.first(where: { $0.id == appID })
            {
                selectedSpecificAppName = matched.name
                feedback.resolve(issueID: FeedbackIssueID.tapTargetMissing)
            } else if case .allSystemExcludingSelf = target {
                selectedSpecificAppName = nil
                feedback.resolve(issueID: FeedbackIssueID.tapTargetMissing)
            }
            setInfo(L10n.tr("mac.info.managed_mix_deferred"))
        } catch {
            let recovery: SingeeRecoveryAction = if case .tapSafety(.permissionDeniedOrSilent) = error {
                .openSystemPrivacy(.audioCapture)
            } else {
                .reconnectAudioDevice
            }
            feedback.raise(
                SingeeIssue(
                    id: FeedbackIssueID.modeSwitch,
                    severity: .error,
                    title: Self.describeEngineError(error),
                    recovery: recovery
                )
            )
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
            setError(L10n.tr("mac.err.file_locked_while_recording"))
            return
        }
        guard !isSeparatingLoadedFile else {
            setError(L10n.tr("mac.err.file_locked_while_separating"))
            return
        }
        let panel = NSOpenPanel()
        panel.title = L10n.tr("mac.panel.choose_accompaniment")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let durationSec = try engine.loadAccompanimentFile(url: url)
            loadedOriginalFileURL = url
            loadedActiveEngineFileURL = url
            loadedFileUsingInstrumental = false
            loadedFileName = url.lastPathComponent
            loadedFileDurationSec = durationSec
            applyModeAndTarget(mode: .filePlayback, target: tapTarget)
            if feedback.issues.isEmpty {
                setInfo(L10n.fmt("mac.info.file_loaded", Self.formatDuration(seconds: durationSec)))
            }
        } catch {
            setError(Self.describeEngineError(error))
        }
    }

    internal func loadAccompanimentFileForTesting(
        originalURL: URL,
        instrumentalURL: URL? = nil
    ) throws {
        let activeURL = instrumentalURL ?? originalURL
        let durationSec = try engine.loadAccompanimentFile(url: activeURL)
        loadedOriginalFileURL = originalURL
        loadedActiveEngineFileURL = activeURL
        loadedFileUsingInstrumental = (instrumentalURL != nil)
        loadedFileName = originalURL.lastPathComponent
        loadedFileDurationSec = durationSec
        selectedMode = .filePlayback
    }

    func loadDemoAccompaniment() {
        guard !isRecording else {
            setError(L10n.tr("mac.err.file_locked_while_recording"))
            return
        }
        guard !isSeparatingLoadedFile else {
            setError(L10n.tr("mac.err.file_locked_while_separating"))
            return
        }
        demoLoadTask?.cancel()
        demoLoadTask = Task { @MainActor [weak self] in
            defer { self?.demoLoadTask = nil }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try DemoAccompanimentGenerator.ensureDemoTrackURL()
                }.value
                try Task.checkCancellation()
                guard let self else { return }
                guard !self.isRecording else {
                    self.setError(L10n.tr("mac.err.file_locked_while_recording"))
                    return
                }
                guard !self.isSeparatingLoadedFile else {
                    self.setError(L10n.tr("mac.err.file_locked_while_separating"))
                    return
                }
                let durationSec = try self.engine.loadAccompanimentFile(url: url)
                self.loadedOriginalFileURL = url
                self.loadedActiveEngineFileURL = url
                self.loadedFileUsingInstrumental = false
                self.loadedFileName = DemoAccompanimentGenerator.displayName
                self.loadedFileDurationSec = durationSec
                self.applyModeAndTarget(mode: .filePlayback, target: self.tapTarget)
                if self.feedback.issues.isEmpty {
                    self.setInfo(L10n.fmt("mac.info.demo_loaded", Self.formatDuration(seconds: durationSec)))
                }
            } catch is CancellationError {
                return
            } catch let error as MacAudioEngineError {
                self?.setError(Self.describeEngineError(error))
            } catch {
                self?.setError(error.localizedDescription)
            }
        }
    }

    // MARK: - Monitor Controls

    func setMonitorEnabled(_ enabled: Bool) {
        if enabled && health.monitoringLockedOff {
            monitorEnabled = false
            engine.setMonitorEnabled(false)
            setInfo(L10n.tr("mac.info.monitor_locked_speaker"))
            return
        }
        if !health.monitoringLockedOff && !(health.isBluetoothOutput || health.isBluetoothInput) {
            preferredHeadphoneMonitorEnabled = enabled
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
        setInfo(L10n.tr("mac.info.emergency_mute_cleared"))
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
                setError(L10n.tr("mac.err.stop_recording_before_monitor_off"))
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
                    title: L10n.tr("mac.err.mic_permission_denied"),
                    recovery: .openSystemPrivacy(.microphone)
                )
            )
            return
        }

        applyHealthSnapshot(engine.healthSnapshot())
        applyMonitorSettingsToEngine()

        do {
            try startEngineWithSelectedMode()
            applyHealthSnapshot(engine.healthSnapshot())
            applyMonitorSettingsToEngine()
            telemetry = engine.telemetry()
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
            setError(L10n.tr("mac.err.record_blocked_while_separating"))
            return
        }
        if selectedMode == .filePlayback
            && (loadedFileName == nil || loadedOriginalFileURL == nil || !engine.hasLoadedAccompanimentFile)
        {
            setError(L10n.tr("mac.err.record_needs_file"))
            return
        }
        if (selectedMode == .systemPassthrough || selectedMode == .systemManagedMix),
           case .specificApp = tapTarget
        {
            refreshRunningApps()
            if isSelectedTapTargetMissing {
                feedback.raise(
                    SingeeIssue(
                        id: FeedbackIssueID.tapTargetMissing,
                        severity: .warning,
                        title: L10n.tr("mac.err.tap_target_missing")
                    )
                )
                return
            }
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
                    title: L10n.tr("mac.err.mic_permission_denied"),
                    recovery: .openSystemPrivacy(.microphone)
                )
            )
            return
        }

        guard ensureProjectsDirectoryExists() else {
            setError(L10n.tr("mac.err.projects_dir_create_failed"))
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
            setError(L10n.tr("mac.err.recorder_init_failed"))
            return
        }

        let sink = AppleRecorderPcmSink(recorder: recorder)
        do {
            try engine.startRecording(sink: sink)
            activeRecorderSink = sink
            telemetry = engine.telemetry()
            resetWaveforms()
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
        isFinishingRecording = true
        defer { isFinishingRecording = false }

        let timing = engine.stopRecording()
        let sink = activeRecorderSink
        activeRecorderSink = nil
        engine.stopMonitoring()
        stopTelemetryLoop()
        telemetry = engine.telemetry()
        if pendingDeviceRefreshAfterRecording {
            pendingDeviceRefreshAfterRecording = false
            refreshDevices()
            refreshRunningApps()
        }

        guard let sink else { return }

        let inputs = SingeeCore.AlignmentInputs(
            mode: timing.mode.coreMode,
            inputLatencyMs: timing.inputLatencyMs,
            outputLatencyMs: timing.outputLatencyMs,
            tapToMixLatencyMs: timing.tapToMixLatencyMs,
            streamStartDeltaMs: timing.streamStartDeltaMs
        )
        let offsetMs = SingeeCore.computeAlignmentOffsetMs(inputs: inputs)

        inFlightRecordingFinalize = (sink: sink, offsetMs: offsetMs)
        defer { inFlightRecordingFinalize = nil }

        do {
            let summary = try await Task.detached(priority: .userInitiated) {
                try sink.finish(alignmentOffsetMs: offsetMs)
            }.value

            reloadProjects(selecting: summary.instanceKey)
            activeTab = .projects
            if sink.hadWriteError {
                feedback.presentFatal(
                    SingeeFatalAlert(
                        id: "recording_write_error",
                        title: L10n.tr("mac.err.recording_saved_with_write_error"),
                        message: L10n.tr("feedback.fatal.recording_write_error_detail")
                    )
                )
            } else if !summary.hasBgm {
                setInfo(L10n.tr("mac.info.recording_saved_vocal_only"), kind: .success)
            } else {
                setInfo(L10n.fmt("mac.info.recording_saved_aligned", Self.formatSignedMs(summary.alignmentOffsetMs)), kind: .success)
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
                    title: L10n.tr("mac.err.recording_save_failed"),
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

    private func resetWaveforms() {
        vocalWaveHistory = Array(repeating: 0, count: Self.waveHistoryCapacity)
        bgmWaveHistory = Array(repeating: 0, count: Self.waveHistoryCapacity)
    }

    private func applyHealthSnapshot(_ snapshot: HardwareHealthSnapshot) {
        let wasLockedOff = health.monitoringLockedOff
        let hasBluetooth = snapshot.isBluetoothOutput || snapshot.isBluetoothInput
        let switchedToBluetooth = hasBluetooth && !lastRouteHadBluetooth
        let leftBluetooth = !hasBluetooth && lastRouteHadBluetooth
        lastOutputWasBluetooth = snapshot.isBluetoothOutput
        lastRouteHadBluetooth = hasBluetooth
        health = snapshot
        if snapshot.monitoringLockedOff || switchedToBluetooth {
            if monitorEnabled {
                monitorEnabled = false
            }
            engine.setMonitorEnabled(false)
        } else if (wasLockedOff || leftBluetooth) && !snapshot.monitoringLockedOff && !hasBluetooth {
            monitorEnabled = preferredHeadphoneMonitorEnabled
            engine.setMonitorEnabled(preferredHeadphoneMonitorEnabled)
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
                if lhs.projectId != rhs.projectId {
                    return lhs.projectId > rhs.projectId
                }
                return lhs.bundlePath < rhs.bundlePath
            }

            let targetID = preferredID ?? selectedProjectID
            if let resolved = resolveProject(matching: targetID) {
                selectProject(id: resolved.instanceKey, reloadPlayer: true)
            } else if let first = projects.first {
                selectProject(id: first.instanceKey, reloadPlayer: true)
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
            setError(L10n.tr("mac.err.projects_load_failed"))
        }
    }

    func selectProject(id: String?, reloadPlayer: Bool = true) {
        let resolvedTarget = resolveProject(matching: id)
        let normalizedID = resolvedTarget?.instanceKey ?? id
        if !reloadPlayer && normalizedID == selectedProjectID { return }
        if normalizedID != selectedProjectID {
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
        selectedProjectID = normalizedID
        lastExportRecord = nil
        lastExportedURL = nil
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
            mixIncludeBgm = false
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
        mixIncludeBgm = project.hasBgm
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
            // SG-014: Clear previous project media on load failure so play/scrub can never
            // operate on a previous project's tracks while a broken project is selected.
            mixPlayer.unload()
            isPlayerReady = false
            isPlaying = false
            playbackTime = 0
            playbackDuration = 0
            setError(L10n.tr("mac.err.player_load_failed"))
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
            if let index = projects.firstIndex(where: { $0.instanceKey == updated.instanceKey }) {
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
                setInfo(L10n.tr("mac.info.mix_saved"))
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
            if let idx = projects.firstIndex(where: { $0.instanceKey == updated.instanceKey }) {
                projects[idx] = updated
            }
            mixTrimStartSec = max(0, updated.trimStartMs / 1_000.0)
            mixTrimEndSec = updated.trimEndMs.map { max(0, $0 / 1_000.0) }
        } catch {
            // Keep UI responsive; non-fatal if cancelled mid-edit.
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
            setError(L10n.tr("mac.err.playback_blocked_while_recording"))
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
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self else { break }

                let withinSeekGrace: Bool = if let lastSeekAt = self.lastSeekAt {
                    (ContinuousClock.now - lastSeekAt) < .milliseconds(100)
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

    func exportSelectedProject(format: MacExportFormat, destinationURL overrideURL: URL? = nil) async {
        guard let project = selectedProject,
              !isProcessing(projectID: project.instanceKey),
              !isExporting
        else { return }

        flushPendingMixSaveIfNeeded()

        let destinationURL: URL
        if let overrideURL {
            destinationURL = overrideURL
        } else {
            let panel = NSSavePanel()
            panel.title = L10n.tr("action.export")
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            let fileStem = Self.safeExportFileStem(Self.projectTitle(project), fallback: project.projectId)
            panel.nameFieldStringValue = "\(fileStem).\(format.fileExtension)"
            panel.allowedContentTypes = [format.contentType]

            guard panel.runModal() == .OK, let pickedURL = panel.url else { return }
            destinationURL = pickedURL
        }

        if AppleAudioExporter.isInsideSingeeBundle(destinationURL) {
            setError(L10n.fmt("feedback.issue.export_failed_detail", Self.describeBridgeError(.InvalidArgument)))
            return
        }

        let projectKey = project.instanceKey
        exportingProjectID = projectKey
        lastExportRecord = nil
        lastExportedURL = nil
        defer {
            if exportingProjectID == projectKey {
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
                        .appendingPathComponent("singee-export-\(UUID().uuidString).wav")
                    defer { try? fileManager.removeItem(at: tempWavURL) }
                    let exportResult = try SingeeCore.exportMixWav(
                        bundlePath: bundlePath,
                        outputWavPath: tempWavURL.path(percentEncoded: false),
                        request: request
                    )
                    // SG-003: Never delete an existing destination M4A before transcoding succeeds;
                    // MacAudioExporter writes to a compact unique temp file, fsyncs, and renames atomically.
                    try MacAudioExporter.transcodeWavToM4A(
                        wavURL: tempWavURL,
                        outputURL: destinationURL,
                        bitRate: 256_000
                    )
                    return exportResult
                }
            }.value

            lastExportRecord = LastExportRecord(
                format: format,
                durationMs: result.durationMs,
                sampleRateHz: result.sampleRateHz,
                peakLinear: result.peakLinear,
                truePeakLinear: result.truePeakLinear
            )
            lastExportedURL = destinationURL
            recoveryRetryHandlers.removeAll()
            feedback.resolve(issueID: FeedbackIssueID.exportFailed)
            setInfo(L10n.tr("mac.info.export_success"), kind: .success)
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
                    title: L10n.tr("mac.err.export_failed"),
                    recovery: .retry(token: token)
                )
            )
        }
    }

    func cancelVinylVideoExport() {
        vinylExportTask?.cancel()
        vinylExportTask = nil
    }

    func exportVinylVideoForSelectedProject(coverImageData: Data?, promptForDestination: Bool = true) async -> URL? {
        guard let project = selectedProject,
              !isProcessing(projectID: project.instanceKey),
              !isExporting,
              !isExportingVinylVideo
        else { return nil }

        flushPendingMixSaveIfNeeded()
        trimSaveDebounceTask?.cancel()
        trimSaveDebounceTask = nil
        persistSelectedProjectTrim()

        let displayTitle = SingeeProjectTitleFormatter.displayTitle(Self.projectTitle(project))
        let fileStem = Self.safeExportFileStem(Self.projectTitle(project), fallback: project.projectId)
        let destinationURL: URL
        if promptForDestination {
            let panel = NSSavePanel()
            panel.title = L10n.tr("shared.vinyl.export_title")
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            panel.nameFieldStringValue = "\(fileStem)-vinyl.mp4"
            panel.allowedContentTypes = [.mpeg4Movie]
            guard panel.runModal() == .OK, let picked = panel.url else { return nil }
            destinationURL = picked
        } else {
            let exportsDir = projectsDirectoryURL.deletingLastPathComponent()
                .appendingPathComponent("Exports", isDirectory: true)
            try? FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)
            destinationURL = exportsDir.appendingPathComponent("\(fileStem)-vinyl.mp4")
        }

        if AppleAudioExporter.isInsideSingeeBundle(destinationURL) {
            setError(L10n.tr("shared.vinyl.export_failed"))
            return nil
        }

        isExportingVinylVideo = true
        vinylExportingProjectID = project.instanceKey
        vinylExportProgress = 0.01
        lastExportedVinylURL = nil
        defer {
            isExportingVinylVideo = false
            vinylExportingProjectID = nil
            vinylExportTask = nil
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
            let tempWav = fm.temporaryDirectory.appendingPathComponent("singee-vinyl-src-\(UUID().uuidString).wav")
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
            lastExportedURL = url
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
        guard let project = resolveProject(matching: id) else { return }
        let projectKey = project.instanceKey
        guard !isProcessing(projectID: projectKey) else {
            setError(L10n.tr("mac.projects.header.delete_busy_help"))
            return
        }

        let wasSelected = isProjectSelected(project)
        let nextPreferredID: String?
        if wasSelected {
            alignmentDebounceTask?.cancel()
            alignmentDebounceTask = nil
            mixSaveDebounceTask?.cancel()
            mixSaveDebounceTask = nil
            stopPlayback()
            mixPlayer.unload()
            if let index = projects.firstIndex(where: { $0.instanceKey == projectKey }) {
                if index + 1 < projects.count {
                    nextPreferredID = projects[index + 1].instanceKey
                } else if index > 0 {
                    nextPreferredID = projects[index - 1].instanceKey
                } else {
                    nextPreferredID = nil
                }
            } else {
                nextPreferredID = nil
            }
            selectedProjectID = nil
            lastExportRecord = nil
            lastExportedURL = nil
        } else {
            nextPreferredID = selectedProjectID
        }

        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        do {
            try FileManager.default.trashItem(at: bundleURL, resultingItemURL: nil)
            lastEchoResults.removeValue(forKey: projectKey)
            lastPolishResults.removeValue(forKey: projectKey)
            musicAnalysisCache.removeValue(forKey: projectKey)
            musicAnalysisSourceTag.removeValue(forKey: projectKey)
            pendingAutoPolishProjectIDs.remove(projectKey)
            lastEchoUsedAI.removeValue(forKey: projectKey)
            lastEchoUsedDFNet3.removeValue(forKey: projectKey)
            if wasSelected {
                reloadProjects(selecting: nextPreferredID)
            } else {
                projects.removeAll { $0.instanceKey == projectKey }
                refreshStorageUsage()
            }
            setInfo(L10n.tr("mac.info.project_trashed"))
        } catch {
            if wasSelected {
                reloadProjects(selecting: projectKey)
            }
            setError(L10n.tr("mac.err.project_trash_failed"))
        }
    }

    @discardableResult
    func renameProject(id: String, newName: String) -> Bool {
        guard let project = resolveProject(matching: id) else { return false }
        let projectKey = project.instanceKey
        guard exportingProjectID != projectKey && exportingProjectID != project.projectId else {
            setError(L10n.tr("mac.err.rename_blocked_while_exporting"))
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
            if let index = projects.firstIndex(where: { $0.instanceKey == projectKey }) {
                projects[index] = updated
            }
            setInfo(L10n.tr("feedback.toast.project_renamed"))
            return true
        } catch let error as SingeeCore.BridgeError {
            setError(L10n.fmt("feedback.issue.rename_failed_detail", Self.describeBridgeError(error)))
            return false
        } catch {
            setError(L10n.tr("mac.err.rename_failed"))
            return false
        }
    }

    func revealProjectInFinder(id: String) {
        guard let project = resolveProject(matching: id) else { return }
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

    func openModelPackSheet(packID: String? = nil, pendingAction: PendingAIAction? = nil) {
        feedback.resolve(issueID: FeedbackIssueID.modelPackMissing)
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
        acceptModelPackLicenses(ids: [activeModelSheetEntry.id])
    }

    func acceptLicense(for packID: String) {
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
                requestSeparateSelectedProjectBgm()
            case .separateLoadedFile:
                requestSeparateLoadedFile()
            case .processAllSelectedProject:
                requestProcessAllAIForSelectedProject()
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

    func downloadActiveModelPack() {
        downloadModelPacks(ids: [activeModelSheetEntry.id])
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
            setModelPackState(.downloading(progress: 0.02), for: first.id)
        }

        let manager = modelPackManager
        modelDownloadTask?.cancel()
        modelDownloadTask = Task { @MainActor [weak self] in
            defer {
                self?.isImportingModelPack = false
                self?.modelDownloadTask = nil
            }
            do {
                for entry in downloadable {
                    try Task.checkCancellation()
                    self?.setModelPackState(.downloading(progress: 0.02), for: entry.id)
                    let packID = entry.id
                    _ = try await manager.downloadModelPack(
                        for: entry,
                        acceptLicense: false
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.isImportingModelPack else { return }
                            self.setModelPackState(.downloading(progress: progress), for: packID)
                        }
                    }
                    self?.refreshModelPackState()
                }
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
        refreshModelPackState()
    }

    func importLocalStemPack() async {
        await importLocalActiveModelPack()
    }

    func importLocalModelPack(for packID: String) async {
        activeModelSheetPackID = packID
        await importLocalActiveModelPack()
    }

    func importLocalActiveModelPack() async {
        guard !isImportingModelPack else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.tr("mac.panel.import_model_pack")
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
        removeModelPacks(ids: [activeModelSheetEntry.id])
    }

    func removeModelPack(id: String) {
        removeModelPacks(ids: [id])
    }

    func removeVoxGlueBundle() {
        removeModelPacks(ids: voxGluePackIDs)
    }

    func removeModelPacks(ids: [String]) {
        guard !isBusyProcessingAudio && !isImportingModelPack else {
            modelPackErrorMessage = L10n.tr("mac.err.model_remove_busy")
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
                setInfo(L10n.fmt("mac.info.model_removed", label))
            }
        } catch {
            modelPackErrorMessage = Self.describeModelPackError(error)
        }
    }

    func requestProcessAllAIForSelectedProject() {
        guard let project = selectedProject else { return }
        guard exportingProjectID != project.projectId else { return }
        if supportsCoreAI {
            if project.hasBgm && !stemPackState.isReady {
                openModelPackSheet(packID: stemPackEntry.id, pendingAction: .processAllSelectedProject)
                return
            }
            if denoisePackState == .installedPendingLicense {
                openModelPackSheet(packID: denoisePackEntry.id, pendingAction: .processAllSelectedProject)
                return
            }
            if fcpePackState == .installedPendingLicense {
                openModelPackSheet(packID: fcpePackEntry.id, pendingAction: .processAllSelectedProject)
                return
            }
            if voxtunePackState == .installedPendingLicense {
                openModelPackSheet(packID: voxtunePackEntry.id, pendingAction: .processAllSelectedProject)
                return
            }
            if voxglueDfnet3PackState == .installedPendingLicense {
                openModelPackSheet(packID: voxglueDfnet3PackEntry.id, pendingAction: .processAllSelectedProject)
                return
            }
            if voxglueGeneralPackState == .installedPendingLicense {
                openModelPackSheet(packID: voxglueGeneralPackEntry.id, pendingAction: .processAllSelectedProject)
                return
            }
        }
        pendingAutoPolishProjectIDs.insert(project.projectId)

        if project.hasBgm {
            // Sequence BGM vocal removal strictly before OfflineEchoCanceller so both never
            // race on `render_cache/bgm_inst.wav` or stack >4.5 GB of concurrent CoreAI tensors.
            let needsBgmFirst = supportsCoreAI
                && stemPackState.isReady
                && !isSeparatingStem
                && !project.hasBgmInstrumental
            if needsBgmFirst {
                pendingAutoEchoProjectIDs.insert(project.projectId)
                requestSeparateSelectedProjectBgm()
            } else if !isCancellingEcho {
                extractCleanVocalForSelectedProject()
            } else {
                pendingAutoPolishProjectIDs.remove(project.projectId)
            }
        } else {
            if supportsCoreAI && denoisePackState.isReady && !isCancellingEcho {
                extractCleanVocalForSelectedProject()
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
                    self.stemStatusText = L10n.tr("mac.progress.waiting_model")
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
                    L10n.fmt("mac.info.stem_done_project", String(format: "%.1f", result.elapsedSeconds))
                )
            } catch is CancellationError {
                self?.pendingAutoEchoProjectIDs.remove(projectID)
                self?.pendingAutoPolishProjectIDs.remove(projectID)
                self?.setInfo(L10n.tr("feedback.toast.stem_cancelled"))
            } catch {
                self?.setError(L10n.fmt("feedback.issue.stem_failed", Self.describeStemError(error)))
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
            if let index = projects.firstIndex(where: { $0.instanceKey == updated.instanceKey }) {
                projects[index] = updated
            }
            loadSelectedProjectIntoPlayer()
            setInfo(L10n.tr("mac.info.stem_cache_cleared"))
        } catch {
            setError(L10n.tr("mac.err.stem_cache_clear_failed"))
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
                loadedActiveEngineFileURL = cacheURL
                loadedFileDurationSec = durationSec
                loadedFileUsingInstrumental = true
                setInfo(L10n.tr("feedback.toast.switched_cached_instrumental"))
                return
            } catch {
                try? FileManager.default.removeItem(at: cacheURL)
            }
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

            let onWaitForGate: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeStemJobID == jobID else { return }
                    self.stemStatusText = L10n.tr("mac.progress.waiting_model")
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
                self.loadedActiveEngineFileURL = cacheURL
                self.loadedFileDurationSec = durationSec
                self.loadedFileUsingInstrumental = true
                self.setInfo(
                    L10n.fmt("mac.info.stem_done_file", String(format: "%.1f", result.elapsedSeconds))
                )
            } catch is CancellationError {
                self?.setInfo(L10n.tr("mac.info.stem_file_cancelled"))
            } catch let error as MacAudioEngineError {
                self?.setError(L10n.fmt("mac.err.stem_file_load_failed_reason", Self.describeEngineError(error)))
            } catch {
                self?.setError(L10n.fmt("mac.err.stem_file_failed_reason", Self.describeStemError(error)))
            }
        }
    }

    func restoreOriginalLoadedFile() {
        guard !isRecording, !isSeparatingLoadedFile, let url = loadedOriginalFileURL else { return }
        do {
            let durationSec = try engine.loadAccompanimentFile(url: url)
            loadedActiveEngineFileURL = url
            loadedFileDurationSec = durationSec
            loadedFileUsingInstrumental = false
            setInfo(L10n.tr("mac.info.loaded_file_restored"))
        } catch {
            setError(Self.describeEngineError(error))
        }
    }

    func extractCleanVocalForSelectedProject() {
        guard let project = selectedProject else { return }
        extractCleanVocal(for: project)
    }

    private func extractCleanVocal(for project: SingeeCore.ProjectSummary) {
        guard !isCancellingEcho,
              exportingProjectID != project.projectId
        else { return }
        if isPlaying {
            stopPlayback()
        }

        let hasBgm = project.hasBgm
        let readyStemModelURL: URL?
        let readyStemConfigURL: URL?
        if hasBgm, echoUseAIResidualCleanup, supportsCoreAI, case let .ready(modelURL, configURL) = stemPackState {
            readyStemModelURL = modelURL
            readyStemConfigURL = configURL
        } else {
            readyStemModelURL = nil
            readyStemConfigURL = nil
        }

        let readyDenoiseModelURL: URL?
        let readyDenoiseConfigURL: URL?
        let allowDenoise = !hasBgm || echoUseAIResidualCleanup
        if allowDenoise, supportsCoreAI, case let .ready(modelURL, configURL) = denoisePackState {
            readyDenoiseModelURL = modelURL
            readyDenoiseConfigURL = configURL
        } else {
            readyDenoiseModelURL = nil
            readyDenoiseConfigURL = nil
        }

        if !hasBgm && readyDenoiseModelURL == nil {
            maybeRunPendingAutoPolish(for: project.projectId)
            return
        }

        let projectID = project.projectId
        let bundlePath = project.bundlePath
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
        let acousticProfile = activeAcousticProfile
            ?? SpeakerAcousticProfileStore.latestProfile(directoryURL: acousticProfilesDirectoryURL)
        let canceller = echoCanceller
        let separator = stemSeparator
        let denoiser = vocalDenoiser
        let inferenceGate = coreAIGate
        let jobID = UUID()
        let gate = AppleProgressGate()

        echoProjectID = projectID
        activeEchoJobID = jobID
        echoProgress = 0
        echoStatusText = L10n.tr("mac.progress.echo.reading_tracks")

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
                let base: Double = if !hasBgm { 0.0 } else if hasMDX { stage2End } else { stage1End }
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
                    self.echoStatusText = L10n.tr("stage.ai.waiting_coreai")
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

                // Vocal-only take: direct DeepFilterNet3 enhancement on vocal_raw.wav.
                if !hasBgm {
                    guard let dfModelURL = readyDenoiseModelURL else {
                        return EchoExtractionOutcome(
                            result: nil,
                            didUseMDX: false,
                            didUseDFNet3: false,
                            aiFallbackSkipped: false,
                            denoisedWithoutBleed: false,
                            vocalOnlyDenoised: false
                        )
                    }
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
                        result: nil,
                        didUseMDX: false,
                        didUseDFNet3: true,
                        aiFallbackSkipped: false,
                        denoisedWithoutBleed: false,
                        vocalOnlyDenoised: true
                    )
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
                            denoisedWithoutBleed: true,
                            vocalOnlyDenoised: false
                        )
                    }
                    return EchoExtractionOutcome(
                        result: aecResult,
                        didUseMDX: false,
                        didUseDFNet3: false,
                        aiFallbackSkipped: false,
                        denoisedWithoutBleed: false,
                        vocalOnlyDenoised: false
                    )
                }

                if !hasAnyNeuralStage {
                    return EchoExtractionOutcome(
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

                if let result = outcome.result {
                    if !result.detectedBleed && !outcome.denoisedWithoutBleed {
                        self.lastEchoResults[projectID] = result
                        self.lastEchoUsedAI[projectID] = false
                        self.lastEchoUsedDFNet3[projectID] = false
                        self.setInfo(
                            L10n.fmt("mac.info.echo_no_bleed", String(format: "%.1f", result.peakZScore))
                        )
                        return
                    }
                    self.lastEchoResults[projectID] = result
                } else if !outcome.vocalOnlyDenoised {
                    return
                }

                // Reload fresh metadata from disk so a concurrent BGM-separation save is never overwritten.
                let reloaded = try SingeeCore.loadProject(bundlePath: bundlePath)
                if let index = self.projects.firstIndex(where: { $0.projectId == projectID }) {
                    self.projects[index] = reloaded
                }
                self.lastEchoUsedAI[projectID] = outcome.didUseAI
                self.lastEchoUsedDFNet3[projectID] = outcome.didUseDFNet3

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

                if outcome.vocalOnlyDenoised || outcome.denoisedWithoutBleed {
                    self.setInfo(L10n.tr("mac.info.echo_denoised_no_bleed"))
                } else if let result = outcome.result {
                    let erleText = String(format: "%.1f", result.erleDb)
                    let delayText = String(format: "%+.1f", result.estimatedDelayMs)
                    if outcome.didUseMDX && outcome.didUseDFNet3 {
                        self.setInfo(L10n.fmt("mac.info.echo_done_triple_ai", erleText, delayText))
                    } else if outcome.didUseDFNet3 {
                        self.setInfo(L10n.fmt("mac.info.echo_done_dfnet3", erleText, delayText))
                    } else if outcome.didUseMDX {
                        self.setInfo(L10n.fmt("mac.info.echo_done_mdx", erleText, delayText))
                    } else if outcome.aiFallbackSkipped {
                        self.setInfo(L10n.fmt("mac.info.echo_done_ai_skipped", erleText, delayText))
                    } else {
                        self.setInfo(L10n.fmt("mac.info.echo_done_dsp", erleText, delayText))
                    }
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
            if let index = projects.firstIndex(where: { $0.instanceKey == updated.instanceKey }) {
                projects[index] = updated
            }
            loadSelectedProjectIntoPlayer()
            setInfo(L10n.tr("mac.info.clean_vocal_cache_cleared"))
        } catch {
            setError(L10n.tr("mac.err.clean_vocal_cache_clear_failed"))
        }
    }

    func applyEstimatedEchoDelayAsAlignment() {
        guard let result = selectedProjectEchoResult, result.detectedBleed else { return }
        updateMixAlignmentOffsetMs(-result.estimatedDelayMs, immediate: true)
        setInfo(L10n.fmt("mac.info.echo_delay_applied", String(format: "%+.0f", -result.estimatedDelayMs)))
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
        setInfo(L10n.tr("mac.info.calibration_cleared"))
    }

    func cancelSpeakerAcousticCalibration() {
        calibrationTask?.cancel()
    }

    internal struct SpeakerCalibrationRestoreSnapshot {
        let prevMode: MacAccompanimentMode
        let prevMonitor: Bool
        let prevBgmGain: Float
        let prevTapTarget: TapTargetSelection
        let prevOriginalURL: URL?
        let prevActiveFileURL: URL?
        let prevFileName: String?
        let prevUsingInstrumental: Bool
        let prevWasMonitoring: Bool
    }

    internal func snapshotPreCalibrationState() -> SpeakerCalibrationRestoreSnapshot {
        let prevOriginalURL = loadedOriginalFileURL
        let prevUsingInstrumental = loadedFileUsingInstrumental
        let prevActiveFileURL: URL? = loadedActiveEngineFileURL
            ?? (prevUsingInstrumental ? prevOriginalURL.map(makeSeparatedCacheURL(for:)) : prevOriginalURL)
        return SpeakerCalibrationRestoreSnapshot(
            prevMode: selectedMode,
            prevMonitor: monitorEnabled,
            prevBgmGain: bgmMonitorGain,
            prevTapTarget: tapTarget,
            prevOriginalURL: prevOriginalURL,
            prevActiveFileURL: prevActiveFileURL,
            prevFileName: loadedFileName,
            prevUsingInstrumental: prevUsingInstrumental,
            prevWasMonitoring: engine.telemetry().isMonitoring
        )
    }

    internal func restoreAfterSpeakerCalibration(
        snapshot: SpeakerCalibrationRestoreSnapshot,
        startedRecording: Bool
    ) {
        if startedRecording {
            _ = engine.stopRecording()
        }
        if !snapshot.prevWasMonitoring && engine.telemetry().isMonitoring {
            engine.stopMonitoring()
        }
        engine.setMonitorEnabled(snapshot.prevMonitor)
        engine.setBgmMonitorGain(snapshot.prevBgmGain)
        try? engine.setMode(snapshot.prevMode, target: snapshot.prevTapTarget)

        // SG-012: Always clear the calibration stimulus before restoring pre-calibration media so
        // the sweep stimulus can never remain loaded on error or missing source file.
        engine.unloadAccompanimentFile()

        if let prevActiveFileURL = snapshot.prevActiveFileURL {
            let originalExists = snapshot.prevOriginalURL.map {
                FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
            } ?? true
            let activeExists = FileManager.default.fileExists(atPath: prevActiveFileURL.path(percentEncoded: false))
            if originalExists && activeExists {
                do {
                    let durationSec = try engine.loadAccompanimentFile(url: prevActiveFileURL)
                    loadedOriginalFileURL = snapshot.prevOriginalURL
                    loadedActiveEngineFileURL = prevActiveFileURL
                    loadedFileName = snapshot.prevFileName
                    loadedFileDurationSec = durationSec
                    loadedFileUsingInstrumental = snapshot.prevUsingInstrumental
                } catch {
                    clearLoadedAccompanimentAfterRestoreFailure()
                }
            } else {
                clearLoadedAccompanimentAfterRestoreFailure()
            }
        } else {
            loadedOriginalFileURL = nil
            loadedActiveEngineFileURL = nil
            loadedFileName = nil
            loadedFileDurationSec = nil
            loadedFileUsingInstrumental = false
        }

        isCalibratingSpeaker = false
        speakerCalibrationProgress = 0
        speakerCalibrationStatusText = ""
        calibrationTask = nil
        telemetry = engine.telemetry()
    }

    private func clearLoadedAccompanimentAfterRestoreFailure() {
        engine.unloadAccompanimentFile()
        loadedOriginalFileURL = nil
        loadedActiveEngineFileURL = nil
        loadedFileName = nil
        loadedFileDurationSec = nil
        loadedFileUsingInstrumental = false
        let message = L10n.tr("mac.err.calibration_restore_file_failed")
        speakerCalibrationErrorMessage = message
        setError(message)
    }

    func startSpeakerAcousticCalibration() {
        guard !isRecording, !isBusyProcessingAudio else { return }
        if inputDevices.isEmpty || outputDevices.isEmpty {
            refreshDevices()
        }
        guard let fingerprint = currentDevicePairFingerprint() else {
            speakerCalibrationErrorMessage = L10n.tr("mac.err.calibration_no_devices")
            return
        }
        if isPlaying {
            stopPlayback()
        }
        speakerCalibrationErrorMessage = nil
        isCalibratingSpeaker = true
        speakerCalibrationProgress = 0
        speakerCalibrationStatusText = L10n.tr("mac.progress.calibration.preparing")

        let snapshot = snapshotPreCalibrationState()
        let profilesDir = acousticProfilesDirectoryURL
        let eng = engine

        calibrationTask = Task { @MainActor [weak self] in
            var startedRecording = false
            let tempStimulusURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("singee-calib-\(UUID().uuidString).wav")

            defer {
                try? FileManager.default.removeItem(at: tempStimulusURL)
                if let self {
                    self.restoreAfterSpeakerCalibration(
                        snapshot: snapshot,
                        startedRecording: startedRecording
                    )
                } else {
                    if startedRecording {
                        _ = eng.stopRecording()
                    }
                    if !snapshot.prevWasMonitoring && eng.telemetry().isMonitoring {
                        eng.stopMonitoring()
                    }
                    eng.setMonitorEnabled(snapshot.prevMonitor)
                    eng.setBgmMonitorGain(snapshot.prevBgmGain)
                    try? eng.setMode(snapshot.prevMode, target: snapshot.prevTapTarget)
                    eng.unloadAccompanimentFile()
                }
            }

            do {
                let granted = await eng.requestMicrophoneAccess()
                guard granted else {
                    self?.speakerCalibrationErrorMessage = L10n.tr("mac.err.calibration_mic_denied")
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
                            self.speakerCalibrationStatusText = L10n.tr("mac.progress.calibration.noise_floor")
                        } else if elapsed < 10.0 {
                            self.speakerCalibrationStatusText = L10n.tr("mac.progress.calibration.sweep")
                        } else {
                            self.speakerCalibrationStatusText = L10n.tr("mac.progress.calibration.nonlinear")
                        }
                    }
                    try await Task.sleep(for: .milliseconds(80))
                }
                try Task.checkCancellation()

                _ = eng.stopRecording()
                startedRecording = false

                self?.speakerCalibrationProgress = 0.88
                self?.speakerCalibrationStatusText = L10n.tr("mac.progress.calibration.training")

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
                    L10n.fmt(
                        "mac.info.calibration_done",
                        String(format: "%.1f", profile.summary.erleTotalDb),
                        String(format: "%.1f", profile.summary.nominalDelayMs),
                        String(format: "%.1f", profile.summary.micNoiseFloorDbfs)
                    )
                )
            } catch is CancellationError {
                self?.speakerCalibrationErrorMessage = nil
                self?.setInfo(L10n.tr("mac.info.calibration_cancelled"))
            } catch let error as EchoCancellationError {
                self?.speakerCalibrationErrorMessage = L10n.fmt(
                    "mac.err.calibration_failed_reason",
                    Self.describeEchoError(error)
                )
            } catch let error as MacAudioEngineError {
                self?.speakerCalibrationErrorMessage = Self.describeEngineError(error)
            } catch {
                self?.speakerCalibrationErrorMessage = L10n.tr("mac.err.calibration_failed")
            }
        }
    }

    // MARK: - Vocal Auto-Tune & Studio Polish (Phase 2)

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
            setError(L10n.tr("mac.err.hot_swap_vocal_failed"))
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
            if let index = projects.firstIndex(where: { $0.instanceKey == updated.instanceKey }) {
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
                if let index = projects.firstIndex(where: { $0.instanceKey == updated.instanceKey }) {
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
        guard let project = selectedProject else { return }
        polishGenerationTracker.bump(bundlePath: project.bundlePath)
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
                    "mac.info.auto_balance_done",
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
        polishTask?.cancel()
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
                if let index = self.projects.firstIndex(where: { $0.instanceKey == result.summary.instanceKey }) {
                    self.projects[index] = result.summary
                }
                if self.isProjectSelected(result.summary) {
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
                        let beforeText = String(format: "%.0f", result.medianAbsCentsBefore)
                        let afterText = String(format: "%.0f", result.medianAbsCentsAfter)
                        let secText = String(format: "%.2f", Double(result.renderDurationMs) / 1_000.0)
                        if usedVoxGlue {
                            self.setInfo(L10n.fmt("mac.info.polish_done_voxglue", keyText, beforeText, afterText, secText))
                        } else {
                            self.setInfo(L10n.fmt("mac.info.polish_done", keyText, beforeText, afterText, secText))
                        }
                    } else if forceAutoBalance {
                        self.setInfo(
                            L10n.fmt(
                                "mac.info.auto_balance_done",
                                Self.formatSignedDb(self.mixVocalGainDb),
                                Self.formatSignedDb(self.mixBgmGainDb)
                            )
                        )
                    }
                } else if autoBalanceIfDefault
                    && abs(result.summary.vocalGainDb) < 0.05
                    && abs(result.summary.bgmGainDb) < 0.05
                {
                    do {
                        let saved = try SingeeCore.saveProjectMix(
                            bundlePath: bundlePath,
                            vocalGainDb: (result.recommendedVocalGainDb * 2).rounded() / 2,
                            bgmGainDb: (result.recommendedBgmGainDb * 2).rounded() / 2,
                            alignmentOffsetMs: result.summary.alignmentOffsetMs,
                            originalVocalMix: Self.normalizeUnit(result.summary.originalVocalMix, defaultValue: 1.0),
                            useCleanVocal: result.summary.useCleanVocal
                        )
                        if let index = self.projects.firstIndex(where: { $0.instanceKey == saved.instanceKey }) {
                            self.projects[index] = saved
                        }
                    } catch let error as SingeeCore.BridgeError {
                        self.setError(L10n.fmt("feedback.issue.save_mix_detail", Self.describeBridgeError(error)))
                    } catch {
                        self.setError(L10n.tr("feedback.issue.save_mix_failed"))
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

    static let pitchClassNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    static func formatKeyLabel(root: UInt8?, scale: SingeeCore.MusicalScale) -> String {
        if scale == .chromatic {
            return L10n.tr("editor.scale.chromatic")
        }
        guard let root else { return L10n.tr("mac.polish.key.auto") }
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
            || combined.contains("\u{5185}\u{7F6E}")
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

    static func formatTruePeakDbtp(_ linear: Float) -> String {
        guard linear > 0.00001 else { return "-∞ dBTP" }
        return String(format: "%.1f dBTP", 20.0 * log10(Double(linear)))
    }

    static func formatExportPeakSummary(samplePeakLinear: Float, truePeakLinear: Float) -> String {
        "\(formatPeakDbfs(samplePeakLinear)) / \(formatTruePeakDbtp(truePeakLinear))"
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
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    static func formatCreatedAt(_ isoString: String) -> String {
        guard let date = isoFormatterWithFraction.date(from: isoString)
            ?? isoFormatterStandard.date(from: isoString)
        else {
            return isoString
        }
        return createdAtDisplayFormatter.string(from: date)
    }

    static func describeEngineError(_ error: MacAudioEngineError) -> String {
        switch error {
        case .noInputDevice:
            return L10n.tr("mac.err.engine.no_input")
        case .noOutputDevice:
            return L10n.tr("mac.err.engine.no_output")
        case .modeLockedWhileRecording:
            return L10n.tr("feedback.issue.mode_locked_recording")
        case .microphonePermissionDenied:
            return L10n.tr("mac.err.mic_permission_denied")
        case let .tapSafety(safety):
            switch safety {
            case .selfProcessObjectUnavailable:
                return L10n.tr("mac.err.engine.tap_self_unavailable")
            case .selfProcessInTargetList:
                return L10n.tr("mac.err.engine.tap_self_in_target")
            case .permissionDeniedOrSilent:
                return L10n.tr("mac.err.engine.tap_permission")
            }
        case let .coreAudioFailure(status):
            return L10n.fmt("mac.err.engine.coreaudio_failure", String(status))
        case .invalidState:
            return L10n.tr("mac.err.engine.invalid_state")
        case .fileLoadFailed:
            return L10n.tr("mac.err.engine.file_load_failed")
        }
    }

    static func describeBridgeError(_ error: SingeeCore.BridgeError) -> String {
        switch error {
        case .InvalidArgument:
            return L10n.tr("mac.err.bridge.invalid_argument")
        case .InvalidState:
            return L10n.tr("mac.err.bridge.invalid_state")
        case .UnsupportedCapability:
            return L10n.tr("feedback.error.unsupported_capability")
        case .SelfExclusionRequired:
            return L10n.tr("mac.err.bridge.self_exclusion_required")
        case .PermissionDenied:
            return L10n.tr("mac.err.bridge.permission_denied")
        case .IoFailure:
            return L10n.tr("mac.err.bridge.io_failure")
        case .SchemaMismatch:
            return L10n.tr("mac.err.bridge.schema_mismatch")
        case .LockedWhileRecording:
            return L10n.tr("feedback.issue.mode_locked_recording")
        }
    }

    private static func describeStemProgress(_ progress: Double) -> String {
        if progress < 0.12 {
            return L10n.tr("stage.ai.loading_coreai")
        }
        if progress < 0.92 {
            return L10n.fmt("stage.ai.separating_progress", String(Int((progress * 100.0).rounded())))
        }
        return L10n.tr("stage.ai.writing_cache")
    }

    private static func describeEchoStage1Progress(stage: Double, overall: Double) -> String {
        if stage < 0.06 {
            return L10n.tr("mac.progress.echo.reading_tracks")
        }
        if stage < 0.16 {
            return L10n.tr("mac.progress.echo.detecting_delay")
        }
        if stage < 0.94 {
            return L10n.fmt("mac.progress.echo.cancelling", String(Int((overall * 100.0).rounded())))
        }
        return L10n.tr("mac.progress.echo.saving_stage1")
    }

    private static func describeEchoStage2Progress(stage: Double, overall: Double) -> String {
        if stage < 0.12 {
            return L10n.tr("mac.progress.echo.loading_stem")
        }
        if stage < 0.92 {
            return L10n.fmt("stage.ai.removing_residual", String(Int((overall * 100.0).rounded())))
        }
        return L10n.tr("mac.progress.echo.handoff")
    }

    private static func describeEchoStage3Progress(stage: Double, overall: Double) -> String {
        if stage < 0.12 {
            return L10n.tr("mac.progress.echo.loading_dfnet3")
        }
        if stage < 0.92 {
            return L10n.fmt("mac.progress.echo.running_dfnet3", String(Int((overall * 100.0).rounded())))
        }
        return L10n.tr("mac.progress.echo.writing_cache")
    }

    private static func describeModelPackError(_ error: Error) -> String {
        guard let packError = error as? ModelPackError else {
            return L10n.tr("mac.err.pack.generic")
        }
        switch packError {
        case .unknownPack:
            return L10n.tr("mac.err.pack.unknown")
        case .invalidArchiveOrBundle:
            return L10n.tr("mac.err.pack.invalid_bundle")
        case .checksumMismatch:
            return L10n.tr("mac.err.pack.checksum_mismatch")
        case .downloadUnavailable:
            return L10n.tr("mac.err.pack.download_unavailable")
        case .downloadFailed:
            return L10n.tr("mac.err.pack.download_failed")
        case .ioFailure:
            return L10n.tr("mac.err.pack.io_failure")
        }
    }

    private static func describeStemError(_ error: Error) -> String {
        if let stemError = error as? StemSeparationError {
            switch stemError {
            case .unsupportedOnSimulator:
                return L10n.tr("mac.err.stem.unsupported_simulator")
            case .modelLoadFailed:
                return L10n.tr("mac.err.stem.model_load_failed")
            case .invalidAudio:
                return L10n.tr("mac.err.stem.invalid_audio")
            case .invalidConfig:
                return L10n.tr("mac.err.stem.invalid_config")
            case .inferenceFailed:
                return L10n.tr("feedback.issue.stem_inference_failed")
            case .ioFailure:
                return L10n.tr("mac.err.stem.io_failure")
            }
        }
        if let bridgeError = error as? SingeeCore.BridgeError {
            return describeBridgeError(bridgeError)
        }
        return L10n.tr("mac.err.stem.generic")
    }

    static func describeEchoError(_ error: Error) -> String {
        if let echoError = error as? EchoCancellationError {
            switch echoError {
            case .invalidAudio:
                return L10n.tr("mac.err.echo.invalid_audio")
            case .ioFailure:
                return L10n.tr("mac.err.echo.io_failure")
            }
        }
        if let denoiseError = error as? VocalDenoiseError {
            switch denoiseError {
            case .unsupportedOnSimulator:
                return L10n.tr("mac.err.stem.unsupported_simulator")
            case .modelLoadFailed:
                return L10n.tr("mac.err.stem.model_load_failed")
            case .invalidAudio:
                return L10n.tr("mac.err.echo.invalid_audio")
            case .invalidConfig:
                return L10n.tr("mac.err.stem.invalid_config")
            case .inferenceFailed:
                return L10n.tr("feedback.issue.stem_inference_failed")
            case .ioFailure:
                return L10n.tr("mac.err.echo.io_failure")
            }
        }
        if let stemError = error as? StemSeparationError {
            return describeStemError(stemError)
        }
        if let bridgeError = error as? SingeeCore.BridgeError {
            return describeBridgeError(bridgeError)
        }
        return L10n.tr("mac.err.echo.generic")
    }
}

extension MacAccompanimentMode {
    var compactSegmentTitle: String {
        switch self {
        case .systemPassthrough:
            L10n.tr("mac.mode.passthrough_short")
        case .systemManagedMix:
            L10n.tr("mac.mode.managed_mix_short")
        case .filePlayback:
            L10n.tr("mac.mode.file_playback_short")
        }
    }

    var localizedTitle: String {
        switch self {
        case .systemPassthrough:
            L10n.tr("record.mode.system_passthrough")
        case .systemManagedMix:
            L10n.tr("record.mode.managed_mix_short")
        case .filePlayback:
            L10n.tr("mac.mode.file_playback")
        }
    }

    var localizedSummary: String {
        switch self {
        case .systemPassthrough:
            L10n.tr("mac.mode.passthrough_summary")
        case .systemManagedMix:
            L10n.tr("mac.mode.managed_mix_summary")
        case .filePlayback:
            L10n.tr("mac.mode.file_playback_summary")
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
            L10n.tr("record.mode.system_passthrough")
        case .systemManagedMix:
            L10n.tr("record.mode.managed_mix_short")
        case .filePlayback:
            L10n.tr("mac.mode.file_playback")
        case .replaykitBroadcast:
            L10n.tr("mac.mode.replaykit_broadcast")
        case .externalMixVocalOnly:
            L10n.tr("mac.mode.vocal_only")
        }
    }
}
#endif
