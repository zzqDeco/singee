// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

private enum MacSettingsTabID: String, Hashable {
    case general
    case studio
    case offlineAI
    case storageAbout
}

/// Native macOS 27 `Settings` scene (`⌘,`) organized into 4 clean toolbar tabs:
/// General, Studio & Audio, Offline AI (Decision 2A), and Storage & About.
struct MacSettingsView: View {
    let store: SingeeSessionStore

    @State private var localeController = SingeeLocaleController.shared
    @State private var selectedTab: MacSettingsTabID = .general
    @State private var showCalibrationSheet = false
    @State private var showStatusSheet = false

    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue
    @AppStorage(SingeeDefaultPolishPreset.storageKey)
    private var defaultPolishPresetRaw: String = SingeeDefaultPolishPreset.popKtv.rawValue
    @AppStorage(SingeePreferenceKeys.macDefaultExportFormat)
    private var defaultExportFormatRaw: String = MacExportFormat.defaultFormat.rawValue

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var visibleTabs: [(id: MacSettingsTabID, title: String, systemImage: String)] {
        var tabs: [(id: MacSettingsTabID, title: String, systemImage: String)] = [
            (.general, L10n.tr("settings.section.general"), "gearshape"),
            (.studio, L10n.tr("settings.section.studio_audio"), "waveform.badge.mic"),
        ]
        if store.supportsCoreAI {
            tabs.append((.offlineAI, L10n.tr("settings.section.offline_ai"), "sparkles.rectangle.stack"))
        }
        tabs.append((.storageAbout, L10n.tr("settings.section.about"), "info.circle"))
        return tabs
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: SingeeSpacing.xs) {
                ForEach(visibleTabs, id: \.id) { tab in
                    let isSelected = selectedTab == tab.id
                    Button {
                        selectedTab = tab.id
                    } label: {
                        VStack(spacing: SingeeSpacing.xxs) {
                            Image(systemName: tab.systemImage)
                                .font(.title3)
                                .symbolVariant(isSelected ? .fill : .none)
                            Text(tab.title)
                                .singeeTextStyle(.captionEmphasized)
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? SingeeColor.brand : Color.secondary)
                        .padding(.horizontal, SingeeSpacing.m)
                        .padding(.vertical, SingeeSpacing.xs)
                        .background(
                            isSelected ? SingeeColor.brand.opacity(SingeeOpacity.muted) : Color.clear,
                            in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings-tab-\(tab.id.rawValue)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, SingeeSpacing.l)
            .padding(.vertical, SingeeSpacing.s)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            Group {
                switch selectedTab {
                case .general:
                    generalTab
                case .studio:
                    studioTab
                case .offlineAI:
                    if store.supportsCoreAI {
                        offlineAITab
                    } else {
                        generalTab
                    }
                case .storageAbout:
                    storageAboutTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 640, height: 560)
        .singeeToastHost(store.feedback)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .environment(\.locale, localeController.activeLocale)
        .onAppear {
            store.bootstrap()
            store.refreshDevices()
            store.refreshModelPackState()
            store.refreshStorageUsage()
        }
        .onChange(of: localeController.revision) { _, _ in
            store.refreshLocalizedIdleStrings()
        }
        .onChange(of: defaultExportFormatRaw) { _, newValue in
            if let format = MacExportFormat(rawValue: newValue) {
                store.setDefaultExportFormat(format)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { showCalibrationSheet },
                set: { isPresented in
                    if !isPresented && !store.isCalibratingSpeaker {
                        showCalibrationSheet = false
                    } else if isPresented {
                        showCalibrationSheet = true
                    }
                }
            )
        ) {
            SpeakerCalibrationSheet(store: store)
                .preferredColorScheme(appearanceMode.preferredColorScheme)
                .environment(\.locale, localeController.activeLocale)
        }
        .sheet(isPresented: $showStatusSheet) {
            SingeeSheetScaffold(title: L10n.tr("shared.settings.diagnostics.title")) {
                VStack(spacing: 0) {
                    RootView(embedsInNavigationStack: false)
                    Divider()
                    HStack(spacing: SingeeSpacing.s) {
                        Text(L10n.fmt("mac.main.core_version", store.coreVersionText))
                            .singeeTextStyle(.caption)
                            .monospaced()
                            .foregroundStyle(.secondary)
                        Spacer(minLength: SingeeSpacing.s)
                        Button(L10n.tr("action.done")) {
                            showStatusSheet = false
                        }
                        .buttonStyle(.singeePrimary)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("btn-close-status-sheet")
                    }
                    .padding(.horizontal, SingeeSpacing.l)
                    .padding(.vertical, SingeeSpacing.m)
                }
            }
            .frame(minWidth: 520, idealWidth: 560, minHeight: 460, idealHeight: 520)
            .preferredColorScheme(appearanceMode.preferredColorScheme)
            .environment(\.locale, localeController.activeLocale)
            .onExitCommand {
                showStatusSheet = false
            }
        }
    }

    // MARK: - 1. General Tab

    private var generalTab: some View {
        Form {
            Section(L10n.tr("settings.section.general")) {
                LabeledContent(L10n.tr("settings.appearance.title")) {
                    Picker(L10n.tr("settings.appearance.title"), selection: $appearanceRaw) {
                        ForEach(SingeeAppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("menu-appearance-mode")
                }

                Picker(L10n.tr("settings.language.title"), selection: appLanguageBinding) {
                    ForEach(SingeeAppLanguage.allCases) { lang in
                        Text(lang.autonym).tag(lang)
                    }
                }
                .accessibilityIdentifier("picker-app-language")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 2. Studio & Audio Tab

    private var studioTab: some View {
        Form {
            Section(L10n.tr("mac.settings.studio.defaults_section")) {
                Picker(L10n.tr("settings.default_polish_preset"), selection: $defaultPolishPresetRaw) {
                    ForEach(SingeeDefaultPolishPreset.allCases) { preset in
                        Text(preset.title).tag(preset.rawValue)
                    }
                }
                .accessibilityIdentifier("picker-default-polish-preset")

                Picker(L10n.tr("settings.default_export_format"), selection: $defaultExportFormatRaw) {
                    ForEach(MacExportFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format.rawValue)
                    }
                }
                .accessibilityIdentifier("picker-default-export-format")

                Toggle(isOn: echoUseAIBinding) {
                    VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                        Text(L10n.tr("mac.settings.models.echo_ai_toggle_title"))
                        Text(L10n.tr("mac.settings.models.echo_ai_toggle_subtitle"))
                            .singeeTextStyle(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(store.isCancellingEcho)
                .accessibilityIdentifier("toggle-echo-ai-cleanup")
            }

            Section {
                Picker(L10n.tr("mac.settings.audio.input_mic"), selection: inputDeviceBinding) {
                    Text(L10n.fmt("mac.device.follow_system_fmt", store.systemDefaultInputDeviceName))
                        .tag(Optional<AudioObjectID>.none)
                    if !store.inputDevices.isEmpty {
                        Divider()
                        ForEach(store.inputDevices, id: \.self) { device in
                            Text(deviceLabel(device)).tag(Optional(device.id))
                        }
                    }
                }
                .disabled(store.isRecording)
                .accessibilityIdentifier("picker-settings-input-device")

                Picker(L10n.tr("mac.settings.audio.monitor_output"), selection: outputDeviceBinding) {
                    Text(L10n.fmt("mac.device.follow_system_fmt", store.systemDefaultOutputDeviceName))
                        .tag(Optional<AudioObjectID>.none)
                    if !store.outputDevices.isEmpty {
                        Divider()
                        ForEach(store.outputDevices, id: \.self) { device in
                            Text(deviceLabel(device)).tag(Optional(device.id))
                        }
                    }
                }
                .disabled(store.isRecording)
                .accessibilityIdentifier("picker-settings-output-device")

                HStack(alignment: .center, spacing: SingeeSpacing.m) {
                    VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                        HStack(spacing: SingeeSpacing.s) {
                            Text(L10n.tr("mac.settings.calibration.title"))
                            if store.activeAcousticProfile != nil {
                                SingeeStatusBadge(
                                    L10n.tr("mac.settings.calibration.badge_active"),
                                    kind: .success
                                )
                            } else {
                                SingeeStatusBadge(
                                    L10n.tr("mac.settings.calibration.badge_auto_learn"),
                                    kind: .neutral,
                                    systemImage: "waveform.and.mic"
                                )
                            }
                        }
                        Text(L10n.tr("mac.settings.calibration.description"))
                            .singeeTextStyle(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: SingeeSpacing.s)

                    if store.activeAcousticProfile != nil {
                        Button(L10n.tr("mac.common.clear"), role: .destructive) {
                            store.clearActiveSpeakerAcousticProfile()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isRecording || store.isCalibratingSpeaker)
                    }

                    Button(L10n.tr("settings.calibration.action")) {
                        showCalibrationSheet = true
                    }
                    .buttonStyle(.singeePrimary)
                    .controlSize(.small)
                    .disabled(store.isRecording)
                    .accessibilityIdentifier("btn-open-speaker-calibration")
                }
            } header: {
                Text(L10n.tr("mac.settings.studio.hardware_section"))
            } footer: {
                Text(L10n.tr("mac.settings.studio.devices_hint"))
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 3. Offline AI Tab (Decision 2A)

    private var offlineAITab: some View {
        MacOfflineModelsManagerView(store: store, isEmbeddedInSettings: true)
    }

    // MARK: - 4. Storage & About Tab

    private var storageAboutTab: some View {
        Form {
            Section(L10n.tr("shared.settings.storage.title")) {
                LabeledContent(L10n.tr("mac.settings.storage.projects_dir")) {
                    HStack(spacing: SingeeSpacing.s) {
                        Text(
                            L10n.fmt(
                                "shared.settings.storage.projects_detail",
                                String(store.projects.count),
                                SingeeDiskUsage.formatBytes(store.projectsStorageBytes)
                            )
                        )
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                        Button(L10n.tr("mac.settings.storage.open_in_finder")) {
                            store.revealProjectsDirectoryInFinder()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if store.supportsCoreAI {
                    LabeledContent(L10n.tr("models.title")) {
                        Text(SingeeDiskUsage.formatBytes(store.modelsStorageBytes))
                            .singeeTextStyle(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(L10n.tr("mac.settings.support.section")) {
                Link(destination: SingeeSupportLinks.privacyPolicy) {
                    HStack {
                        Label(L10n.tr("shared.settings.support.privacy_policy"), systemImage: "hand.raised")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }

                Link(destination: SingeeSupportLinks.support) {
                    HStack {
                        Label(L10n.tr("shared.settings.support.help_faq"), systemImage: "questionmark.circle")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
            }

            Section(L10n.tr("mac.settings.about.section")) {
                LabeledContent("Singee Core") {
                    Text("v\(store.coreVersionText) · Apache-2.0")
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text(L10n.tr("shared.settings.diagnostics.title"))
                    Spacer()
                    Button(L10n.tr("mac.settings.about.capabilities")) {
                        showStatusSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("btn-open-status-sheet")
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers & Bindings

    private var inputDeviceBinding: Binding<AudioObjectID?> {
        Binding(
            get: { store.followsSystemDefaultInput ? nil : store.selectedInputID },
            set: { store.selectInputDevice($0) }
        )
    }

    private var outputDeviceBinding: Binding<AudioObjectID?> {
        Binding(
            get: { store.followsSystemDefaultOutput ? nil : store.selectedOutputID },
            set: { store.selectOutputDevice($0) }
        )
    }

    private func deviceLabel(_ device: AudioDeviceInfo) -> String {
        if device.isBluetooth {
            return L10n.fmt("mac.device.bluetooth_suffix", device.name)
        }
        if device.isBuiltInSpeaker {
            return L10n.fmt("mac.device.speaker_suffix", device.name)
        }
        return device.name
    }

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
}
#endif
