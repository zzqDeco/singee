// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Streamlined macOS Settings tab consolidating studio preferences, audio devices,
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
        (store.stemPackState.isReady ? 1 : 0)
            + (store.denoisePackState.isReady ? 1 : 0)
            + (store.voxglueGeneralPackState.isReady ? 1 : 0)
            + (store.voxglueDfnet3PackState.isReady ? 1 : 0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                preferencesCard
                audioHardwareCard

                if store.supportsCoreAI {
                    offlineModelsCard
                }

                storageAndStatusCard
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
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

    // MARK: - 1. Appearance & Studio Defaults

    private var preferencesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("外观与默认偏好")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 12) {
                Text("外观模式")
                    .font(.subheadline)
                Spacer(minLength: 12)
                Picker("外观模式", selection: $appearanceRaw) {
                    ForEach(SingeeAppearanceMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                .accessibilityIdentifier("menu-appearance-mode")
            }

            Divider().opacity(0.55)

            HStack(spacing: 12) {
                Text("一键优化默认修音风格")
                    .font(.subheadline)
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
                Text("默认导出格式")
                    .font(.subheadline)
                Spacer(minLength: 12)
                Picker("默认导出格式", selection: $defaultExportFormatRaw) {
                    ForEach(MacExportFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
                .accessibilityIdentifier("picker-default-export-format")
            }
        }
        .studioCard(cornerRadius: 16, padding: 16)
    }

    // MARK: - 2. Audio Hardware & Speaker Acoustic Calibration

    private var audioHardwareCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("音频设备与声学标定")
                    .font(.subheadline.weight(.semibold))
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
                    .font(.subheadline)
                    .frame(width: 88, alignment: .leading)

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
                    .font(.subheadline)
                    .frame(width: 88, alignment: .leading)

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
                            .font(.subheadline)
                        if store.activeAcousticProfile != nil {
                            statusBadge("已启用本机模型", tint: SingeePalette.okGreen)
                        } else {
                            statusBadge("前奏自学习", tint: .secondary)
                        }
                    }
                    Text("18 秒扫频采样建立扬声器到麦克风声学模型，外放唱歌提取人声更干净。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if store.activeAcousticProfile != nil {
                    Button("清除", role: .destructive) {
                        store.clearActiveSpeakerAcousticProfile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording || store.isCalibratingSpeaker)
                }

                Button("采样标定…") {
                    store.showSpeakerCalibrationSheet = true
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.bgmAccent)
                .controlSize(.small)
                .disabled(store.isRecording)
                .accessibilityIdentifier("btn-open-speaker-calibration")
            }
        }
        .studioCard(cornerRadius: 16, padding: 16)
    }

    // MARK: - 3. Offline AI Model Packs & Denoise Policy

    private var offlineModelsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("离线 AI 模型")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Text("已就绪 \(readyModelCount)/4")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(readyModelCount == 4 ? SingeePalette.okGreen : .secondary)

                Button("管理模型包…") {
                    store.openModelPackSheet()
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .controlSize(.small)
                .accessibilityIdentifier("btn-model-pack")
            }

            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    modelSummaryPill(
                        title: store.stemPackEntry.displayName,
                        state: store.stemPackState
                    )
                    modelSummaryPill(
                        title: store.denoisePackEntry.displayName,
                        state: store.denoisePackState
                    )
                }
                HStack(spacing: 10) {
                    modelSummaryPill(
                        title: store.voxglueGeneralPackEntry.displayName,
                        state: store.voxglueGeneralPackState
                    )
                    modelSummaryPill(
                        title: store.voxglueDfnet3PackEntry.displayName,
                        state: store.voxglueDfnet3PackState
                    )
                }
            }

            Divider().opacity(0.55)

            Toggle(isOn: echoUseAIBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("外放人声提取启用三级 AI 深度净声")
                        .font(.subheadline)
                    Text("串联声学回声消除 + MDX 伴奏抑制 + DeepFilterNet3 净噪，无模型时自动回退纯 DSP。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(store.isCancellingEcho)
        }
        .studioCard(cornerRadius: 16, padding: 16)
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
            Text("存储与关于")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 12) {
                Text("本地作品目录")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Text("\(store.projects.count) 首 · 48 kHz 无损")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("在访达中打开") {
                    store.revealProjectsDirectoryInFinder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Divider().opacity(0.55)

            HStack(spacing: 12) {
                Text("Singee Core v\(store.coreVersionText)")
                    .font(.subheadline.monospacedDigit())
                Spacer(minLength: 8)
                Text("Apache-2.0")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("平台与能力…") {
                    showStatusSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("btn-open-status-sheet")
            }
        }
        .studioCard(cornerRadius: 16, padding: 16)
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
