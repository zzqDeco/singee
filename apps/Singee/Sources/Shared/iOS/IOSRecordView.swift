// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SwiftUI
import UniformTypeIdentifiers

/// Clean, minimalist iOS 27 studio recording screen backed by `IOSAudioEngine`
/// (RemoteIO + SingeeRT + iOS 27 `ScreenCaptureKit` background audio capture).
///
/// Renders ONLY iOS-capable accompaniment modes from `store.availableModes` and omits
/// mobile vocal ear-return controls per authoritative `PlatformCapabilities.liveVocalMonitoring == false`.
struct IOSRecordView: View {
    let store: IOSSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var showAccompanimentImporter = false
    @State private var showBgmVolumeSheet = false
    @State private var vocalWaveHistory: [Float] = Array(repeating: 0, count: 64)
    @State private var bgmWaveHistory: [Float] = Array(repeating: 0, count: 64)

    private var hasBgmCaptureLane: Bool {
        store.selectedMode == .filePlayback || store.selectedMode == .replaykitBroadcast
    }

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var isLiveStageActive: Bool {
        store.isMonitoring || store.isRecording || store.isSystemBroadcastActive
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topContextBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                modeContextStrip
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                Spacer(minLength: 16)

                heroTimerAndWaveform
                    .padding(.horizontal, 16)

                Spacer(minLength: 16)

                bottomTransportBar
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle("录音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    moreToolbarMenu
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
                    vocalWaveHistory = Array(repeating: 0, count: 64)
                    bgmWaveHistory = Array(repeating: 0, count: 64)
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

                    if vocalWaveHistory.count >= 64 {
                        vocalWaveHistory.removeFirst(vocalWaveHistory.count - 63)
                    }
                    vocalWaveHistory.append(vocalSample)

                    if bgmWaveHistory.count >= 64 {
                        bgmWaveHistory.removeFirst(bgmWaveHistory.count - 63)
                    }
                    bgmWaveHistory.append(bgmSample)

                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
        }
    }

    // MARK: - Single Trailing More Menu

