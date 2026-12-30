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

    @Environment(\.colorScheme) private var colorScheme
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
                            tint: SingeePalette.vocalAccent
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
                            tint: SingeePalette.bgmAccent
                        )
                    }
                    .accessibilityIdentifier("ios-settings-nav-studio-audio")

                    if store.supportsCoreAI {
                        NavigationLink {
                            IOSOfflineModelsView(store: store)
                        } label: {
                            HStack(spacing: 11) {
                                IOSSettingsIconBadge(
                                    systemName: "sparkles.rectangle.stack.fill",
                                    tint: SingeePalette.vocalAccent
                                )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.tr("shared.settings.section.offline_ai"))
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Text(L10n.tr("ios.settings.offline_ai_manage_subtitle"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 6)

                                if store.pendingLicensePackCount > 0 {
                                    Text(L10n.fmt("ios.settings.pending_license_count", store.pendingLicensePackCount))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(SingeePalette.warnAmber)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(SingeePalette.warnAmber.opacity(0.14), in: Capsule())
                                } else {
                                    Text(L10n.fmt("shared.models.summary.ready_count", store.readyCapabilityCount, 5))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(store.readyCapabilityCount == 5 ? SingeePalette.okGreen : .secondary)
                                }
                            }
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
                            tint: .secondary
                        )
                    }
                    .accessibilityIdentifier("ios-settings-nav-about")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(SingeePalette.canvasBackground(colorScheme))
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
        tint: Color
    ) -> some View {
        HStack(spacing: 11) {
            IOSSettingsIconBadge(systemName: systemImage, tint: tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Text(trailing)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// Secondary page: Appearance Mode and Interface Language.
struct IOSGeneralSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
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
                        tint: SingeePalette.vocalAccent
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
                        tint: SingeePalette.bgmAccent
                    )
                }
                .accessibilityIdentifier("ios-picker-app-language")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(SingeePalette.canvasBackground(colorScheme))
        .navigationTitle(L10n.tr("shared.settings.section.general"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Secondary page: Recording defaults, Export Format, AI Echo Cleanup, and active audio route.
struct IOSStudioAudioSettingsView: View {
    let store: IOSSessionStore

    @Environment(\.colorScheme) private var colorScheme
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
                        tint: SingeePalette.vocalAccent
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
                        tint: SingeePalette.bgmAccent
                    )
                }
                .accessibilityIdentifier("ios-picker-default-export-format")

                if store.supportsCoreAI {
                    Toggle(isOn: echoUseAIBinding) {
                        HStack(spacing: 11) {
                            IOSSettingsIconBadge(
                                systemName: "waveform.badge.magnifyingglass",
                                tint: SingeePalette.okGreen
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.tr("ios.settings.echo_ai_title"))
                                    .font(.body)
                                Text(L10n.tr("ios.settings.echo_ai_subtitle"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(store.isCancellingEcho)
                    .accessibilityIdentifier("ios-toggle-echo-ai-cleanup")
                }
            }

            Section {
                LabeledContent {
                    Text(currentRouteLabel)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } label: {
                    IOSSettingsRowLabel(
                        title: L10n.tr("ios.settings.current_audio_route"),
                        systemImage: currentRouteIconName,
                        tint: SingeePalette.bgmAccent
                    )
                }
            } footer: {
                Text(L10n.tr("ios.settings.audio_route_footer"))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(SingeePalette.canvasBackground(colorScheme))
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

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        List {
            Section(L10n.tr("shared.settings.storage.title")) {
                LabeledContent {
                    Text(storageSummaryText)
                        .font(.caption.monospacedDigit())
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
                    HStack {
                        IOSSettingsRowLabel(
                            title: L10n.tr("shared.settings.support.privacy_policy"),
                            systemImage: "hand.raised.fill",
                            tint: SingeePalette.bgmAccent
                        )
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)

                Link(destination: SingeeSupportLinks.support) {
                    HStack {
                        IOSSettingsRowLabel(
                            title: L10n.tr("shared.settings.support.help_faq"),
                            systemImage: "questionmark.circle.fill",
                            tint: SingeePalette.okGreen
                        )
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)
            }

            Section {
                NavigationLink {
                    RootView()
                } label: {
                    HStack {
                        IOSSettingsRowLabel(
                            title: L10n.tr("shared.settings.diagnostics.title"),
                            systemImage: "cpu.fill",
                            tint: .secondary
                        )
                        Spacer()
                        Text("v\(store.coreVersionText)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Singee Core v\(store.coreVersionText) · Apache-2.0")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(SingeePalette.canvasBackground(colorScheme))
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
        HStack(spacing: 11) {
            IOSSettingsIconBadge(systemName: systemImage, tint: tint)
            Text(title)
        }
    }
}

private struct IOSSettingsIconBadge: View {
    let systemName: String
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint == .secondary ? Color.primary.opacity(0.08) : tint.opacity(0.15))
                .frame(width: 26, height: 26)
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint == .secondary ? Color.secondary : tint)
        }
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
