// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import SingeeApple
import SwiftUI

/// Primary macOS recording workspace with spatially grouped vocal/accompaniment cards,
/// compact output header, progressive-disclosure monitor tuning, dual waveform, and transport bar.
struct RecordView: View {
    let store: SingeeSessionStore

    @State private var showVocalMonitorOptions = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let message = store.bannerMessage {
                        statusBanner(message: message, isError: store.bannerIsError)
                    }

                    outputHeaderRow
                    activeAlertStrips
                    trackCardsRow
                    waveformSection
                }
                .padding(14)
            }

            Divider()
            transportBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("录音")
    }

    // MARK: - Status Banner

    private func statusBanner(message: String, isError: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.accentColor)
            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Button {
                store.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            (isError ? Color.red : Color.accentColor).opacity(0.10),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder((isError ? Color.red : Color.accentColor).opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - Top Slim Output Row

    private var outputHeaderRow: some View {
        HStack(spacing: 8) {
            Image(systemName: store.health.isBuiltInSpeakerOutput ? "speaker.wave.2" : "headphones")
                .foregroundStyle(.secondary)
            Text("输出")
                .font(.subheadline)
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
            .frame(minWidth: 150, maxWidth: 250)

            Button {
                store.refreshDevices()
                store.refreshRunningApps()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .disabled(store.isRecording)
            .help("刷新音频设备与运行中的应用")

            Spacer(minLength: 8)

            latencyBadge
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private var activeAlertStrips: some View {
        if store.telemetry.feedbackTripped {
            alertStrip(
                icon: "speaker.slash.fill",
                tint: .red,
                message: "检测到疑似啸叫，已自动静音耳返。"
            ) {
                Button("解除静音") {
                    store.clearEmergencyMute()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            }
        }

        if store.shouldShowTapSilentWarning {
            alertStrip(
                icon: "exclamationmark.triangle.fill",
                tint: .orange,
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
                tint: .orange,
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
                tint: .orange,
                message: "蓝牙耳机延迟较高已关闭耳返，且蓝牙麦会降质为通话音质。"
            ) {
                switchNonBluetoothMicButton
            }
        } else if store.health.isBluetoothOutput {
            alertStrip(
                icon: "wave.3.right",
                tint: .orange,
                message: "蓝牙耳机延迟较高，已自动关闭耳返（建议开启耳机通透模式）。"
            ) {
                EmptyView()
            }
        } else if store.health.isBluetoothInput {
            alertStrip(
                icon: "wave.3.right",
                tint: .orange,
                message: "蓝牙麦克风会降质为通话音质，建议切换为内置或有线麦克风。"
            ) {
                switchNonBluetoothMicButton
            }
        }

        if store.health.inputDevice == nil {
            alertStrip(
                icon: "mic.slash.fill",
                tint: .orange,
                message: "未检测到可用麦克风。"
            ) {
                EmptyView()
            }
        }

        if store.health.outputDevice == nil {
            alertStrip(
                icon: "speaker.slash.fill",
                tint: .orange,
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
            (String(format: "%.1f ms · 蓝牙高延迟", ms), .orange)
        } else if ms <= 12 {
            (String(format: "%.1f ms · 极低延迟", ms), .green)
        } else if ms <= 25 {
            (String(format: "%.1f ms · 低延迟", ms), .blue)
        } else {
            (String(format: "%.1f ms · 延迟偏高", ms), .orange)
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
        .padding(.vertical, 5)
        .background(tint.opacity(0.12), in: Capsule())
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
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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

    // MARK: - Side-by-Side Track Cards

    private var trackCardsRow: some View {
        HStack(alignment: .top, spacing: 12) {
            vocalTrackCard
            bgmTrackCard
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var vocalTrackCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("我的人声", systemImage: "mic.fill")
                    .font(.headline)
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
                .frame(minWidth: 110, maxWidth: 190)
            }

            HStack(spacing: 8) {
                Toggle("耳返监听", isOn: monitorEnabledBinding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(store.health.monitoringLockedOff)
                    .accessibilityIdentifier("toggle-monitor")

                if store.health.monitoringLockedOff {
                    statusPill("外放已锁定", systemImage: "lock.fill", tint: .orange)
                } else if store.health.isBluetoothOutput {
                    statusPill("蓝牙建议关闭", systemImage: nil, tint: .orange)
                }

                Spacer(minLength: 4)

                if store.telemetry.vocalClipped {
                    statusPill("稍微离麦远一点", systemImage: nil, tint: .red)
                }
            }

            LevelMeterView(
                level: store.telemetry.vocalPeak,
                peakHold: store.vocalPeakHold,
                rms: store.telemetry.vocalRms,
                clipped: store.telemetry.vocalClipped
            )

            DisclosureGroup("耳返音量与混响", isExpanded: $showVocalMonitorOptions) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("耳返音量")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .leading)
                        Slider(value: vocalGainBinding, in: 0.0...1.5)
                            .controlSize(.small)
                            .disabled(store.health.monitoringLockedOff || !store.monitorEnabled)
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
                            Slider(value: reverbWetBinding, in: 0.0...0.6)
                                .controlSize(.small)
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
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }

    private var bgmTrackCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("伴奏", systemImage: "music.note")
                    .font(.headline)
                    .lineLimit(1)
                    .layoutPriority(1)

                if store.isRecording {
                    statusPill("已锁定", systemImage: "lock.fill", tint: .orange)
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

            LevelMeterView(
                level: store.telemetry.bgmPeak,
                peakHold: store.bgmPeakHold,
                rms: store.telemetry.bgmRms,
                clipped: false
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }

    @ViewBuilder
    private var bgmSourceControls: some View {
        switch store.selectedMode {
        case .systemPassthrough, .systemManagedMix:
            HStack(spacing: 6) {
                Text("来源")
                    .font(.subheadline)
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
                    .font(.caption)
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
            Slider(value: bgmGainBinding, in: 0.0...1.5)
                .controlSize(.small)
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
                statusPill("已去原唱", systemImage: nil, tint: .green)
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
        .background(tint.opacity(0.12), in: Capsule())
    }

    // MARK: - Waveform

    private var waveformSection: some View {
        DualWaveformView(
            vocalSamples: store.vocalWaveHistory,
            bgmSamples: store.bgmWaveHistory,
            isActive: store.isMonitoring || store.isRecording,
            isRecording: store.isRecording,
            bgmLabel: store.selectedMode == .filePlayback ? "本地伴奏" : "电脑伴奏"
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("双轨实时波形")
        .accessibilityIdentifier("waveform-dual")
    }

    // MARK: - Bottom Transport Bar

    private var transportBar: some View {
        HStack(spacing: 16) {
            Button {
                Task { await store.toggleMonitoring() }
            } label: {
                Label(
                    store.isMonitoring ? "停止监听" : "开启试麦监听",
                    systemImage: store.isMonitoring ? "speaker.slash" : "headphones"
                )
                .frame(minWidth: 120)
            }
            .buttonStyle(.bordered)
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
                            .strokeBorder(Color.red.opacity(0.45), lineWidth: 2.5)
                            .frame(width: 40, height: 40)

                        if store.isFinishingRecording {
                            ProgressView()
                                .controlSize(.small)
                        } else if store.isRecording {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.red)
                                .frame(width: 14, height: 14)
                        } else {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 26, height: 26)
                        }
                    }

                    Text(
                        store.isFinishingRecording
                            ? "正在保存…"
                            : (store.isRecording ? "停止录制" : "开始录制")
                    )
                    .font(.headline)
                    .foregroundStyle(.primary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .disabled(!store.canToggleAudio)
            .accessibilityIdentifier("btn-record-toggle")
            .accessibilityLabel(store.isRecording ? "停止录制" : "开始录制")

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 6) {
                    if store.isRecording {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                    } else if store.isMonitoring {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 8, height: 8)
                    }
                    Text(store.recordedDurationText)
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(store.isRecording ? .primary : .secondary)
                }

                if store.totalDroppedSamples > 0 {
                    Label("丢帧 \(store.totalDroppedSamples)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.orange)
                } else {
                    Text(store.isRecording ? "录制中 · 双轨 48 kHz" : (store.isMonitoring ? "监听中" : "就绪"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 136, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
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

    private var vocalGainBinding: Binding<Float> {
        Binding(
            get: { min(max(store.vocalMonitorGain, 0.0), 1.5) },
            set: { store.setVocalMonitorGain($0) }
        )
    }

    private var bgmGainBinding: Binding<Float> {
        Binding(
            get: { min(max(store.bgmMonitorGain, 0.0), 1.5) },
            set: { store.setBgmMonitorGain($0) }
        )
    }

    private var reverbEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.reverbEnabled },
            set: { store.setReverbEnabled($0) }
        )
    }

    private var reverbWetBinding: Binding<Float> {
        Binding(
            get: { min(max(store.reverbWet, 0.0), 0.6) },
            set: { store.setReverbWet($0) }
        )
    }
}

private extension View {
    func cardSurface() -> some View {
        self
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
            )
    }
}
#endif