    private var moreToolbarMenu: some View {
        Menu {
            Button {
                store.openModelPackSheet()
            } label: {
                Label(
                    store.pendingLicensePackCount > 0
                        ? "离线 AI 模型管理（\(store.pendingLicensePackCount) 待确认）"
                        : "离线 AI 模型管理",
                    systemImage: "sparkles.rectangle.stack"
                )
            }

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
                Label("外观模式", systemImage: currentAppearance.iconName)
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis.circle")
                    .font(.body.weight(.medium))
                if store.pendingLicensePackCount > 0 {
                    Circle()
                        .fill(SingeePalette.warnAmber)
                        .frame(width: 7, height: 7)
                        .offset(x: 2, y: -2)
                }
            }
        }
        .accessibilityLabel("更多选项")
    }

    // MARK: - Minimal Top Bar (Audio Output Pill + Tucked Mode Menu)

    private var topContextBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                routeIcon
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(routeTint)
                Text(cleanRouteName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(SingeePalette.cardBackground(colorScheme), in: Capsule())

            if store.telemetry.vocalClipped && (store.isRecording || store.isMonitoring) {
                Text("音量偏大")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(SingeePalette.dangerRed)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(SingeePalette.dangerRed.opacity(0.14), in: Capsule())
            }

            Spacer(minLength: 8)

            if store.availableModes.count > 1 {
                modeSelectorMenu
            }
        }
    }

    private var modeSelectorMenu: some View {
        let isDefaultMode = (store.selectedMode == .replaykitBroadcast)
        let chipTitle = isDefaultMode ? "系统内录" : store.selectedMode.shortSegmentTitle
        let chipForeground: Color = isDefaultMode ? .secondary : SingeePalette.vocalAccent
        let chipBackground: Color = isDefaultMode
            ? SingeePalette.cardBackground(colorScheme)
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
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(chipForeground)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(chipBackground, in: Capsule())
        }
        .disabled(store.isRecording || store.isLoadingAccompaniment)
        .opacity((store.isRecording || store.isLoadingAccompaniment) ? 0.45 : 1.0)
        .accessibilityIdentifier("ios-mode-menu")
        .accessibilityLabel("切换伴奏模式")
    }

    // MARK: - Lightweight Contextual Strip

    @ViewBuilder
    private var modeContextStrip: some View {
        switch store.selectedMode {
        case .replaykitBroadcast:
            HStack(spacing: 6) {
                Circle()
                    .fill(store.isSystemBroadcastActive ? SingeePalette.okGreen : Color.secondary.opacity(0.45))
                    .frame(width: 6, height: 6)
                Text(
                    store.isSystemBroadcastActive
                        ? "系统内录已就绪，切到音乐或视频 App 播放伴奏"
                        : "点右下角开启内录，切到音乐 App 播放伴奏即可跟唱"
                )
                .font(.caption)
                .foregroundStyle(store.isSystemBroadcastActive ? SingeePalette.okGreen : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 4)

        case .filePlayback:
            filePlaybackStrip

        case .externalMixVocalOnly:
            Text("后台播放任意音乐 App，仅录制纯净人声干轨")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 4)
        }
    }

    private var filePlaybackStrip: some View {
        VStack(spacing: 8) {
            if let fileName = store.loadedFileName {
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .font(.caption.weight(.semibold))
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
                                Text("纯伴奏")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(SingeePalette.okGreen)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    if store.supportsCoreAI && !store.isSeparatingLoadedFile {
                        if store.loadedFileUsingInstrumental {
                            Button("原曲") {
                                Task { await store.restoreOriginalLoadedFile() }
                            }
                            .font(.caption2.weight(.semibold))
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isRecording)
                        } else {
                            Button("去原唱") {
                                store.requestSeparateLoadedFile()
                            }
                            .font(.caption2.weight(.semibold))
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
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(SingeePalette.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                if store.isSeparatingLoadedFile {
                    HStack(spacing: 8) {
                        ProgressView(value: min(max(store.stemProgress, 0), 1), total: 1.0)
                            .tint(SingeePalette.bgmAccent)
                        Button("取消") {
                            store.cancelStemSeparation()
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(SingeePalette.dangerRed)
                    }
                    .padding(.horizontal, 4)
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
                            Image(systemName: "plus.circle.fill")
                            Text("导入伴奏音频或视频")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .disabled(store.isRecording || store.isLoadingAccompaniment)
            }
        }
    }

    // MARK: - Center Hero Timer & Calm Waveform

    private var heroTimerAndWaveform: some View {
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                if store.isRecording || store.isMonitoring {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.isRecording ? SingeePalette.dangerRed : SingeePalette.okGreen)
                            .frame(width: 7, height: 7)
                        Text(store.isRecording ? "正在录制" : "试麦中")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(store.isRecording ? SingeePalette.dangerRed : SingeePalette.okGreen)
                    }
                } else {
                    Text(" ")
                        .font(.caption)
                        .accessibilityHidden(true)
                }

                Text(store.isRecording ? store.recordedDurationText : "00:00.0")
                    .font(.system(size: 46, weight: store.isRecording ? .semibold : .light, design: .rounded).monospacedDigit())
                    .foregroundStyle(store.isRecording ? SingeePalette.dangerRed : Color.primary)
                    .contentTransition(.numericText())
            }

            IOSCleanLiveWaveformView(
                vocalSamples: vocalWaveHistory,
                bgmSamples: bgmWaveHistory,
                isActive: isLiveStageActive,
                isRecording: store.isRecording,
                showBgmLane: hasBgmCaptureLane
            )
            .frame(height: hasBgmCaptureLane ? 160 : 112)
        }
    }

    // MARK: - Airy Bottom Transport Bar

    private var bottomTransportBar: some View {
        HStack(alignment: .center, spacing: 0) {
            // Left: Mic level preview
            Button {
                Task { await store.toggleMonitoring() }
            } label: {
                VStack(spacing: 6) {
                    Circle()
                        .fill(
                            store.isMonitoring
                                ? SingeePalette.vocalAccent.opacity(0.16)
                                : SingeePalette.cardBackground(colorScheme)
                        )
                        .frame(width: 50, height: 50)
                        .overlay {
                            Image(systemName: store.isMonitoring ? "mic.fill" : "mic")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(store.isMonitoring ? SingeePalette.vocalAccent : Color.primary)
                        }

                    Text(store.isMonitoring ? "试麦中" : "试麦")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(store.isMonitoring ? SingeePalette.vocalAccent : Color.secondary)
                }
                .frame(width: 68)
            }
            .buttonStyle(.plain)
            .disabled(!store.canToggleAudio || store.isRecording)
            .opacity((!store.canToggleAudio || store.isRecording) ? 0.42 : 1.0)

            Spacer(minLength: 16)

            // Center: Sculpted Record / Stop button
            Button {
                Task { await store.toggleRecording() }
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(
                            SingeePalette.dangerRed.opacity(store.isRecording ? 0.65 : 0.35),
                            lineWidth: 3.5
                        )
                        .frame(width: 78, height: 78)

                    if store.isFinishingRecording {
                        ProgressView()
                            .tint(SingeePalette.dangerRed)
                    } else if store.isRecording {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(SingeePalette.dangerRed)
                            .frame(width: 28, height: 28)
                    } else {
                        Circle()
                            .fill(SingeePalette.dangerRed)
                            .frame(width: 62, height: 62)
                    }
                }
                .scaleEffect(store.isRecording ? 0.96 : 1.0)
                .animation(.snappy(duration: 0.2), value: store.isRecording)
            }
            .buttonStyle(.plain)
            .disabled(!store.canToggleAudio)
            .accessibilityLabel(store.isRecording ? "停止录音" : "开始录音")

            Spacer(minLength: 16)

            // Right: Contextual control (single source of truth for internal capture)
            rightTransportControl
        }
    }

    @ViewBuilder
    private var rightTransportControl: some View {
        switch store.selectedMode {
        case .replaykitBroadcast:
            let active = store.isSystemBroadcastActive
            Button {
                if active {
                    store.stopSystemBroadcast()
                } else {
                    store.startSystemBroadcastPicker()
                }
            } label: {
                VStack(spacing: 6) {
                    ZStack(alignment: .topTrailing) {
                        Circle()
                            .fill(
                                active
                                    ? SingeePalette.okGreen.opacity(0.16)
                                    : SingeePalette.cardBackground(colorScheme)
                            )
                            .frame(width: 50, height: 50)
                            .overlay {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(active ? SingeePalette.okGreen : SingeePalette.bgmAccent)
                            }

                        if active {
                            Circle()
                                .fill(SingeePalette.okGreen)
                                .frame(width: 9, height: 9)
                                .offset(x: -1, y: 1)
                        }
                    }

                    Text(active ? "停止内录" : "开启内录")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(active ? SingeePalette.okGreen : Color.secondary)
                }
                .frame(width: 68)
            }
            .buttonStyle(.plain)
            .disabled(store.isRecording)
            .opacity(store.isRecording ? 0.42 : 1.0)
            .accessibilityLabel(active ? "停止系统内录" : "开启系统内录")

        case .filePlayback:
            Button {
                showBgmVolumeSheet = true
            } label: {
                VStack(spacing: 6) {
                    Circle()
                        .fill(SingeePalette.cardBackground(colorScheme))
                        .frame(width: 50, height: 50)
                        .overlay {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(SingeePalette.bgmAccent)
                        }

                    Text("伴奏音量")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 68)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("调节本地伴奏播放音量")

        case .externalMixVocalOnly:
            Color.clear
                .frame(width: 68, height: 68)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Route Helpers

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
            SingeePalette.bgmAccent
        case .builtInSpeaker:
            .secondary
        }
    }

    private var cleanRouteName: String {
        let name = store.health.outputName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            return name
        }
        switch store.health.routeKind {
        case .wiredHeadphones: return "有线耳机"
        case .bluetooth: return "蓝牙耳机"
        case .builtInSpeaker: return "扬声器"
        }
    }
}

