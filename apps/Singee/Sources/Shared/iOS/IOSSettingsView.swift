// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Streamlined iOS 27 Settings tab organized into clean hierarchical category entries:
/// General, Studio & Audio, Offline Studio AI, and About (housing Storage, Support, and Diagnostics).
struct IOSSettingsView: View {
    let store: IOSSessionStore

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var localeController = SingeeLocaleController.shared
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue
    @AppStorage(SingeeDefaultPolishPreset.storageKey)
    private var defaultPolishPresetRaw: String = SingeeDefaultPolishPreset.popKtv.rawValue
    @AppStorage(SingeePreferenceKeys.iosDefaultExportFormat)
    private var defaultExportFormatRaw: String = IOSExportFormat.m4a.rawValue

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var currentDefaultPreset: SingeeDefaultPolishPreset {
        SingeeDefaultPolishPreset(rawValue: defaultPolishPresetRaw) ?? .popKtv
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        IOSGeneralSettingsView()
                    } label: {
                        categoryRow(
                            title: L10n.tr("shared.settings.section.general"),
                            subtitle: L10n.tr("shared.settings.row.general.subtitle"),
                            trailing: currentAppearance.title,
                            systemImage: "gearshape.fill",
                            tint: SingeeColor.brand
                        )
                    }
                    .accessibilityIdentifier("ios-settings-nav-general")

                    NavigationLink {
                        IOSStudioAudioSettingsView(store: store)
                    } label: {
                        categoryRow(
                            title: L10n.tr("shared.settings.section.studio_audio"),
                            subtitle: L10n.tr("shared.settings.row.studio_audio.subtitle"),
                            trailing: currentDefaultPreset.title,
                            systemImage: "waveform.badge.mic",
                            tint: SingeeColor.brand
                        )
                    }
                    .accessibilityIdentifier("ios-settings-nav-studio-audio")

