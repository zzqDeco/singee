// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Streamlined iOS 27 Settings tab organized into 4 native `.insetGrouped` sections:
/// General, Studio & Audio, Offline Studio AI (single entry pushing 2A manager), and Storage, Support & About.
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

    private var appLanguageBinding: Binding<SingeeAppLanguage> {
        Binding(
            get: { localeController.language },
            set: { localeController.setLanguage($0) }
        )
    }

    private var echoUseAIBinding: Binding<Bool> {
        Binding(
            get: { store.echoUseAIResidualCleanup },
            set: { store.setEchoUseAIResidualCleanup($0) }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                generalSection
                studioAudioSection

                if store.supportsCoreAI {
                    offlineModelsSection
                }

                storageSupportAboutSection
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

    // MARK: - 1. General

    private var generalSection: some View {
        Section(L10n.tr("shared.settings.section.general")) {
            Picker(selection: $appearanceRaw) {
                ForEach(SingeeAppearanceMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.iconName)
                        .tag(mode.rawValue)
                }
            } label: {
                settingsRowLabel(
                    L10n.tr("ios.settings.appearance_mode"),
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
                settingsRowLabel(
                    L10n.tr("ios.settings.language"),
                    systemImage: "globe",
                    tint: SingeePalette.bgmAccent
                )
            }
            .accessibilityIdentifier("ios-picker-app-language")
        }
    }

    // MARK: - 2. Studio & Audio

    private var studioAudioSection: some View {
        Section {
            Picker(selection: $defaultPolishPresetRaw) {
                ForEach(SingeeDefaultPolishPreset.allCases) { preset in
                    Text(preset.title).tag(preset.rawValue)
                }
            } label: {
                settingsRowLabel(
                    L10n.tr("ios.settings.default_polish_preset"),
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
                settingsRowLabel(
                    L10n.tr("ios.settings.default_export_format"),
                    systemImage: "square.and.arrow.up.fill",
                    tint: SingeePalette.bgmAccent
                )
            }
            .accessibilityIdentifier("ios-picker-default-export-format")

            if store.supportsCoreAI {
                Toggle(isOn: echoUseAIBinding) {
                    HStack(spacing: 11) {
                        settingsIconBadge(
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

            LabeledContent {
                Text(currentRouteLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } label: {
                settingsRowLabel(
                    L10n.tr("ios.settings.current_audio_route"),
                    systemImage: currentRouteIconName,
                    tint: SingeePalette.bgmAccent
                )
            }
        } header: {
            Text(L10n.tr("shared.settings.section.studio_audio"))
        } footer: {
            Text(L10n.tr("ios.settings.audio_route_footer"))
        }
    }

    // MARK: - 3. Offline Studio AI (Single Summary Entry)

    private var offlineModelsSection: some View {
        Section {
            NavigationLink {
                IOSOfflineModelsView(store: store)
            } label: {
                HStack(spacing: 11) {
                    settingsIconBadge(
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
                        Text(L10n.fmt("shared.models.summary.ready_count", store.readyCapabilityCount, 3))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(store.readyCapabilityCount == 3 ? SingeePalette.okGreen : .secondary)
                    }
                }
            }
            .accessibilityIdentifier("ios-settings-btn-model-pack")
        } header: {
            Text(L10n.tr("shared.settings.section.offline_ai"))
        } footer: {
            Text(L10n.tr("shared.models.core_independent_short"))
        }
    }

    // MARK: - 4. Storage, Support & About

    private var storageSupportAboutSection: some View {
        Section {
            LabeledContent {
                Text(storageSummaryText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } label: {
                settingsRowLabel(
                    L10n.tr("shared.settings.storage.title"),
                    systemImage: "internaldrive.fill",
                    tint: .secondary
                )
            }

            Link(destination: SingeeSupportLinks.privacyPolicy) {
                HStack {
                    settingsRowLabel(
                        L10n.tr("shared.settings.support.privacy_policy"),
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
                    settingsRowLabel(
                        L10n.tr("shared.settings.support.help_faq"),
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

            NavigationLink {
                RootView()
            } label: {
                HStack {
                    settingsRowLabel(
                        L10n.tr("shared.settings.diagnostics.title"),
                        systemImage: "cpu.fill",
                        tint: .secondary
                    )
                    Spacer()
                    Text("v\(store.coreVersionText)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(L10n.tr("shared.settings.section.storage_about"))
        } footer: {
            Text("Singee Core v\(store.coreVersionText) · Apache-2.0")
        }
    }

    // MARK: - Helpers

    private var storageSummaryText: String {
        let projText = SingeeDiskUsage.formatBytes(store.projectsStorageBytes)
        if store.supportsCoreAI {
            let modText = SingeeDiskUsage.formatBytes(store.modelsStorageBytes)
            return L10n.fmt("shared.settings.storage.breakdown", projText, modText)
        }
        return L10n.fmt("shared.settings.storage.projects_detail", store.projects.count, projText)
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

    private func settingsRowLabel(_ title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 11) {
            settingsIconBadge(systemName: systemImage, tint: tint)
            Text(title)
        }
    }

    private func settingsIconBadge(systemName: String, tint: Color) -> some View {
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
