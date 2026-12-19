// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Touch-first iOS 27 recording view backed by `IOSAudioEngine` (RemoteIO + SingeeRT).
///
/// Renders ONLY iOS-capable accompaniment modes from `store.availableModes` (`file_playback`
/// and `external_mix_vocal_only`), never disabled macOS tap or process-mute placeholders.
struct IOSRecordView: View {
    let store: IOSSessionStore

    @State private var showAccompanimentImporter = false

    private var modeBinding: Binding<IOSAccompanimentMode> {
        Binding(
            get: { store.selectedMode },
            set: { store.switchMode($0) }
        )
    }

    private var monitorEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.monitorEnabled },
            set: { store.setMonitorEnabled($0) }
        )
    }

    private var reverbEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.reverbEnabled },
            set: { store.setReverbEnabled($0) }
        )
    }

    private var reverbWetBinding: Binding<Double> {
        Binding(
            get: { Double(store.reverbWet) },
            set: { store.setReverbWet(Float($0)) }
        )
    }

    private var vocalGainBinding: Binding<Double> {
        Binding(
            get: { Double(store.vocalMonitorGain) },
            set: { store.setVocalMonitorGain(Float($0)) }
        )
    }

    private var bgmGainBinding: Binding<Double> {
        Binding(
            get: { Double(store.bgmMonitorGain) },
            set: { store.setBgmMonitorGain(Float($0)) }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    routeHealthSection
                    accompanimentModeSection
                    liveMetersCard
                    transportCard
                    monitorControlsCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("录音")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.openModelPackSheet()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "sparkles.rectangle.stack")
                            if store.pendingLicensePackCount > 0 {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 3, y: -3)
                            }
                        }
                    }
                    .accessibilityLabel("离线 AI 模型管理")
                }
            }
            .fileImporter(
                isPresented: $showAccompanimentImporter,
                allowedContentTypes: [.audio, .movie, .mpeg4Movie, .quickTimeMovie]
            ) { result in
                switch result {
                case let .success(url):
                    Task {
                        await store.loadAccompaniment(url: url)
                    }
                case .failure:
                    break
                }
            }
        }
    }

    // MARK: - Route & Latency Health

    private var routeHealthSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                routeIcon
                    .foregroundStyle(routeTint)
                    .font(.subheadline.weight(.semibold))

                Text(routeDisplayLabel)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(String(format: "%.1f ms", store.health.totalRoundTripLatencyMs))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(routeTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(routeTint.opacity(0.14), in: Capsule())

                Button {
                    store.refreshHealth()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新音频路由")
            }

            if let warning = store.health.warningMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if store.telemetry.feedbackTripped {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.slash.fill")
                        .foregroundStyle(.red)
                    Text("检测到疑似啸叫，已自动应急静音耳返。")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                    Spacer()
                    Button("解除") {
                        store.clearEmergencyMute()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var routeIcon: Image {
        switch store.health.routeKind {
        case .wiredHeadphones:
            Image(systemName: "headphones")
        case .bluetooth:
            Image(systemName: "airpodspro")
        case .builtInSpeaker:
            Image(systemName: "speaker.wave.2.fill")
        }
    }

    private var routeTint: Color {
        switch store.health.routeKind {
        case .wiredHeadphones:
            .green
        case .bluetooth:
            .orange
        case .builtInSpeaker:
            .secondary
        }
    }

    private var routeDisplayLabel: String {
        switch store.health.routeKind {
        case .wiredHeadphones:
            "有线耳机 · \(store.health.outputName)"
        case .bluetooth:
            "蓝牙 · \(store.health.outputName)"
        case .builtInSpeaker:
            "扬声器 · \(store.health.outputName)"
        }
    }

    // MARK: - Accompaniment Mode & Source Card

    private var accompanimentModeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.availableModes.count > 1 {
                Picker("伴奏模式", selection: modeBinding) {
                    ForEach(store.availableModes) { mode in
                        Text(mode.shortSegmentTitle).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(store.isRecording || store.isLoadingAccompaniment)
            }

            HStack(spacing: 6) {
                Image(systemName: store.selectedMode == .filePlayback ? "music.note" : "waveform")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(store.selectedMode.localizedTitle)
                    .font(.subheadline.weight(.semibold))
            }

            switch store.selectedMode {
            case .filePlayback:
                filePlaybackCardContent
            case .externalMixVocalOnly:
                externalMixCardContent
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var filePlaybackCardContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let fileName = store.loadedFileName {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fileName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if let dur = store.loadedFileDurationSec {
                                Text(IOSSessionStore.formatDuration(seconds: dur))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if store.loadedFileUsingInstrumental {
                                Text("AI 纯伴奏")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                            }
                        }
                    }

                    Spacer()

                    Button("更换") {
                        showAccompanimentImporter = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isRecording || store.isLoadingAccompaniment || store.isSeparatingLoadedFile)
                }

                if store.isSeparatingLoadedFile {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(store.stemStatusText.isEmpty ? "正在 AI 去原唱…" : store.stemStatusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("取消") {
                                store.cancelStemSeparation()
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.red)
                        }
                        ProgressView(value: store.stemProgress, total: 1.0)
                    }
                } else if store.supportsCoreAI {
                    if store.loadedFileUsingInstrumental {
                        Button {
                            Task { await store.restoreOriginalLoadedFile() }
                        } label: {
                            Label("恢复原曲伴奏", systemImage: "arrow.uturn.backward")
                                .font(.footnote.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isRecording)
                    } else {
                        Button {
                            store.requestSeparateLoadedFile()
                        } label: {
                            Label("AI 去原唱（提取纯伴奏）", systemImage: "sparkles")
                                .font(.footnote.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isRecording || store.isSeparatingStem)
                    }
                }
            } else {
                Button {
                    showAccompanimentImporter = true
                } label: {
                    HStack(spacing: 8) {
                        if store.isLoadingAccompaniment {
                            ProgressView().controlSize(.small)
                            Text("正在解析音轨…")
                        } else {
                            Image(systemName: "folder.badge.plus")
                            Text("导入伴奏音频或视频（MP3 / WAV / M4A / MP4）")
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isRecording || store.isLoadingAccompaniment)
            }
        }
    }

    private var externalMixCardContent: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "music.quarternote.3")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .padding(.top, 2)
            Text("打开 Apple Music / QQ 音乐 / 网易云播放伴奏，返回此处直接录制干声（建议佩戴有线耳机）。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .tertiarySystemFill).opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Live Dual Level Meters

    private var liveMetersCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            meterRow(
                title: "人声",
                level: store.telemetry.vocalPeak,
                peakHold: store.vocalPeakHold,
                clipped: store.telemetry.vocalClipped,
                tint: .accentColor
            )

            if store.selectedMode == .filePlayback {
                meterRow(
                    title: "伴奏",
                    level: store.telemetry.bgmPeak,
                    peakHold: store.bgmPeakHold,
                    clipped: false,
                    tint: .teal
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func meterRow(
        title: String,
        level: Float,
        peakHold: Float,
        clipped: Bool,
        tint: Color
    ) -> some View {
        let clamped = CGFloat(min(max(level.isFinite ? level : 0, 0), 1))
        let hold = CGFloat(min(max(peakHold.isFinite ? peakHold : 0, 0), 1))

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if clipped {
                    Text("削波")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.red)
                }
                Text(IOSSessionStore.formatPeakDbfs(max(level, peakHold)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(uiColor: .tertiarySystemFill))

                    Capsule()
                        .fill(clipped ? Color.red : tint)
                        .frame(width: max(0, geo.size.width * clamped))

                    if hold > 0.02 {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(clipped ? Color.red : Color.primary.opacity(0.7))
                            .frame(width: 2.5)
                            .offset(x: max(0, geo.size.width * hold - 2.5))
                    }
                }
            }
            .frame(height: 10)
        }
    }

    // MARK: - Transport (Record / Stop / Monitor)

    private var transportCard: some View {
        VStack(spacing: 14) {
            Text(store.isRecording ? store.recordedDurationText : (store.isMonitoring ? "监听中 · 随时开唱" : "就绪"))
                .font(store.isRecording ? .title2.monospacedDigit().weight(.bold) : .subheadline.weight(.medium))
                .foregroundStyle(store.isRecording ? Color.red : Color.secondary)

            HStack(spacing: 28) {
                Button {
                    Task { await store.toggleMonitoring() }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: store.isMonitoring ? "ear.fill" : "ear")
                            .font(.title3)
                            .frame(width: 48, height: 48)
                            .background(
                                store.isMonitoring ? Color.accentColor.opacity(0.18) : Color(uiColor: .tertiarySystemFill),
                                in: Circle()
                            )
                        Text(store.isMonitoring ? "监听开" : "试音监听")
                            .font(.caption2.weight(.medium))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(store.isMonitoring ? Color.accentColor : Color.primary)
                .disabled(!store.canToggleAudio || store.isRecording)

                Button {
                    Task { await store.toggleRecording() }
                } label: {
                    ZStack {
                        Circle()
                            .strokeBorder(Color.red.opacity(0.35), lineWidth: 4)
                            .frame(width: 82, height: 82)

                        if store.isFinishingRecording {
                            ProgressView()
                                .tint(.red)
                        } else if store.isRecording {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.red)
                                .frame(width: 30, height: 30)
                        } else {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 64, height: 64)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(!store.canToggleAudio)
                .accessibilityLabel(store.isRecording ? "停止录音" : "开始录音")

                Color.clear
                    .frame(width: 48, height: 48)
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Monitor Controls

    private var monitorControlsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("耳返与监听调节")
                .font(.subheadline.weight(.semibold))

            Toggle("实时人声耳返", isOn: monitorEnabledBinding)
            Toggle("监听混响（仅耳返，不影响干声）", isOn: reverbEnabledBinding)

            if store.reverbEnabled {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("混响比例")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((store.reverbWet * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: reverbWetBinding, in: 0...0.6)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("人声监听音量")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((store.vocalMonitorGain * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: vocalGainBinding, in: 0...2.0)
            }

            if store.selectedMode == .filePlayback {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("伴奏监听音量（落盘保持推子前原声）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((store.bgmMonitorGain * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: bgmGainBinding, in: 0...2.0)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
#endif