                    if store.supportsCoreAI {
                        NavigationLink {
                            IOSOfflineModelsView(store: store)
                        } label: {
                            HStack(spacing: SingeeSpacing.m) {
                                IOSSettingsIcon(
                                    systemName: "sparkles.rectangle.stack.fill",
                                    tint: SingeeColor.brand
                                )

                                VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                                    Text(L10n.tr("shared.settings.section.offline_ai"))
                                        .singeeTextStyle(.body)
                                        .foregroundStyle(.primary)
                                    Text(L10n.tr("ios.settings.offline_ai_manage_subtitle"))
                                        .singeeTextStyle(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                                    if dynamicTypeSize.isAccessibilitySize {
                                        offlineModelsBadge
                                    }
                                }

                                if !dynamicTypeSize.isAccessibilitySize {
                                    Spacer(minLength: SingeeSpacing.s)
                                    offlineModelsBadge
                                }
                            }
                            .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                        }
                        .accessibilityIdentifier("ios-settings-btn-model-pack")
                    }
                }

                Section {
                    NavigationLink {
                        IOSAboutSettingsView(store: store)
                    } label: {
                        categoryRow(
                            title: L10n.tr("shared.settings.section.about"),
                            subtitle: L10n.tr("shared.settings.row.about.subtitle"),
                            trailing: "v\(store.coreVersionText)",
                            systemImage: "info.circle.fill",
                            tint: .secondary,
                            monospacedTrailing: true
                        )
                    }
                    .accessibilityIdentifier("ios-settings-nav-about")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L10n.tr("ios.tab.settings"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                store.refreshStorageUsage()
            }
            .onChange(of: defaultExportFormatRaw) { _, newValue in
                if let fmt = IOSExportFormat(rawValue: newValue) {
                    store.setDefaultExportFormat(fmt)
                }
            }
        }
    }

    private func categoryRow(
        title: String,
        subtitle: String,
        trailing: String,
        systemImage: String,
        tint: Color,
        monospacedTrailing: Bool = false
    ) -> some View {
        HStack(spacing: SingeeSpacing.m) {
            IOSSettingsIcon(systemName: systemImage, tint: tint)

            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                Text(title)
                    .singeeTextStyle(.body)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                if dynamicTypeSize.isAccessibilitySize {
                    trailingValueText(trailing, monospaced: monospacedTrailing)
                }
            }

            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: SingeeSpacing.s)
                trailingValueText(trailing, monospaced: monospacedTrailing)
            }
        }
        .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
    }

    @ViewBuilder
    private var offlineModelsBadge: some View {
        if store.pendingLicensePackCount > 0 {
            SingeeStatusBadge(
                L10n.fmt("ios.settings.pending_license_count", store.pendingLicensePackCount),
                kind: .warning
            )
        } else {
            SingeeStatusBadge(
                L10n.fmt("shared.models.summary.ready_count", store.readyCapabilityCount, 5),
                kind: store.readyCapabilityCount == 5 ? .success : .neutral,
                systemImage: store.readyCapabilityCount == 5 ? "checkmark.circle.fill" : "circle.dashed"
            )
        }
    }

    @ViewBuilder
    private func trailingValueText(_ text: String, monospaced: Bool) -> some View {
        if monospaced {
            Text(text)
                .singeeTextStyle(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            Text(text)
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// Secondary page: Appearance Mode and Interface Language.
struct IOSGeneralSettingsView: View {
    @State private var localeController = SingeeLocaleController.shared
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    private var appLanguageBinding: Binding<SingeeAppLanguage> {
        Binding(
            get: { localeController.language },
            set: { localeController.setLanguage($0) }
        )
    }

    var body: some View {
        List {
            Section {
                Picker(selection: $appearanceRaw) {
                    ForEach(SingeeAppearanceMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.iconName)
                            .tag(mode.rawValue)
                    }
                } label: {
                    IOSSettingsRowLabel(
                        title: L10n.tr("ios.settings.appearance_mode"),
                        systemImage: "paintbrush.fill",
                        tint: SingeeColor.brand
                    )
                }
                .accessibilityIdentifier("ios-picker-appearance-mode")

                Picker(selection: appLanguageBinding) {
                    ForEach(SingeeAppLanguage.allCases) { lang in
                        Text(lang.autonym).tag(lang)
                    }
                } label: {
                    IOSSettingsRowLabel(
                        title: L10n.tr("ios.settings.language"),
                        systemImage: "globe",
                        tint: SingeeColor.brand
                    )
                }
                .accessibilityIdentifier("ios-picker-app-language")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("shared.settings.section.general"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Secondary page: Recording defaults, Export Format, AI Echo Cleanup, and active audio route.
struct IOSStudioAudioSettingsView: View {
    let store: IOSSessionStore

    @AppStorage(SingeeDefaultPolishPreset.storageKey)
    private var defaultPolishPresetRaw: String = SingeeDefaultPolishPreset.popKtv.rawValue
    @AppStorage(SingeePreferenceKeys.iosDefaultExportFormat)
    private var defaultExportFormatRaw: String = IOSExportFormat.m4a.rawValue

    private var echoUseAIBinding: Binding<Bool> {
        Binding(
            get: { store.echoUseAIResidualCleanup },
            set: { store.setEchoUseAIResidualCleanup($0) }
        )
    }

    var body: some View {
        List {
            Section {
                Picker(selection: $defaultPolishPresetRaw) {
                    ForEach(SingeeDefaultPolishPreset.allCases) { preset in
                        Text(preset.title).tag(preset.rawValue)
                    }
                } label: {
                    IOSSettingsRowLabel(
                        title: L10n.tr("ios.settings.default_polish_preset"),
                        systemImage: "wand.and.stars",
                        tint: SingeeColor.brand
                    )
                }
                .accessibilityIdentifier("ios-picker-default-polish-preset")

                Picker(selection: $defaultExportFormatRaw) {
                    ForEach(IOSExportFormat.allCases) { format in
                        Text(format.title).tag(format.rawValue)
                    }
                } label: {
                    IOSSettingsRowLabel(
                        title: L10n.tr("ios.settings.default_export_format"),
                        systemImage: "square.and.arrow.up.fill",
                        tint: SingeeColor.brand
                    )
                }
                .accessibilityIdentifier("ios-picker-default-export-format")

                if store.supportsCoreAI {
                    Toggle(isOn: echoUseAIBinding) {
                        HStack(spacing: SingeeSpacing.m) {
                            IOSSettingsIcon(
                                systemName: "waveform.badge.magnifyingglass",
                                tint: SingeeColor.brand
                            )
                            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                                Text(L10n.tr("ios.settings.echo_ai_title"))
                                    .singeeTextStyle(.body)
                                Text(L10n.tr("ios.settings.echo_ai_subtitle"))
                                    .singeeTextStyle(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .disabled(store.isCancellingEcho)
                    .accessibilityIdentifier("ios-toggle-echo-ai-cleanup")
                }
            }

            Section {
                LabeledContent {
                    Text(currentRouteLabel)
                        .singeeTextStyle(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } label: {
                    IOSSettingsRowLabel(
                        title: L10n.tr("ios.settings.current_audio_route"),
                        systemImage: currentRouteIconName,
                        tint: .secondary
                    )
                }
            } footer: {
                Text(L10n.tr("ios.settings.audio_route_footer"))
                    .singeeTextStyle(.footnote)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("shared.settings.section.studio_audio"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: defaultExportFormatRaw) { _, newValue in
            if let fmt = IOSExportFormat(rawValue: newValue) {
                store.setDefaultExportFormat(fmt)
            }
        }
    }

    private var currentRouteLabel: String {
        let name = store.health.outputName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            return name
        }
        switch store.health.routeKind {
        case .wiredHeadphones: return L10n.tr("ios.route.wired_headphones")
        case .bluetooth: return L10n.tr("ios.route.bluetooth_headphones")
        case .builtInSpeaker: return L10n.tr("ios.route.builtin_speaker")
        }
    }

    private var currentRouteIconName: String {
        switch store.health.routeKind {
        case .wiredHeadphones: return "headphones"
        case .bluetooth: return "airpodspro"
        case .builtInSpeaker: return "speaker.wave.2.fill"
        }
    }
}

/// Secondary page: Storage usage, Privacy Policy & Support links, and Core Diagnostics.
struct IOSAboutSettingsView: View {
    let store: IOSSessionStore

    var body: some View {
        List {
            Section(L10n.tr("shared.settings.storage.title")) {
                LabeledContent {
                    Text(storageSummaryText)
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } label: {
                    IOSSettingsRowLabel(
                        title: L10n.tr("shared.settings.storage.title"),
                        systemImage: "internaldrive.fill",
                        tint: .secondary
                    )
                }
            }

            Section {
                Link(destination: SingeeSupportLinks.privacyPolicy) {
                    HStack(spacing: SingeeSpacing.s) {
                        IOSSettingsRowLabel(
                            title: L10n.tr("shared.settings.support.privacy_policy"),
                            systemImage: "hand.raised.fill",
                            tint: .secondary
                        )
                        Spacer(minLength: SingeeSpacing.s)
                        Image(systemName: "arrow.up.right")
                            .singeeTextStyle(.captionEmphasized)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)

                Link(destination: SingeeSupportLinks.support) {
                    HStack(spacing: SingeeSpacing.s) {
                        IOSSettingsRowLabel(
                            title: L10n.tr("shared.settings.support.help_faq"),
                            systemImage: "questionmark.circle.fill",
                            tint: .secondary
                        )
                        Spacer(minLength: SingeeSpacing.s)
                        Image(systemName: "arrow.up.right")
                            .singeeTextStyle(.captionEmphasized)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
            }

            Section {
                NavigationLink {
                    RootView()
                } label: {
                    HStack(spacing: SingeeSpacing.s) {
                        IOSSettingsRowLabel(
                            title: L10n.tr("shared.settings.diagnostics.title"),
                            systemImage: "cpu.fill",
                            tint: .secondary
                        )
                        Spacer(minLength: SingeeSpacing.s)
                        Text("v\(store.coreVersionText)")
                            .singeeTextStyle(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Singee Core v\(store.coreVersionText) · Apache-2.0")
                    .singeeTextStyle(.footnote)
                    .monospacedDigit()
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("shared.settings.section.about"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.refreshStorageUsage()
        }
    }

    private var storageSummaryText: String {
        let projText = SingeeDiskUsage.formatBytes(store.projectsStorageBytes)
        if store.supportsCoreAI {
            let modText = SingeeDiskUsage.formatBytes(store.modelsStorageBytes)
            return L10n.fmt("shared.settings.storage.breakdown", projText, modText)
        }
        return L10n.fmt("shared.settings.storage.projects_detail", store.projects.count, projText)
    }
}

private struct IOSSettingsRowLabel: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: SingeeSpacing.m) {
            IOSSettingsIcon(systemName: systemImage, tint: tint)
            Text(title)
                .singeeTextStyle(.body)
        }
        .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
    }
}

private struct IOSSettingsIcon: View {
    let systemName: String
    let tint: Color

    var body: some View {
        Image(systemName: systemName)
            .singeeTextStyle(.bodyEmphasized)
            .foregroundStyle(tint)
            .frame(width: SingeeSpacing.xl, height: SingeeSpacing.xl)
            .accessibilityHidden(true)
    }
}

/// Pushed secondary screen from iOS Settings for managing the 3 Offline Studio AI capabilities (Decision 2A).
struct IOSOfflineModelsView: View {
    let store: IOSSessionStore

    var body: some View {
        IOSOfflineModelsContentView(store: store, isModalSheet: false)
    }
}
#endif
