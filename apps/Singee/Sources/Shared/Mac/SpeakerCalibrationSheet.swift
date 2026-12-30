// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation
import SingeeApple
import SwiftUI

/// Guided 18-second local speaker-to-microphone sampling and hybrid acoustic-neural trainer sheet.
/// Runs 100% offline on any Mac (built-in speakers/mic or external USB interfaces with drift tracking)
/// and binds saved profiles to an anonymous SHA-256 device-pair fingerprint.
struct SpeakerCalibrationSheet: View {
    let store: SingeeSessionStore

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SingeeSheetScaffold(title: L10n.tr("mac.calibration.title")) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: SingeeSpacing.m) {
                    HStack(alignment: .top, spacing: SingeeSpacing.m) {
                        Image(systemName: "waveform.and.mic")
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(SingeeColor.brand)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                            Text(L10n.tr("mac.calibration.title"))
                                .singeeTextStyle(.sectionTitle)
                            Text(L10n.tr("mac.calibration.subtitle"))
                                .singeeTextStyle(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: SingeeSpacing.s)
                    }

                    calibrationMeterCard

                    if let error = store.speakerCalibrationErrorMessage {
                        SingeeInlineIssue(
                            SingeeIssue(
                                id: "speaker_calibration_error",
                                severity: .error,
                                title: error,
                                message: nil,
                                recovery: nil
                            ),
                            onAction: { _ in }
                        )
                    }

                    if store.isCalibratingSpeaker {
                        let clamped = min(max(store.speakerCalibrationProgress, 0), 1)
                        let statusTitle = store.speakerCalibrationStatusText.isEmpty
                            ? L10n.tr("mac.calibration.status.sampling_default")
                            : store.speakerCalibrationStatusText
                        SingeeParameterRow(
                            statusTitle,
                            value: "\(Int((clamped * 100).rounded()))%"
                        ) {
                            ProgressView(value: clamped, total: 1.0)
                        }
                        .singeeStageSurface(.inset)
                    }

                    VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                        Text(L10n.tr("mac.calibration.steps.title"))
                            .singeeTextStyle(.captionEmphasized)
                            .foregroundStyle(.secondary)

                        calibrationStepRow(step: "1", text: L10n.tr("mac.calibration.steps.step1"))
                        calibrationStepRow(step: "2", text: L10n.tr("mac.calibration.steps.step2"))
                        calibrationStepRow(step: "3", text: L10n.tr("mac.calibration.steps.step3"))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Spacer(minLength: SingeeSpacing.xs)
                }
                .padding(SingeeSpacing.l)

                Divider()

                HStack(spacing: SingeeSpacing.s) {
                    if store.activeAcousticProfile != nil && !store.isCalibratingSpeaker {
                        Button(L10n.tr("mac.calibration.action.clear_profile"), role: .destructive) {
                            store.clearActiveSpeakerAcousticProfile()
                        }
                        .buttonStyle(.borderless)
                        .singeeTextStyle(.caption)
                        .accessibilityIdentifier("btn-clear-speaker-profile")
                    }

                    Spacer(minLength: SingeeSpacing.s)

                    if store.isCalibratingSpeaker {
                        Button(L10n.tr("mac.common.cancel")) {
                            store.cancelSpeakerAcousticCalibration()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .accessibilityIdentifier("btn-cancel-speaker-calibration")
                    } else {
                        Button(
                            store.activeAcousticProfile != nil
                                ? L10n.tr("mac.calibration.action.retrain")
                                : L10n.tr("mac.calibration.action.start")
                        ) {
                            store.startSpeakerAcousticCalibration()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(store.isRecording || store.isBusyProcessingAudio)
                        .accessibilityIdentifier("btn-start-speaker-calibration")

                        Button(L10n.tr("mac.common.done")) {
                            store.showSpeakerCalibrationSheet = false
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("btn-close-calibration-sheet")
                    }
                }
                .padding(.horizontal, SingeeSpacing.l)
                .padding(.vertical, SingeeSpacing.m)
            }
        }
        .frame(minWidth: 530, idealWidth: 570, minHeight: 390, idealHeight: 440)
        .interactiveDismissDisabled(store.isCalibratingSpeaker)
    }

    // MARK: - Stage Meter Readout

    private var calibrationMeterCard: some View {
        let outName = store.selectedOutputDeviceName
        let inName = store.selectedInputDeviceName

        return VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            HStack(spacing: SingeeSpacing.s) {
                SingeeStatusBadge(
                    store.activeAcousticProfile != nil
                        ? L10n.tr("mac.settings.calibration.badge_active")
                        : L10n.tr("mac.settings.calibration.badge_auto_learn"),
                    kind: store.activeAcousticProfile != nil ? .success : .neutral,
                    systemImage: store.activeAcousticProfile != nil ? "checkmark.seal.fill" : "circle.dashed"
                )
                Text(L10n.fmt("mac.calibration.device_pair", outName, inName))
                    .singeeTextStyle(.captionEmphasized)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let summary = store.activeAcousticProfile?.summary {
                HStack(spacing: SingeeSpacing.s) {
                    metricItem(
                        title: L10n.tr("mac.calibration.metric.erle"),
                        value: String(format: "%.1f dB", summary.erleTotalDb),
                        tint: SingeeColor.success
                    )
                    metricItem(
                        title: L10n.tr("mac.calibration.metric.delay"),
                        value: String(format: "%.1f ms", summary.nominalDelayMs),
                        tint: .primary
                    )
                    metricItem(
                        title: L10n.tr("mac.calibration.metric.drift"),
                        value: String(format: "%+.1f ppm", summary.measuredDriftPpm),
                        tint: .primary
                    )
                    metricItem(
                        title: L10n.tr("mac.calibration.metric.noise_floor"),
                        value: String(format: "%.1f dBFS", summary.micNoiseFloorDbfs),
                        tint: .primary
                    )
                }

                Text(L10n.fmt("mac.calibration.profile_bound", summary.fingerprint))
                    .singeeTextStyle(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Text(L10n.tr("mac.calibration.profile_missing"))
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .singeeStageSurface(.card)
    }

    private func calibrationStepRow(step: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SingeeSpacing.s) {
            Text(step)
                .singeeTextStyle(.captionEmphasized)
                .monospacedDigit()
                .foregroundStyle(SingeeColor.brand)
                .frame(width: SingeeSpacing.l, height: SingeeSpacing.l)
                .background(SingeeColor.brand.opacity(SingeeOpacity.subtle), in: Circle())
                .accessibilityHidden(true)

            Text(text)
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metricItem(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
            Text(title)
                .singeeTextStyle(.stageLabel)
                .foregroundStyle(.secondary)
            Text(value)
                .singeeTextStyle(.stageValue)
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .singeeStageSurface(.inset)
    }
}
#endif
