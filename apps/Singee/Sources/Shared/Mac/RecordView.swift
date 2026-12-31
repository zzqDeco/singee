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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @State private var showVocalMonitorOptions = false

    private var isLiveStageActive: Bool {
        store.isMonitoring || store.isRecording
    }

    private var showsBgmMonitorSlider: Bool {
        store.selectedMode == .systemManagedMix
            || (store.selectedMode == .filePlayback && store.loadedFileName != nil)
    }

    private var displayedDurationText: String {
        store.isRecording ? store.recordedDurationText : "00:00.0"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: SingeeSpacing.m) {
                topContextBar
                modeContextStrip
                primaryNoticeStrip
                heroStageSection
            }
            .padding(.horizontal, SingeeSpacing.l)
            .padding(.top, SingeeSpacing.m)
            .padding(.bottom, SingeeSpacing.l)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            transportBar
        }
        .background(SingeeColor.stageCanvas)
        .navigationTitle(L10n.tr("record.title"))
    }

    // MARK: - 1. Minimal Top Context Pill Bar

    private var topContextBar: some View {
        HStack(alignment: .center, spacing: SingeeSpacing.s) {
            inputDevicePillMenu
            outputDevicePillMenu
            latencyBadge

            if isLiveStageActive && store.telemetry.vocalClipped {
                SingeeStatusBadge(
                    L10n.tr("mac.record.clipping_badge"),
                    kind: .danger,
                    systemImage: "exclamationmark.octagon.fill"
                )
            }

            Spacer(minLength: SingeeSpacing.s)

            SlidingCapsuleSwitch(
                options: store.availableModes.map { (title: $0.compactSegmentTitle, value: $0) },
                selection: modeBinding,
                accent: SingeeColor.brand,
                isEnabled: !store.isRecording,
                accessibilityId: "picker-mode"
            )
            .fixedSize(horizontal: true, vertical: false)
            .help(L10n.tr("mac.record.mode_picker_help"))
        }
    }

    private var inputDevicePillMenu: some View {
        let isWarning = store.health.inputDevice == nil || store.health.isBluetoothInput
        let iconName = store.health.inputDevice == nil ? "mic.slash.fill" : "mic.fill"
        let badgeKind: SingeeStatusBadge.Kind = isWarning ? .warning : .neutral

        return Menu {
            Button {
                store.selectSystemDefaultInput()
            } label: {
                let title = L10n.fmt("mac.device.follow_system_fmt", store.systemDefaultInputDeviceName)
                if store.followsSystemDefaultInput {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
            Divider()
            if store.inputDevices.isEmpty {
                Text(L10n.tr("mac.record.no_mic_available"))
            } else {
                ForEach(store.inputDevices, id: \.self) { device in
                    Button {
                        store.selectInputDevice(device.id)
                    } label: {
                        if !store.followsSystemDefaultInput && store.selectedInputID == device.id {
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
            deviceMenuPillLabel(
                title: store.selectedInputDeviceName,
                kind: badgeKind,
                systemImage: iconName
            )
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(store.isRecording)
        .accessibilityLabel(L10n.tr("mac.settings.audio.input_mic"))
        .accessibilityValue(store.selectedInputDeviceName)
        .accessibilityIdentifier("menu-input-device")
        .help(L10n.tr("mac.record.switch_input_help"))
    }

    private func deviceMenuPillLabel(
        title: String,
        kind: SingeeStatusBadge.Kind,
        systemImage: String
    ) -> some View {
        HStack(spacing: SingeeSpacing.xs) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(kind.iconColor)
                .accessibilityHidden(true)
            Text(title)
                .singeeTextStyle(.captionEmphasized)
                .foregroundStyle(kind.textColor)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(kind.textColor.opacity(SingeeOpacity.strong))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, SingeeSpacing.s)
        .padding(.vertical, SingeeSpacing.xs)
        .frame(minHeight: 26)
        .background(kind.fillColor, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(kind.iconColor.opacity(SingeeOpacity.muted), lineWidth: 1)
        )
    }

    private var outputDevicePillMenu: some View {
        let routeIcon: String = if store.health.isBuiltInSpeakerOutput {
            "speaker.wave.2.fill"
        } else if store.health.isBluetoothOutput {
            "airpodspro"
        } else {
            "headphones"
        }
        let isWarning = store.health.outputDevice == nil || store.health.isBluetoothOutput
        let badgeKind: SingeeStatusBadge.Kind = isWarning ? .warning : .neutral

        return Menu {
            Button {
                store.selectSystemDefaultOutput()
            } label: {
                let title = L10n.fmt("mac.device.follow_system_fmt", store.systemDefaultOutputDeviceName)
                if store.followsSystemDefaultOutput {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
            Divider()
            if store.outputDevices.isEmpty {
                Text(L10n.tr("mac.record.no_output_available"))
            } else {
                ForEach(store.outputDevices, id: \.self) { device in
                    Button {
                        store.selectOutputDevice(device.id)
                    } label: {
                        if !store.followsSystemDefaultOutput && store.selectedOutputID == device.id {
                            Label(deviceLabel(device), systemImage: "checkmark")
                        } else {
                            Text(deviceLabel(device))
                        }
                    }
                }
            }
            if store.health.isBuiltInSpeakerOutput {
                Divider()
                Button {
                    store.showSpeakerCalibrationSheet = true
                } label: {
                    Label(
                        store.activeAcousticProfile != nil
                            ? L10n.tr("mac.record.menu.speaker_calibrated")
                            : L10n.tr("mac.record.menu.speaker_calibrate"),
                        systemImage: "waveform.and.mic"
                    )
                }
                .disabled(store.isRecording || store.isBusyProcessingAudio)
            }
            Divider()
            Button {
                store.refreshDevices()
                store.refreshRunningApps()
            } label: {
                Label(L10n.tr("mac.record.refresh_audio_devices"), systemImage: "arrow.clockwise")
            }
        } label: {
            deviceMenuPillLabel(
                title: store.selectedOutputDeviceName,
                kind: badgeKind,
                systemImage: routeIcon
            )
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(store.isRecording)
        .accessibilityLabel(L10n.tr("mac.settings.audio.monitor_output"))
        .accessibilityValue(store.selectedOutputDeviceName)
        .accessibilityIdentifier("menu-output-device")
        .help(L10n.tr("mac.record.switch_output_help"))
    }

    private var latencyBadge: some View {
        let ms = store.health.estimatedRoundTripMs
        let isBluetooth = store.health.isBluetoothOutput || store.health.isBluetoothInput
        let msText = String(format: "%.1f", ms)
        let (text, kind, icon): (String, SingeeStatusBadge.Kind, String) = if ms <= 0 {
            (L10n.tr("mac.latency.pending"), .neutral, "clock")
        } else if isBluetooth {
            (L10n.fmt("mac.record.latency.bluetooth", msText), .warning, "wave.3.right")
        } else if ms <= 12 {
            (L10n.fmt("mac.record.latency.ultra_low", msText), .success, "bolt.fill")
        } else if ms <= 25 {
            (L10n.fmt("mac.record.latency.low", msText), .neutral, "gauge.with.dots.needle.33percent")
        } else {
            (L10n.fmt("mac.record.latency.high", msText), .warning, "exclamationmark.triangle.fill")
        }

        return SingeeStatusBadge(text, kind: kind, systemImage: icon)
            .lineLimit(1)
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
        if let appID = store.tapTargetAppID {
            if let app = store.runningApps.first(where: { $0.id == appID }) {
                return app.name
            }
            return store.selectedSpecificAppName ?? "App #\(appID)"
        }
        return L10n.tr("mac.record.tap.all_system")
    }

    private var systemTapContextStrip: some View {
        HStack(alignment: .center, spacing: SingeeSpacing.s) {
            SingeeTrackLabel(.bgm)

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
                HStack(spacing: SingeeSpacing.xs) {
                    Text(currentTapTargetName)
                        .singeeTextStyle(.captionEmphasized)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, SingeeSpacing.s)
                .padding(.vertical, SingeeSpacing.xs)
                .frame(minHeight: 24)
                .background(SingeeColor.stageInset, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(SingeeColor.stageBorder, lineWidth: 1)
                )
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(store.isRecording)
            .accessibilityLabel(L10n.tr("mac.record.tap.source_label"))
            .accessibilityValue(currentTapTargetName)
            .accessibilityIdentifier("menu-tap-source")

            if store.isRecording {
                SingeeStatusBadge(
                    L10n.tr("mac.record.tap.locked"),
                    kind: .warning,
                    systemImage: "lock.fill"
                )
            } else {
                Text(
                    store.selectedMode == .systemManagedMix
                        ? L10n.tr("mac.record.tap.hint_managed")
                        : L10n.tr("mac.record.tap.hint_passthrough")
                )
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .padding(.horizontal, SingeeSpacing.l)
        .padding(.vertical, SingeeSpacing.xs)
        .background(SingeeColor.stageSurface, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SingeeColor.stageBorder, lineWidth: 1)
        )
        .compositingGroup()
    }

    private var filePlaybackStrip: some View {
        VStack(spacing: SingeeSpacing.xs) {
            if let fileName = store.loadedFileName {
                HStack(spacing: SingeeSpacing.m) {
                    Image(systemName: "music.note")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SingeeColor.bgm)
                        .frame(width: SingeeSpacing.xl + SingeeSpacing.xs, height: SingeeSpacing.xl + SingeeSpacing.xs)
                        .background(SingeeColor.bgm.opacity(SingeeOpacity.subtle), in: Circle())
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                        Text(fileName)
                            .singeeTextStyle(.bodyEmphasized)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        HStack(spacing: SingeeSpacing.s) {
                            if let duration = store.loadedFileDurationSec {
                                Text(SingeeSessionStore.formatDuration(seconds: duration))
                                    .singeeTextStyle(.stageValue)
                                    .foregroundStyle(.secondary)
                            }
                            if store.loadedFileUsingInstrumental {
                                SingeeStatusBadge(
                                    L10n.tr("record.badge.instrumental"),
                                    kind: .success,
                                    systemImage: "checkmark.circle.fill"
                                )
                            }
                        }
                    }

                    Spacer(minLength: SingeeSpacing.s)

                    if store.supportsCoreAI && !store.isSeparatingLoadedFile {
                        if store.loadedFileUsingInstrumental {
                            Button(L10n.tr("mac.record.file.restore_original")) {
                                store.restoreOriginalLoadedFile()
                            }
                            .buttonStyle(.singeeSecondary)
                            .controlSize(.small)
                            .disabled(store.isRecording)
                        } else {
                            Button {
                                store.requestSeparateLoadedFile()
                            } label: {
                                Label(L10n.tr("mac.record.file.ai_remove_vocals"), systemImage: "sparkles")
                            }
                            .buttonStyle(.singeePrimary)
                            .controlSize(.small)
                            .disabled(store.isRecording || store.isSeparatingStem)
                            .help(L10n.tr("mac.record.file.ai_remove_vocals_help"))
                        }
                    }

                    Button(L10n.tr("action.change")) {
                        store.importAccompanimentFile()
                    }
                    .buttonStyle(.singeeSecondary)
                    .controlSize(.small)
                    .disabled(store.isRecording || store.isSeparatingLoadedFile)
                }
                .singeeStageSurface(.card, padding: SingeeSpacing.m)
                .frame(maxWidth: 640)

                if store.isSeparatingLoadedFile {
                    HStack(spacing: SingeeSpacing.s) {
                        ProgressView(value: min(max(store.stemProgress, 0), 1), total: 1.0)
                        Text(store.stemStatusText.isEmpty ? L10n.tr("mac.record.file.separating_default") : store.stemStatusText)
                            .singeeTextStyle(.stageValue)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Button(L10n.tr("action.cancel")) {
                            store.cancelStemSeparation()
                        }
                        .buttonStyle(.singeeSecondary)
                        .controlSize(.mini)
                    }
                    .frame(maxWidth: 640)
                }
            } else {
                HStack(spacing: SingeeSpacing.m) {
                    Button {
                        store.importAccompanimentFile()
                    } label: {
                        Label(L10n.tr("mac.record.file.choose"), systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.singeePrimary)
                    .controlSize(.regular)
                    .disabled(store.isRecording)

                    Button {
                        store.loadDemoAccompaniment()
                    } label: {
                        Label(L10n.tr("mac.record.file.try_demo"), systemImage: "waveform.badge.plus")
                    }
                    .buttonStyle(.singeeSecondary)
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
                tint: SingeeColor.danger,
                message: L10n.tr("mac.record.notice.feedback")
            ) {
                Button(L10n.tr("mac.record.notice.unmute_emergency")) {
                    store.clearEmergencyMute()
                }
                .buttonStyle(.singeePrimary)
                .controlSize(.small)
            }
        } else if store.health.inputDevice == nil || store.health.outputDevice == nil {
            let missingMsg = store.health.inputDevice == nil
                ? L10n.tr("mac.record.notice.no_mic")
                : L10n.tr("mac.record.notice.no_output")
            noticeStrip(
                icon: store.health.inputDevice == nil ? "mic.slash.fill" : "speaker.slash.fill",
                tint: SingeeColor.warning,
                message: missingMsg
            ) {
                EmptyView()
            }
        } else if store.shouldShowTapSilentWarning {
            noticeStrip(
                icon: "exclamationmark.triangle.fill",
                tint: SingeeColor.warning,
                message: L10n.tr("mac.record.notice.tap_silent")
            ) {
                Button(L10n.tr("mac.record.notice.open_system_settings")) {
                    store.openSystemAudioPrivacySettings()
                }
                .buttonStyle(.singeeSecondary)
                .controlSize(.small)
            }
        } else if store.health.isBluetoothInput, store.preferredNonBluetoothMic != nil {
            let btMessage: String = store.health.isBluetoothOutput
                ? L10n.tr("mac.record.notice.bt_both")
                : L10n.tr("mac.record.notice.bt_input")
            noticeStrip(
                icon: "wave.3.right",
                tint: SingeeColor.warning,
                message: btMessage
            ) {
                Button(L10n.tr("mac.record.notice.switch_non_bt_mic")) {
                    store.switchToPreferredNonBluetoothMic()
                }
                .buttonStyle(.singeeSecondary)
                .controlSize(.small)
                .disabled(store.isRecording)
                .accessibilityIdentifier("btn-switch-non-bt-mic")
            }
        }
    }

    private func noticeStrip<Action: View>(
        icon: String,
        tint: Color,
        message: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)

        return HStack(spacing: SingeeSpacing.s) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)

            Text(message)
                .singeeTextStyle(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: SingeeSpacing.s)

            action()
        }
        .padding(.horizontal, SingeeSpacing.m)
        .padding(.vertical, SingeeSpacing.s)
        .frame(maxWidth: 740)
        .background(tint.opacity(SingeeOpacity.subtle), in: shape)
        .overlay(
            shape.strokeBorder(tint.opacity(SingeeOpacity.medium), lineWidth: 1)
        )
    }

    // MARK: - 4. Centered Hero Timer & Calm Dual-Lane Waveform

    private var heroStageSection: some View {
        VStack(spacing: SingeeSpacing.m) {
            VStack(spacing: SingeeSpacing.xs) {
                if store.totalDroppedFrames > 0 {
                    SingeeStatusBadge(
                        L10n.fmt("mac.record.hero.dropped_samples", String(store.totalDroppedFrames)),
                        kind: .warning,
                        systemImage: "exclamationmark.triangle.fill"
                    )
                } else if store.isRecording {
                    SingeeStatusBadge(
                        L10n.tr("mac.record.hero.recording_status"),
                        kind: .danger,
                        systemImage: "record.circle.fill"
                    )
                } else if store.isMonitoring {
                    SingeeStatusBadge(
                        L10n.tr("mac.record.hero.monitoring_status"),
                        kind: .success,
                        systemImage: "headphones"
                    )
                } else {
                    Text(L10n.tr("mac.record.hero.ready_status"))
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                }

                Text(displayedDurationText)
                    .singeeTextStyle(.heroTimer)
                    .foregroundStyle(store.isRecording ? SingeeColor.record : Color.primary)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .accessibilityLabel(L10n.tr("record.timer.a11y_label"))
                    .accessibilityValue(spokenElapsedTime(from: displayedDurationText))
                    .accessibilityAddTraits(.updatesFrequently)
            }
            .padding(.top, SingeeSpacing.xs)

            MacCleanLiveWaveformView(
                vocalSamples: store.vocalWaveHistory,
                bgmSamples: store.bgmWaveHistory,
                isActive: isLiveStageActive,
                isRecording: store.isRecording
            )
            .frame(maxWidth: .infinity, minHeight: 136, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.tr("record.waveform_accessibility"))
            .accessibilityIdentifier("waveform-dual")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 5. Airy Bottom Studio Transport Bar

    private var transportBar: some View {
        let recordLabel = store.isFinishingRecording
            ? L10n.tr("mac.record.transport.saving")
            : (
                store.isRecording
                    ? L10n.tr("mac.record.transport.stop_recording")
                    : L10n.tr("mac.record.transport.start_recording")
            )

        return HStack(alignment: .center, spacing: SingeeSpacing.l) {
            // Left half: Ear-return toggle + compact popover tuning (or calm speaker note) + Mic Check right-aligned next to center Record
            HStack(alignment: .center, spacing: SingeeSpacing.s) {
                Toggle(L10n.tr("mac.record.transport.monitor_toggle"), isOn: monitorEnabledBinding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(store.health.monitoringLockedOff)
                    .accessibilityIdentifier("toggle-monitor")
                    .help(store.health.monitoringLockedOff ? L10n.tr("mac.record.notice.speaker_locked") : "")

                if store.health.monitoringLockedOff {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: SingeeSpacing.xs) {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            Text(L10n.tr("mac.record.transport.speaker_mute_hint"))
                                .singeeTextStyle(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, SingeeSpacing.xs)
                            .padding(.vertical, SingeeSpacing.xxs)
                            .background(SingeeColor.stageInset, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(SingeeColor.stageBorder, lineWidth: 1)
                            )
                            .accessibilityLabel(L10n.tr("mac.record.transport.speaker_mute_hint"))
                    }
                    .help(L10n.tr("mac.record.notice.speaker_locked"))
                } else {
                    Button {
                        showVocalMonitorOptions.toggle()
                    } label: {
                        Label(L10n.tr("mac.record.transport.monitor_tuning"), systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(.singeeSecondary(isActive: showVocalMonitorOptions))
                    .controlSize(.small)
                    .popover(isPresented: $showVocalMonitorOptions, arrowEdge: .top) {
                        vocalMonitorPopover
                    }
                    .accessibilityIdentifier("btn-monitor-fx")
                    .help(L10n.tr("mac.record.transport.monitor_tuning_help"))
                }

                Spacer(minLength: SingeeSpacing.s)

                Button {
                    Task { await store.toggleMonitoring() }
                } label: {
                    Label(
                        store.isMonitoring
                            ? L10n.tr("mac.record.transport.stop_mic_test")
                            : L10n.tr("record.mic_check"),
                        systemImage: store.isMonitoring ? "speaker.slash" : "headphones"
                    )
                }
                .buttonStyle(
                    .singeeSecondary(
                        isActive: store.isMonitoring,
                        tint: SingeeColor.success,
                        activeForeground: SingeeColor.successText
                    )
                )
                .controlSize(.regular)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(!store.canToggleAudio || store.isRecording)
                .accessibilityIdentifier("btn-monitor-toggle")
            }
            .frame(maxWidth: .infinity)

            // Dead-center: Hardware Record / Stop button aligned strictly beneath the hero timer
            Button {
                Task { await store.toggleRecording() }
            } label: {
                Text(recordLabel)
            }
            .buttonStyle(.singeeRecord(isRecording: store.isRecording))
            .overlay {
                if store.isFinishingRecording {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                        .allowsHitTesting(false)
                }
            }
            .disabled(!store.canToggleAudio)
            .accessibilityIdentifier("btn-record-toggle")
            .accessibilityLabel(recordLabel)
            .help(recordLabel)

            // Right half (symmetric width so Record stays centered): Contextual BGM monitor volume
            HStack(alignment: .center, spacing: SingeeSpacing.s) {
                Spacer(minLength: SingeeSpacing.s)

                if showsBgmMonitorSlider {
                    HStack(spacing: SingeeSpacing.s) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SingeeColor.bgm)
                            .accessibilityHidden(true)

                        StudioFaderSlider(
                            value: bgmGainDoubleBinding,
                            range: 0.0...1.5,
                            defaultMark: 1.0,
                            snapEpsilon: 0.03,
                            tint: SingeeColor.bgm,
                            isEnabled: true,
                            accessibilityId: "slider-record-bgm-monitor",
                            accessibilityTitle: L10n.tr("mac.record.transport.bgm_monitor_volume")
                        )
                        .frame(width: 112)

                        Text("\(Int((min(store.bgmMonitorGain, 1.5) * 100).rounded()))%")
                            .singeeTextStyle(.stageValue)
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                    .help(L10n.tr("mac.record.transport.bgm_monitor_help"))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, SingeeSpacing.l)
        .padding(.vertical, SingeeSpacing.m)
        .background(SingeeColor.stageSurface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(SingeeColor.stageDivider)
                .frame(height: 1)
        }
    }

    private var vocalMonitorPopover: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            Text(L10n.tr("mac.record.monitor_popover.title"))
                .singeeTextStyle(.sectionTitle)

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                HStack {
                    Text(L10n.tr("mac.record.monitor_popover.volume"))
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((min(store.vocalMonitorGain, 1.5) * 100).rounded()))%")
                        .singeeTextStyle(.stageValue)
                        .foregroundStyle(.secondary)
                }

                StudioFaderSlider(
                    value: vocalGainDoubleBinding,
                    range: 0.0...1.5,
                    defaultMark: 1.0,
                    snapEpsilon: 0.03,
                    tint: SingeeColor.vocal,
                    isEnabled: !(store.health.monitoringLockedOff || !store.monitorEnabled),
                    accessibilityId: nil,
                    accessibilityTitle: L10n.tr("mac.record.monitor_popover.volume")
                )
            }

            Divider()

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                HStack {
                    Toggle(L10n.tr("mac.record.monitor_popover.reverb"), isOn: reverbEnabledBinding)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    Spacer()
                    if store.reverbEnabled {
                        Text("\(Int((store.reverbWet * 100).rounded()))%")
                            .singeeTextStyle(.stageValue)
                            .foregroundStyle(.secondary)
                    }
                }

                if store.reverbEnabled {
                    StudioFaderSlider(
                        value: reverbWetDoubleBinding,
                        range: 0.0...0.6,
                        defaultMark: 0.18,
                        snapEpsilon: 0.02,
                        tint: SingeeColor.vocal,
                        isEnabled: true,
                        accessibilityId: nil,
                        accessibilityTitle: L10n.tr("mac.record.monitor_popover.reverb_wet")
                    )
                }
            }

            Text(L10n.tr("mac.record.monitor_popover.dry_note"))
                .singeeTextStyle(.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding(SingeeSpacing.m)
        .frame(width: 268)
    }

    // MARK: - Helpers & Bindings

    private func spokenElapsedTime(from stopwatch: String) -> String {
        let parts = stopwatch.split(separator: ":")
        guard parts.count == 2, let minutes = Int(parts[0]) else {
            return stopwatch
        }
        let secParts = parts[1].split(separator: ".")
        guard let seconds = secParts.first.flatMap({ Int($0) }) else {
            return stopwatch
        }
        let totalSeconds = minutes * 60 + seconds
        let allowedUnits: Set<Duration.UnitsFormatStyle.Unit> = minutes > 0 ? [.minutes, .seconds] : [.seconds]
        return Duration.seconds(totalSeconds)
            .formatted(
                .units(allowed: allowedUnits, width: .wide)
                    .locale(locale)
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
/// on the studio stage surface with icon+text `SingeeTrackLabel` track identity.
private struct MacCleanLiveWaveformView: View {
    let vocalSamples: [Float]
    let bgmSamples: [Float]
    let isActive: Bool
    let isRecording: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.large, style: .continuous)

        VStack(spacing: 0) {
            waveformLane(
                track: .vocal,
                samples: vocalSamples
            )

            Rectangle()
                .fill(SingeeColor.stageDivider)
                .frame(height: 1)
                .padding(.horizontal, SingeeSpacing.l)

            waveformLane(
                track: .bgm,
                samples: bgmSamples
            )
        }
        .singeeStageSurface(.card, padding: 0)
        .overlay {
            if isRecording {
                shape.strokeBorder(
                    SingeeColor.vocal.opacity(SingeeOpacity.medium),
                    lineWidth: 1.5
                )
            }
        }
    }

    private func waveformLane(track: SingeeTrack, samples: [Float]) -> some View {
        let scheme = colorScheme
        let active = isActive
        let tint = track.graphicColor

        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let midY = size.height / 2
                let count = samples.count
                guard count > 0 else { return }

                let horizInset: CGFloat = SingeeSpacing.l
                let usableW = max(1, size.width - horizInset * 2)
                let step = usableW / CGFloat(count)
                let barW = max(1.8, min(3.4, step * 0.56))
                let maxHalf = max(3, (size.height - SingeeSpacing.xl) / 2)

                for i in 0..<count {
                    let s = samples[i]
                    let raw = s.isFinite ? Double(min(max(s, 0), 1)) : 0
                    let shaped = sqrt(raw)
                    let halfH = max(1.5, CGFloat(shaped) * maxHalf)
                    let x = horizInset + CGFloat(i) * step + (step - barW) / 2
                    let rect = CGRect(x: x, y: midY - halfH, width: barW, height: halfH * 2)
                    let alpha: Double = raw < 0.006
                        ? (scheme == .dark ? SingeeOpacity.muted : SingeeOpacity.subtle)
                        : (active ? 0.90 : SingeeOpacity.medium)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barW / 2),
                        with: .color(tint.opacity(alpha))
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)

            SingeeTrackLabel(track)
                .padding(.horizontal, SingeeSpacing.m)
                .padding(.top, SingeeSpacing.s)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
