// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SwiftUI
import UniformTypeIdentifiers

/// Touch-first iOS 27 studio recording view backed by `IOSAudioEngine` (RemoteIO + SingeeRT).
///
/// Renders ONLY iOS-capable accompaniment modes from `store.availableModes` (`file_playback`
/// and `external_mix_vocal_only`), never disabled macOS tap or process-mute placeholders.
struct IOSRecordView: View {
    let store: IOSSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var showAccompanimentImporter = false
    @State private var showMonitorSheet = false
    @State private var vocalWaveHistory: [Float] = Array(repeating: 0, count: 72)
    @State private var bgmWaveHistory: [Float] = Array(repeating: 0, count: 72)

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var modeBinding: Binding<IOSAccompanimentMode> {
        Binding(
            get: { store.selectedMode },
            set: { store.switchMode($0) }
        )
    }

    private var sampleRateLabel: String {
        let khz = store.health.sampleRateHz > 0
            ? Int((store.health.sampleRateHz / 1_000.0).rounded())
            : 48
        return "\(khz) kHz"
    }

    private var isLiveStageActive: Bool {
        store.isMonitoring || store.isRecording
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 12) {
                        routeAndModeCard
                        liveStageCard
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
                }
                .scrollBounceBehavior(.basedOnSize)

                thumbZoneStudioDock
            }
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle("录音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    appearanceMenu
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.openModelPackSheet()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "sparkles.rectangle.stack")
                            if store.pendingLicensePackCount > 0 {
                                Circle()
                                    .fill(SingeePalette.warnAmber)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 3, y: -3)
                            }
                        }
                    }
                    .accessibilityLabel("离线 AI 模型管理")
                }
            }
            .fileImporter(
                isPresented: $showAccompanimentImporter,
                allowedContentTypes: [.audio, .movie, .mpeg4Movie, .quickTimeMovie]
            ) { result in
                switch result {
                case let .success(url):
                    Task {
                        await store.loadAccompaniment(url: url)
                    }
                case .failure:
                    break
                }
            }
            .sheet(isPresented: $showMonitorSheet) {
                IOSMonitorControlsSheet(store: store)
            }
            .task(id: isLiveStageActive) {
                guard isLiveStageActive else {
                    vocalWaveHistory = Array(repeating: 0, count: 72)
                    bgmWaveHistory = Array(repeating: 0, count: 72)
                    return
                }
                while !Task.isCancelled {
                    let rawVocal = store.telemetry.vocalPeak
                    let vocalSample = min(max(rawVocal.isFinite ? rawVocal : 0, 0), 1)
                    let bgmSample: Float
                    if store.selectedMode == .filePlayback {
                        let rawBgm = store.telemetry.bgmPeak
                        bgmSample = min(max(rawBgm.isFinite ? rawBgm : 0, 0), 1)
                    } else {
                        bgmSample = 0
                    }

                    if vocalWaveHistory.count >= 72 {
                        vocalWaveHistory.removeFirst(vocalWaveHistory.count - 71)
                    }
                    vocalWaveHistory.append(vocalSample)

                    if bgmWaveHistory.count >= 72 {
                        bgmWaveHistory.removeFirst(bgmWaveHistory.count - 71)
                    }
                    bgmWaveHistory.append(bgmSample)

                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
        }
    }

    // MARK: - Appearance Toolbar Menu

    private var appearanceMenu: some View {
        Menu {
            ForEach(SingeeAppearanceMode.allCases) { mode in
                Button {
                    appearanceRaw = mode.rawValue
                } label: {
                    if currentAppearance == mode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Label(mode.title, systemImage: mode.iconName)
                    }
                }
            }
        } label: {
            Image(systemName: currentAppearance.iconName)
                .font(.body.weight(.medium))
        }
        .accessibilityLabel("外观模式")
    }

    // MARK: - Compact Route & Mode Card

    private var routeAndModeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                routeIcon
                    .foregroundStyle(routeTint)
                    .font(.subheadline.weight(.semibold))

                Text(routeDisplayLabel)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(String(format: "%.1f ms", store.health.totalRoundTripLatencyMs))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(routeTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(routeTint.opacity(0.14), in: Capsule())

                Button {
                    store.refreshHealth()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新音频路由")
            }

            if let warning = store.health.warningMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(SingeePalette.warnAmber)
                        .padding(.top, 1)
                    Text(warning)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioInset(cornerRadius: 8, padding: 8)
            }

            if store.telemetry.feedbackTripped {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.slash.fill")
                        .foregroundStyle(SingeePalette.dangerRed)
                    Text("检测到疑似啸叫，已应急静音耳返。")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(SingeePalette.dangerRed)
                    Spacer(minLength: 4)
                    Button("解除") {
                        store.clearEmergencyMute()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.dangerRed)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    SingeePalette.dangerRed.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }

            if store.availableModes.count > 1 {
                SlidingCapsuleSwitch(
                    options: store.availableModes.map { (title: $0.shortSegmentTitle, value: $0) },
                    selection: modeBinding,
                    accent: SingeePalette.vocalAccent,
                    isEnabled: !store.isRecording && !store.isLoadingAccompaniment,
                    accessibilityId: "ios-mode-switch"
                )
            }

            switch store.selectedMode {
            case .filePlayback:
                filePlaybackBar
            case .externalMixVocalOnly:
                externalMixNotice
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14, padding: 12)
    }

    private var filePlaybackBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let fileName = store.loadedFileName {
                HStack(spacing: 8) {
                    Image(systemName: "music.note")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SingeePalette.bgmAccent)
                        .frame(width: 28, height: 28)
                        .background(SingeePalette.bgmAccent.opacity(0.14), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(fileName)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            if let dur = store.loadedFileDurationSec {
                                Text(IOSSessionStore.formatDuration(seconds: dur))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if store.loadedFileUsingInstrumental {
                                Text("AI 纯伴奏")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(SingeePalette.okGreen)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(SingeePalette.okGreen.opacity(0.14), in: Capsule())
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    if store.supportsCoreAI && !store.isSeparatingLoadedFile {
                        if store.loadedFileUsingInstrumental {
                            Button {
                                Task { await store.restoreOriginalLoadedFile() }
                            } label: {
                                Label("原曲", systemImage: "arrow.uturn.backward")
                                    .font(.caption2.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isRecording)
                        } else {
                            Button {
                                store.requestSeparateLoadedFile()
                            } label: {
                                Label("AI 去原唱", systemImage: "sparkles")
                                    .font(.caption2.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(SingeePalette.bgmAccent)
                            .controlSize(.small)
                            .disabled(store.isRecording || store.isSeparatingStem)
                        }
                    }

                    Button("更换") {
                        showAccompanimentImporter = true
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording || store.isLoadingAccompaniment || store.isSeparatingLoadedFile)
                }
                .studioInset(cornerRadius: 10, padding: 9)

                if store.isSeparatingLoadedFile {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(store.stemStatusText.isEmpty ? "正在 AI 去原唱…" : store.stemStatusText)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("取消") {
                                store.cancelStemSeparation()
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(SingeePalette.dangerRed)
                        }
                        ProgressView(value: min(max(store.stemProgress, 0), 1), total: 1.0)
                            .tint(SingeePalette.bgmAccent)
                    }
                    .studioInset(cornerRadius: 10, padding: 9)
                }
            } else {
                Button {
                    showAccompanimentImporter = true
                } label: {
                    HStack(spacing: 8) {
                        if store.isLoadingAccompaniment {
                            ProgressView().controlSize(.small)
                            Text("正在解析音轨…")
                        } else {
                            Image(systemName: "folder.badge.plus")
                            Text("导入伴奏音频或视频（MP3 / WAV / M4A / MP4）")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .disabled(store.isRecording || store.isLoadingAccompaniment)
            }
        }
    }

    private var externalMixNotice: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "music.quarternote.3")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SingeePalette.vocalAccent)
            Text("后台播放 Apple Music / QQ 音乐 / 网易云，直接录制干声（建议佩戴有线耳机）。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioInset(cornerRadius: 10, padding: 9)
    }

    private var routeIcon: Image {
        switch store.health.routeKind {
        case .wiredHeadphones:
            Image(systemName: "headphones")
        case .bluetooth:
            Image(systemName: "airpodspro")
        case .builtInSpeaker:
            Image(systemName: "speaker.wave.2.fill")
        }
    }

    private var routeTint: Color {
        switch store.health.routeKind {
        case .wiredHeadphones:
            SingeePalette.okGreen
        case .bluetooth:
            SingeePalette.warnAmber
        case .builtInSpeaker:
            .secondary
        }
    }

    private var routeDisplayLabel: String {
        switch store.health.routeKind {
        case .wiredHeadphones:
            "有线耳机 · \(store.health.outputName)"
        case .bluetooth:
            "蓝牙 · \(store.health.outputName)"
        case .builtInSpeaker:
            "扬声器 · \(store.health.outputName)"
        }
    }

    // MARK: - Hero Live Dual-Track Stage

    private var liveStageCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                stageStatusPill
                Spacer(minLength: 8)
                Text(store.isRecording ? store.recordedDurationText : "00:00.0")
                    .font(.system(size: 26, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(
                        store.isRecording
                            ? SingeePalette.dangerRed
                            : (store.isMonitoring ? Color.primary : Color.secondary)
                    )
            }

            LiveStageWaveformView(
                vocalSamples: vocalWaveHistory,
                bgmSamples: bgmWaveHistory,
                isActive: isLiveStageActive,
                isRecording: store.isRecording,
                vocalLabel: "人声",
                bgmLabel: "伴奏",
                showBgmLane: store.selectedMode == .filePlayback
            )
            .frame(height: store.selectedMode == .filePlayback ? 136 : 112)

            VStack(spacing: 8) {
                compactMeterRow(
                    title: "人声",
                    level: store.telemetry.vocalPeak,
                    peakHold: store.vocalPeakHold,
                    rms: store.telemetry.vocalRms,
                    clipped: store.telemetry.vocalClipped,
                    accent: SingeePalette.vocalAccent,
                    showScaleLabels: true
                )

                if store.selectedMode == .filePlayback {
                    compactMeterRow(
                        title: "伴奏",
                        level: store.telemetry.bgmPeak,
                        peakHold: store.bgmPeakHold,
                        rms: store.telemetry.bgmRms,
                        clipped: false,
                        accent: SingeePalette.bgmAccent,
                        showScaleLabels: false
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 16, padding: 12)
    }

    private var stageStatusPill: some View {
        let (dotColor, labelText): (Color, String) = if store.isRecording {
            (SingeePalette.dangerRed, "录制中 · \(sampleRateLabel)")
        } else if store.isMonitoring {
            (SingeePalette.okGreen, "试麦监听中")
        } else {
            (.secondary, "就绪")
        }

        return HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(labelText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(store.isRecording ? SingeePalette.dangerRed : Color.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            store.isRecording
                ? SingeePalette.dangerRed.opacity(0.14)
                : SingeePalette.insetBackground(colorScheme),
            in: Capsule()
        )
    }

    private func compactMeterRow(
        title: String,
        level: Float,
        peakHold: Float,
        rms: Float,
        clipped: Bool,
        accent: Color,
        showScaleLabels: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(clipped ? SingeePalette.dangerRed : accent)
                    .frame(width: 6, height: 6)

                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if clipped {
                    Text("削波")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(SingeePalette.dangerRed)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(SingeePalette.dangerRed.opacity(0.14), in: Capsule())
                }

                Text(IOSSessionStore.formatPeakDbfs(max(level, peakHold)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            SegmentedPeakMeter(
                level: level,
                peakHold: peakHold,
                rms: rms,
                clipped: clipped,
                accent: accent,
                showScaleLabels: showScaleLabels
            )
        }
    }

    // MARK: - Thumb-Zone Studio Dock

    private var thumbZoneStudioDock: some View {
        VStack(spacing: 0) {
            Divider()

            HStack(spacing: 0) {
                // Left: Monitor toggle pill
                Button {
                    Task { await store.toggleMonitoring() }
                } label: {
                    VStack(spacing: 5) {
                        ZStack {
                            Circle()
                                .fill(
                                    store.isMonitoring
                                        ? SingeePalette.vocalAccent.opacity(0.18)
                                        : SingeePalette.insetBackground(colorScheme)
                                )
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            store.isMonitoring
                                                ? SingeePalette.vocalAccent.opacity(0.65)
                                                : SingeePalette.cardBorder(colorScheme),
                                            lineWidth: 1
                                        )
                                )
                                .frame(width: 52, height: 52)

                            Image(systemName: store.isMonitoring ? "ear.fill" : "ear")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(store.isMonitoring ? SingeePalette.vocalAccent : Color.primary)
                        }

                        Text(store.isMonitoring ? "监听中" : "试麦监听")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(store.isMonitoring ? SingeePalette.vocalAccent : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .disabled(!store.canToggleAudio || store.isRecording)
                .opacity((!store.canToggleAudio || store.isRecording) ? 0.45 : 1.0)

                // Center: Sculpted 84pt Record / Stop button
                Button {
                    Task { await store.toggleRecording() }
                } label: {
                    ZStack {
                        Circle()
                            .fill(SingeePalette.dangerRed.opacity(store.isRecording ? 0.14 : 0.08))
                            .frame(width: 84, height: 84)

                        Circle()
                            .strokeBorder(
                                SingeePalette.dangerRed.opacity(store.isRecording ? 0.65 : 0.38),
                                lineWidth: 3.5
                            )
                            .frame(width: 84, height: 84)

                        if store.isFinishingRecording {
                            ProgressView()
                                .tint(SingeePalette.dangerRed)
                        } else if store.isRecording {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(SingeePalette.dangerRed)
                                .frame(width: 30, height: 30)
                                .shadow(color: SingeePalette.dangerRed.opacity(0.45), radius: 8, y: 2)
                        } else {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [SingeePalette.vocalAccent, SingeePalette.dangerRed],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 64, height: 64)
                                .shadow(color: SingeePalette.dangerRed.opacity(0.35), radius: 8, y: 3)
                        }
                    }
                    .scaleEffect(store.isRecording ? 0.96 : 1.0)
                    .animation(.snappy(duration: 0.2), value: store.isRecording)
                }
                .buttonStyle(.plain)
                .disabled(!store.canToggleAudio)
                .accessibilityLabel(store.isRecording ? "停止录音" : "开始录音")

                // Right: Ear-return & monitor tuning sheet button
                Button {
                    showMonitorSheet = true
                } label: {
                    let monitorActive = store.monitorEnabled || store.reverbEnabled
                    VStack(spacing: 5) {
                        ZStack(alignment: .topTrailing) {
                            Circle()
                                .fill(
                                    monitorActive
                                        ? SingeePalette.bgmAccent.opacity(0.16)
                                        : SingeePalette.insetBackground(colorScheme)
                                )
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            monitorActive
                                                ? SingeePalette.bgmAccent.opacity(0.55)
                                                : SingeePalette.cardBorder(colorScheme),
                                            lineWidth: 1
                                        )
                                )
                                .frame(width: 52, height: 52)
                                .overlay {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(monitorActive ? SingeePalette.bgmAccent : Color.primary)
                                }

                            if monitorActive {
                                Circle()
                                    .fill(SingeePalette.bgmAccent)
                                    .frame(width: 9, height: 9)
                                    .offset(x: -2, y: 2)
                            }
                        }

                        Text("耳返调节")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(monitorActive ? SingeePalette.bgmAccent : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开耳返与监听调节")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .background(SingeePalette.cardBackground(colorScheme))
        }
    }
}

/// Compact medium-detent sheet for low-latency ear-return & monitor faders,
/// keeping the main recording stage clean and uncluttered.
private struct IOSMonitorControlsSheet: View {
    let store: IOSSessionStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var monitorEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.monitorEnabled },
            set: { store.setMonitorEnabled($0) }
        )
    }

    private var reverbEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.reverbEnabled },
            set: { store.setReverbEnabled($0) }
        )
    }

    private var reverbWetBinding: Binding<Double> {
        Binding(
            get: { Double(store.reverbWet) },
            set: { store.setReverbWet(Float($0)) }
        )
    }

    private var vocalGainBinding: Binding<Double> {
        Binding(
            get: { Double(store.vocalMonitorGain) },
            set: { store.setVocalMonitorGain(Float($0)) }
        )
    }

    private var bgmGainBinding: Binding<Double> {
        Binding(
            get: { Double(store.bgmMonitorGain) },
            set: { store.setBgmMonitorGain(Float($0)) }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: monitorEnabledBinding) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("实时人声耳返")
                                    .font(.subheadline.weight(.semibold))
                                Text(store.health.isWiredHeadphones ? "有线耳机已连接，推荐开启" : "建议佩戴有线耳机以获最低延迟")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tint(SingeePalette.vocalAccent)

                        Divider()

                        Toggle(isOn: reverbEnabledBinding) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("监听混响")
                                    .font(.subheadline.weight(.semibold))
                                Text("仅耳返润色，落盘干声完全无损")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tint(SingeePalette.vocalAccent)

                        if store.reverbEnabled {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("混响比例")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(Int((store.reverbWet * 100).rounded()))%")
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(SingeePalette.vocalAccent)
                                }
                                StudioFaderSlider(
                                    value: reverbWetBinding,
                                    range: 0...0.6,
                                    defaultMark: 0.18,
                                    snapEpsilon: 0.02,
                                    tint: SingeePalette.vocalAccent,
                                    isEnabled: true,
                                    accessibilityId: "ios-slider-reverb-wet",
                                    accessibilityTitle: "监听混响比例"
                                )
                            }
                            .padding(.top, 2)
                        }
                    }
                    .studioCard(cornerRadius: 14, padding: 14)

                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(SingeePalette.vocalAccent)
                                        .frame(width: 7, height: 7)
                                    Text("人声监听音量")
                                        .font(.subheadline.weight(.semibold))
                                }
                                Spacer()
                                Text("\(Int((store.vocalMonitorGain * 100).rounded()))%")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            StudioFaderSlider(
                                value: vocalGainBinding,
                                range: 0...2.0,
                                defaultMark: 1.0,
                                snapEpsilon: 0.04,
                                tint: SingeePalette.vocalAccent,
                                isEnabled: true,
                                accessibilityId: "ios-slider-vocal-monitor-gain",
                                accessibilityTitle: "人声监听音量"
                            )
                        }

                        if store.selectedMode == .filePlayback {
                            Divider()

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(SingeePalette.bgmAccent)
                                                .frame(width: 7, height: 7)
                                            Text("伴奏监听音量")
                                                .font(.subheadline.weight(.semibold))
                                        }
                                        Text("落盘伴奏保持推子前原电平")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(Int((store.bgmMonitorGain * 100).rounded()))%")
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                StudioFaderSlider(
                                    value: bgmGainBinding,
                                    range: 0...2.0,
                                    defaultMark: 1.0,
                                    snapEpsilon: 0.04,
                                    tint: SingeePalette.bgmAccent,
                                    isEnabled: true,
                                    accessibilityId: "ios-slider-bgm-monitor-gain",
                                    accessibilityTitle: "伴奏监听音量"
                                )
                            }
                        }
                    }
                    .studioCard(cornerRadius: 14, padding: 14)
                }
                .padding(16)
            }
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle("耳返与监听调节")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(currentAppearance.preferredColorScheme)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
#endif
