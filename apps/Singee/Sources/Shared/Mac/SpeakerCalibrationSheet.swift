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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(SingeePalette.vocalAccent.opacity(0.14))
                        .frame(width: 38, height: 38)
                    Image(systemName: "waveform.and.mic")
                        .font(.title3)
                        .foregroundStyle(SingeePalette.vocalAccent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("mac.calibration.title"))
                        .font(.headline)
                    Text(L10n.tr("mac.calibration.subtitle"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            statusCard

            if let error = store.speakerCalibrationErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(SingeePalette.dangerRed)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(SingeePalette.dangerRed)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    SingeePalette.dangerRed.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
            }

            if store.isCalibratingSpeaker {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(store.speakerCalibrationStatusText.isEmpty ? L10n.tr("mac.calibration.status.sampling_default") : store.speakerCalibrationStatusText)
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text("\(Int((store.speakerCalibrationProgress * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(SingeePalette.vocalAccent)
                    }
                    ProgressView(value: min(max(store.speakerCalibrationProgress, 0), 1), total: 1.0)
                        .tint(SingeePalette.vocalAccent)
                }
                .studioInset(cornerRadius: 10, padding: 10)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("mac.calibration.steps.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                calibrationStepRow(step: "1", text: L10n.tr("mac.calibration.steps.step1"))
                calibrationStepRow(step: "2", text: L10n.tr("mac.calibration.steps.step2"))
                calibrationStepRow(step: "3", text: L10n.tr("mac.calibration.steps.step3"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioInset(cornerRadius: 10, padding: 10)

            Spacer(minLength: 4)

            Divider()

            HStack(spacing: 10) {
                if store.activeAcousticProfile != nil && !store.isCalibratingSpeaker {
                    Button(L10n.tr("mac.calibration.action.clear_profile"), role: .destructive) {
                        store.clearActiveSpeakerAcousticProfile()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .accessibilityIdentifier("btn-clear-speaker-profile")
                }

                Spacer()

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
                    .tint(SingeePalette.vocalAccent)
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
        }
        .padding(18)
        .frame(minWidth: 530, idealWidth: 570, minHeight: 370, idealHeight: 410)
        .background(SingeePalette.canvasBackground(colorScheme))
        .interactiveDismissDisabled(store.isCalibratingSpeaker)
    }

    @ViewBuilder
    private var statusCard: some View {
        let outName = store.selectedOutputDeviceName
        let inName = store.selectedInputDeviceName

        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: store.activeAcousticProfile != nil ? "checkmark.seal.fill" : "circle.dashed")
                    .foregroundStyle(store.activeAcousticProfile != nil ? SingeePalette.okGreen : Color.secondary)
                Text(L10n.fmt("mac.calibration.device_pair", outName, inName))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let summary = store.activeAcousticProfile?.summary {
                HStack(spacing: 10) {
                    metricItem(title: L10n.tr("mac.calibration.metric.erle"), value: String(format: "%.1f dB", summary.erleTotalDb), tint: SingeePalette.okGreen)
                    metricItem(title: L10n.tr("mac.calibration.metric.delay"), value: String(format: "%.1f ms", summary.nominalDelayMs), tint: .primary)
                    metricItem(title: L10n.tr("mac.calibration.metric.drift"), value: String(format: "%+.1f ppm", summary.measuredDriftPpm), tint: .primary)
                    metricItem(title: L10n.tr("mac.calibration.metric.noise_floor"), value: String(format: "%.1f dBFS", summary.micNoiseFloorDbfs), tint: .primary)
                }

                Text(L10n.fmt("mac.calibration.profile_bound", summary.fingerprint))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text(L10n.tr("mac.calibration.profile_missing"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 12, padding: 12)
    }

    private func calibrationStepRow(step: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(step)
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .foregroundStyle(SingeePalette.vocalAccent)
                .frame(width: 15, height: 15)
                .background(SingeePalette.vocalAccent.opacity(0.14), in: Circle())

            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metricItem(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioInset(cornerRadius: 8, padding: 7)
    }
}
#endif
