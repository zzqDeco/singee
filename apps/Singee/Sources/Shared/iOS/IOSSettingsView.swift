// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Dedicated iOS 27 Settings tab consolidating global appearance, studio defaults,
/// offline CoreAI model packs, audio route diagnostics, and platform capabilities.
struct IOSSettingsView: View {
    let store: IOSSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue
    @AppStorage(SingeeDefaultPolishPreset.storageKey)
    private var defaultPolishPresetRaw: String = SingeeDefaultPolishPreset.popKtv.rawValue
    @AppStorage(SingeePreferenceKeys.iosDefaultExportFormat)
    private var defaultExportFormatRaw: String = IOSExportFormat.m4a.rawValue

    @State private var isScanningModels = false

    private var readyModelCount: Int {
        (store.stemPackState.isReady ? 1 : 0) + (store.denoisePackState.isReady ? 1 : 0)
    }

    var body: some View {
        NavigationStack {
            List {
                preferencesSection

                if store.supportsCoreAI {
                    offlineModelsSection
                }

                audioDiagnosticsSection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: defaultExportFormatRaw) { _, newValue in
                if let fmt = IOSExportFormat(rawValue: newValue) {
                    store.setDefaultExportFormat(fmt)
                }
            }
        }
    }

    // MARK: - Appearance & Studio Defaults

    private var preferencesSection: some View {
        Section("外观与默认偏好") {
            Picker("外观模式", selection: $appearanceRaw) {
                ForEach(SingeeAppearanceMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.iconName)
                        .tag(mode.rawValue)
                }
            }
            .accessibilityIdentifier("ios-picker-appearance-mode")

            Picker("一键优化默认修音风格", selection: $defaultPolishPresetRaw) {
                ForEach(SingeeDefaultPolishPreset.allCases) { preset in
                    Text(preset.title).tag(preset.rawValue)
                }
            }
            .accessibilityIdentifier("ios-picker-default-polish-preset")

            Picker("默认导出格式", selection: $defaultExportFormatRaw) {
                ForEach(IOSExportFormat.allCases) { format in
                    Text(format.title).tag(format.rawValue)
                }
            }
            .accessibilityIdentifier("ios-picker-default-export-format")
        }
    }

    // MARK: - Offline CoreAI Model Packs

    private var offlineModelsSection: some View {
        Section {
            modelStatusRow(
                title: store.stemPackEntry.displayName,
                state: store.stemPackState
            )
            modelStatusRow(
                title: store.denoisePackEntry.displayName,
                state: store.denoisePackState
            )

            Button {
                store.openModelPackSheet()
            } label: {
                HStack {
                    Label("管理离线 AI 模型包", systemImage: "sparkles.rectangle.stack")
                    Spacer()
                    if store.pendingLicensePackCount > 0 {
                        Text("\(store.pendingLicensePackCount) 待确认")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(SingeePalette.warnAmber)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(SingeePalette.warnAmber.opacity(0.14), in: Capsule())
                    } else {
                        Text("\(readyModelCount)/2 已就绪")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier("ios-settings-btn-model-pack")

            Button {
                isScanningModels = true
                Task {
                    await store.scanPreStagedModelPacks()
                    isScanningModels = false
                }
            } label: {
                HStack {
                    Label("扫描「文件」预置模型目录", systemImage: "folder.badge.gearshape")
                    Spacer()
                    if isScanningModels {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isScanningModels || store.isImportingModelPack)
        } header: {
            Text("离线 AI 模型")
        } footer: {
            Text("零模型包也可完整使用录音、混音、自动修音与导出；移除模型不会影响已保存作品。")
        }
    }

    private func modelStatusRow(title: String, state: ModelPackInstallState) -> some View {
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
            ("导入失败", SingeePalette.dangerRed)
        }

        return HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(tint)
        }
    }

    // MARK: - Audio & Route Diagnostics

    private var audioDiagnosticsSection: some View {
        Section {
            LabeledContent("当前音频路由", value: currentRouteLabel)
            LabeledContent("音频采集规格", value: "48 kHz / 32-bit Float 双轨无损")
            LabeledContent("伴奏内录方案", value: "iOS 27 ScreenCaptureKit")
        } header: {
            Text("音频与路由状态")
        } footer: {
            Text("移动端耳返已关闭以避免回环与蓝牙延迟干扰；录音原轨始终保持无损。")
        }
    }

    private var currentRouteLabel: String {
        let name = store.health.outputName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            return name
        }
        switch store.health.routeKind {
        case .wiredHeadphones: return "有线耳机"
        case .bluetooth: return "蓝牙耳机"
        case .builtInSpeaker: return "内置扬声器"
        }
    }

    // MARK: - Storage & About

    private var aboutSection: some View {
        Section("关于与能力") {
            LabeledContent("已保存作品", value: "\(store.projects.count) 首")
            NavigationLink {
                RootView()
            } label: {
                Label("平台与 Apple 27 ML 能力", systemImage: "cpu")
            }
            LabeledContent("核心版本", value: "v\(store.coreVersionText) · Apache-2.0")
        }
    }
}
#endif
