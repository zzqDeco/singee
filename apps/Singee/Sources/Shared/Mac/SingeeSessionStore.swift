// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import Foundation
import Observation
import SingeeApple
import SingeeCore
import UniformTypeIdentifiers

/// Top-level workspace destinations in the macOS Phase 1 UI.
enum MacWorkspaceTab: String, Hashable, CaseIterable, Identifiable, Sendable {
    case record
    case projects

    var id: Self { self }

    var title: String {
        switch self {
        case .record:
            "录音"
        case .projects:
            "作品与导出"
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
    private let bridge: any UniffiBridge

    private var activeRecorderSink: RecorderPcmSink?
    private var telemetryTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var alignmentDebounceTask: Task<Void, Never>?
    private var hasBootstrapped = false
    private var isTransitioningAudio = false
    private var healthPollCounter = 0
    private var lastOutputWasBluetooth = false

    // MARK: - Navigation & Status

    var activeTab: MacWorkspaceTab = .record
    var bannerMessage: String?
    var bannerIsError = false
    var isFinishingRecording = false
    var isExporting = false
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
    var mixIncludeBgm = true
    var selectedExportFormat: MacExportFormat = .m4a
    var isPlaying = false
    var playbackTime: Double = 0
    var playbackDuration: Double = 0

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
        self.projectsDirectoryURL = appSupport
            .appendingPathComponent("Singee", isDirectory: true)
            .appendingPathComponent("Projects", isDirectory: true)

        let rawCaps = SingeeCore.platformCapabilities(platform: .macOs)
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
        reloadProjects(selecting: nil)
    }

    func shutdown() {
        telemetryTask?.cancel()
        telemetryTask = nil
        playbackTask?.cancel()
        playbackTask = nil
        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil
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
        if activeTab == .projects && tab != .projects && isPlaying {
            stopPlayback()
        }
        if tab == .projects && !isRecording && isMonitoring {
            engine.stopMonitoring()
            stopTelemetryLoop()
            resetMeters()
            telemetry = engine.telemetry()
        }
        activeTab = tab
    }

    func dismissBanner() {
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
        let panel = NSOpenPanel()
        panel.title = "选择本地伴奏文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let durationSec = try engine.loadAccompanimentFile(url: url)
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
        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil
        selectedProjectID = id
        lastExportNotice = nil
        lastExportedURL = nil
        stopPlayback()

        guard let project = selectedProject else {
            playbackTime = 0
            playbackDuration = 0
            return
        }

        mixVocalGainDb = project.vocalGainDb
        mixBgmGainDb = project.bgmGainDb
        mixAlignmentOffsetMs = project.alignmentOffsetMs
        mixIncludeBgm = project.hasBgm
        playbackTime = 0
        let fallbackDuration = Double(max(project.vocalDurationMs, project.bgmDurationMs)) / 1_000.0
        playbackDuration = fallbackDuration

        loadSelectedProjectIntoPlayer()
    }

    private func loadSelectedProjectIntoPlayer() {
        guard let project = selectedProject else { return }
        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        let vocalURL = bundleURL.appendingPathComponent("vocal_raw.wav")
        let bgmURL = project.hasBgm ? bundleURL.appendingPathComponent("bgm_raw.wav") : nil
        do {
            try mixPlayer.load(
                vocalURL: vocalURL,
                bgmURL: bgmURL,
                alignmentOffsetMs: mixAlignmentOffsetMs
            )
            applyMixGainsToPlayer()
            let fallbackDuration = Double(max(project.vocalDurationMs, project.bgmDurationMs)) / 1_000.0
            playbackDuration = mixPlayer.duration > 0 ? mixPlayer.duration : fallbackDuration
            playbackTime = 0
        } catch {
            setError("无法载入该作品的试听音轨，请确认原始音频文件未被移动。")
        }
    }

    func updateMixVocalGainDb(_ db: Double) {
        let clamped = Self.clamp(db.isFinite ? db : 0, min: Self.minGainDb, max: Self.maxGainDb)
        let rounded = (clamped * 2).rounded() / 2
        mixVocalGainDb = rounded == 0 ? 0 : rounded
        applyMixGainsToPlayer()
    }

    func updateMixBgmGainDb(_ db: Double) {
        let clamped = Self.clamp(db.isFinite ? db : 0, min: Self.minGainDb, max: Self.maxGainDb)
        let rounded = (clamped * 2).rounded() / 2
        mixBgmGainDb = rounded == 0 ? 0 : rounded
        applyMixGainsToPlayer()
    }

    func updateMixAlignmentOffsetMs(_ ms: Double, immediate: Bool = false) {
        let rounded = ms.isFinite ? ms.rounded() : 0
        let clamped = Self.clamp(rounded, min: Self.minAlignmentOffsetMs, max: Self.maxAlignmentOffsetMs)
        let normalized = clamped == 0 ? 0 : clamped
        mixAlignmentOffsetMs = normalized
        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil

        if immediate {
            mixPlayer.setAlignmentOffsetMs(normalized)
            if mixPlayer.duration > 0 {
                playbackDuration = mixPlayer.duration
            }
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
        }
    }

    func updateMixIncludeBgm(_ include: Bool) {
        mixIncludeBgm = include
        applyMixGainsToPlayer()
    }

    private func applyMixGainsToPlayer() {
        let hasBgm = selectedProject?.hasBgm ?? false
        let vocalLinear = Self.dbToLinear(mixVocalGainDb)
        let bgmLinear = (hasBgm && mixIncludeBgm) ? Self.dbToLinear(mixBgmGainDb) : 0
        mixPlayer.setGains(vocal: vocalLinear, bgm: bgmLinear)
    }

    func saveSelectedProjectMix() {
        guard let project = selectedProject else { return }
        alignmentDebounceTask?.cancel()
        alignmentDebounceTask = nil
        let vocalGainDb = Self.clamp(mixVocalGainDb, min: Self.minGainDb, max: Self.maxGainDb)
        let bgmGainDb = Self.clamp(mixBgmGainDb, min: Self.minGainDb, max: Self.maxGainDb)
        let alignmentOffsetMs = Self.clamp(
            mixAlignmentOffsetMs,
            min: Self.minAlignmentOffsetMs,
            max: Self.maxAlignmentOffsetMs
        )

        do {
            let updated = try SingeeCore.saveProjectMix(
                bundlePath: project.bundlePath,
                vocalGainDb: vocalGainDb,
                bgmGainDb: bgmGainDb,
                alignmentOffsetMs: alignmentOffsetMs
            )
            if let index = projects.firstIndex(where: { $0.projectId == updated.projectId }) {
                projects[index] = updated
            }
            mixVocalGainDb = updated.vocalGainDb
            mixBgmGainDb = updated.bgmGainDb
            mixAlignmentOffsetMs = updated.alignmentOffsetMs
            applyMixGainsToPlayer()
            mixPlayer.setAlignmentOffsetMs(updated.alignmentOffsetMs)
            setInfo("混音参数已保存（原始干声与伴奏保持不变）。")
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
    }

    func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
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

                self.isPlaying = self.mixPlayer.isPlaying
                self.playbackTime = self.mixPlayer.currentTime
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
        guard let project = selectedProject, !isExporting else { return }

        let panel = NSSavePanel()
        panel.title = "导出作品"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = "\(project.projectId).\(format.fileExtension)"
        panel.allowedContentTypes = [format.contentType]

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        isExporting = true
        lastExportNotice = nil
        lastExportedURL = nil
        defer { isExporting = false }

        let bundlePath = project.bundlePath
        let vocalGainDb = Self.clamp(mixVocalGainDb, min: Self.minGainDb, max: Self.maxGainDb)
        let bgmGainDb = Self.clamp(mixBgmGainDb, min: Self.minGainDb, max: Self.maxGainDb)
        let alignmentOffsetMs = Self.clamp(
            mixAlignmentOffsetMs,
            min: Self.minAlignmentOffsetMs,
            max: Self.maxAlignmentOffsetMs
        )
        let includeBgm = project.hasBgm && mixIncludeBgm

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let request = SingeeCore.ExportRequest(
                    vocalGainDb: vocalGainDb,
                    bgmGainDb: bgmGainDb,
                    alignmentOffsetMs: alignmentOffsetMs,
                    includeBgm: includeBgm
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
        guard !isExporting else {
            setError("正在导出作品，请等待完成后再删除。")
            return
        }
        guard let project = projects.first(where: { $0.projectId == id }) else { return }

        let nextPreferredID: String?
        if selectedProjectID == id {
            alignmentDebounceTask?.cancel()
            alignmentDebounceTask = nil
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
            reloadProjects(selecting: nextPreferredID)
            setInfo("已将作品移至废纸篓。")
        } catch {
            reloadProjects(selecting: id)
            setError("无法将作品移至废纸篓，请检查文件权限。")
        }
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
        bannerMessage = message
        bannerIsError = false
    }

    private func setError(_ message: String) {
        bannerMessage = message
        bannerIsError = true
    }

    private static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(Swift.max(value, lower), upper)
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
}

extension MacAccompanimentMode {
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
        case .externalMixVocalOnly:
            "仅人声"
        }
    }
}
#endif
