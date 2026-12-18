// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Non-destructive mix preview and export view for saved `.singee` projects.
struct MixExportView: View {
    let store: SingeeSessionStore

    @State private var hoveredProjectID: String?
    @State private var isSeeking = false
    @State private var seekDraftTime: Double = 0
    @State private var wideAlignmentRange = false
    @State private var showDeleteConfirmation = false

    var body: some View {
        HStack(spacing: 0) {
            projectListColumn
                .frame(width: 248)

            Divider()

            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("作品与导出")
        .onAppear {
            syncProjectViewState(for: store.selectedProject)
        }
        .onChange(of: store.selectedProjectID) { _, _ in
            syncProjectViewState(for: store.selectedProject)
        }
        .confirmationDialog(
            "将作品移至废纸篓？",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("移至废纸篓", role: .destructive) {
                if let id = store.selectedProjectID {
                    store.deleteProject(id: id)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该作品的原始干声与伴奏文件将被移至废纸篓，如有需要可随时从废纸篓恢复。")
        }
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
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(store.projects, id: \.projectId) { project in
                            projectRowButton(project)
                        }
                    }
                    .padding(8)
                }
                .accessibilityIdentifier("project-list")
            }
        }
    }

    private func projectRowButton(_ project: SingeeCore.ProjectSummary) -> some View {
        let isSelected = store.selectedProjectID == project.projectId
        let isHovered = hoveredProjectID == project.projectId
        return Button {
            store.selectProject(id: project.projectId, reloadPlayer: true)
        } label: {
            projectRow(project, isSelected: isSelected)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            isSelected
                                ? Color.accentColor.opacity(0.16)
                                : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.45) : Color.clear,
                            lineWidth: 1
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredProjectID = project.projectId
            } else if hoveredProjectID == project.projectId {
                hoveredProjectID = nil
            }
        }
        .accessibilityIdentifier("project-row-\(project.projectId)")
        .accessibilityLabel(project.projectId)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func projectRow(_ project: SingeeCore.ProjectSummary, isSelected: Bool) -> some View {
        let totalMs = max(project.vocalDurationMs, project.bgmDurationMs)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(project.projectId)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Text(SingeeSessionStore.formatDuration(ms: totalMs))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 5) {
                Text(SingeeSessionStore.formatCreatedAt(project.createdAt))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("·")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text(project.accompanimentMode.localizedShortLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if project.hasBgm {
                    Text("双轨")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }

            if project.hasBgmInstrumental || project.hasCleanVocal {
                HStack(spacing: 4) {
                    if project.hasBgmInstrumental {
                        compactBadge("纯伴奏", tint: .green)
                    }
                    if project.hasCleanVocal {
                        compactBadge("已提人声", tint: .accentColor)
                    }
                }
            }
        }
    }

    // MARK: - Right Detail Panel

    private var detailColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let message = store.bannerMessage {
                    statusBanner(message: message, isError: store.bannerIsError)
                }

                if let project = store.selectedProject {
                    projectHeaderCard(project)
                    playbackCard
                    mixCard(project)
                    if project.hasBgm {
                        aiProcessingCard(project)
                    }
                    exportCard(project)

                    Text("原始干声（vocal_raw.wav）与伴奏（bgm_raw.wav）始终完整保留，所有音量、对齐与 AI 处理均为非破坏性。")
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
            .padding(14)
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
                    .lineLimit(1)
                    .truncationMode(.middle)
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

            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Label("删除", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.isBusyProcessingAudio)
            .accessibilityIdentifier("btn-delete-project")
            .help("将此作品移至废纸篓")
        }
        .padding(14)
        .mixCardSurface()
    }

    private var playbackCard: some View {
        let total = max(store.playbackDuration, 0)
        let sliderMax = max(total, 0.001)
        let displayedTime = min(max(isSeeking ? seekDraftTime : store.playbackTime, 0), sliderMax)

        let seekBinding = Binding<Double>(
            get: { displayedTime },
            set: { newValue in
                let clamped = min(max(newValue, 0), sliderMax)
                seekDraftTime = clamped
                if !isSeeking {
                    store.seekPlayback(to: clamped)
                }
            }
        )

        return VStack(alignment: .leading, spacing: 10) {
            Text("试听预览")
                .font(.headline)

            HStack(spacing: 10) {
                Button {
                    store.togglePlayback()
                } label: {
                    Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("btn-play-toggle")
                .help(store.isPlaying ? "暂停" : "播放")

                Button {
                    isSeeking = false
                    seekDraftTime = 0
                    store.stopPlayback()
                } label: {
                    Image(systemName: "stop.fill")
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!store.isPlaying && store.playbackTime <= 0.01)
                .help("停止并回到开头")

                Button {
                    let target = max(0, store.playbackTime - 5)
                    isSeeking = false
                    seekDraftTime = target
                    store.seekPlayback(to: target)
                } label: {
                    Image(systemName: "gobackward.5")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(total <= 0.01)
                .help("快退 5 秒")
                .accessibilityLabel("快退 5 秒")

                Button {
                    let target = min(total, store.playbackTime + 5)
                    isSeeking = false
                    seekDraftTime = target
                    store.seekPlayback(to: target)
                } label: {
                    Image(systemName: "goforward.5")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(total <= 0.01)
                .help("快进 5 秒")
                .accessibilityLabel("快进 5 秒")

                Slider(
                    value: seekBinding,
                    in: 0...sliderMax,
                    onEditingChanged: { editing in
                        if editing {
                            seekDraftTime = store.playbackTime
                            isSeeking = true
                        } else {
                            isSeeking = false
                            store.seekPlayback(to: seekDraftTime)
                        }
                    }
                )
                .disabled(total <= 0.01)
                .accessibilityIdentifier("slider-seek")
                .accessibilityLabel("播放进度")

                Text(
                    "\(SingeeSessionStore.formatDuration(seconds: displayedTime)) / \(SingeeSessionStore.formatDuration(seconds: total))"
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
        let alignmentRange: ClosedRange<Double> = wideAlignmentRange
            ? SingeeSessionStore.minAlignmentOffsetMs...SingeeSessionStore.maxAlignmentOffsetMs
            : -1_000.0...1_000.0
        let clampedAlignmentBinding = Binding<Double>(
            get: { min(max(store.mixAlignmentOffsetMs, alignmentRange.lowerBound), alignmentRange.upperBound) },
            set: { store.updateMixAlignmentOffsetMs($0) }
        )
        let vocalMs = Int64(clamping: project.vocalDurationMs)
        let bgmMs = Int64(clamping: project.bgmDurationMs)
        let durationDeltaMs = abs(vocalMs - bgmMs)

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
                .accessibilityIdentifier("btn-save-mix")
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
                Slider(value: vocalDbBinding, in: -60.0...18.0)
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
                    Slider(value: bgmDbBinding, in: -60.0...18.0)
                }

                Divider()
                    .opacity(0.6)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text("人声对齐")
                            .font(.subheadline)
                        Spacer(minLength: 6)

                        Button("-100") { nudgeAlignment(by: -100) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                        Button("-10") { nudgeAlignment(by: -10) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .accessibilityIdentifier("btn-align-minus-10")

                        Button("-1") { nudgeAlignment(by: -1) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                        Text(SingeeSessionStore.formatSignedMs(store.mixAlignmentOffsetMs))
                            .font(.caption.weight(.medium).monospacedDigit())
                            .frame(minWidth: 64, alignment: .center)
                            .accessibilityIdentifier("label-alignment-ms")

                        Button("+1") { nudgeAlignment(by: 1) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                        Button("+10") { nudgeAlignment(by: 10) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .accessibilityIdentifier("btn-align-plus-10")

                        Button("+100") { nudgeAlignment(by: 100) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                        Button("重置") {
                            setAlignmentImmediate(project.alignmentOffsetMs)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .padding(.leading, 4)
                        .disabled(abs(store.mixAlignmentOffsetMs - project.alignmentOffsetMs) < 0.05)
                    }

                    Slider(
                        value: clampedAlignmentBinding,
                        in: alignmentRange,
                        onEditingChanged: { editing in
                            if !editing {
                                store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs, immediate: true)
                            }
                        }
                    )
                    .accessibilityIdentifier("slider-alignment")
                    .accessibilityLabel("人声对齐偏移")

                    HStack(spacing: 8) {
                        Text("负值提前、正值延后（录制结束时已按设备延迟自动估算初值）。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 6)
                        Toggle("大范围 ±10s", isOn: $wideAlignmentRange)
                            .toggleStyle(.button)
                            .controlSize(.mini)
                    }

                    if durationDeltaMs > 1_500 {
                        let estimatedOffset = Double(bgmMs - vocalMs) - 180.0
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .font(.caption)
                            Text(
                                String(
                                    format: "人声与伴奏时长相差 %.1f 秒，可能是伴奏延迟启动所致。",
                                    Double(durationDeltaMs) / 1_000.0
                                )
                            )
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("按尾端估算对齐") {
                                setAlignmentImmediate(estimatedOffset)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .mixCardSurface()
    }

    private func aiProcessingCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("AI 伴奏与人声处理", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                if store.supportsCoreAI {
                    Button("模型包") {
                        store.openModelPackSheet()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .accessibilityIdentifier("btn-model-pack")
                }
            }

            if store.supportsCoreAI {
                if store.isSeparatingStem {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(store.stemStatusText.isEmpty ? "正在离线分离伴奏…" : store.stemStatusText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("取消") {
                                store.cancelStemSeparation()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        ProgressView(value: store.stemProgress, total: 1.0)
                    }
                } else if project.hasBgmInstrumental {
                    let pct = Int((store.mixOriginalVocalMix * 100.0).rounded())
                    let mixLabel: String = if pct <= 0 {
                        "0%（纯伴奏）"
                    } else if pct >= 100 {
                        "100%（原曲）"
                    } else {
                        "\(pct)%"
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text("原唱音量")
                                .font(.subheadline)
                            compactBadge("已分离", tint: .green)
                            Spacer(minLength: 6)
                            Text(mixLabel)
                                .font(.caption.weight(.medium).monospacedDigit())
                            Button("重新分离") {
                                store.requestSeparateSelectedProjectBgm()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isBusyProcessingAudio)
                            .accessibilityIdentifier("btn-separate-bgm")
                            Button("清除") {
                                store.clearSelectedProjectStemCache()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .disabled(store.isBusyProcessingAudio)
                        }
                        Slider(value: origVocalMixBinding, in: 0.0...1.0)
                            .accessibilityIdentifier("slider-orig-vocal-mix")
                            .accessibilityLabel("原唱音量")
                    }
                } else {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("离线 AI 去原唱")
                                .font(.subheadline)
                            Text("从伴奏轨离线提取纯伴奏（原始伴奏永不覆盖）。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        if case .installedPendingLicense = store.stemPackState {
                            compactBadge("待确认许可", tint: .orange)
                        } else if case .notInstalled = store.stemPackState {
                            compactBadge("需安装模型", tint: .secondary)
                        } else if case .failed = store.stemPackState {
                            compactBadge("模型异常", tint: .red)
                        }
                        Button("AI 去除原唱") {
                            store.requestSeparateSelectedProjectBgm()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isBusyProcessingAudio)
                        .accessibilityIdentifier("btn-separate-bgm")
                    }
                }

                Divider()
                    .opacity(0.6)
            }

            if store.isCancellingEcho {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(store.echoStatusText.isEmpty ? "正在提取干净人声…" : store.echoStatusText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("取消") {
                            store.cancelEchoCancellation()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    ProgressView(value: store.echoProgress, total: 1.0)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("外放人声提取")
                            .font(.subheadline)
                        Spacer(minLength: 6)
                        if project.hasCleanVocal {
                            Picker("人声来源", selection: useCleanVocalBinding) {
                                Text("原始人声").tag(false)
                                Text("提取人声").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 168)
                            .disabled(store.isBusyProcessingAudio)
                            .accessibilityIdentifier("picker-vocal-source")
                        }
                        Button(project.hasCleanVocal ? "重新提取" : "提取干净人声") {
                            store.extractCleanVocalForSelectedProject()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isBusyProcessingAudio)
                        .accessibilityIdentifier("btn-extract-vocal")
                        if project.hasCleanVocal {
                            Button("清除") {
                                store.clearSelectedProjectCleanVocalCache()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .disabled(store.isBusyProcessingAudio)
                        }
                    }

                    if store.supportsCoreAI && store.stemPackState.isReady {
                        Toggle("同时用 AI 清理残留伴奏", isOn: echoUseAIBinding)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            .disabled(store.isBusyProcessingAudio)
                    }

                    if let echo = store.selectedProjectEchoResult {
                        if echo.detectedBleed {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                                    .font(.caption)
                                Text(
                                    String(
                                        format: "串音降低约 %.1f dB · 实测外放延迟 %+.1f ms（z=%.0f）%@",
                                        echo.erleDb,
                                        echo.estimatedDelayMs,
                                        echo.peakZScore,
                                        store.selectedProjectEchoUsedAI ? " · 含 AI 清理" : ""
                                    )
                                )
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 6)
                                if abs(store.mixAlignmentOffsetMs - (-echo.estimatedDelayMs)) > 5 {
                                    Button(String(format: "应用对齐（%.0f ms）", -echo.estimatedDelayMs)) {
                                        if abs(-echo.estimatedDelayMs) > 1_000 {
                                            wideAlignmentRange = true
                                        }
                                        store.applyEstimatedEchoDelayAsAlignment()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Color.accentColor.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        } else {
                            Text("未检测到明显外放串音（可能已佩戴耳机），未修改人声。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if !project.hasCleanVocal {
                        Text("使用电脑外放录音时，可利用伴奏参考消除麦克风里的伴奏与原唱串音（无需模型包）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(14)
        .mixCardSurface()
    }

    private func compactBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.12),
                in: Capsule()
            )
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
                    ForEach(MacExportFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
                .disabled(store.isBusyProcessingAudio)

                Spacer()
            }

            if project.hasBgm {
                Toggle("包含伴奏", isOn: includeBgmBinding)
                    .toggleStyle(.checkbox)
                    .disabled(store.isBusyProcessingAudio)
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
                .disabled(store.isBusyProcessingAudio)
                .accessibilityIdentifier("btn-export")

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

    // MARK: - Helpers & Bindings

    private func syncProjectViewState(for project: SingeeCore.ProjectSummary?) {
        isSeeking = false
        seekDraftTime = 0
        showDeleteConfirmation = false
        if let project {
            wideAlignmentRange = abs(project.alignmentOffsetMs) > 1_000
        } else {
            wideAlignmentRange = false
        }
    }

    private func nudgeAlignment(by deltaMs: Double) {
        setAlignmentImmediate(store.mixAlignmentOffsetMs + deltaMs)
    }

    private func setAlignmentImmediate(_ offsetMs: Double) {
        let clamped = min(
            max(offsetMs.rounded(), SingeeSessionStore.minAlignmentOffsetMs),
            SingeeSessionStore.maxAlignmentOffsetMs
        )
        if abs(clamped) > 1_000 {
            wideAlignmentRange = true
        }
        store.updateMixAlignmentOffsetMs(clamped, immediate: true)
    }

    private var vocalDbBinding: Binding<Double> {
        Binding(
            get: { min(max(store.mixVocalGainDb, -60.0), 18.0) },
            set: { store.updateMixVocalGainDb($0) }
        )
    }

    private var bgmDbBinding: Binding<Double> {
        Binding(
            get: { min(max(store.mixBgmGainDb, -60.0), 18.0) },
            set: { store.updateMixBgmGainDb($0) }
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

    private var origVocalMixBinding: Binding<Double> {
        Binding(
            get: { min(max(store.mixOriginalVocalMix, 0.0), 1.0) },
            set: { store.updateMixOriginalVocalMix($0) }
        )
    }

    private var useCleanVocalBinding: Binding<Bool> {
        Binding(
            get: { store.mixUseCleanVocal },
            set: { store.updateMixUseCleanVocal($0) }
        )
    }

    private var echoUseAIBinding: Binding<Bool> {
        Binding(
            get: { store.echoUseAIResidualCleanup },
            set: { store.echoUseAIResidualCleanup = $0 }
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
