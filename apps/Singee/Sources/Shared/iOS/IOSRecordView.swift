// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SwiftUI
import UniformTypeIdentifiers

/// Touch-first iOS 27 studio recording view backed by `IOSAudioEngine` (RemoteIO + SingeeRT
/// + iOS 27 `ScreenCaptureKit` system audio capture).
///
/// Renders ONLY iOS-capable accompaniment modes from `store.availableModes` (`file_playback`,
/// `replaykit_broadcast`, and `external_mix_vocal_only`), and omits mobile vocal ear-return
/// controls per authoritative `PlatformCapabilities.liveVocalMonitoring == false`.
struct IOSRecordView: View {
    let store: IOSSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var showAccompanimentImporter = false
    @State private var showBgmVolumeSheet = false
    @State private var vocalWaveHistory: [Float] = Array(repeating: 0, count: 72)
    @State private var bgmWaveHistory: [Float] = Array(repeating: 0, count: 72)

    private var hasBgmCaptureLane: Bool {
        store.selectedMode == .filePlayback || store.selectedMode == .replaykitBroadcast
    }

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var sampleRateLabel: String {
        let khz = store.health.sampleRateHz > 0
            ? Int((store.health.sampleRateHz / 1_000.0).rounded())
            : 48
        return "\(khz) kHz"
    }

