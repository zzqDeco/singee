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
        .navigationTitle(L10n.tr("mac.tab.settings"))
        .onChange(of: defaultExportFormatRaw) { _, newValue in
            if let format = MacExportFormat(rawValue: newValue) {
                store.setDefaultExportFormat(format)
            }
        }
    }

    // MARK: - 1. Appearance & Studio Defaults

    private var preferencesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("mac.settings.preferences.title"))
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 12) {
                Text(L10n.tr("mac.settings.preferences.appearance"))
                    .font(.subheadline)
                Spacer(minLength: 12)
                Picker(L10n.tr("mac.settings.preferences.appearance"), selection: $appearanceRaw) {
                    ForEach(SingeeAppearanceMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(minWidth: 220, maxWidth: 340)
                .accessibilityIdentifier("menu-appearance-mode")
            }

            Divider().opacity(0.55)

            HStack(spacing: 12) {
                Text(L10n.tr("mac.settings.preferences.language"))
                    .font(.subheadline)
                Spacer(minLength: 12)
                Picker(L10n.tr("mac.settings.preferences.language"), selection: appLanguageBinding) {
                    ForEach(SingeeAppLanguage.allCases) { lang in
                        Text(lang.autonym).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
                .accessibilityIdentifier("picker-app-language")
            }

            Divider().opacity(0.55)

            HStack(spacing: 12) {
                Text(L10n.tr("mac.settings.preferences.default_polish_preset"))
                    .font(.subheadline)
                Spacer(minLength: 12)
                Picker(L10n.tr("mac.settings.preferences.default_polish_preset"), selection: $defaultPolishPresetRaw) {
                    ForEach(SingeeDefaultPolishPreset.allCases) { preset in
                        Text(preset.title).tag(preset.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
                .accessibilityIdentifier("picker-default-polish-preset")
            }

            Divider().opacity(0.55)

            HStack(spacing: 12) {
                Text(L10n.tr("mac.settings.preferences.default_export_format"))
                    .font(.subheadline)
                Spacer(minLength: 12)
                Picker(L10n.tr("mac.settings.preferences.default_export_format"), selection: $defaultExportFormatRaw) {
                    ForEach(MacExportFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
                .accessibilityIdentifier("picker-default-export-format")
            }
        }
        .studioCard(cornerRadius: 16, padding: 16)
    }

    // MARK: - 2. Audio Hardware & Speaker Acoustic Calibration

    private var audioHardwareCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("mac.settings.audio.title"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    store.refreshDevices()
                    store.refreshRunningApps()
                } label: {
                    Label(L10n.tr("mac.settings.audio.refresh_devices"), systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isRecording)
            }

            HStack(spacing: 12) {
                Text(L10n.tr("mac.settings.audio.input_mic"))
                    .font(.subheadline)
                    .frame(width: 132, alignment: .leading)

                Picker(L10n.tr("mac.settings.audio.input_mic"), selection: inputDeviceBinding) {
                    if store.inputDevices.isEmpty {
                        Text(L10n.tr("mac.settings.audio.no_mic")).tag(AudioObjectID?.none)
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
                Text(L10n.tr("mac.settings.audio.monitor_output"))
                    .font(.subheadline)
                    .frame(width: 132, alignment: .leading)

                Picker(L10n.tr("mac.settings.audio.monitor_output"), selection: outputDeviceBinding) {
                    if store.outputDevices.isEmpty {
                        Text(L10n.tr("mac.settings.audio.no_output")).tag(AudioObjectID?.none)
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
                        Text(L10n.tr("mac.settings.calibration.title"))
                            .font(.subheadline)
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
                Text(L10n.tr("mac.settings.models.title"))
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Text(L10n.fmt("mac.settings.models.ready_count", String(readyModelCount), "4"))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(readyModelCount == 4 ? SingeePalette.okGreen : .secondary)

                Button(L10n.tr("mac.settings.models.manage")) {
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
                    Text(L10n.tr("mac.settings.models.echo_ai_toggle_title"))
                        .font(.subheadline)
                    Text(L10n.tr("mac.settings.models.echo_ai_toggle_subtitle"))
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
            (L10n.tr("mac.model.status.ready"), SingeePalette.okGreen)
        case .installedPendingLicense:
            (L10n.tr("mac.model.status.pending_license"), SingeePalette.warnAmber)
        case .notInstalled:
            (L10n.tr("mac.model.status.not_installed"), .secondary)
        case .downloading:
            (L10n.tr("mac.model.status.importing"), SingeePalette.bgmAccent)
        case .failed:
            (L10n.tr("mac.model.status.error_short"), SingeePalette.dangerRed)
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
            Text(L10n.tr("mac.settings.storage.title"))
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 12) {
                Text(L10n.tr("mac.settings.storage.projects_dir"))
                    .font(.subheadline)
                Spacer(minLength: 8)
                Text(L10n.fmt("mac.settings.storage.projects_summary", String(store.projects.count)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button(L10n.tr("mac.settings.storage.open_in_finder")) {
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
                Button(L10n.tr("mac.settings.about.capabilities")) {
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
            return L10n.fmt("mac.device.bluetooth_suffix", device.name)
        }
        if device.isBuiltInSpeaker {
            return L10n.fmt("mac.device.speaker_suffix", device.name)
        }
        return device.name
    }

    private var appLanguageBinding: Binding<SingeeAppLanguage> {
        Binding(
            get: { SingeeLocaleController.shared.language },
            set: { SingeeLocaleController.shared.setLanguage($0) }
        )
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
