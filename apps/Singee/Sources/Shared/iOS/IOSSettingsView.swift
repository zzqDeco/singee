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
    @State private var localeController = SingeeLocaleController.shared
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue
    @AppStorage(SingeeDefaultPolishPreset.storageKey)
    private var defaultPolishPresetRaw: String = SingeeDefaultPolishPreset.popKtv.rawValue
    @AppStorage(SingeePreferenceKeys.iosDefaultExportFormat)
    private var defaultExportFormatRaw: String = IOSExportFormat.m4a.rawValue

    @State private var isScanningModels = false

    private var appLanguageBinding: Binding<SingeeAppLanguage> {
        Binding(
            get: { localeController.language },
            set: { localeController.setLanguage($0) }
        )
    }

    private var readyModelCount: Int {
        ModelPackCatalog.all.filter { store.state(for: $0.id).isReady }.count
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
            .navigationTitle(L10n.tr("ios.tab.settings"))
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
        Section(L10n.tr("ios.settings.section.preferences")) {
            Picker(L10n.tr("ios.settings.language"), selection: appLanguageBinding) {
                ForEach(SingeeAppLanguage.allCases) { lang in
                    Text(lang.autonym).tag(lang)
                }
            }
            .accessibilityIdentifier("ios-picker-app-language")

            Picker(L10n.tr("ios.settings.appearance_mode"), selection: $appearanceRaw) {
                ForEach(SingeeAppearanceMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.iconName)
                        .tag(mode.rawValue)
                }
            }
            .accessibilityIdentifier("ios-picker-appearance-mode")

            Picker(L10n.tr("ios.settings.default_polish_preset"), selection: $defaultPolishPresetRaw) {
                ForEach(SingeeDefaultPolishPreset.allCases) { preset in
                    Text(preset.title).tag(preset.rawValue)
                }
            }
            .accessibilityIdentifier("ios-picker-default-polish-preset")

            Picker(L10n.tr("ios.settings.default_export_format"), selection: $defaultExportFormatRaw) {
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
            ForEach(ModelPackCatalog.all) { entry in
                modelStatusRow(
                    title: entry.displayName,
                    state: store.state(for: entry.id)
                )
            }

            Button {
                store.openModelPackSheet()
            } label: {
                HStack {
                    Label(L10n.tr("ios.settings.manage_model_packs"), systemImage: "sparkles.rectangle.stack")
                    Spacer()
                    if store.pendingLicensePackCount > 0 {
                        Text(L10n.fmt("ios.settings.pending_license_count", store.pendingLicensePackCount))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(SingeePalette.warnAmber)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(SingeePalette.warnAmber.opacity(0.14), in: Capsule())
                    } else {
                        Text(L10n.fmt("ios.settings.ready_model_count", readyModelCount, ModelPackCatalog.all.count))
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
                    Label(L10n.tr("ios.settings.scan_prestaged_models"), systemImage: "folder.badge.gearshape")
                    Spacer()
                    if isScanningModels {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isScanningModels || store.isImportingModelPack)
        } header: {
            Text(L10n.tr("ios.settings.section.offline_models"))
        } footer: {
            Text(L10n.tr("ios.settings.offline_models_footer"))
        }
    }

    private func modelStatusRow(title: String, state: ModelPackInstallState) -> some View {
        let (label, tint): (String, Color) = switch state {
        case .ready:
            (L10n.tr("ios.model_pack.status.ready"), SingeePalette.okGreen)
        case .installedPendingLicense:
            (L10n.tr("ios.model_pack.status.pending_license"), SingeePalette.warnAmber)
        case .notInstalled:
            (L10n.tr("ios.model_pack.status.not_installed"), .secondary)
        case .downloading:
            (L10n.tr("ios.settings.model_status.importing"), SingeePalette.bgmAccent)
        case .failed:
            (L10n.tr("ios.settings.model_status.import_failed"), SingeePalette.dangerRed)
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
            LabeledContent(L10n.tr("ios.settings.current_audio_route"), value: currentRouteLabel)
            LabeledContent(
                L10n.tr("ios.settings.capture_spec_label"),
                value: L10n.tr("ios.settings.capture_spec_value")
            )
            LabeledContent(L10n.tr("ios.settings.internal_capture_label"), value: "iOS 27 ScreenCaptureKit")
        } header: {
            Text(L10n.tr("ios.settings.section.audio_route"))
        } footer: {
            Text(L10n.tr("ios.settings.audio_route_footer"))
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

    // MARK: - Storage & About

    private var aboutSection: some View {
        Section(L10n.tr("ios.settings.section.about")) {
            LabeledContent(
                L10n.tr("ios.settings.saved_projects"),
                value: L10n.fmt("ios.settings.saved_projects_count", store.projects.count)
            )
            NavigationLink {
                RootView()
            } label: {
                Label(L10n.tr("ios.settings.platform_capabilities"), systemImage: "cpu")
            }
            LabeledContent(L10n.tr("ios.settings.core_version"), value: "v\(store.coreVersionText) · Apache-2.0")
        }
    }
}
#endif