/// Calm, minimalist iOS live waveform replacing heavy desktop DAW gridlines and LED dBFS meters.
private struct IOSCleanLiveWaveformView: View {
    let vocalSamples: [Float]
    let bgmSamples: [Float]
    let isActive: Bool
    let isRecording: Bool
    let showBgmLane: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        VStack(spacing: 0) {
            waveformLane(
                label: "人声",
                samples: vocalSamples,
                tint: SingeePalette.vocalAccent
            )

            if showBgmLane {
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.05))
                    .frame(height: 1)
                    .padding(.horizontal, 14)

                waveformLane(
                    label: "伴奏",
                    samples: bgmSamples,
                    tint: SingeePalette.bgmAccent
                )
            }
        }
        .background(SingeePalette.cardBackground(colorScheme), in: shape)
        .overlay(
            shape.strokeBorder(
                isRecording
                    ? SingeePalette.vocalAccent.opacity(0.32)
                    : Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.0),
                lineWidth: 1
            )
        )
        .shadow(
            color: colorScheme == .light ? Color.black.opacity(0.035) : Color.clear,
            radius: 10,
            x: 0,
            y: 3
        )
    }

    private func waveformLane(label: String, samples: [Float], tint: Color) -> some View {
        let scheme = colorScheme
        let active = isActive

        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let midY = size.height / 2
                let count = samples.count
                guard count > 0 else { return }

                let horizInset: CGFloat = 12
                let usableW = max(1, size.width - horizInset * 2)
                let step = usableW / CGFloat(count)
                let barW = max(2.0, min(3.4, step * 0.56))
                let maxHalf = max(3, (size.height - 22) / 2)

                for i in 0..<count {
                    let s = samples[i]
                    let raw = s.isFinite ? Double(min(max(s, 0), 1)) : 0
                    let shaped = sqrt(raw)
                    let halfH = max(1.6, CGFloat(shaped) * maxHalf)
                    let x = horizInset + CGFloat(i) * step + (step - barW) / 2
                    let rect = CGRect(x: x, y: midY - halfH, width: barW, height: halfH * 2)
                    let alpha: Double = raw < 0.006
                        ? (scheme == .dark ? 0.14 : 0.11)
                        : (active ? 0.90 : 0.35)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barW / 2),
                        with: .color(tint.opacity(alpha))
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(tint.opacity(active ? 0.85 : 0.55))
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                            Text("仅调节跟唱时的伴奏听感，落盘伴奏保持原电平")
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
                .padding(14)
                .background(SingeePalette.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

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
        .presentationDetents([.height(210)])
        .presentationDragIndicator(.visible)
    }
}
#endif
