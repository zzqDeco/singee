// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import SingeeApple
import SwiftUI

/// Primary macOS recording workspace with hardware health checks, mode switch, live faders, and waveform.
struct RecordView: View {
    let store: SingeeSessionStore

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let message = store.bannerMessage {
                        statusBanner(message: message, isError: store.bannerIsError)
                    }

                    hardwareHealthCard
                    accompanimentModeCard
                    liveMixerSection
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

    // MARK: - Hardware Health

    private var hardwareHealthCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "mic")
                        .foregroundStyle(.secondary)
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
                    .disabled(store.isRecording || store.inputDevices.isEmpty)
                    .frame(minWidth: 130, maxWidth: 210)
                }

                HStack(spacing: 6) {
                    Image(systemName: store.health.isBuiltInSpeakerOutput ? "speaker.wave.2" : "headphones")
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
                    .disabled(store.isRecording || store.outputDevices.isEmpty)
                    .frame(minWidth: 130, maxWidth: 210)
                }

                Button {
                    store.refreshDevices()
                    store.refreshRunningApps()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isRecording)
                .help("刷新音频设备与运行中的应用")

                Spacer(minLength: 8)

                latencyBadge
            }

            if store.telemetry.feedbackTripped {
                alertStrip(
                    icon: "speaker.slash.fill",
                    tint: .red,
                    message: "检测到疑似啸叫，已自动静音耳返"
                ) {
                    Button("解除静音并恢复") {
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
                    message: "暂未收到系统声音，若已播放伴奏请检查系统音频录制权限"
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
                    message: "当前使用内置扬声器，已锁定关闭耳返以防啸叫；录完可在「作品与导出」中一键提取人声、消除外放串音。"
                ) {
                    EmptyView()
                }
            }

            if store.health.isBluetoothOutput && store.health.isBluetoothInput {
                alertStrip(
                    icon: "wave.3.right",
                    tint: .orange,
                    message: "已连接蓝牙耳机与蓝牙麦克风：无线延迟较高（已自动关闭耳返，可改用通透模式），且蓝牙麦会降质为通话音质。"
                ) {
                    switchNonBluetoothMicButton
                }
            } else if store.health.isBluetoothOutput && !store.health.isBluetoothInput {
                alertStrip(
                    icon: "wave.3.right",
                    tint: .orange,
                    message: "当前使用蓝牙耳机，往返延迟较高，已自动关闭软件耳返（建议开启耳机通透模式，录完将自动对齐）。"
                ) {
                    EmptyView()
                }
            } else if !store.health.isBluetoothOutput && store.health.isBluetoothInput {
                alertStrip(
                    icon: "wave.3.right",
                    tint: .orange,
                    message: "当前使用蓝牙麦克风，可能触发通话降质，建议切换为内置或有线麦克风。"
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
        .padding(12)
        .cardSurface()
    }

    @ViewBuilder
    private var switchNonBluetoothMicButton: some View {
        if store.preferredNonBluetoothMic != nil {
            Button("改用内置/有线麦克风") {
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
                : "估算往返音频延迟"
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
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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

    // MARK: - Accompaniment Mode

    private var accompanimentModeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("伴奏模式")
                    .font(.headline)
                Spacer()
                if store.isRecording {
                    Label("录音中已锁定模式切换", systemImage: "lock.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
            }

            Picker("伴奏模式", selection: modeBinding) {
                ForEach(store.availableModes, id: \.self) { mode in
                    Text(mode.localizedTitle).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(store.isRecording)
            .accessibilityIdentifier("picker-mode")

            Text(store.selectedMode.localizedSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()
                .opacity(0.6)

            switch store.selectedMode {
            case .systemPassthrough, .systemManagedMix:
                HStack(spacing: 10) {
                    Text("伴奏来源")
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
                    .disabled(store.isRecording)
                    .frame(maxWidth: 320)

                    Button {
                        store.refreshRunningApps()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording)
                    .help("刷新正在运行的 App 列表")

                    Spacer()
                }

            case .filePlayback:
                HStack(spacing: 12) {
                    Button {
                        store.importAccompanimentFile()
                    } label: {
                        Label(
                            store.loadedFileName == nil ? "选择伴奏文件" : "更换伴奏文件",
                            systemImage: "folder.badge.plus"
                        )
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isRecording || store.isSeparatingStem)

                    if let fileName = store.loadedFileName {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fileName)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let duration = store.loadedFileDurationSec {
                                Text("时长 \(SingeeSessionStore.formatDuration(seconds: duration))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("尚未载入本地伴奏（支持 WAV、MP3、M4A、FLAC、AIFF 等）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if store.loadedFileName != nil && store.supportsCoreAI {
                        if store.isSeparatingStem {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(store.stemStatusText.isEmpty ? "正在离线分离…" : store.stemStatusText)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Button("取消") {
                                    store.cancelStemSeparation()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        } else if store.loadedFileUsingInstrumental {
                            HStack(spacing: 6) {
                                Text("已去原唱")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.12), in: Capsule())
                                Button("恢复原文件") {
                                    store.restoreOriginalLoadedFile()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(store.isRecording || store.isBusyProcessingAudio)
                            }
                        } else {
                            Button("AI 去原唱") {
                                store.requestSeparateLoadedFile()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isRecording || store.isBusyProcessingAudio)
                        }
                    }
                }
            }
        }
        .padding(12)
        .cardSurface()
    }

    // MARK: - Live Dual-Fader Mixer

    private var liveMixerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            vocalMixerCard
            bgmMixerCard
        }
    }

    private var vocalMixerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("我的声音（耳返）", systemImage: "mic.fill")
                    .font(.headline)
                Spacer()
                if store.telemetry.vocalClipped {
                    Text("稍微离麦远一点")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.14), in: Capsule())
                }
            }

            HStack(spacing: 8) {
                Toggle("开启耳返", isOn: monitorEnabledBinding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(store.health.monitoringLockedOff)
                    .accessibilityIdentifier("toggle-monitor")

                if store.health.monitoringLockedOff {
                    Label("外放已防啸叫锁定", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("耳返音量")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((store.vocalMonitorGain * 100).rounded()))%")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                Slider(value: vocalGainBinding, in: 0.0...2.0)
                    .disabled(store.health.monitoringLockedOff || !store.monitorEnabled)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Toggle("轻混响", isOn: reverbEnabledBinding)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    Spacer()
                    if store.reverbEnabled {
                        Text("湿声比 \(Int((store.reverbWet * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if store.reverbEnabled {
                    Slider(value: reverbWetBinding, in: 0.0...0.6)
                        .controlSize(.small)
                }
                Text("混响与耳返音量仅作用于监听，原始干声始终保持纯净。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            LevelMeterView(
                level: store.telemetry.vocalPeak,
                peakHold: store.vocalPeakHold,
                rms: store.telemetry.vocalRms,
                clipped: store.telemetry.vocalClipped
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 162, alignment: .topLeading)
        .cardSurface()
    }

    private var bgmMixerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(store.selectedMode == .filePlayback ? "本地伴奏" : "电脑伴奏", systemImage: "music.note")
                    .font(.headline)
                Spacer()
                Text("推子前原声落盘")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            switch store.selectedMode {
            case .systemManagedMix, .filePlayback:
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("伴奏监听音量（实时）")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((store.bgmMonitorGain * 100).rounded()))%")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    Slider(value: bgmGainBinding, in: 0.0...2.0)
                }

                Text(
                    store.selectedMode == .systemManagedMix
                        ? "此滑块实时控制耳机中听到的伴奏大小，不影响录制的伴奏原声电平。"
                        : "试唱时可随时平衡本地伴奏与人声监听比例，录音与导出阶段仍可再次微调。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)

            case .systemPassthrough:
                VStack(alignment: .leading, spacing: 8) {
                    Text("伴奏电平（直通 · 监听请在播放器调节）")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Text("系统直通模式不接管播放器输出，以保持最低延迟。如需在此直接推拉伴奏监听音量，可切换为接管调音。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)

                    if store.availableModes.contains(.systemManagedMix) {
                        Button {
                            store.switchMode(.systemManagedMix)
                        } label: {
                            Label("切换为接管调音", systemImage: "slider.horizontal.3")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isRecording)
                    }
                }
            }

            Spacer(minLength: 0)

            LevelMeterView(
                level: store.telemetry.bgmPeak,
                peakHold: store.bgmPeakHold,
                rms: store.telemetry.bgmRms,
                clipped: false
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 162, alignment: .topLeading)
        .cardSurface()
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
            get: { store.vocalMonitorGain },
            set: { store.setVocalMonitorGain($0) }
        )
    }

    private var bgmGainBinding: Binding<Float> {
        Binding(
            get: { store.bgmMonitorGain },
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
            get: { store.reverbWet },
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