    private var isLiveStageActive: Bool {
        store.isMonitoring || store.isRecording || store.isSystemBroadcastActive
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
            .sheet(isPresented: $showBgmVolumeSheet) {
                IOSBgmVolumeSheet(store: store)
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
                    if hasBgmCaptureLane {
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
            HStack(spacing: 6) {
                routeIcon
                    .foregroundStyle(routeTint)
                    .font(.subheadline.weight(.semibold))

                Text(routeDisplayLabel)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Text(String(format: "%.1f ms", store.health.totalRoundTripLatencyMs))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(routeTint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(routeTint.opacity(0.14), in: Capsule())

                Button {
                    store.refreshHealth()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新音频路由")

                Spacer(minLength: 4)

                if store.availableModes.count > 1 {
                    modeSelectorMenu
                }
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

            switch store.selectedMode {
            case .filePlayback:
                filePlaybackBar
            case .replaykitBroadcast:
                systemBroadcastBar
            case .externalMixVocalOnly:
                externalMixNotice
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14, padding: 12)
    }

    private var modeSelectorMenu: some View {
        let isDefaultMode = (store.selectedMode == .replaykitBroadcast)
        let chipTitle = isDefaultMode ? "其他模式" : store.selectedMode.shortSegmentTitle
        let chipForeground: Color = isDefaultMode ? .secondary : SingeePalette.vocalAccent
        let chipBackground: Color = isDefaultMode
            ? SingeePalette.insetBackground(colorScheme)
            : SingeePalette.vocalAccent.opacity(0.14)

        return Menu {
            ForEach(store.availableModes) { mode in
                Button {
                    store.switchMode(mode)
                } label: {
                    let itemTitle = mode == .replaykitBroadcast ? "系统内录（默认）" : mode.shortSegmentTitle
                    if store.selectedMode == mode {
                        Label(itemTitle, systemImage: "checkmark")
                    } else {
                        Text(itemTitle)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(chipTitle)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(chipForeground)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(chipBackground, in: Capsule())
        }
        .disabled(store.isRecording || store.isLoadingAccompaniment)
        .opacity((store.isRecording || store.isLoadingAccompaniment) ? 0.45 : 1.0)
        .accessibilityIdentifier("ios-mode-menu")
        .accessibilityLabel("切换伴奏模式")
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

    private var systemBroadcastBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: store.isSystemBroadcastActive ? "dot.radiowaves.left.and.right" : "waveform.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(store.isSystemBroadcastActive ? SingeePalette.okGreen : SingeePalette.bgmAccent)
                    .frame(width: 28, height: 28)
                    .background(
                        (store.isSystemBroadcastActive ? SingeePalette.okGreen : SingeePalette.bgmAccent).opacity(0.14),
                        in: Circle()
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(store.isSystemBroadcastActive ? "系统内录已连接 · 48 kHz 立体声" : "等待开启系统内录")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(store.isSystemBroadcastActive ? SingeePalette.okGreen : Color.primary)
                    Text("切到音乐或视频 App 播放伴奏，后台同步分轨录制伴奏与干声。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                if store.isSystemBroadcastActive {
                    Button("停止") {
                        store.stopSystemBroadcast()
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording)
                } else {
                    Button("开启内录") {
                        store.startSystemBroadcastPicker()
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.bgmAccent)
                    .controlSize(.small)
                    .disabled(store.isRecording)
                }
            }
            .studioInset(cornerRadius: 10, padding: 9)
        }
    }

    private var externalMixNotice: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "music.quarternote.3")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SingeePalette.vocalAccent)
            Text("后台播放 Apple Music / QQ 音乐 / 网易云，直接录制干声（建议佩戴耳机防漏音）。")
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
                bgmLabel: store.selectedMode == .replaykitBroadcast ? "内录伴奏" : "伴奏",
                showBgmLane: hasBgmCaptureLane
            )
            .frame(height: hasBgmCaptureLane ? 136 : 112)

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

                if hasBgmCaptureLane {
                    compactMeterRow(
                        title: store.selectedMode == .replaykitBroadcast ? "内录伴奏" : "伴奏",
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
            (SingeePalette.okGreen, "试麦电平中")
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
                // Left: Mic level check toggle pill (vocal ear-return disabled on mobile)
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

                            Image(systemName: store.isMonitoring ? "waveform.circle.fill" : "waveform")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(store.isMonitoring ? SingeePalette.vocalAccent : Color.primary)
                        }

                        Text(store.isMonitoring ? "测电平中" : "试麦电平")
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

                // Right: Mode-specific secondary control (zero disabled placeholders)
                rightDockControl
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .background(SingeePalette.cardBackground(colorScheme))
        }
    }

    @ViewBuilder
    private var rightDockControl: some View {
        switch store.selectedMode {
        case .filePlayback:
            Button {
                showBgmVolumeSheet = true
            } label: {
                VStack(spacing: 5) {
                    Circle()
                        .fill(SingeePalette.insetBackground(colorScheme))
                        .overlay(
                            Circle()
                                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
                        )
                        .frame(width: 52, height: 52)
                        .overlay {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(SingeePalette.bgmAccent)
                        }

                    Text("伴奏音量")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("调节本地伴奏播放音量")

        case .replaykitBroadcast:
            Button {
                if store.isSystemBroadcastActive {
                    store.stopSystemBroadcast()
                } else {
                    store.startSystemBroadcastPicker()
                }
            } label: {
                let active = store.isSystemBroadcastActive
                VStack(spacing: 5) {
                    ZStack(alignment: .topTrailing) {
                        Circle()
                            .fill(
                                active
                                    ? SingeePalette.okGreen.opacity(0.16)
                                    : SingeePalette.insetBackground(colorScheme)
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        active
                                            ? SingeePalette.okGreen.opacity(0.55)
                                            : SingeePalette.cardBorder(colorScheme),
                                        lineWidth: 1
                                    )
                            )
                            .frame(width: 52, height: 52)
                            .overlay {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(active ? SingeePalette.okGreen : SingeePalette.bgmAccent)
                            }

                        if active {
                            Circle()
                                .fill(SingeePalette.okGreen)
                                .frame(width: 9, height: 9)
                                .offset(x: -2, y: 2)
                        }
                    }

                    Text(active ? "停止内录" : "开启内录")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(active ? SingeePalette.okGreen : Color.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .disabled(store.isRecording)
            .opacity(store.isRecording ? 0.45 : 1.0)
            .accessibilityLabel(store.isSystemBroadcastActive ? "停止系统内录" : "开启系统内录")

        case .externalMixVocalOnly:
            Button {
                store.selectTab(.projects)
            } label: {
                VStack(spacing: 5) {
                    Circle()
                        .fill(SingeePalette.insetBackground(colorScheme))
                        .overlay(
                            Circle()
                                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
                        )
                        .frame(width: 52, height: 52)
                        .overlay {
                            Image(systemName: "music.note.list")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(Color.primary)
                        }

                    Text("作品库")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .disabled(store.isRecording)
            .opacity(store.isRecording ? 0.45 : 1.0)
            .accessibilityLabel("切换到作品库")
        }
    }
}

/// Compact sheet for local file accompaniment playback volume only.
/// Vocal ear-return is authoritatively disabled on mobile platforms.
private struct IOSBgmVolumeSheet: View {
    let store: IOSSessionStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var bgmGainBinding: Binding<Double> {
        Binding(
            get: { Double(store.bgmMonitorGain) },
            set: { store.setBgmMonitorGain(Float($0)) }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(SingeePalette.bgmAccent)
                                    .frame(width: 7, height: 7)
                                Text("伴奏播放音量")
                                    .font(.subheadline.weight(.semibold))
                            }
                            Text("仅调节跟唱时的伴奏听感，落盘伴奏保持推子前原电平")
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
                        accessibilityTitle: "伴奏播放音量"
                    )
                }
                .studioCard(cornerRadius: 14, padding: 14)

                Spacer(minLength: 0)
            }
            .padding(16)
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle("伴奏音量")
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
        .presentationDetents([.height(220)])
        .presentationDragIndicator(.visible)
    }
}
#endif
