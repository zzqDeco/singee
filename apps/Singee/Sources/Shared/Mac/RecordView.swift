// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import CoreAudio
import SingeeApple
import SwiftUI

/// Calm, minimalist macOS 27 studio recording stage with compact top route/mode pills,
/// single-priority contextual notices, centered hero timer & dual-lane live waveform,
/// and an airy bottom transport bar with popover ear-return tuning.
struct RecordView: View {
    let store: SingeeSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var showVocalMonitorOptions = false

    private var isLiveStageActive: Bool {
        store.isMonitoring || store.isRecording
    }

    private var showsBgmMonitorSlider: Bool {
        store.selectedMode == .systemManagedMix
            || (store.selectedMode == .filePlayback && store.loadedFileName != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                topContextBar
                modeContextStrip
                primaryNoticeStrip
                heroStageSection
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            transportBar
        }
        .background(SingeePalette.canvasBackground(colorScheme))
        .navigationTitle(L10n.tr("mac.tab.record"))
    }

    // MARK: - 1. Minimal Top Context Pill Bar

    private var topContextBar: some View {
        HStack(spacing: 8) {
            inputDevicePillMenu
            outputDevicePillMenu
            latencyBadge

            if isLiveStageActive && store.telemetry.vocalClipped {
                Text(L10n.tr("mac.record.clipping_badge"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(SingeePalette.dangerRed)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(SingeePalette.dangerRed.opacity(0.14), in: Capsule())
            }

            Spacer(minLength: 8)

            Picker(L10n.tr("mac.record.mode_picker"), selection: modeBinding) {
                ForEach(store.availableModes, id: \.self) { mode in
                    Text(mode.compactSegmentTitle).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .disabled(store.isRecording)
            .accessibilityIdentifier("picker-mode")
            .help(L10n.tr("mac.record.mode_picker_help"))
        }
    }

    private var inputDevicePillMenu: some View {
        let micTint: Color = store.health.inputDevice == nil || store.health.isBluetoothInput
            ? SingeePalette.warnAmber
            : SingeePalette.vocalAccent

        return HStack(spacing: 5) {
            Image(systemName: store.health.inputDevice == nil ? "mic.slash.fill" : "mic.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(micTint)

            Menu {
                if store.inputDevices.isEmpty {
                    Text(L10n.tr("mac.record.no_mic_available"))
                } else {
                    ForEach(store.inputDevices, id: \.self) { device in
                        Button {
                            store.selectInputDevice(device.id)
                        } label: {
                            if store.selectedInputID == device.id {
                                Label(deviceLabel(device), systemImage: "checkmark")
                            } else {
                                Text(deviceLabel(device))
                            }
                        }
                    }
                }
                Divider()
                Button {
                    store.refreshDevices()
                    store.refreshRunningApps()
                } label: {
                    Label(L10n.tr("mac.record.refresh_audio_devices"), systemImage: "arrow.clockwise")
                }
            } label: {
                Text(store.selectedInputDeviceName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(store.isRecording)

            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.tertiary)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(SingeePalette.cardBackground(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
        )
        .help(L10n.tr("mac.record.switch_input_help"))
    }

    private var outputDevicePillMenu: some View {
        let routeIcon: String = if store.health.isBuiltInSpeakerOutput {
            "speaker.wave.2.fill"
        } else if store.health.isBluetoothOutput {
            "airpodspro"
        } else {
            "headphones"
        }
        let routeTint: Color = if store.health.outputDevice == nil || store.health.isBuiltInSpeakerOutput || store.health.isBluetoothOutput {
            SingeePalette.warnAmber
        } else {
            SingeePalette.bgmAccent
        }

        return HStack(spacing: 5) {
            Image(systemName: routeIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(routeTint)

            Menu {
                if store.outputDevices.isEmpty {
                    Text(L10n.tr("mac.record.no_output_available"))
                } else {
                    ForEach(store.outputDevices, id: \.self) { device in
                        Button {
                            store.selectOutputDevice(device.id)
                        } label: {
                            if store.selectedOutputID == device.id {
                                Label(deviceLabel(device), systemImage: "checkmark")
                            } else {
                                Text(deviceLabel(device))
                            }
                        }
                    }
                }
                Divider()
                Button {
                    store.refreshDevices()
                    store.refreshRunningApps()
                } label: {
                    Label(L10n.tr("mac.record.refresh_audio_devices"), systemImage: "arrow.clockwise")
                }
            } label: {
                Text(store.selectedOutputDeviceName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(store.isRecording)

            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.tertiary)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(SingeePalette.cardBackground(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
        )
        .help(L10n.tr("mac.record.switch_output_help"))
    }

    private var latencyBadge: some View {
        let ms = store.health.estimatedRoundTripMs
        let isBluetooth = store.health.isBluetoothOutput || store.health.isBluetoothInput
        let msText = String(format: "%.1f", ms)
        let (text, tint): (String, Color) = if ms <= 0 {
            (L10n.tr("mac.latency.pending"), .secondary)
        } else if isBluetooth {
            (L10n.fmt("mac.record.latency.bluetooth", msText), SingeePalette.warnAmber)
        } else if ms <= 12 {
            (L10n.fmt("mac.record.latency.ultra_low", msText), SingeePalette.okGreen)
        } else if ms <= 25 {
            (L10n.fmt("mac.record.latency.low", msText), SingeePalette.bgmAccent)
        } else {
            (L10n.fmt("mac.record.latency.high", msText), SingeePalette.warnAmber)
        }

        return HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(tint == .secondary ? .secondary : tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(tint.opacity(0.11), in: Capsule())
        .accessibilityIdentifier("latency-badge")
        .help(
            store.selectedMode == .systemManagedMix && store.health.tapToMixMs > 0
                ? L10n.fmt(
                    "mac.record.latency.help_managed",
                    msText,
                    String(format: "%.1f", store.health.tapToMixMs)
                )
                : L10n.fmt("mac.record.latency.help_default", String(format: "%.1f", max(ms, 0)))
        )
    }

    // MARK: - 2. Lightweight Contextual Mode Strip

    @ViewBuilder
    private var modeContextStrip: some View {
        switch store.selectedMode {
        case .systemPassthrough, .systemManagedMix:
            systemTapContextStrip
        case .filePlayback:
            filePlaybackStrip
        }
    }

    private var currentTapTargetName: String {
        if let appID = store.tapTargetAppID,
           let app = store.runningApps.first(where: { $0.id == appID })
        {
            return app.name
        }
        return L10n.tr("mac.record.tap.all_system")
    }

    private var systemTapContextStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "music.note")
                .font(.caption.weight(.semibold))
                .foregroundStyle(SingeePalette.bgmAccent)

            Text(L10n.tr("mac.record.tap.source_label"))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                Menu {
                    Button {
                        store.switchTapTargetByAppID(nil)
                    } label: {
                        if store.tapTargetAppID == nil {
                            Label(L10n.tr("mac.record.tap.all_system_excluding_self"), systemImage: "checkmark")
                        } else {
                            Text(L10n.tr("mac.record.tap.all_system_excluding_self"))
                        }
                    }

                    if !store.runningApps.isEmpty {
                        Divider()
                        ForEach(store.runningApps, id: \.self) { app in
                            Button {
                                store.switchTapTargetByAppID(app.id)
                            } label: {
                                if store.tapTargetAppID == app.id {
                                    Label(app.name, systemImage: "checkmark")
                                } else {
                                    Text(app.name)
                                }
                            }
                        }
                    }

                    Divider()
                    Button {
                        store.refreshRunningApps()
                    } label: {
                        Label(L10n.tr("mac.record.tap.refresh_apps"), systemImage: "arrow.clockwise")
                    }
                } label: {
                    Text(currentTapTargetName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(store.isRecording)

                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(SingeePalette.insetBackground(colorScheme), in: Capsule())

            if store.isRecording {
                Label(L10n.tr("mac.record.tap.locked"), systemImage: "lock.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(SingeePalette.warnAmber)
            } else {
                Text(
                    store.selectedMode == .systemManagedMix
                        ? L10n.tr("mac.record.tap.hint_managed")
                        : L10n.tr("mac.record.tap.hint_passthrough")
                )
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(SingeePalette.cardBackground(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
        )
    }

    private var filePlaybackStrip: some View {
        VStack(spacing: 6) {
            if let fileName = store.loadedFileName {
                HStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SingeePalette.bgmAccent)
                        .frame(width: 28, height: 28)
                        .background(SingeePalette.bgmAccent.opacity(0.14), in: Circle())

                    VStack(alignment: .leading, spacing: 1) {
                        Text(fileName)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
                            if let duration = store.loadedFileDurationSec {
                                Text(SingeeSessionStore.formatDuration(seconds: duration))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if store.loadedFileUsingInstrumental {
                                Text(L10n.tr("mac.bgm.instrumental_badge"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(SingeePalette.okGreen)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    if store.supportsCoreAI && !store.isSeparatingLoadedFile {
                        if store.loadedFileUsingInstrumental {
                            Button(L10n.tr("mac.record.file.restore_original")) {
                                store.restoreOriginalLoadedFile()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isRecording)
                        } else {
                            Button {
                                store.requestSeparateLoadedFile()
                            } label: {
                                Label(L10n.tr("mac.record.file.ai_remove_vocals"), systemImage: "sparkles")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(SingeePalette.bgmAccent)
                            .controlSize(.small)
                            .disabled(store.isRecording || store.isSeparatingStem)
                            .help(L10n.tr("mac.record.file.ai_remove_vocals_help"))
                        }
                    }

                    Button(L10n.tr("mac.record.file.replace")) {
                        store.importAccompanimentFile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording || store.isSeparatingLoadedFile)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: 640)
                .background(
                    SingeePalette.cardBackground(colorScheme),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
                )

                if store.isSeparatingLoadedFile {
                    HStack(spacing: 8) {
                        ProgressView(value: min(max(store.stemProgress, 0), 1), total: 1.0)
                            .tint(SingeePalette.bgmAccent)
                        Text(store.stemStatusText.isEmpty ? L10n.tr("mac.record.file.separating_default") : store.stemStatusText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Button(L10n.tr("mac.common.cancel")) {
                            store.cancelStemSeparation()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .frame(maxWidth: 640)
                }
            } else {
                HStack(spacing: 10) {
                    Button {
                        store.importAccompanimentFile()
                    } label: {
                        Label(L10n.tr("mac.record.file.choose"), systemImage: "plus.circle.fill")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.vocalAccent)
                    .controlSize(.regular)
                    .disabled(store.isRecording)

                    Button {
                        store.loadDemoAccompaniment()
                    } label: {
                        Label(L10n.tr("mac.record.file.try_demo"), systemImage: "waveform.badge.plus")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(store.isRecording)
                    .accessibilityIdentifier("btn-try-demo-bgm")
                }
            }
        }
    }

    // MARK: - 3. Single Highest-Priority Notice Strip

    @ViewBuilder
    private var primaryNoticeStrip: some View {
        if store.telemetry.feedbackTripped {
            noticeStrip(
                icon: "speaker.slash.fill",
                tint: SingeePalette.dangerRed,
                message: L10n.tr("mac.record.notice.feedback")
            ) {
                Button(L10n.tr("mac.record.notice.unmute_emergency")) {
                    store.clearEmergencyMute()
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.dangerRed)
                .controlSize(.small)
            }
        } else if store.health.inputDevice == nil || store.health.outputDevice == nil {
            let missingMsg = store.health.inputDevice == nil
                ? L10n.tr("mac.record.notice.no_mic")
                : L10n.tr("mac.record.notice.no_output")
            noticeStrip(
                icon: store.health.inputDevice == nil ? "mic.slash.fill" : "speaker.slash.fill",
                tint: SingeePalette.warnAmber,
                message: missingMsg
            ) {
                EmptyView()
            }
        } else if store.shouldShowTapSilentWarning {
            noticeStrip(
                icon: "exclamationmark.triangle.fill",
                tint: SingeePalette.warnAmber,
                message: L10n.tr("mac.record.notice.tap_silent")
            ) {
                Button(L10n.tr("mac.record.notice.open_system_settings")) {
                    store.openSystemAudioPrivacySettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else if store.health.isBuiltInSpeakerOutput {
            noticeStrip(
                icon: "lock.shield.fill",
                tint: SingeePalette.warnAmber,
                message: L10n.tr("mac.record.notice.speaker_locked")
            ) {
                Button(
                    store.activeAcousticProfile != nil
                        ? L10n.tr("mac.record.notice.calibrated")
                        : L10n.tr("mac.record.notice.calibrate_action")
                ) {
                    store.showSpeakerCalibrationSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isRecording || store.isBusyProcessingAudio)
                .accessibilityIdentifier("btn-record-speaker-calibrate")
            }
        } else if store.health.isBluetoothOutput || store.health.isBluetoothInput {
            let btMessage: String = if store.health.isBluetoothOutput && store.health.isBluetoothInput {
                L10n.tr("mac.record.notice.bt_both")
            } else if store.health.isBluetoothOutput {
                L10n.tr("mac.record.notice.bt_output")
            } else {
                L10n.tr("mac.record.notice.bt_input")
            }
            noticeStrip(
                icon: "wave.3.right",
                tint: SingeePalette.warnAmber,
                message: btMessage
            ) {
                if store.health.isBluetoothInput, store.preferredNonBluetoothMic != nil {
                    Button(L10n.tr("mac.record.notice.switch_non_bt_mic")) {
                        store.switchToPreferredNonBluetoothMic()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording)
                    .accessibilityIdentifier("btn-switch-non-bt-mic")
                }
            }
        }
    }

    private func noticeStrip<Action: View>(
        icon: String,
        tint: Color,
        message: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.caption.weight(.semibold))
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: 740)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 1)
        )
    }

    // MARK: - 4. Centered Hero Timer & Calm Dual-Lane Waveform

    private var heroStageSection: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                if store.totalDroppedSamples > 0 {
                    Label(
                        L10n.fmt("mac.record.hero.dropped_samples", String(store.totalDroppedSamples)),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(SingeePalette.warnAmber)
                } else if store.isRecording || store.isMonitoring {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.isRecording ? SingeePalette.dangerRed : SingeePalette.okGreen)
                            .frame(width: 7, height: 7)
                        Text(
                            store.isRecording
                                ? L10n.tr("mac.record.hero.recording_status")
                                : L10n.tr("mac.record.hero.monitoring_status")
                        )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(store.isRecording ? SingeePalette.dangerRed : SingeePalette.okGreen)
                    }
                } else {
                    Text(L10n.tr("mac.record.hero.ready_status"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text(store.isRecording ? store.recordedDurationText : "00:00.0")
                    .font(
                        .system(
                            size: 42,
                            weight: store.isRecording ? .semibold : .light,
                            design: .rounded
                        )
                        .monospacedDigit()
                    )
                    .foregroundStyle(store.isRecording ? SingeePalette.dangerRed : Color.primary)
                    .contentTransition(.numericText())
            }
            .padding(.top, 4)

            MacCleanLiveWaveformView(
                vocalSamples: store.vocalWaveHistory,
                bgmSamples: store.bgmWaveHistory,
                isActive: isLiveStageActive,
                isRecording: store.isRecording,
                vocalLabel: L10n.tr("mac.audio.vocal"),
                bgmLabel: store.selectedMode == .filePlayback
                    ? L10n.tr("mac.mode.file_playback")
                    : L10n.tr("mac.audio.bgm")
            )
            .frame(maxWidth: .infinity, minHeight: 136, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.tr("mac.record.waveform_accessibility"))
            .accessibilityIdentifier("waveform-dual")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 5. Airy Bottom Studio Transport Bar

    private var transportBar: some View {
        HStack(spacing: 16) {
            // Left: Ear-return toggle + compact popover tuning
            HStack(spacing: 10) {
                Toggle(L10n.tr("mac.record.transport.monitor_toggle"), isOn: monitorEnabledBinding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(store.health.monitoringLockedOff)
                    .accessibilityIdentifier("toggle-monitor")

                Button {
                    showVocalMonitorOptions.toggle()
                } label: {
                    Label(L10n.tr("mac.record.transport.monitor_tuning"), systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.health.monitoringLockedOff)
                .popover(isPresented: $showVocalMonitorOptions, arrowEdge: .top) {
                    vocalMonitorPopover
                }
                .help(L10n.tr("mac.record.transport.monitor_tuning_help"))
            }
            .frame(minWidth: 218, alignment: .leading)

            Spacer(minLength: 8)

            // Center: Mic test + Sculpted Record / Stop
            HStack(spacing: 16) {
                Button {
                    Task { await store.toggleMonitoring() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: store.isMonitoring ? "speaker.slash" : "headphones")
                            .font(.subheadline.weight(.semibold))
                        Text(
                            store.isMonitoring
                                ? L10n.tr("mac.record.transport.stop_mic_test")
                                : L10n.tr("mac.record.transport.mic_test")
                        )
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(store.isMonitoring ? SingeePalette.okGreen : Color.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        store.isMonitoring
                            ? SingeePalette.okGreen.opacity(0.14)
                            : SingeePalette.insetBackground(colorScheme),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                store.isMonitoring
                                    ? SingeePalette.okGreen.opacity(0.40)
                                    : SingeePalette.cardBorder(colorScheme),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(!store.canToggleAudio || store.isRecording)
                .opacity((!store.canToggleAudio || store.isRecording) ? 0.45 : 1.0)
                .accessibilityIdentifier("btn-monitor-toggle")

                Button {
                    Task { await store.toggleRecording() }
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .strokeBorder(
                                    SingeePalette.dangerRed.opacity(store.isRecording ? 0.85 : 0.45),
                                    lineWidth: 2.2
                                )
                                .frame(width: 44, height: 44)

                            if store.isFinishingRecording {
                                ProgressView()
                                    .controlSize(.small)
                            } else if store.isRecording {
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .fill(SingeePalette.dangerRed)
                                    .frame(width: 16, height: 16)
                            } else {
                                Circle()
                                    .fill(SingeePalette.dangerRed)
                                    .frame(width: 30, height: 30)
                            }
                        }

                        Text(
                            store.isFinishingRecording
                                ? L10n.tr("mac.record.transport.saving")
                                : (
                                    store.isRecording
                                        ? L10n.tr("mac.record.transport.stop_recording")
                                        : L10n.tr("mac.record.transport.start_recording")
                                )
                        )
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(store.isRecording ? SingeePalette.dangerRed : Color.primary)
                    }
                    .padding(.leading, 5)
                    .padding(.trailing, 16)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(
                                store.isRecording
                                    ? SingeePalette.dangerRed.opacity(colorScheme == .dark ? 0.16 : 0.08)
                                    : SingeePalette.insetBackground(colorScheme)
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                store.isRecording
                                    ? SingeePalette.dangerRed.opacity(0.45)
                                    : SingeePalette.cardBorder(colorScheme),
                                lineWidth: 1
                            )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!store.canToggleAudio)
                .accessibilityIdentifier("btn-record-toggle")
                .accessibilityLabel(
                    store.isRecording
                        ? L10n.tr("mac.record.transport.stop_recording")
                        : L10n.tr("mac.record.transport.start_recording")
                )
            }

            Spacer(minLength: 8)

            // Right: Contextual BGM monitor volume
            Group {
                if showsBgmMonitorSlider {
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SingeePalette.bgmAccent)

                        StudioFaderSlider(
                            value: bgmGainDoubleBinding,
                            range: 0.0...1.5,
                            defaultMark: 1.0,
                            snapEpsilon: 0.03,
                            tint: SingeePalette.bgmAccent,
                            isEnabled: true,
                            accessibilityId: nil,
                            accessibilityTitle: L10n.tr("mac.record.transport.bgm_monitor_volume")
                        )
                        .frame(width: 112)

                        Text("\(Int((min(store.bgmMonitorGain, 1.5) * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                    .help(L10n.tr("mac.record.transport.bgm_monitor_help"))
                } else {
                    Text(L10n.tr("mac.record.transport.passthrough_note"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(minWidth: 218, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(SingeePalette.cardBackground(colorScheme))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(SingeePalette.cardBorder(colorScheme))
                .frame(height: 1)
        }
    }

    private var vocalMonitorPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("mac.record.monitor_popover.title"))
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(L10n.tr("mac.record.monitor_popover.volume"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((min(store.vocalMonitorGain, 1.5) * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                StudioFaderSlider(
                    value: vocalGainDoubleBinding,
                    range: 0.0...1.5,
                    defaultMark: 1.0,
                    snapEpsilon: 0.03,
                    tint: SingeePalette.vocalAccent,
                    isEnabled: !(store.health.monitoringLockedOff || !store.monitorEnabled),
                    accessibilityId: nil,
                    accessibilityTitle: L10n.tr("mac.record.monitor_popover.volume")
                )
            }

            Divider().opacity(0.55)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle(L10n.tr("mac.record.monitor_popover.reverb"), isOn: reverbEnabledBinding)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    Spacer()
                    if store.reverbEnabled {
                        Text("\(Int((store.reverbWet * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if store.reverbEnabled {
                    StudioFaderSlider(
                        value: reverbWetDoubleBinding,
                        range: 0.0...0.6,
                        defaultMark: 0.18,
                        snapEpsilon: 0.02,
                        tint: SingeePalette.vocalAccent,
                        isEnabled: true,
                        accessibilityId: nil,
                        accessibilityTitle: L10n.tr("mac.record.monitor_popover.reverb_wet")
                    )
                }
            }

            Text(L10n.tr("mac.record.monitor_popover.dry_note"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 268)
    }

    // MARK: - Helpers & Bindings

    private func deviceLabel(_ device: AudioDeviceInfo) -> String {
        if device.isBluetooth {
            return L10n.fmt("mac.device.bluetooth_suffix", device.name)
        }
        if device.isBuiltInSpeaker {
            return L10n.fmt("mac.device.speaker_suffix", device.name)
        }
        return device.name
    }

    private var modeBinding: Binding<MacAccompanimentMode> {
        Binding(
            get: { store.selectedMode },
            set: { store.switchMode($0) }
        )
    }

    private var monitorEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.monitorEnabled && !store.health.monitoringLockedOff },
            set: { store.setMonitorEnabled($0) }
        )
    }

    private var vocalGainDoubleBinding: Binding<Double> {
        Binding(
            get: { Double(min(max(store.vocalMonitorGain, 0.0), 1.5)) },
            set: { store.setVocalMonitorGain(Float($0)) }
        )
    }

    private var bgmGainDoubleBinding: Binding<Double> {
        Binding(
            get: { Double(min(max(store.bgmMonitorGain, 0.0), 1.5)) },
            set: { store.setBgmMonitorGain(Float($0)) }
        )
    }

    private var reverbEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.reverbEnabled },
            set: { store.setReverbEnabled($0) }
        )
    }

    private var reverbWetDoubleBinding: Binding<Double> {
        Binding(
            get: { Double(min(max(store.reverbWet, 0.0), 0.6)) },
            set: { store.setReverbWet(Float($0)) }
        )
    }
}

/// Calm, minimalist macOS live dual-lane waveform matching `IOSCleanLiveWaveformView`
/// without heavy DAW gridlines or blinking LED scale clutter.
private struct MacCleanLiveWaveformView: View {
    let vocalSamples: [Float]
    let bgmSamples: [Float]
    let isActive: Bool
    let isRecording: Bool
    let vocalLabel: String
    let bgmLabel: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        VStack(spacing: 0) {
            waveformLane(
                label: vocalLabel,
                samples: vocalSamples,
                tint: SingeePalette.vocalAccent
            )

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.055))
                .frame(height: 1)
                .padding(.horizontal, 16)

            waveformLane(
                label: bgmLabel,
                samples: bgmSamples,
                tint: SingeePalette.bgmAccent
            )
        }
        .background(SingeePalette.cardBackground(colorScheme), in: shape)
        .overlay(
            shape.strokeBorder(
                isRecording
                    ? SingeePalette.vocalAccent.opacity(0.36)
                    : SingeePalette.cardBorder(colorScheme),
                lineWidth: isRecording ? 1.25 : 1
            )
        )
        .shadow(
            color: colorScheme == .light ? Color.black.opacity(0.035) : Color.clear,
            radius: 10,
            x: 0,
            y: 3
        )
    }

    private func waveformLane(label: String, samples: [Float], tint: Color) -> some View {
        let scheme = colorScheme
        let active = isActive

        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let midY = size.height / 2
                let count = samples.count
                guard count > 0 else { return }

                let horizInset: CGFloat = 16
                let usableW = max(1, size.width - horizInset * 2)
                let step = usableW / CGFloat(count)
                let barW = max(1.8, min(3.4, step * 0.56))
                let maxHalf = max(3, (size.height - 26) / 2)

                for i in 0..<count {
                    let s = samples[i]
                    let raw = s.isFinite ? Double(min(max(s, 0), 1)) : 0
                    let shaped = sqrt(raw)
                    let halfH = max(1.5, CGFloat(shaped) * maxHalf)
                    let x = horizInset + CGFloat(i) * step + (step - barW) / 2
                    let rect = CGRect(x: x, y: midY - halfH, width: barW, height: halfH * 2)
                    let alpha: Double = raw < 0.006
                        ? (scheme == .dark ? 0.14 : 0.11)
                        : (active ? 0.90 : 0.34)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barW / 2),
                        with: .color(tint.opacity(alpha))
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 5) {
                Circle()
                    .fill(tint.opacity(active ? 0.92 : 0.45))
                    .frame(width: 5.5, height: 5.5)
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(tint.opacity(active ? 0.88 : 0.58))
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
