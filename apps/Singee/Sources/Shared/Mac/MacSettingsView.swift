// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Dedicated macOS Settings tab consolidating fixed studio preferences, audio devices,
/// built-in speaker acoustic calibration, offline CoreAI model packs, storage, and capabilities.
struct MacSettingsView: View {
    let store: SingeeSessionStore
    @Binding var showStatusSheet: Bool

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue
    @AppStorage(SingeeDefaultPolishPreset.storageKey)
    private var defaultPolishPresetRaw: String = SingeeDefaultPolishPreset.popKtv.rawValue
    @AppStorage(SingeePreferenceKeys.macDefaultExportFormat)
    private var defaultExportFormatRaw: String = MacExportFormat.wav.rawValue

    private var readyModelCount: Int {
        (store.stemPackState.isReady ? 1 : 0) + (store.denoisePackState.isReady ? 1 : 0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let message = store.bannerMessage {
                    statusBanner(message: message, isError: store.bannerIsError)
                }

                preferencesCard
                audioHardwareCard

                if store.supportsCoreAI {
                    offlineModelsCard
                }

                storageAndStatusCard
            }
            .frame(maxWidth: 780, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(SingeePalette.canvasBackground(colorScheme))
        .navigationTitle("设置")
        .onChange(of: defaultExportFormatRaw) { _, newValue in
            if let format = MacExportFormat(rawValue: newValue) {
                store.setDefaultExportFormat(format)
            }
        }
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
        .padding(.vertical, 8)
        .background(
            tint.opacity(0.10),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - 1. Appearance & Studio Defaults

    private var preferencesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("外观与默认偏好", systemImage: "paintbrush")
                .font(.headline)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("外观模式")
                        .font(.subheadline.weight(.medium))
                    Text("默认跟随 macOS 系统浅/深色切换")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 12)

                Picker("外观模式", selection: $appearanceRaw) {
                    ForEach(SingeeAppearanceMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)
                .accessibilityIdentifier("menu-appearance-mode")
            }

            Divider().opacity(0.55)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("一键优化默认修音风格")
                        .font(.subheadline.weight(.medium))
                    Text("点击「一键全部处理」时自动应用的默认人声润色与融合预设")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 12)

                Picker("默认修音风格", selection: $defaultPolishPresetRaw) {
                    ForEach(SingeeDefaultPolishPreset.allCases) { preset in
                        Text(preset.title).tag(preset.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 170)
                .accessibilityIdentifier("picker-default-polish-preset")
            }

            Divider().opacity(0.55)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("默认导出格式")
                        .font(.subheadline.weight(.medium))
                    Text("打开作品页面时默认选中的混音导出格式")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 12)

                Picker("默认导出格式", selection: $defaultExportFormatRaw) {
                    ForEach(MacExportFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 210)
                .accessibilityIdentifier("picker-default-export-format")
            }
        }
        .studioCard(cornerRadius: 14, padding: 16)
    }

    // MARK: - 2. Audio Hardware & Speaker Acoustic Calibration

    private var audioHardwareCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("音频设备与外放声学标定", systemImage: "headphones")
                    .font(.headline)
                Spacer()
                Button {
                    store.refreshDevices()
                    store.refreshRunningApps()
                } label: {
                    Label("刷新设备", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isRecording)
            }

            HStack(spacing: 12) {
                Text("输入麦克风")
                    .font(.subheadline.weight(.medium))
                    .frame(width: 96, alignment: .leading)

                Picker("输入麦克风", selection: inputDeviceBinding) {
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
            }

            HStack(spacing: 12) {
                Text("监听输出")
                    .font(.subheadline.weight(.medium))
                    .frame(width: 96, alignment: .leading)

                Picker("监听输出", selection: outputDeviceBinding) {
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
            }

            Divider().opacity(0.55)

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("本机外放声学标定")
                            .font(.subheadline.weight(.medium))
                        if store.activeAcousticProfile != nil {
                            statusBadge("已启用本机模型", tint: SingeePalette.okGreen)
                        } else {
                            statusBadge("自动前奏自学习", tint: .secondary)
                        }
                    }
                    Text("播放 18 秒测试扫频并在本地训练当前扬声器 → 麦克风去背景声学模型，外放唱歌提取人声更干净。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if store.activeAcousticProfile != nil {
                    Button("清除标定", role: .destructive) {
                        store.clearActiveSpeakerAcousticProfile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording || store.isCalibratingSpeaker)
                }

                Button("本机采样标定…") {
                    store.showSpeakerCalibrationSheet = true
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.bgmAccent)
                .controlSize(.small)
                .disabled(store.isRecording)
                .accessibilityIdentifier("btn-open-speaker-calibration")
            }
        }
        .studioCard(cornerRadius: 14, padding: 16)
    }

    // MARK: - 3. Offline AI Model Packs & Denoise Policy

    private var offlineModelsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label("离线 AI 模型与净声策略", systemImage: "sparkles.rectangle.stack")
                    .font(.headline)

                Spacer()

                Text("已就绪 \(readyModelCount)/2")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(readyModelCount == 2 ? SingeePalette.okGreen : .secondary)

                Button("离线模型包管理…") {
                    store.openModelPackSheet()
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .controlSize(.small)
                .accessibilityIdentifier("btn-model-pack")
            }

            HStack(spacing: 12) {
                modelSummaryPill(
                    title: store.stemPackEntry.displayName,
                    state: store.stemPackState
                )
                modelSummaryPill(
                    title: store.denoisePackEntry.displayName,
                    state: store.denoisePackState
                )
            }

            Divider().opacity(0.55)

            Toggle(isOn: echoUseAIBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("外放人声提取启用三级 AI 深度净声（推荐）")
                        .font(.subheadline.weight(.medium))
                    Text("自动串联声学回声消除 + MDX 伴奏抑制 + DeepFilterNet3 48 kHz 净噪，未安装模型包时自动回退纯 DSP。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(store.isCancellingEcho)
        }
        .studioCard(cornerRadius: 14, padding: 16)
    }

    private func modelSummaryPill(title: String, state: ModelPackInstallState) -> some View {
        let (label, tint): (String, Color) = switch state {
        case .ready:
            ("已就绪", SingeePalette.okGreen)
        case .installedPendingLicense:
            ("待确认许可", SingeePalette.warnAmber)
        case .notInstalled:
            ("未安装", .secondary)
        case .downloading:
            ("导入中", SingeePalette.bgmAccent)
        case .failed:
            ("异常", SingeePalette.dangerRed)
        }

        return HStack(spacing: 8) {
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            statusBadge(label, tint: tint)
        }
        .frame(maxWidth: .infinity)
        .studioInset(cornerRadius: 9, padding: 9)
    }

    // MARK: - 4. Storage & Core Capabilities

    private var storageAndStatusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("存储与核心状态", systemImage: "internaldrive")
                .font(.headline)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("作品本地存储目录")
                        .font(.subheadline.weight(.medium))
                    Text("当前共保存 \(store.projects.count) 个非破坏性双轨 .singee 作品包（48 kHz / 32-bit Float）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button("在访达中打开目录") {
                    store.revealProjectsDirectoryInFinder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Divider().opacity(0.55)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Singee Core v\(store.coreVersionText)")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                    Text("Rust UniFFI + C11 无锁实时管线 · Apache-2.0 开源许可")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Button("查看平台与框架能力…") {
                    showStatusSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("btn-open-status-sheet")
            }
        }
        .studioCard(cornerRadius: 14, padding: 16)
    }

    // MARK: - Helpers & Bindings

    private func statusBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                tint == .secondary ? Color.primary.opacity(0.07) : tint.opacity(0.14),
                in: Capsule()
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

    private var inputDeviceBinding: Binding<AudioObjectID?> {
        Binding(
            get: { store.selectedInputID },
            set: { newID in
                if let newID {
                    store.selectInputDevice(newID)
                }
            }
        )
    }

    private var outputDeviceBinding: Binding<AudioObjectID?> {
        Binding(
            get: { store.selectedOutputID },
            set: { newID in
                if let newID {
                    store.selectOutputDevice(newID)
                }
            }
        )
    }

    private var echoUseAIBinding: Binding<Bool> {
        Binding(
            get: { store.echoUseAIResidualCleanup },
            set: { store.echoUseAIResidualCleanup = $0 }
        )
    }
}
#endif
