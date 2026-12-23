// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import SingeeApple
import SwiftUI

/// Primary macOS recording workspace with full-height responsive stage waveform,
/// studio vocal/accompaniment channel strips, compact route bar, and tactile transport dock.
struct RecordView: View {
    let store: SingeeSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var showVocalMonitorOptions = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if let message = store.bannerMessage {
                    statusBanner(message: message, isError: store.bannerIsError)
                }

                outputHeaderRow
                activeAlertStrips
                trackCardsRow
                waveformSection
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            transportBar
        }
        .background(SingeePalette.canvasBackground(colorScheme))
        .navigationTitle("录音")
    }

    // MARK: - Status Banner

    private func statusBanner(message: String, isError: Bool) -> some View {
        let tint = isError ? SingeePalette.dangerRed : SingeePalette.vocalAccent
        return HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button {
                store.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            tint.opacity(0.10),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - Top Studio Route Bar

    private var outputHeaderRow: some View {
        HStack(spacing: 8) {
            Image(systemName: store.health.isBuiltInSpeakerOutput ? "speaker.wave.2.fill" : "headphones")
                .font(.subheadline)
                .foregroundStyle(store.health.isBuiltInSpeakerOutput ? SingeePalette.warnAmber : SingeePalette.bgmAccent)

            Text("监听输出")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("输出设备", selection: outputDeviceBinding) {
                if store.outputDevices.isEmpty {
                    Text("未检测到输出设备").tag(AudioObjectID?.none)
                } else {
                    ForEach(store.outputDevices, id: \.self) { device in
                        Text(deviceLabel(device)).tag(Optional(device.id))
                    }
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .disabled(store.isRecording || store.outputDevices.isEmpty)
            .frame(minWidth: 150, maxWidth: 260)

            Button {
                store.refreshDevices()
                store.refreshRunningApps()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(store.isRecording)
            .help("刷新音频设备与运行中的应用")

            Spacer(minLength: 8)

            latencyBadge
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .studioCard(cornerRadius: 12, padding: 0)
    }

    @ViewBuilder
    private var activeAlertStrips: some View {
        if store.telemetry.feedbackTripped {
            alertStrip(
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
        }

        if store.shouldShowTapSilentWarning {
            alertStrip(
                icon: "exclamationmark.triangle.fill",
                tint: SingeePalette.warnAmber,
                message: "暂未收到系统声音，若已播放伴奏请检查系统音频录制权限。"
            ) {
                Button("打开系统设置") {
                    store.openSystemAudioPrivacySettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }

        if store.health.isBuiltInSpeakerOutput {
            alertStrip(
                icon: "lock.shield.fill",
                tint: SingeePalette.warnAmber,
                message: "当前为内置扬声器，已锁定关闭耳返防啸叫；录完可在「作品与导出」中提取干净人声。"
            ) {
                Button(store.activeAcousticProfile != nil ? "已标定本机模型" : "本机采样标定…") {
                    store.showSpeakerCalibrationSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isRecording || store.isBusyProcessingAudio)
                .accessibilityIdentifier("btn-record-speaker-calibrate")
            }
        }

        if store.health.isBluetoothOutput && store.health.isBluetoothInput {
            alertStrip(
                icon: "wave.3.right",
                tint: SingeePalette.warnAmber,
                message: "蓝牙耳机延迟较高已关闭耳返，且蓝牙麦会降质为通话音质。"
            ) {
                switchNonBluetoothMicButton
            }
        } else if store.health.isBluetoothOutput {
            alertStrip(
                icon: "wave.3.right",
                tint: SingeePalette.warnAmber,
                message: "蓝牙耳机延迟较高，已自动关闭耳返（建议开启耳机通透模式）。"
            ) {
                EmptyView()
            }
        } else if store.health.isBluetoothInput {
            alertStrip(
                icon: "wave.3.right",
                tint: SingeePalette.warnAmber,
                message: "蓝牙麦克风会降质为通话音质，建议切换为内置或有线麦克风。"
            ) {
                switchNonBluetoothMicButton
            }
        }

        if store.health.inputDevice == nil {
            alertStrip(
                icon: "mic.slash.fill",
                tint: SingeePalette.warnAmber,
                message: "未检测到可用麦克风。"
            ) {
                EmptyView()
            }
        }

        if store.health.outputDevice == nil {
            alertStrip(
                icon: "speaker.slash.fill",
                tint: SingeePalette.warnAmber,
                message: "未检测到可用输出设备。"
            ) {
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var switchNonBluetoothMicButton: some View {
        if store.preferredNonBluetoothMic != nil {
            Button("改用内置/有线麦") {
                store.switchToPreferredNonBluetoothMic()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.isRecording)
            .accessibilityIdentifier("btn-switch-non-bt-mic")
        }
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
                .frame(width: 7, height: 7)
            Text(text)
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(tint == .secondary ? .secondary : tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(tint.opacity(0.13), in: Capsule())
        .accessibilityIdentifier("latency-badge")
        .help(
            store.selectedMode == .systemManagedMix && store.health.tapToMixMs > 0
                ? String(format: "往返监听约 %.1f ms，伴奏采集混音额外延迟约 %.1f ms", ms, store.health.tapToMixMs)
                : String(format: "估算往返音频延迟约 %.1f ms", max(ms, 0))
        )
    }

    private func alertStrip<Action: View>(
        icon: String,
        tint: Color,
        message: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.callout)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.24), lineWidth: 1)
        )
    }

    private func deviceLabel(_ device: AudioDeviceInfo) -> String {
        if device.isBluetooth {
            return "\(device.name)（蓝牙）"
        }
        if device.isBuiltInSpeaker {
            return "\(device.name)（外放）"
        }
        return device.name
    }

    // MARK: - Side-by-Side Channel Strips

    private var trackCardsRow: some View {
        HStack(alignment: .top, spacing: 12) {
            vocalTrackCard
            bgmTrackCard
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var vocalTrackCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(SingeePalette.vocalAccent)
                    .frame(width: 3.5, height: 16)
                    .accessibilityHidden(true)

                Label("我的人声", systemImage: "mic.fill")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(1)

                Spacer(minLength: 4)

                Picker("麦克风", selection: inputDeviceBinding) {
                    if store.inputDevices.isEmpty {
                        Text("未检测到麦克风").tag(AudioObjectID?.none)
                    } else {
                        ForEach(store.inputDevices, id: \.self) { device in
                            Text(deviceLabel(device)).tag(Optional(device.id))
                        }
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .disabled(store.isRecording || store.inputDevices.isEmpty)
                .frame(minWidth: 110, maxWidth: 195)
            }

            HStack(spacing: 8) {
                Toggle("耳返监听", isOn: monitorEnabledBinding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(store.health.monitoringLockedOff)
                    .accessibilityIdentifier("toggle-monitor")

                if store.health.monitoringLockedOff {
                    statusPill("外放已锁定", systemImage: "lock.fill", tint: SingeePalette.warnAmber)
                } else if store.health.isBluetoothOutput {
                    statusPill("蓝牙建议关闭", systemImage: nil, tint: SingeePalette.warnAmber)
                }

                Spacer(minLength: 4)

                if store.telemetry.vocalClipped {
                    statusPill("稍微离麦远一点", systemImage: nil, tint: SingeePalette.dangerRed)
                }
            }

            SegmentedPeakMeter(
                level: store.telemetry.vocalPeak,
                peakHold: store.vocalPeakHold,
                rms: store.telemetry.vocalRms,
                clipped: store.telemetry.vocalClipped,
                accent: SingeePalette.vocalAccent,
                showScaleLabels: true
            )

            DisclosureGroup("耳返音量与混响", isExpanded: $showVocalMonitorOptions) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("耳返音量")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .leading)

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

                        Text("\(Int((min(store.vocalMonitorGain, 1.5) * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }

                    HStack(spacing: 8) {
                        Toggle("轻混响", isOn: reverbEnabledBinding)
                            .toggleStyle(.switch)
                            .controlSize(.mini)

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

                            Text("\(Int((store.reverbWet * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 38, alignment: .trailing)
                        } else {
                            Spacer()
                        }
                    }

                    Text("仅用于监听，录制干声始终纯净。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.top, 6)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity, alignment: .topLeading)
        .studioCard(cornerRadius: 14, padding: 12)
    }

    private var bgmTrackCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(SingeePalette.bgmAccent)
                    .frame(width: 3.5, height: 16)
                    .accessibilityHidden(true)

                Label("伴奏", systemImage: "music.note")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(1)

                if store.isRecording {
                    statusPill("已锁定", systemImage: "lock.fill", tint: SingeePalette.warnAmber)
                }

                Spacer(minLength: 4)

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
                .help("直通：零额外延迟，在原播放器调音量\n调音：接管伴奏并在下方实时调监听音量（原声落盘）\n本地：直接播放本地音频文件")
            }

            bgmSourceControls

            Spacer(minLength: 0)

            SegmentedPeakMeter(
                level: store.telemetry.bgmPeak,
                peakHold: store.bgmPeakHold,
                rms: store.telemetry.bgmRms,
                clipped: false,
                accent: SingeePalette.bgmAccent,
                showScaleLabels: true
            )
        }
        .frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity, alignment: .topLeading)
        .studioCard(cornerRadius: 14, padding: 12)
    }

    @ViewBuilder
    private var bgmSourceControls: some View {
        switch store.selectedMode {
        case .systemPassthrough, .systemManagedMix:
            HStack(spacing: 6) {
                Text("来源")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Picker("伴奏来源", selection: tapTargetBinding) {
                    Text("全部电脑声音（自动排除 Singee）").tag(AudioObjectID?.none)
                    if !store.runningApps.isEmpty {
                        Divider()
                        ForEach(store.runningApps, id: \.self) { app in
                            Text(app.name).tag(Optional(app.id))
                        }
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .disabled(store.isRecording)
                .frame(maxWidth: .infinity)

                Button {
                    store.refreshRunningApps()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(store.isRecording)
                .help("刷新正在运行的 App 列表")
            }

            if store.selectedMode == .systemManagedMix {
                bgmMonitorVolumeRow
            } else {
                Text("在原播放器调节音量，录制自动保存原声。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

        case .filePlayback:
            HStack(spacing: 8) {
                Button {
                    store.importAccompanimentFile()
                } label: {
                    Label(
                        store.loadedFileName == nil ? "选择文件" : "更换",
                        systemImage: "folder.badge.plus"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isRecording || store.isSeparatingLoadedFile)

                if let fileName = store.loadedFileName {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fileName)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let duration = store.loadedFileDurationSec {
                            Text(SingeeSessionStore.formatDuration(seconds: duration))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("支持 WAV、MP3、M4A、FLAC、AIFF")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }

            if store.loadedFileName != nil {
                bgmMonitorVolumeRow
                if store.supportsCoreAI {
                    loadedFileAIControls
                }
            }
        }
    }

    private var bgmMonitorVolumeRow: some View {
        HStack(spacing: 8) {
            Text("监听音量")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)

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

            Text("\(Int((min(store.bgmMonitorGain, 1.5) * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
        }
        .help("仅控制耳机监听音量，不影响录制的伴奏原声。")
    }

    @ViewBuilder
    private var loadedFileAIControls: some View {
        if store.isSeparatingLoadedFile {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(store.stemStatusText.isEmpty ? "正在离线分离…" : store.stemStatusText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("取消") {
                    store.cancelStemSeparation()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        } else if store.loadedFileUsingInstrumental {
            HStack(spacing: 6) {
                statusPill("已去原唱", systemImage: nil, tint: SingeePalette.okGreen)
                Button("恢复原文件") {
                    store.restoreOriginalLoadedFile()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
                .disabled(store.isRecording || store.isSeparatingLoadedFile)
                Spacer(minLength: 0)
            }
        } else {
            HStack(spacing: 6) {
                Button {
                    store.requestSeparateLoadedFile()
                } label: {
                    Label("AI 去原唱", systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(store.isRecording || store.isSeparatingStem)
                .help(store.isSeparatingStem ? "其他作品正在去原唱，请稍候" : "离线生成纯伴奏，不改动原文件")
                Spacer(minLength: 0)
            }
        }
    }

    private func statusPill(_ text: String, systemImage: String?, tint: Color) -> some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2)
            }
            Text(text)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(tint.opacity(0.13), in: Capsule())
    }

    // MARK: - Responsive Live Stage Waveform

    private var waveformSection: some View {
        LiveStageWaveformView(
            vocalSamples: store.vocalWaveHistory,
            bgmSamples: store.bgmWaveHistory,
            isActive: store.isMonitoring || store.isRecording,
            isRecording: store.isRecording,
            vocalLabel: "我的人声",
            bgmLabel: store.selectedMode == .filePlayback ? "本地伴奏" : "电脑伴奏",
            showBgmLane: true
        )
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("双轨实时波形")
        .accessibilityIdentifier("waveform-dual")
    }

    // MARK: - Elevated Studio Transport Dock

    private var transportBar: some View {
        HStack(spacing: 16) {
            Button {
                Task { await store.toggleMonitoring() }
            } label: {
                Label(
                    store.isMonitoring ? "停止监听" : "开启试麦监听",
                    systemImage: store.isMonitoring ? "speaker.slash" : "headphones"
                )
                .frame(minWidth: 122)
            }
            .buttonStyle(.bordered)
            .tint(store.isMonitoring ? SingeePalette.okGreen : nil)
            .controlSize(.large)
            .disabled(!store.canToggleAudio || store.isRecording)
            .accessibilityIdentifier("btn-monitor-toggle")

            Spacer()

            Button {
                Task { await store.toggleRecording() }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(SingeePalette.dangerRed.opacity(store.isRecording ? 0.18 : 0.10))
                            .frame(width: 40, height: 40)

                        Circle()
                            .strokeBorder(
                                SingeePalette.dangerRed.opacity(store.isRecording ? 0.85 : 0.45),
                                lineWidth: 2
                            )
                            .frame(width: 40, height: 40)

                        if store.isFinishingRecording {
                            ProgressView()
                                .controlSize(.small)
                        } else if store.isRecording {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(SingeePalette.dangerRed)
                                .frame(width: 14, height: 14)
                        } else {
                            Circle()
                                .fill(SingeePalette.dangerRed)
                                .frame(width: 24, height: 24)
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
                .padding(.leading, 6)
                .padding(.trailing, 16)
                .padding(.vertical, 5)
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

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 7) {
                    if store.isRecording {
                        Circle()
                            .fill(SingeePalette.dangerRed)
                            .frame(width: 8, height: 8)
                    } else if store.isMonitoring {
                        Circle()
                            .fill(SingeePalette.okGreen)
                            .frame(width: 8, height: 8)
                    }

                    Text(store.recordedDurationText)
                        .font(.system(size: 21, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(store.isRecording ? .primary : .secondary)
                }

                if store.totalDroppedSamples > 0 {
                    Label("丢帧 \(store.totalDroppedSamples)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(SingeePalette.warnAmber)
                } else {
                    Text(store.isRecording ? "录制中 · 双轨 48 kHz" : (store.isMonitoring ? "试麦监听中 · 48 kHz" : "就绪 · 双轨 48 kHz"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 146, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(SingeePalette.cardBackground(colorScheme))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(SingeePalette.cardBorder(colorScheme))
                .frame(height: 1)
        }
    }

    // MARK: - Bindings

    private var inputDeviceBinding: Binding<AudioObjectID?> {
        Binding(
            get: { store.selectedInputID },
            set: { store.selectInputDevice($0) }
        )
    }

    private var outputDeviceBinding: Binding<AudioObjectID?> {
        Binding(
            get: { store.selectedOutputID },
            set: { store.selectOutputDevice($0) }
        )
    }

    private var modeBinding: Binding<MacAccompanimentMode> {
        Binding(
            get: { store.selectedMode },
            set: { store.switchMode($0) }
        )
    }

    private var tapTargetBinding: Binding<AudioObjectID?> {
        Binding(
            get: { store.tapTargetAppID },
            set: { store.switchTapTargetByAppID($0) }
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
#endif
