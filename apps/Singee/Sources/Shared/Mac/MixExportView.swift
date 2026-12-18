// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeCore
import SwiftUI

/// Non-destructive mix preview and export view for saved `.singee` projects.
struct MixExportView: View {
    let store: SingeeSessionStore

    var body: some View {
        HStack(spacing: 0) {
            projectListColumn
                .frame(width: 262)

            Divider()

            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("作品与导出")
    }

    // MARK: - Left Project List

    private var projectListColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("已录制作品")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.reloadProjects()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("刷新作品列表")

                Button {
                    store.revealSelectedProjectInFinder()
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("在访达中显示")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if store.projects.isEmpty {
                ContentUnavailableView {
                    Label("暂无作品", systemImage: "waveform")
                } description: {
                    Text("完成一次录制后，作品会自动保存在这里。")
                } actions: {
                    Button("前往录音") {
                        store.selectTab(.record)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            } else {
                List(selection: selectedProjectBinding) {
                    ForEach(store.projects, id: \.projectId) { project in
                        projectRow(project)
                            .tag(project.projectId)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func projectRow(_ project: SingeeCore.ProjectSummary) -> some View {
        let totalMs = max(project.vocalDurationMs, project.bgmDurationMs)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(project.projectId)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Text(SingeeSessionStore.formatDuration(ms: totalMs))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Text(SingeeSessionStore.formatCreatedAt(project.createdAt))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("·")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text(project.accompanimentMode.localizedShortLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if project.hasBgm {
                    Text("双轨")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: - Right Detail Panel

    private var detailColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let message = store.bannerMessage {
                    statusBanner(message: message, isError: store.bannerIsError)
                }

                if let project = store.selectedProject {
                    projectHeaderCard(project)
                    playbackCard
                    mixCard(project)
                    exportCard(project)

                    Text("原始干声（vocal_raw.wav）与伴奏（bgm_raw.wav）始终完整保留，所有音量与对齐调整均为非破坏性。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                } else {
                    ContentUnavailableView(
                        "选择一个作品",
                        systemImage: "music.note",
                        description: Text("从左侧列表选择已录制的作品，即可试听、调整音量与人声对齐，并导出为 M4A 或 WAV。")
                    )
                    .frame(maxWidth: .infinity, minHeight: 420)
                }
            }
            .padding(18)
        }
    }

    private func statusBanner(message: String, isError: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.accentColor)
            Text(message)
                .font(.callout)
            Spacer(minLength: 8)
            Button {
                store.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            (isError ? Color.red : Color.accentColor).opacity(0.10),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    private func projectHeaderCard(_ project: SingeeCore.ProjectSummary) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(project.projectId)
                    .font(.title3.weight(.semibold))
                HStack(spacing: 8) {
                    Text(SingeeSessionStore.formatCreatedAt(project.createdAt))
                    Text("·")
                    Text("\(project.sampleRateHz / 1_000) kHz / 32-bit float")
                    Text("·")
                    Text(project.accompanimentMode.localizedShortLabel)
                    Text("·")
                    Text(project.hasBgm ? "人声 + 伴奏" : "仅人声")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                store.revealSelectedProjectInFinder()
            } label: {
                Label("在访达中显示", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .mixCardSurface()
    }

    private var playbackCard: some View {
        let total = max(store.playbackDuration, 0.001)
        let current = min(max(store.playbackTime, 0), total)

        return VStack(alignment: .leading, spacing: 10) {
            Text("试听预览")
                .font(.headline)

            HStack(spacing: 12) {
                Button {
                    store.togglePlayback()
                } label: {
                    Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .help(store.isPlaying ? "暂停" : "播放")

                Button {
                    store.stopPlayback()
                } label: {
                    Image(systemName: "stop.fill")
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!store.isPlaying && store.playbackTime <= 0.01)
                .help("停止并回到开头")

                ProgressView(value: current, total: total)
                    .progressViewStyle(.linear)

                Text(
                    "\(SingeeSessionStore.formatDuration(seconds: current)) / \(SingeeSessionStore.formatDuration(seconds: store.playbackDuration))"
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 84, alignment: .trailing)
            }
        }
        .padding(14)
        .mixCardSurface()
    }

    private func mixCard(_ project: SingeeCore.ProjectSummary) -> some View {
        let vocalRange = min(-36.0, max(-60.0, floor(store.mixVocalGainDb)))...max(12.0, min(24.0, ceil(store.mixVocalGainDb)))
        let bgmRange = min(-36.0, max(-60.0, floor(store.mixBgmGainDb)))...max(12.0, min(24.0, ceil(store.mixBgmGainDb)))
        let alignMin = min(-200.0, max(-1_000.0, floor(store.mixAlignmentOffsetMs)))
        let alignMax = max(200.0, min(1_000.0, ceil(store.mixAlignmentOffsetMs)))

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("混音与对齐")
                    .font(.headline)
                Spacer()
                Button("保存混音参数") {
                    store.saveSelectedProjectMix()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!store.hasUnsavedMixChanges)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("人声音量")
                        .font(.subheadline)
                    Spacer()
                    Text(SingeeSessionStore.formatSignedDb(store.mixVocalGainDb))
                        .font(.caption.weight(.medium).monospacedDigit())
                    Button("归零") {
                        store.updateMixVocalGainDb(0)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(abs(store.mixVocalGainDb) < 0.05)
                }
                Slider(value: vocalDbBinding, in: vocalRange, step: 0.5)
            }

            if project.hasBgm {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("伴奏音量")
                            .font(.subheadline)
                        Spacer()
                        Text(SingeeSessionStore.formatSignedDb(store.mixBgmGainDb))
                            .font(.caption.weight(.medium).monospacedDigit())
                        Button("归零") {
                            store.updateMixBgmGainDb(0)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .disabled(abs(store.mixBgmGainDb) < 0.05)
                    }
                    Slider(value: bgmDbBinding, in: bgmRange, step: 0.5)
                }

                Divider()
                    .opacity(0.6)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text("人声对齐")
                            .font(.subheadline)
                        Spacer()
                        Button("-1") {
                            store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs - 1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Text(SingeeSessionStore.formatSignedMs(store.mixAlignmentOffsetMs))
                            .font(.caption.weight(.medium).monospacedDigit())
                            .frame(minWidth: 56, alignment: .center)

                        Button("+1") {
                            store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs + 1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button("重置") {
                            store.updateMixAlignmentOffsetMs(project.alignmentOffsetMs)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .disabled(abs(store.mixAlignmentOffsetMs - project.alignmentOffsetMs) < 0.05)
                    }

                    Slider(value: alignmentBinding, in: alignMin...alignMax, step: 1)

                    Text("负值提前、正值延后（支持 ±200 ms 精调；录制结束时已按设备延迟自动估算初值）。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .mixCardSurface()
    }

    private func exportCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导出作品")
                .font(.headline)

            HStack(spacing: 12) {
                Text("导出格式")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Picker("导出格式", selection: exportFormatBinding) {
                    ForEach(MacExportFormat.allCases, id: \.rawValue) { format in
                        Text(format.title).tag(format)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
                .disabled(store.isExporting)

                Spacer()
            }

            if project.hasBgm {
                Toggle("包含伴奏", isOn: includeBgmBinding)
                    .toggleStyle(.checkbox)
                    .disabled(store.isExporting)
            }

            HStack(spacing: 12) {
                Button {
                    Task { await store.exportSelectedProject(format: store.selectedExportFormat) }
                } label: {
                    HStack(spacing: 6) {
                        if store.isExporting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Text(store.isExporting ? "正在导出…" : "导出作品")
                    }
                    .frame(minWidth: 112)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.isExporting)

                if let notice = store.lastExportNotice {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(notice)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if store.lastExportedURL != nil {
                            Button("在访达中显示") {
                                store.revealLastExportInFinder()
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }
            }
        }
        .padding(14)
        .mixCardSurface()
    }

    // MARK: - Bindings

    private var selectedProjectBinding: Binding<String?> {
        Binding(
            get: { store.selectedProjectID },
            set: { store.selectProject(id: $0, reloadPlayer: false) }
        )
    }

    private var vocalDbBinding: Binding<Double> {
        Binding(
            get: { store.mixVocalGainDb },
            set: { store.updateMixVocalGainDb($0) }
        )
    }

    private var bgmDbBinding: Binding<Double> {
        Binding(
            get: { store.mixBgmGainDb },
            set: { store.updateMixBgmGainDb($0) }
        )
    }

    private var alignmentBinding: Binding<Double> {
        Binding(
            get: { store.mixAlignmentOffsetMs },
            set: { store.updateMixAlignmentOffsetMs($0) }
        )
    }

    private var exportFormatBinding: Binding<MacExportFormat> {
        Binding(
            get: { store.selectedExportFormat },
            set: { store.selectedExportFormat = $0 }
        )
    }

    private var includeBgmBinding: Binding<Bool> {
        Binding(
            get: { store.mixIncludeBgm },
            set: { store.updateMixIncludeBgm($0) }
        )
    }
}

private extension View {
    func mixCardSurface() -> some View {
        self
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
            )
    }
}
#endif
