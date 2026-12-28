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

    @Environment(\.colorScheme) private var colorScheme
    @State private var localeController = SingeeLocaleController.shared
    @State private var selectedTab: MacSettingsTabID = .general
    @State private var showCalibrationSheet = false
    @State private var showStatusSheet = false

    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue
    @AppStorage(SingeeDefaultPolishPreset.storageKey)
    private var defaultPolishPresetRaw: String = SingeeDefaultPolishPreset.popKtv.rawValue
    @AppStorage(SingeePreferenceKeys.macDefaultExportFormat)
    private var defaultExportFormatRaw: String = MacExportFormat.wav.rawValue

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tabItem {
                    Label(L10n.tr("mac.settings.tab.general"), systemImage: "gearshape")
                }
                .tag(MacSettingsTabID.general)

            studioTab
                .tabItem {
                    Label(L10n.tr("mac.settings.tab.studio"), systemImage: "waveform.badge.mic")
                }
                .tag(MacSettingsTabID.studio)

            if store.supportsCoreAI {
                offlineAITab
                    .tabItem {
                        Label(L10n.tr("mac.settings.tab.offline_ai"), systemImage: "sparkles.rectangle.stack")
                    }
                    .tag(MacSettingsTabID.offlineAI)
            }

            storageAboutTab
                .tabItem {
                    Label(L10n.tr("mac.settings.tab.storage_about"), systemImage: "internaldrive")
                }
                .tag(MacSettingsTabID.storageAbout)
        }
        .frame(width: 600, height: 490)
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
            VStack(spacing: 0) {
                RootView()
                Divider()
                HStack {
                    Text(L10n.fmt("mac.main.core_version", store.coreVersionText))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("mac.common.done")) {
                        showStatusSheet = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("btn-close-status-sheet")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(SingeePalette.stageBackground(colorScheme))
            }
            .frame(minWidth: 520, idealWidth: 560, minHeight: 460, idealHeight: 520)
            .preferredColorScheme(appearanceMode.preferredColorScheme)
            .environment(\.locale, localeController.activeLocale)
        }
    }

    // MARK: - 1. General Tab

    private var generalTab: some View {
        Form {
            Section(L10n.tr("shared.settings.section.general")) {
                LabeledContent(L10n.tr("mac.settings.preferences.appearance")) {
                    Picker(L10n.tr("mac.settings.preferences.appearance"), selection: $appearanceRaw) {
                        ForEach(SingeeAppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 250)
                    .accessibilityIdentifier("menu-appearance-mode")
                }

                Picker(L10n.tr("mac.settings.preferences.language"), selection: appLanguageBinding) {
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
                Picker(L10n.tr("mac.settings.preferences.default_polish_preset"), selection: $defaultPolishPresetRaw) {
                    ForEach(SingeeDefaultPolishPreset.allCases) { preset in
                        Text(preset.title).tag(preset.rawValue)
                    }
                }
                .accessibilityIdentifier("picker-default-polish-preset")

                Picker(L10n.tr("mac.settings.preferences.default_export_format"), selection: $defaultExportFormatRaw) {
                    ForEach(MacExportFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format.rawValue)
                    }
                }
                .accessibilityIdentifier("picker-default-export-format")

                Toggle(isOn: echoUseAIBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("mac.settings.models.echo_ai_toggle_title"))
                        Text(L10n.tr("mac.settings.models.echo_ai_toggle_subtitle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(store.isCancellingEcho)
                .accessibilityIdentifier("toggle-echo-ai-cleanup")
            }

            Section {
                LabeledContent(L10n.tr("mac.settings.audio.input_mic")) {
                    HStack(spacing: 8) {
                        Text(activeInputDeviceName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Button {
                            store.refreshDevices()
                            store.refreshRunningApps()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help(L10n.tr("mac.settings.audio.refresh_devices"))
                        .disabled(store.isRecording)
                    }
                }

                LabeledContent(L10n.tr("mac.settings.audio.monitor_output")) {
                    Text(activeOutputDeviceName)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(L10n.tr("mac.settings.calibration.title"))
                            if store.activeAcousticProfile != nil {
                                statusBadge(L10n.tr("mac.settings.calibration.badge_active"), tint: SingeePalette.okGreen)
                            } else {
                                statusBadge(L10n.tr("mac.settings.calibration.badge_auto_learn"), tint: .secondary)
                            }
                        }
                        Text(L10n.tr("mac.settings.calibration.description"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    if store.activeAcousticProfile != nil {
                        Button(L10n.tr("mac.common.clear"), role: .destructive) {
                            store.clearActiveSpeakerAcousticProfile()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isRecording || store.isCalibratingSpeaker)
                    }

                    Button(L10n.tr("mac.settings.calibration.action")) {
                        showCalibrationSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.bgmAccent)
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
        ScrollView {
            MacOfflineModelsManagerView(store: store, isEmbeddedInSettings: true)
                .padding(18)
        }
        .background(SingeePalette.canvasBackground(colorScheme))
    }

    // MARK: - 4. Storage & About Tab

    private var storageAboutTab: some View {
        Form {
            Section(L10n.tr("shared.settings.storage.title")) {
                LabeledContent(L10n.tr("mac.settings.storage.projects_dir")) {
                    HStack(spacing: 10) {
                        Text(
                            L10n.fmt(
                                "shared.settings.storage.projects_detail",
                                String(store.projects.count),
                                SingeeDiskUsage.formatBytes(store.projectsStorageBytes)
                            )
                        )
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                        Button(L10n.tr("mac.settings.storage.open_in_finder")) {
                            store.revealProjectsDirectoryInFinder()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if store.supportsCoreAI {
                    LabeledContent(L10n.tr("shared.settings.storage.models_label")) {
                        Text(SingeeDiskUsage.formatBytes(store.modelsStorageBytes))
                            .font(.caption.monospacedDigit())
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
                    }
                }

                Link(destination: SingeeSupportLinks.support) {
                    HStack {
                        Label(L10n.tr("shared.settings.support.help_faq"), systemImage: "questionmark.circle")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            Section(L10n.tr("mac.settings.about.section")) {
                LabeledContent("Singee Core") {
                    Text("v\(store.coreVersionText) · Apache-2.0")
                        .font(.caption.monospacedDigit())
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

    private var activeInputDeviceName: String {
        if let selected = store.inputDevices.first(where: { $0.id == store.selectedInputID }) {
            return deviceLabel(selected)
        }
        return L10n.tr("mac.settings.audio.no_mic")
    }

    private var activeOutputDeviceName: String {
        if let selected = store.outputDevices.first(where: { $0.id == store.selectedOutputID }) {
            return deviceLabel(selected)
        }
        return L10n.tr("mac.settings.audio.no_output")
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
