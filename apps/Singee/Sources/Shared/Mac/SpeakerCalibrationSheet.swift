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
                    Text("本机外放声学采样训练")
                        .font(.headline)
                    Text("请将电脑音量调到平时外放唱歌的大小，按平时唱歌坐姿保持安静 18 秒。")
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
                        Text(store.speakerCalibrationStatusText.isEmpty ? "正在采样…" : store.speakerCalibrationStatusText)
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
                Text("采样内容（全离线，约 18 秒采样 + 1–2 秒本地训练）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                calibrationStepRow(step: "1", text: "0–2.5 秒：纯静音，采集本机麦克风固有底噪频谱")
                calibrationStepRow(step: "2", text: "2.5–10 秒：三档音量扫频，测量延迟、时钟漂移与 213 ms 房间反射")
                calibrationStepRow(step: "3", text: "10–18 秒：大动态多频段激励，拟合扬声器非线性压缩并训练本地残差网络")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioInset(cornerRadius: 10, padding: 10)

            Spacer(minLength: 4)

            Divider()

            HStack(spacing: 10) {
                if store.activeAcousticProfile != nil && !store.isCalibratingSpeaker {
                    Button("清除当前设备模型", role: .destructive) {
                        store.clearActiveSpeakerAcousticProfile()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .accessibilityIdentifier("btn-clear-speaker-profile")
                }

                Spacer()

                if store.isCalibratingSpeaker {
                    Button("取消") {
                        store.cancelSpeakerAcousticCalibration()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .accessibilityIdentifier("btn-cancel-speaker-calibration")
                } else {
                    Button(store.activeAcousticProfile != nil ? "重新 18 秒采样训练" : "开始 18 秒采样训练") {
                        store.startSpeakerAcousticCalibration()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.vocalAccent)
                    .controlSize(.regular)
                    .disabled(store.isRecording || store.isBusyProcessingAudio)
                    .accessibilityIdentifier("btn-start-speaker-calibration")

                    Button("完成") {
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
                Text("当前设备组合：\(outName) → \(inName)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let summary = store.activeAcousticProfile?.summary {
                HStack(spacing: 10) {
                    metricItem(title: "背景消除提升", value: String(format: "%.1f dB", summary.erleTotalDb), tint: SingeePalette.okGreen)
                    metricItem(title: "直达延迟", value: String(format: "%.1f ms", summary.nominalDelayMs), tint: .primary)
                    metricItem(title: "时钟漂移", value: String(format: "%+.1f ppm", summary.measuredDriftPpm), tint: .primary)
                    metricItem(title: "麦克风底噪", value: String(format: "%.1f dBFS", summary.micNoiseFloorDbfs), tint: .primary)
                }

                Text("已按匿名设备指纹 \(summary.fingerprint) 绑定；更换音箱或麦克风后将自动切换对应档案。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("当前设备组合尚未采样标定。提取人声时会自动利用作品前奏/间奏自学习；完成一次 18 秒本机标定可进一步提升非线性与原唱消除精度。")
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
