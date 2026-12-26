// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import SingeeApple
import SwiftUI

/// Calm, minimalist macOS 27 studio recording stage with compact top route/mode pills,
/// single-priority contextual notices, centered hero timer & dual-lane live waveform,
/// and an airy bottom transport bar with popover ear-return tuning.
struct RecordView: View {
    let store: SingeeSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var showVocalMonitorOptions = false

    private var isLiveStageActive: Bool {
        store.isMonitoring || store.isRecording
    }

    private var showsBgmMonitorSlider: Bool {
        store.selectedMode == .systemManagedMix
            || (store.selectedMode == .filePlayback && store.loadedFileName != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                topContextBar
                modeContextStrip
                primaryNoticeStrip
                heroStageSection
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            transportBar
        }
        .background(SingeePalette.canvasBackground(colorScheme))
        .navigationTitle("录音")
    }

    // MARK: - 1. Minimal Top Context Pill Bar

    private var topContextBar: some View {
        HStack(spacing: 8) {
            inputDevicePillMenu
            outputDevicePillMenu
            latencyBadge

            if isLiveStageActive && store.telemetry.vocalClipped {
                Text("音量偏大")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(SingeePalette.dangerRed)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(SingeePalette.dangerRed.opacity(0.14), in: Capsule())
            }

            Spacer(minLength: 8)

            Picker("伴奏模式", selection: modeBinding) {
                ForEach(store.availableModes, id: \.self) { mode in
                    Text(mode.compactSegmentTitle).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .disabled(store.isRecording)
            .accessibilityIdentifier("picker-mode")
            .help("直通：零额外延迟，在原播放器调音量\n调音：接管伴奏并在右下角实时调监听音量（原声落盘）\n本地：直接播放本地音频文件")
        }
    }

    private var inputDevicePillMenu: some View {
        let micTint: Color = store.health.inputDevice == nil || store.health.isBluetoothInput
            ? SingeePalette.warnAmber
            : SingeePalette.vocalAccent

        return HStack(spacing: 5) {
            Image(systemName: store.health.inputDevice == nil ? "mic.slash.fill" : "mic.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(micTint)

            Menu {
                if store.inputDevices.isEmpty {
                    Text("未检测到可用麦克风")
                } else {
                    ForEach(store.inputDevices, id: \.self) { device in
                        Button {
                            store.selectInputDevice(device.id)
                        } label: {
                            if store.selectedInputID == device.id {
                                Label(deviceLabel(device), systemImage: "checkmark")
                            } else {
                                Text(deviceLabel(device))
                            }
                        }
                    }
                }
                Divider()
                Button {
                    store.refreshDevices()
                    store.refreshRunningApps()
                } label: {
                    Label("刷新音频设备", systemImage: "arrow.clockwise")
                }
            } label: {
                Text(store.selectedInputDeviceName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(store.isRecording)

            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.tertiary)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(SingeePalette.cardBackground(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
        )
        .help("切换输入麦克风")
    }

    private var outputDevicePillMenu: some View {
        let routeIcon: String = if store.health.isBuiltInSpeakerOutput {
            "speaker.wave.2.fill"
        } else if store.health.isBluetoothOutput {
            "airpodspro"
        } else {
            "headphones"
        }
        let routeTint: Color = if store.health.outputDevice == nil || store.health.isBuiltInSpeakerOutput || store.health.isBluetoothOutput {
            SingeePalette.warnAmber
        } else {
            SingeePalette.bgmAccent
        }

        return HStack(spacing: 5) {
            Image(systemName: routeIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(routeTint)

            Menu {
                if store.outputDevices.isEmpty {
                    Text("未检测到可用输出设备")
                } else {
                    ForEach(store.outputDevices, id: \.self) { device in
                        Button {
                            store.selectOutputDevice(device.id)
                        } label: {
                            if store.selectedOutputID == device.id {
                                Label(deviceLabel(device), systemImage: "checkmark")
                            } else {
                                Text(deviceLabel(device))
                            }
                        }
                    }
                }
                Divider()
                Button {
                    store.refreshDevices()
                    store.refreshRunningApps()
                } label: {
                    Label("刷新音频设备", systemImage: "arrow.clockwise")
                }
            } label: {
                Text(store.selectedOutputDeviceName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(store.isRecording)

            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.tertiary)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(SingeePalette.cardBackground(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
        )
        .help("切换监听输出设备")
    }

    private var latencyBadge: some View {
        let ms = store.health.estimatedRoundTripMs
        let isBluetooth = store.health.isBluetoothOutput || store.health.isBluetoothInput
        let (text, tint): (String, Color) = if ms <= 0 {
            ("延迟待检测", .secondary)
        } else if isBluetooth {
            (String(format: "%.1f ms · 蓝牙高延迟", ms), SingeePalette.warnAmber)
        } else if ms <= 12 {
            (String(format: "%.1f ms · 极低延迟", ms), SingeePalette.okGreen)
        } else if ms <= 25 {
            (String(format: "%.1f ms · 低延迟", ms), SingeePalette.bgmAccent)
        } else {
            (String(format: "%.1f ms · 延迟偏高", ms), SingeePalette.warnAmber)
        }

        return HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(tint == .secondary ? .secondary : tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(tint.opacity(0.11), in: Capsule())
        .accessibilityIdentifier("latency-badge")
        .help(
            store.selectedMode == .systemManagedMix && store.health.tapToMixMs > 0
                ? String(format: "往返监听约 %.1f ms，伴奏采集混音额外延迟约 %.1f ms", ms, store.health.tapToMixMs)
                : String(format: "估算往返音频延迟约 %.1f ms", max(ms, 0))
        )
    }

    // MARK: - 2. Lightweight Contextual Mode Strip

    @ViewBuilder
    private var modeContextStrip: some View {
        switch store.selectedMode {
        case .systemPassthrough, .systemManagedMix:
            systemTapContextStrip
        case .filePlayback:
            filePlaybackStrip
        }
    }

    private var currentTapTargetName: String {
        if let appID = store.tapTargetAppID,
           let app = store.runningApps.first(where: { $0.id == appID })
        {
            return app.name
        }
        return "全部电脑声音"
    }

    private var systemTapContextStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "music.note")
                .font(.caption.weight(.semibold))
                .foregroundStyle(SingeePalette.bgmAccent)

            Text("伴奏来源")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                Menu {
                    Button {
                        store.switchTapTargetByAppID(nil)
                    } label: {
                        if store.tapTargetAppID == nil {
                            Label("全部电脑声音（自动排除 Singee）", systemImage: "checkmark")
                        } else {
                            Text("全部电脑声音（自动排除 Singee）")
                        }
                    }

                    if !store.runningApps.isEmpty {
                        Divider()
                        ForEach(store.runningApps, id: \.self) { app in
                            Button {
                                store.switchTapTargetByAppID(app.id)
                            } label: {
                                if store.tapTargetAppID == app.id {
                                    Label(app.name, systemImage: "checkmark")
                                } else {
                                    Text(app.name)
                                }
                            }
                        }
                    }

                    Divider()
                    Button {
                        store.refreshRunningApps()
                    } label: {
                        Label("刷新正在运行的应用", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Text(currentTapTargetName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(store.isRecording)

                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(SingeePalette.insetBackground(colorScheme), in: Capsule())

            if store.isRecording {
                Label("已锁定", systemImage: "lock.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(SingeePalette.warnAmber)
            } else {
                Text(
                    store.selectedMode == .systemManagedMix
                        ? "右下角可调伴奏监听，原声独立落盘"
                        : "在原播放器调音量，原声独立落盘"
                )
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(SingeePalette.cardBackground(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
        )
    }

    private var filePlaybackStrip: some View {
        VStack(spacing: 6) {
            if let fileName = store.loadedFileName {
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SingeePalette.bgmAccent)
                        .frame(width: 28, height: 28)
                        .background(SingeePalette.bgmAccent.opacity(0.14), in: Circle())

                    VStack(alignment: .leading, spacing: 1) {
                        Text(fileName)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
                            if let duration = store.loadedFileDurationSec {
                                Text(SingeeSessionStore.formatDuration(seconds: duration))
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

                    Spacer(minLength: 8)

                    if store.supportsCoreAI && !store.isSeparatingLoadedFile {
                        if store.loadedFileUsingInstrumental {
                            Button("恢复原曲") {
                                store.restoreOriginalLoadedFile()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isRecording)
                        } else {
                            Button {
                                store.requestSeparateLoadedFile()
                            } label: {
                                Label("AI 去原唱", systemImage: "sparkles")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(SingeePalette.bgmAccent)
                            .controlSize(.small)
                            .disabled(store.isRecording || store.isSeparatingStem)
                            .help("离线生成纯伴奏，不改动原文件")
                        }
                    }

                    Button("更换") {
                        store.importAccompanimentFile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording || store.isSeparatingLoadedFile)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: 640)
                .background(
                    SingeePalette.cardBackground(colorScheme),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
                )

                if store.isSeparatingLoadedFile {
                    HStack(spacing: 8) {
                        ProgressView(value: min(max(store.stemProgress, 0), 1), total: 1.0)
                            .tint(SingeePalette.bgmAccent)
                        Text(store.stemStatusText.isEmpty ? "正在离线分离…" : store.stemStatusText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Button("取消") {
                            store.cancelStemSeparation()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .frame(maxWidth: 640)
                }
            } else {
                Button {
                    store.importAccompanimentFile()
                } label: {
                    Label("选择本地伴奏文件（WAV / MP3 / M4A / FLAC）", systemImage: "plus.circle.fill")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .controlSize(.regular)
                .disabled(store.isRecording)
            }
        }
    }

    // MARK: - 3. Single Highest-Priority Notice Strip

    @ViewBuilder
    private var primaryNoticeStrip: some View {
        if store.telemetry.feedbackTripped {
            noticeStrip(
                icon: "speaker.slash.fill",
                tint: SingeePalette.dangerRed,
                message: "检测到疑似啸叫，已自动静音耳返。"
            ) {
                Button("解除静音") {
                    store.clearEmergencyMute()
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.dangerRed)
                .controlSize(.small)
            }
        } else if store.health.inputDevice == nil || store.health.outputDevice == nil {
            let missingMsg = store.health.inputDevice == nil
                ? "未检测到可用麦克风，请在顶部切换输入设备。"
                : "未检测到可用输出设备，请在顶部切换监听输出。"
            noticeStrip(
                icon: store.health.inputDevice == nil ? "mic.slash.fill" : "speaker.slash.fill",
                tint: SingeePalette.warnAmber,
                message: missingMsg
            ) {
                EmptyView()
            }
        } else if store.shouldShowTapSilentWarning {
            noticeStrip(
                icon: "exclamationmark.triangle.fill",
                tint: SingeePalette.warnAmber,
                message: "暂未收到系统伴奏声音，若已播放请检查系统音频录制权限。"
            ) {
                Button("打开系统设置") {
                    store.openSystemAudioPrivacySettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if store.health.isBuiltInSpeakerOutput {
            noticeStrip(
                icon: "lock.shield.fill",
                tint: SingeePalette.warnAmber,
                message: "当前为内置扬声器，已锁定关闭耳返防啸叫；录完可在「作品」中提取干净人声。"
            ) {
                Button(store.activeAcousticProfile != nil ? "已标定本机模型" : "声学标定…") {
                    store.showSpeakerCalibrationSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isRecording || store.isBusyProcessingAudio)
                .accessibilityIdentifier("btn-record-speaker-calibrate")
            }
        } else if store.health.isBluetoothOutput || store.health.isBluetoothInput {
            let btMessage: String = if store.health.isBluetoothOutput && store.health.isBluetoothInput {
                "蓝牙高延迟已自动关闭耳返，且蓝牙麦会降为通话音质。"
            } else if store.health.isBluetoothOutput {
                "蓝牙高延迟已自动关闭耳返，建议开启耳机通透模式。"
            } else {
                "蓝牙麦克风会降质为通话音质，建议改用内置或有线麦克风。"
            }
            noticeStrip(
                icon: "wave.3.right",
                tint: SingeePalette.warnAmber,
                message: btMessage
            ) {
                if store.health.isBluetoothInput, store.preferredNonBluetoothMic != nil {
                    Button("改用内置/有线麦") {
                        store.switchToPreferredNonBluetoothMic()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording)
                    .accessibilityIdentifier("btn-switch-non-bt-mic")
                }
            }
        }
    }

    private func noticeStrip<Action: View>(
        icon: String,
        tint: Color,
        message: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.caption.weight(.semibold))
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: 740)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 1)
        )
    }

    // MARK: - 4. Centered Hero Timer & Calm Dual-Lane Waveform

    private var heroStageSection: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                if store.totalDroppedSamples > 0 {
                    Label("丢帧 \(store.totalDroppedSamples)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(SingeePalette.warnAmber)
                } else if store.isRecording || store.isMonitoring {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.isRecording ? SingeePalette.dangerRed : SingeePalette.okGreen)
                            .frame(width: 7, height: 7)
                        Text(store.isRecording ? "正在录制 · 双轨 48 kHz" : "试麦监听中 · 48 kHz")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(store.isRecording ? SingeePalette.dangerRed : SingeePalette.okGreen)
                    }
                } else {
                    Text("双轨 48 kHz 无损就绪")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text(store.isRecording ? store.recordedDurationText : "00:00.0")
                    .font(
                        .system(
                            size: 42,
                            weight: store.isRecording ? .semibold : .light,
                            design: .rounded
                        )
                        .monospacedDigit()
                    )
                    .foregroundStyle(store.isRecording ? SingeePalette.dangerRed : Color.primary)
                    .contentTransition(.numericText())
            }
            .padding(.top, 4)

            MacCleanLiveWaveformView(
                vocalSamples: store.vocalWaveHistory,
                bgmSamples: store.bgmWaveHistory,
                isActive: isLiveStageActive,
                isRecording: store.isRecording,
                vocalLabel: "人声",
                bgmLabel: store.selectedMode == .filePlayback ? "本地伴奏" : "伴奏"
            )
            .frame(maxWidth: .infinity, minHeight: 136, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("双轨实时波形")
            .accessibilityIdentifier("waveform-dual")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 5. Airy Bottom Studio Transport Bar

    private var transportBar: some View {
        HStack(spacing: 16) {
            // Left: Ear-return toggle + compact popover tuning
            HStack(spacing: 10) {
                Toggle("耳返监听", isOn: monitorEnabledBinding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(store.health.monitoringLockedOff)
                    .accessibilityIdentifier("toggle-monitor")

                Button {
                    showVocalMonitorOptions.toggle()
                } label: {
                    Label("耳返调音", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.health.monitoringLockedOff)
                .popover(isPresented: $showVocalMonitorOptions, arrowEdge: .top) {
                    vocalMonitorPopover
                }
                .help("调节耳返监听音量与轻混响（不影响录制干声）")
            }
            .frame(minWidth: 218, alignment: .leading)

            Spacer(minLength: 8)

            // Center: Mic test + Sculpted Record / Stop
            HStack(spacing: 16) {
                Button {
                    Task { await store.toggleMonitoring() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: store.isMonitoring ? "speaker.slash" : "headphones")
                            .font(.subheadline.weight(.semibold))
                        Text(store.isMonitoring ? "停止试麦" : "试麦")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(store.isMonitoring ? SingeePalette.okGreen : Color.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        store.isMonitoring
                            ? SingeePalette.okGreen.opacity(0.14)
                            : SingeePalette.insetBackground(colorScheme),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                store.isMonitoring
                                    ? SingeePalette.okGreen.opacity(0.40)
                                    : SingeePalette.cardBorder(colorScheme),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(!store.canToggleAudio || store.isRecording)
                .opacity((!store.canToggleAudio || store.isRecording) ? 0.45 : 1.0)
                .accessibilityIdentifier("btn-monitor-toggle")

                Button {
                    Task { await store.toggleRecording() }
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .strokeBorder(
                                    SingeePalette.dangerRed.opacity(store.isRecording ? 0.85 : 0.45),
                                    lineWidth: 2.2
                                )
                                .frame(width: 44, height: 44)

                            if store.isFinishingRecording {
                                ProgressView()
                                    .controlSize(.small)
                            } else if store.isRecording {
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .fill(SingeePalette.dangerRed)
                                    .frame(width: 16, height: 16)
                            } else {
                                Circle()
                                    .fill(SingeePalette.dangerRed)
                                    .frame(width: 30, height: 30)
                            }
                        }

                        Text(
                            store.isFinishingRecording
                                ? "正在保存…"
                                : (store.isRecording ? "停止录制" : "开始录制")
                        )
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(store.isRecording ? SingeePalette.dangerRed : Color.primary)
                    }
                    .padding(.leading, 5)
                    .padding(.trailing, 16)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(
                                store.isRecording
                                    ? SingeePalette.dangerRed.opacity(colorScheme == .dark ? 0.16 : 0.08)
                                    : SingeePalette.insetBackground(colorScheme)
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                store.isRecording
                                    ? SingeePalette.dangerRed.opacity(0.45)
                                    : SingeePalette.cardBorder(colorScheme),
                                lineWidth: 1
                            )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!store.canToggleAudio)
                .accessibilityIdentifier("btn-record-toggle")
                .accessibilityLabel(store.isRecording ? "停止录制" : "开始录制")
            }

            Spacer(minLength: 8)

            // Right: Contextual BGM monitor volume
            Group {
                if showsBgmMonitorSlider {
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SingeePalette.bgmAccent)

                        StudioFaderSlider(
                            value: bgmGainDoubleBinding,
                            range: 0.0...1.5,
                            defaultMark: 1.0,
                            snapEpsilon: 0.03,
                            tint: SingeePalette.bgmAccent,
                            isEnabled: true,
                            accessibilityId: nil,
                            accessibilityTitle: "伴奏监听音量"
                        )
                        .frame(width: 112)

                        Text("\(Int((min(store.bgmMonitorGain, 1.5) * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                    .help("仅调节耳机中的伴奏监听音量，录制伴奏保持原声电平")
                } else {
                    Text("原播放器控音 · 原声落盘")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(minWidth: 218, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(SingeePalette.cardBackground(colorScheme))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(SingeePalette.cardBorder(colorScheme))
                .frame(height: 1)
        }
    }

    private var vocalMonitorPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("耳返监听调音")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("耳返音量")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((min(store.vocalMonitorGain, 1.5) * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                StudioFaderSlider(
                    value: vocalGainDoubleBinding,
                    range: 0.0...1.5,
                    defaultMark: 1.0,
                    snapEpsilon: 0.03,
                    tint: SingeePalette.vocalAccent,
                    isEnabled: !(store.health.monitoringLockedOff || !store.monitorEnabled),
                    accessibilityId: nil,
                    accessibilityTitle: "耳返音量"
                )
            }

            Divider().opacity(0.55)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle("监听轻混响", isOn: reverbEnabledBinding)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    Spacer()
                    if store.reverbEnabled {
                        Text("\(Int((store.reverbWet * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if store.reverbEnabled {
                    StudioFaderSlider(
                        value: reverbWetDoubleBinding,
                        range: 0.0...0.6,
                        defaultMark: 0.18,
                        snapEpsilon: 0.02,
                        tint: SingeePalette.vocalAccent,
                        isEnabled: true,
                        accessibilityId: nil,
                        accessibilityTitle: "轻混响比例"
                    )
                }
            }

            Text("仅作用于实时耳返，录制的人声干轨始终纯净。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 268)
    }

    // MARK: - Helpers & Bindings

    private func deviceLabel(_ device: AudioDeviceInfo) -> String {
        if device.isBluetooth {
            return "\(device.name)（蓝牙）"
        }
        if device.isBuiltInSpeaker {
            return "\(device.name)（外放）"
        }
        return device.name
    }

    private var modeBinding: Binding<MacAccompanimentMode> {
        Binding(
            get: { store.selectedMode },
            set: { store.switchMode($0) }
        )
    }

    private var monitorEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.monitorEnabled && !store.health.monitoringLockedOff },
            set: { store.setMonitorEnabled($0) }
        )
    }

    private var vocalGainDoubleBinding: Binding<Double> {
        Binding(
            get: { Double(min(max(store.vocalMonitorGain, 0.0), 1.5)) },
            set: { store.setVocalMonitorGain(Float($0)) }
        )
    }

    private var bgmGainDoubleBinding: Binding<Double> {
        Binding(
            get: { Double(min(max(store.bgmMonitorGain, 0.0), 1.5)) },
            set: { store.setBgmMonitorGain(Float($0)) }
        )
    }

    private var reverbEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.reverbEnabled },
            set: { store.setReverbEnabled($0) }
        )
    }

    private var reverbWetDoubleBinding: Binding<Double> {
        Binding(
            get: { Double(min(max(store.reverbWet, 0.0), 0.6)) },
            set: { store.setReverbWet(Float($0)) }
        )
    }
}

/// Calm, minimalist macOS live dual-lane waveform matching `IOSCleanLiveWaveformView`
/// without heavy DAW gridlines or blinking LED scale clutter.
private struct MacCleanLiveWaveformView: View {
    let vocalSamples: [Float]
    let bgmSamples: [Float]
    let isActive: Bool
    let isRecording: Bool
    let vocalLabel: String
    let bgmLabel: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        VStack(spacing: 0) {
            waveformLane(
                label: vocalLabel,
                samples: vocalSamples,
                tint: SingeePalette.vocalAccent
            )

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.055))
                .frame(height: 1)
                .padding(.horizontal, 16)

            waveformLane(
                label: bgmLabel,
                samples: bgmSamples,
                tint: SingeePalette.bgmAccent
            )
        }
        .background(SingeePalette.cardBackground(colorScheme), in: shape)
        .overlay(
            shape.strokeBorder(
                isRecording
                    ? SingeePalette.vocalAccent.opacity(0.36)
                    : SingeePalette.cardBorder(colorScheme),
                lineWidth: isRecording ? 1.25 : 1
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

                let horizInset: CGFloat = 16
                let usableW = max(1, size.width - horizInset * 2)
                let step = usableW / CGFloat(count)
                let barW = max(1.8, min(3.4, step * 0.56))
                let maxHalf = max(3, (size.height - 26) / 2)

                for i in 0..<count {
                    let s = samples[i]
                    let raw = s.isFinite ? Double(min(max(s, 0), 1)) : 0
                    let shaped = sqrt(raw)
                    let halfH = max(1.5, CGFloat(shaped) * maxHalf)
                    let x = horizInset + CGFloat(i) * step + (step - barW) / 2
                    let rect = CGRect(x: x, y: midY - halfH, width: barW, height: halfH * 2)
                    let alpha: Double = raw < 0.006
                        ? (scheme == .dark ? 0.14 : 0.11)
                        : (active ? 0.90 : 0.34)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barW / 2),
                        with: .color(tint.opacity(alpha))
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 5) {
                Circle()
                    .fill(tint.opacity(active ? 0.92 : 0.45))
                    .frame(width: 5.5, height: 5.5)
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(tint.opacity(active ? 0.88 : 0.58))
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
