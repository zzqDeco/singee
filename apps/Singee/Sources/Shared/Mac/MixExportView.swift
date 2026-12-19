// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Track-centric non-destructive mix preview, concurrent AI processing, and export view
/// for saved `.singee` projects.
struct MixExportView: View {
    let store: SingeeSessionStore

    @State private var hoveredProjectID: String?
    @State private var isScrubbing = false
    @State private var scrubDraftTime: Double = 0
    @State private var showVocalDetails = false
    @State private var showBgmDetails = false
    @State private var showPolishDetails = false
    @State private var wideAlignmentRange = false
    @State private var pendingDeleteProject: SingeeCore.ProjectSummary?
    @State private var pendingRenameProject: SingeeCore.ProjectSummary?
    @State private var renameDraft = ""

    var body: some View {
        HStack(spacing: 0) {
            projectListColumn
                .frame(width: 240)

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
        .alert(
            "将作品移至废纸篓？",
            isPresented: Binding(
                get: { pendingDeleteProject != nil },
                set: { if !$0 { pendingDeleteProject = nil } }
            ),
            presenting: pendingDeleteProject
        ) { project in
            Button("移至废纸篓", role: .destructive) {
                store.deleteProject(id: project.projectId)
                pendingDeleteProject = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteProject = nil
            }
        } message: { project in
            Text("「\(SingeeSessionStore.projectTitle(project))」的原始干声与伴奏将被移至废纸篓，可随时从废纸篓恢复。")
        }
        .alert(
            "重命名作品",
            isPresented: Binding(
                get: { pendingRenameProject != nil },
                set: { if !$0 { pendingRenameProject = nil } }
            ),
            presenting: pendingRenameProject
        ) { project in
            TextField("输入新名称", text: $renameDraft)
            Button("保存") {
                if store.renameProject(id: project.projectId, newName: renameDraft) {
                    pendingRenameProject = nil
                }
            }
            Button("取消", role: .cancel) {
                pendingRenameProject = nil
            }
        } message: { _ in
            Text("仅修改显示名称，不会改动原始录音文件。")
        }
        .sheet(
            isPresented: Binding(
                get: { store.showNoteTuningSheet },
                set: { store.showNoteTuningSheet = $0 }
            )
        ) {
            NoteTuningSheet(store: store)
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
                            projectRowContainer(project)
                        }
                    }
                    .padding(8)
                }
                .accessibilityIdentifier("project-list")
            }
        }
    }

    private func projectRowContainer(_ project: SingeeCore.ProjectSummary) -> some View {
        let isSelected = store.selectedProjectID == project.projectId
        let isHovered = hoveredProjectID == project.projectId
        let title = SingeeSessionStore.projectTitle(project)

        return HStack(alignment: .center, spacing: 4) {
            Button {
                store.selectProject(id: project.projectId, reloadPlayer: true)
            } label: {
                projectRowContent(project, title: title, isSelected: isSelected)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("project-row-\(project.projectId)")
            .accessibilityLabel(title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Menu {
                projectRowMenuItems(project)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isHovered || isSelected ? 1 : 0)
            .allowsHitTesting(isHovered || isSelected)
            .accessibilityLabel("更多操作")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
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
        .onHover { hovering in
            if hovering {
                hoveredProjectID = project.projectId
            } else if hoveredProjectID == project.projectId {
                hoveredProjectID = nil
            }
        }
        .contextMenu {
            projectRowMenuItems(project)
        }
    }

    @ViewBuilder
    private func projectRowMenuItems(_ project: SingeeCore.ProjectSummary) -> some View {
        Button("重命名…") {
            beginRename(project)
        }
        .disabled(store.exportingProjectID == project.projectId)

        Button("在访达中显示") {
            store.revealProjectInFinder(id: project.projectId)
        }

        Divider()

        Button("移至废纸篓", role: .destructive) {
            pendingDeleteProject = project
        }
        .disabled(store.isProcessing(projectID: project.projectId))
    }

    private func projectRowContent(
        _ project: SingeeCore.ProjectSummary,
        title: String,
        isSelected: Bool
    ) -> some View {
        let totalMs = max(project.vocalDurationMs, project.bgmDurationMs)
        let processing = store.isProcessing(projectID: project.projectId)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if processing {
                    ProgressView()
                        .controlSize(.mini)
                }
            }

            HStack(spacing: 4) {
                Text(Self.compactDate(project.createdAt))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("·")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text(SingeeSessionStore.formatDuration(ms: totalMs))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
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
                    projectHeader(project)
                    playbackCard
                    if project.hasBgm {
                        aiSummaryBar(project)
                    }
                    tracksCard(project)
                    exportBar(project)

                    Text("原始干声与伴奏始终完整保留，所有音量、对齐与智能处理均为非破坏性。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 4)
                } else {
                    ContentUnavailableView(
                        "选择一个作品",
                        systemImage: "music.note",
                        description: Text("从左侧列表选择已录制的作品，即可试听、分轨调整并导出。")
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
            .help("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            (isError ? Color.red : Color.accentColor).opacity(0.10),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    // MARK: - 1. Compact Header

    private func projectHeader(_ project: SingeeCore.ProjectSummary) -> some View {
        let title = SingeeSessionStore.projectTitle(project)
        let totalMs = max(project.vocalDurationMs, project.bgmDurationMs)
        let isProcessing = store.isProcessing(projectID: project.projectId)

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("label-project-title")
                        .onTapGesture(count: 2) {
                            beginRename(project)
                        }
                        .help("双击重命名")

                    Button {
                        beginRename(project)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .disabled(store.exportingProjectID == project.projectId)
                    .accessibilityIdentifier("btn-rename-project")
                    .accessibilityLabel("重命名作品")
                    .help("重命名作品")
                }

                Text(
                    "\(Self.compactDate(project.createdAt)) · \(SingeeSessionStore.formatDuration(ms: totalMs)) · \(project.hasBgm ? "双轨" : "仅人声") · \(project.sampleRateHz / 1_000) kHz"
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(minWidth: 0, alignment: .leading)

            Spacer(minLength: 8)

            saveMixButton

            Button {
                store.revealProjectInFinder(id: project.projectId)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("在访达中显示")
            .help("在访达中显示")

            Button(role: .destructive) {
                pendingDeleteProject = project
            } label: {
                Label("删除", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isProcessing)
            .accessibilityIdentifier("btn-delete-project")
            .help(isProcessing ? "该作品正在处理中，请先取消后再删除" : "将此作品移至废纸篓")
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private var saveMixButton: some View {
        if store.hasUnsavedMixChanges {
            Button("保存") {
                store.saveSelectedProjectMix()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .accessibilityIdentifier("btn-save-mix")
            .help("保存当前音量与对齐参数")
        } else {
            Button("保存") {
                store.saveSelectedProjectMix()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(true)
            .accessibilityIdentifier("btn-save-mix")
            .help("当前混音参数已保存")
        }
    }

    // MARK: - 2. Transport & Scrubber Card

    private var playbackCard: some View {
        let total = max(store.playbackDuration.isFinite ? store.playbackDuration : 0, 0)
        let displayedTime = min(max(isScrubbing ? scrubDraftTime : store.playbackTime, 0), max(total, 0))

        return HStack(spacing: 8) {
            Button {
                store.togglePlayback()
            } label: {
                Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .accessibilityIdentifier("btn-play-toggle")
            .accessibilityLabel(store.isPlaying ? "暂停" : "播放")
            .help(store.isPlaying ? "暂停" : "播放")

            Button {
                isScrubbing = false
                scrubDraftTime = 0
                store.stopPlayback()
            } label: {
                Image(systemName: "stop.fill")
                    .frame(width: 12, height: 12)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(!store.isPlaying && displayedTime <= 0.01)
            .accessibilityIdentifier("btn-stop-playback")
            .accessibilityLabel("停止")
            .help("停止并回到开头")

            Button {
                let target = max(0, store.playbackTime - 5)
                isScrubbing = false
                scrubDraftTime = target
                store.seekPlayback(to: target)
            } label: {
                Image(systemName: "gobackward.5")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(total <= 0.01)
            .accessibilityLabel("快退 5 秒")
            .help("快退 5 秒")

            Button {
                let target = min(total, store.playbackTime + 5)
                isScrubbing = false
                scrubDraftTime = target
                store.seekPlayback(to: target)
            } label: {
                Image(systemName: "goforward.5")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(total <= 0.01)
            .accessibilityLabel("快进 5 秒")
            .help("快进 5 秒")

            PlaybackScrubberBar(
                currentTime: store.playbackTime,
                duration: total,
                isEnabled: total > 0.01,
                onScrub: { target in
                    isScrubbing = true
                    scrubDraftTime = target
                },
                onCommit: { target in
                    isScrubbing = false
                    scrubDraftTime = target
                    store.seekPlayback(to: target)
                }
            )
            .padding(.horizontal, 4)

            Text(
                "\(SingeeSessionStore.formatDuration(seconds: displayedTime)) / \(SingeeSessionStore.formatDuration(seconds: total))"
            )
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: 80, alignment: .trailing)
            .accessibilityIdentifier("label-playback-time")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .mixCardSurface()
    }

    // MARK: - 3. One-Click AI Bar

    private func aiSummaryBar(_ project: SingeeCore.ProjectSummary) -> some View {
        let isSep = store.isSeparating(projectID: project.projectId)
        let isEcho = store.isCancellingEcho(projectID: project.projectId)

        return Group {
            let isPolishing = store.isPolishing(projectID: project.projectId)
            if isSep || isEcho || isPolishing {
                let (statusText, combinedProgress): (String, Double?) = {
                    if isSep && isEcho {
                        let sepPct = Int((store.stemProgress * 100).rounded())
                        let echoPct = Int((store.echoProgress * 100).rounded())
                        return ("去原唱 \(sepPct)% · 提取人声 \(echoPct)%", (store.stemProgress + store.echoProgress) / 2.0)
                    } else if isSep {
                        return (store.stemStatusText.isEmpty ? "正在去除原唱…" : store.stemStatusText, store.stemProgress)
                    } else if isEcho {
                        return (store.echoStatusText.isEmpty ? "正在提取干净人声…" : store.echoStatusText, store.echoProgress)
                    } else {
                        return ("正在自动修音与人声润色…", nil)
                    }
                }()

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Color.accentColor)
                        Text(statusText)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button("取消") {
                            store.cancelAllAIForSelectedProject()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("btn-ai-cancel-all")
                    }
                    if let combinedProgress {
                        ProgressView(value: min(max(combinedProgress, 0), 1), total: 1.0)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            } else {
                let hasInst = project.hasBgmInstrumental
                let hasClean = project.hasCleanVocal
                let bothDone = (hasInst || !store.supportsCoreAI) && hasClean
                let otherAIBusy = store.isSeparatingStem || store.isCancellingEcho
                let caption: String = if bothDone {
                    store.supportsCoreAI
                        ? "已完成去原唱与人声提取（可在下方轨道中单独调节）"
                        : "已完成人声提取（可在下方轨道中单独调节）"
                } else if hasInst {
                    "已完成去原唱，还可提取外放人声"
                } else if hasClean {
                    store.supportsCoreAI ? "已完成人声提取，还可去除原唱" : "已完成人声提取"
                } else {
                    store.supportsCoreAI ? "一键去原唱、提取人声，并自动修音润色与配平" : "一键提取干净人声，并自动修音润色与配平"
                }

                HStack(spacing: 10) {
                    Image(systemName: bothDone ? "checkmark.circle.fill" : "sparkles")
                        .foregroundStyle(bothDone ? Color.green : Color.accentColor)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("智能处理")
                            .font(.subheadline.weight(.semibold))
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(minWidth: 0, alignment: .leading)

                    Spacer(minLength: 8)

                    if store.supportsCoreAI {
                        Button("模型包") {
                            store.openModelPackSheet()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("btn-model-pack")
                    }

                    processAllButton(
                        bothDone: bothDone,
                        disabled: store.exportingProjectID == project.projectId || otherAIBusy,
                        otherAIBusy: otherAIBusy
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .mixCardSurface()
    }

    @ViewBuilder
    private func processAllButton(bothDone: Bool, disabled: Bool, otherAIBusy: Bool) -> some View {
        let label = bothDone ? "重新全部处理" : "一键全部处理"
        let tip = otherAIBusy ? "其他作品正在处理中，请稍候" : "同时去除伴奏原唱并提取干净人声"
        if bothDone {
            Button(label) {
                store.requestProcessAllAIForSelectedProject()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(disabled)
            .accessibilityIdentifier("btn-ai-process-all")
            .help(tip)
        } else {
            Button(label) {
                store.requestProcessAllAIForSelectedProject()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(disabled)
            .accessibilityIdentifier("btn-ai-process-all")
            .help(tip)
        }
    }

    // MARK: - 4. Unified Tracks Card

    private func tracksCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("轨道")
                    .font(.headline)
                Spacer()
                if store.soloTrack != .none {
                    HStack(spacing: 5) {
                        Text("独奏中（仅影响试听）")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                        Button {
                            store.toggleSolo(.none)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("取消独奏")
                        .help("取消独奏")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                }
            }

            vocalTrackRow(project)

            if project.hasBgm {
                Divider()
                    .opacity(0.6)
                bgmTrackRow(project)
            }
        }
        .padding(14)
        .mixCardSurface()
    }

    private func vocalTrackRow(_ project: SingeeCore.ProjectSummary) -> some View {
        let isEcho = store.isCancellingEcho(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId
        let isSolo = store.soloTrack == .vocal
        let isMuted = store.mixVocalMuted
        let isAudible = (store.soloTrack == .none) ? !isMuted : isSolo
        let isExpanded = showVocalDetails || isEcho
        let vocalMs = Int64(clamping: project.vocalDurationMs)
        let bgmMs = Int64(clamping: project.bgmDurationMs)
        let durationDeltaMs = project.hasBgm ? abs(vocalMs - bgmMs) : 0

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("我的人声", systemImage: "mic.fill")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .frame(width: 78, alignment: .leading)

                if project.hasCleanVocal {
                    Picker("人声来源", selection: useCleanVocalBinding) {
                        Text("原始").tag(false)
                        Text("提取").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 104)
                    .disabled(isEcho || isExportingThis)
                    .accessibilityIdentifier("picker-vocal-source")
                } else if project.hasBgmInstrumental {
                    Color.clear
                        .frame(width: 104, height: 1)
                }

                muteButton(
                    isMuted: isMuted,
                    identifier: "btn-mute-vocal",
                    label: isMuted ? "取消静音人声" : "静音人声"
                ) {
                    store.toggleVocalMute()
                }

                if project.hasBgm {
                    soloButton(
                        isSolo: isSolo,
                        identifier: "btn-solo-vocal",
                        label: isSolo ? "取消独奏人声" : "独奏人声"
                    ) {
                        store.toggleSolo(.vocal)
                    }
                }

                Slider(value: vocalDbBinding, in: -60.0...18.0)
                    .controlSize(.small)
                    .frame(minWidth: 80)
                    .opacity(isAudible ? 1.0 : 0.4)
                    .accessibilityLabel("人声音量")

                Text(SingeeSessionStore.formatSignedDb(store.mixVocalGainDb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isAudible ? .primary : .secondary)
                    .frame(width: 52, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        store.updateMixVocalGainDb(0)
                    }
                    .help("双击归零")

                if project.hasBgm {
                    expandDrawerButton(
                        isExpanded: isExpanded,
                        identifier: "btn-expand-vocal",
                        label: isExpanded ? "收起人声详情" : "展开人声详情"
                    ) {
                        showVocalDetails.toggle()
                    }
                }
            }

            vocalPolishStrip(project, isDisabled: isEcho || isExportingThis)

            if durationDeltaMs > 1_500 {
                let estimatedOffset = Double(bgmMs - vocalMs) - 180.0
                inlineNoticeRow(
                    icon: "exclamationmark.triangle.fill",
                    tint: .orange,
                    text: String(format: "人声与伴奏时长差 %.1f 秒", Double(durationDeltaMs) / 1_000.0),
                    buttonTitle: "一键估算对齐"
                ) {
                    setAlignmentImmediate(estimatedOffset)
                }
            } else if let echo = store.selectedProjectEchoResult,
                      echo.detectedBleed,
                      abs(store.mixAlignmentOffsetMs - (-echo.estimatedDelayMs)) > 5
            {
                inlineNoticeRow(
                    icon: "checkmark.circle.fill",
                    tint: .accentColor,
                    text: String(
                        format: "实测外放延迟 %+.0f ms（串音 -%.1f dB）",
                        echo.estimatedDelayMs,
                        echo.erleDb
                    ),
                    buttonTitle: "应用对齐"
                ) {
                    if abs(-echo.estimatedDelayMs) > 1_000 {
                        wideAlignmentRange = true
                    }
                    store.applyEstimatedEchoDelayAsAlignment()
                }
            }

            if project.hasBgm && isExpanded {
                vocalDetailsDrawer(project, isEcho: isEcho)
            }
        }
    }

    private func vocalPolishStrip(_ project: SingeeCore.ProjectSummary, isDisabled: Bool) -> some View {
        let cfg = store.polishConfig
        let isPolishing = store.isPolishing(projectID: project.projectId)
        let isComparing = store.isComparingDryVocal
        let keyLabel = SingeeSessionStore.formatKeyLabel(
            root: cfg.keyRoot ?? store.selectedProjectPolishResult?.detectedKeyRootPitchClass,
            scale: cfg.keyManual ? cfg.scale : (store.selectedProjectPolishResult?.detectedScale ?? cfg.scale)
        )
        let presets: [(String, String, SingeeCore.VocalPolishPreset?)] = [
            ("原声", "btn-preset-off", nil),
            ("自然微修", "btn-preset-natural", .natural),
            ("流行 KTV", "btn-preset-pop-ktv", .popKtv),
            ("录音棚", "btn-preset-studio", .studio),
            ("温暖民谣", "btn-preset-warm-folk", .warmFolk),
            ("轻电音", "btn-preset-light-electro", .lightElectro),
        ]

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("修音美声")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                ForEach(presets, id: \.1) { title, id, preset in
                    let active: Bool = if let preset {
                        cfg.enabled && cfg.preset == preset
                    } else {
                        !cfg.enabled
                    }
                    Button {
                        if let preset {
                            store.applyPolishPreset(preset)
                        } else {
                            store.setPolishDisabled()
                        }
                    } label: {
                        Text(title)
                            .font(.caption2.weight(active ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .tint(active ? .accentColor : .secondary)
                    .controlSize(.mini)
                    .disabled(isDisabled)
                    .accessibilityIdentifier(id)
                }

                if cfg.enabled && cfg.preset == .custom {
                    compactBadge("自定义", tint: .accentColor)
                }

                if isPolishing {
                    ProgressView()
                        .controlSize(.mini)
                        .padding(.leading, 2)
                }

                Spacer(minLength: 4)
            }

            HStack(spacing: 6) {
                Menu {
                    Button("自动识别") {
                        store.updatePolishKey(root: nil, scale: .major, manual: false)
                    }
                    Button("半音阶（自由转调）") {
                        store.updatePolishKey(root: 0, scale: .chromatic, manual: true)
                    }
                    Divider()
                    Menu("大调") {
                        ForEach(0..<12, id: \.self) { pc in
                            Button("\(SingeeSessionStore.pitchClassNames[pc]) 大调") {
                                store.updatePolishKey(root: UInt8(pc), scale: .major, manual: true)
                            }
                        }
                    }
                    Menu("小调") {
                        ForEach(0..<12, id: \.self) { pc in
                            Button("\(SingeeSessionStore.pitchClassNames[pc]) 小调") {
                                store.updatePolishKey(root: UInt8(pc), scale: .minor, manual: true)
                            }
                        }
                    }
                } label: {
                    Text(cfg.keyManual ? keyLabel : "自动 · \(keyLabel)")
                        .font(.caption2.weight(.medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(isDisabled)
                .accessibilityIdentifier("menu-polish-key")
                .help("调性仅用于微调音准，不会强行拉回原唱旋律")

                Toggle(
                    isOn: Binding(
                        get: { isComparing },
                        set: { store.setComparingDryVocal($0) }
                    )
                ) {
                    Text("对比未修")
                        .font(.caption2)
                }
                .toggleStyle(.button)
                .controlSize(.mini)
                .disabled(isDisabled || !cfg.enabled || !project.hasPolishedVocal)
                .accessibilityIdentifier("btn-ab-dry-compare")
                .help("即时切换试听未修音人声，零延迟不中断播放")

                Button("配平音量") {
                    store.autoBalanceSelectedProjectLoudness()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(isDisabled || isPolishing)
                .accessibilityIdentifier("btn-auto-balance")
                .help("按伴奏响度自动将人声配平到 +2.5 dB 领先位置")

                Spacer(minLength: 4)

                if let res = store.selectedProjectPolishResult, cfg.enabled {
                    compactBadge(
                        String(format: "音准 %.0f¢ → %.0f¢", res.medianAbsCentsBefore, res.medianAbsCentsAfter),
                        tint: .green
                    )
                }

                Button {
                    showPolishDetails.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Text("调音参数")
                            .font(.caption2.weight(.medium))
                        Image(systemName: showPolishDetails ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("btn-expand-polish")
            }

            if showPolishDetails {
                VStack(alignment: .leading, spacing: 6) {
                    polishSliderRow(
                        title: "修音力度",
                        value: Double(cfg.pitchAmount),
                        identifier: "slider-polish-amount",
                        disabled: isDisabled || !cfg.enabled
                    ) { store.updatePolishSliders(pitchAmount: Float($0)) }

                    polishSliderRow(
                        title: "修音速度",
                        value: Double(cfg.pitchSpeed),
                        identifier: "slider-polish-speed",
                        disabled: isDisabled || !cfg.enabled
                    ) { store.updatePolishSliders(pitchSpeed: Float($0)) }

                    polishSliderRow(
                        title: "人声清晰度",
                        value: Double(cfg.clarity),
                        identifier: "slider-polish-clarity",
                        disabled: isDisabled || !cfg.enabled
                    ) { store.updatePolishSliders(clarity: Float($0)) }

                    polishSliderRow(
                        title: "混响空间",
                        value: Double(cfg.reverb),
                        identifier: "slider-polish-reverb",
                        disabled: isDisabled || !cfg.enabled
                    ) { store.updatePolishSliders(reverb: Float($0)) }

                    HStack(spacing: 8) {
                        Text(cfg.pitchSpeed < 0.85 ? "已开启自由发挥保护（半音即兴 + 滑音退让 + 自然颤音）" : "当前为强吸附模式（轻电音）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("手动微调音符…") {
                            store.openNoteTuningSheet()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(isDisabled)
                        .accessibilityIdentifier("btn-open-note-editor")
                    }
                    .padding(.top, 2)
                }
                .padding(8)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.leading, 4)
        .padding(.top, 2)
    }

    private func polishSliderRow(
        title: String,
        value: Double,
        identifier: String,
        disabled: Bool,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
            Slider(
                value: Binding(
                    get: { min(max(value, 0), 1) },
                    set: { onChange($0) }
                ),
                in: 0...1
            )
            .controlSize(.mini)
            .disabled(disabled)
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(title)
            Text("\(Int((value * 100).rounded()))%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .trailing)
        }
    }

    private func vocalDetailsDrawer(_ project: SingeeCore.ProjectSummary, isEcho: Bool) -> some View {
        let alignmentRange: ClosedRange<Double> = wideAlignmentRange
            ? SingeeSessionStore.minAlignmentOffsetMs...SingeeSessionStore.maxAlignmentOffsetMs
            : -1_000.0...1_000.0
        let clampedAlignmentBinding = Binding<Double>(
            get: { min(max(store.mixAlignmentOffsetMs, alignmentRange.lowerBound), alignmentRange.upperBound) },
            set: { store.updateMixAlignmentOffsetMs($0) }
        )
        let isProcessingThis = store.isProcessing(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("人声对齐")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)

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
                    .frame(minWidth: 58, alignment: .center)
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
                .font(.caption2)
                .padding(.leading, 4)
                .disabled(abs(store.mixAlignmentOffsetMs - project.alignmentOffsetMs) < 0.05)
            }

            HStack(spacing: 8) {
                Slider(
                    value: clampedAlignmentBinding,
                    in: alignmentRange,
                    onEditingChanged: { editing in
                        if !editing {
                            store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs, immediate: true)
                        }
                    }
                )
                .controlSize(.small)
                .accessibilityIdentifier("slider-alignment")
                .accessibilityLabel("人声对齐偏移")

                Toggle("大范围 ±10s", isOn: $wideAlignmentRange)
                    .toggleStyle(.button)
                    .controlSize(.mini)
            }

            Divider()
                .opacity(0.6)

            if isEcho {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(store.echoStatusText.isEmpty ? "正在提取干净人声…" : store.echoStatusText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("取消") {
                            store.cancelEchoCancellation()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    ProgressView(value: store.echoProgress, total: 1.0)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("外放人声提取")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        if store.activeAcousticProfile != nil {
                            compactBadge("已启用本机声学模型", tint: .green)
                        } else {
                            compactBadge("自动前奏自学习", tint: .secondary)
                        }
                        Spacer(minLength: 4)
                        Button("本机采样训练…") {
                            store.showSpeakerCalibrationSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isRecording || store.isBusyProcessingAudio)
                        .accessibilityIdentifier("btn-open-speaker-calibration")
                        .help("播放 18 秒测试信号并在本地训练当前扬声器→麦克风去背景模型")

                        Button(project.hasCleanVocal ? "重新提取人声" : "仅提取干净人声") {
                            store.extractCleanVocalForSelectedProject()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isCancellingEcho || isExportingThis)
                        .accessibilityIdentifier("btn-extract-vocal")
                        .help(store.isCancellingEcho ? "其他作品正在提取人声，请稍候" : "利用伴奏参考消除外放串音")

                        if project.hasCleanVocal {
                            Button("清除") {
                                store.clearSelectedProjectCleanVocalCache()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .disabled(isProcessingThis)
                        }
                    }

                    if store.supportsCoreAI && (store.stemPackState.isReady || store.denoisePackState.isReady) {
                        let toggleLabel: String = if store.stemPackState.isReady && store.denoisePackState.isReady {
                            "启用三级 AI 净声（MDX 去乐器 + DFNet3 48 kHz 净噪，推荐）"
                        } else if store.denoisePackState.isReady {
                            "同时用 DeepFilterNet3 进行 48 kHz 人声净噪（推荐）"
                        } else {
                            "同时用 AI 深度清理残留伴奏（推荐）"
                        }
                        Toggle(toggleLabel, isOn: echoUseAIBinding)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            .disabled(store.isCancellingEcho || isExportingThis)
                    }

                    if let echo = store.selectedProjectEchoResult {
                        if echo.detectedBleed {
                            let aiTag: String = if store.selectedProjectEchoUsedAI && store.selectedProjectEchoUsedDFNet3 {
                                " · 三级 AI 净声"
                            } else if store.selectedProjectEchoUsedDFNet3 {
                                " · 含 DFNet3 48 kHz 净噪"
                            } else if store.selectedProjectEchoUsedAI {
                                " · 含 AI 清理"
                            } else {
                                ""
                            }
                            Text(
                                String(
                                    format: "串音降低约 %.1f dB · 实测外放延迟 %+.1f ms%@",
                                    echo.erleDb,
                                    echo.estimatedDelayMs,
                                    aiTag
                                )
                            )
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        } else if store.selectedProjectEchoUsedDFNet3 {
                            Text("未检测到外放串音 · 已完成 DeepFilterNet3 48 kHz 人声净噪")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("未检测到明显外放串音")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func bgmTrackRow(_ project: SingeeCore.ProjectSummary) -> some View {
        let isSep = store.isSeparating(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId
        let isSolo = store.soloTrack == .bgm
        let isMuted = store.mixBgmMuted
        let isAudible = (store.soloTrack == .none) ? !isMuted : isSolo
        let isExpanded = showBgmDetails || isSep

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("伴奏", systemImage: "music.note")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .frame(width: 78, alignment: .leading)

                if project.hasBgmInstrumental {
                    Picker("伴奏版本", selection: bgmInstrumentalModeBinding) {
                        Text("纯伴奏").tag(true)
                        Text("原曲").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 104)
                    .disabled(isSep || isExportingThis)
                } else if project.hasCleanVocal {
                    Color.clear
                        .frame(width: 104, height: 1)
                }

                muteButton(
                    isMuted: isMuted,
                    identifier: "btn-mute-bgm",
                    label: isMuted ? "取消静音伴奏" : "静音伴奏"
                ) {
                    store.toggleBgmMute()
                }

                soloButton(
                    isSolo: isSolo,
                    identifier: "btn-solo-bgm",
                    label: isSolo ? "取消独奏伴奏" : "独奏伴奏"
                ) {
                    store.toggleSolo(.bgm)
                }

                Slider(value: bgmDbBinding, in: -60.0...18.0)
                    .controlSize(.small)
                    .frame(minWidth: 80)
                    .opacity(isAudible ? 1.0 : 0.4)
                    .accessibilityLabel("伴奏音量")

                Text(SingeeSessionStore.formatSignedDb(store.mixBgmGainDb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isAudible ? .primary : .secondary)
                    .frame(width: 52, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        store.updateMixBgmGainDb(0)
                    }
                    .help("双击归零")

                expandDrawerButton(
                    isExpanded: isExpanded,
                    identifier: "btn-expand-bgm",
                    label: isExpanded ? "收起伴奏详情" : "展开伴奏详情"
                ) {
                    showBgmDetails.toggle()
                }
            }

            if isExpanded {
                bgmDetailsDrawer(project, isSep: isSep)
            }
        }
    }

    private func bgmDetailsDrawer(_ project: SingeeCore.ProjectSummary, isSep: Bool) -> some View {
        let isProcessingThis = store.isProcessing(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId

        return Group {
            if isSep {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(store.stemStatusText.isEmpty ? "正在离线分离伴奏…" : store.stemStatusText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("取消") {
                            store.cancelStemSeparation()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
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
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("原唱音量")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(mixLabel)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        if store.supportsCoreAI {
                            Button("重新去原唱") {
                                store.requestSeparateSelectedProjectBgm()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isSeparatingStem || isExportingThis)
                            .accessibilityIdentifier("btn-separate-bgm")
                        }
                        Button("清除") {
                            store.clearSelectedProjectStemCache()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .disabled(isProcessingThis)
                    }
                    Slider(value: origVocalMixBinding, in: 0.0...1.0)
                        .controlSize(.small)
                        .accessibilityIdentifier("slider-orig-vocal-mix")
                        .accessibilityLabel("原唱音量")
                }
            } else if store.supportsCoreAI {
                HStack(spacing: 8) {
                    Text("离线 AI 去原唱")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if case .installedPendingLicense = store.stemPackState {
                        compactBadge("待确认许可", tint: .orange)
                    } else if case .notInstalled = store.stemPackState {
                        compactBadge("需安装模型", tint: .secondary)
                    } else if case .failed = store.stemPackState {
                        compactBadge("模型异常", tint: .red)
                    }
                    Spacer(minLength: 4)
                    Button("仅去除原唱") {
                        store.requestSeparateSelectedProjectBgm()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isSeparatingStem || isExportingThis)
                    .accessibilityIdentifier("btn-separate-bgm")
                    .help(store.isSeparatingStem ? "其他作品正在去原唱，请稍候" : "离线提取纯伴奏，原始伴奏始终保留")
                }
            } else {
                Text("当前设备不支持离线 AI 去原唱。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func muteButton(
        isMuted: Bool,
        identifier: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2")
                .font(.caption.weight(.medium))
                .foregroundStyle(isMuted ? Color.red : Color.secondary)
                .frame(width: 24, height: 20)
                .background(
                    (isMuted ? Color.red.opacity(0.14) : Color.primary.opacity(0.06)),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isMuted ? .isSelected : [])
        .help(label)
    }

    private func soloButton(
        isSolo: Bool,
        identifier: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text("独奏")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isSolo ? Color.orange : Color.secondary)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(
                    (isSolo ? Color.orange.opacity(0.18) : Color.primary.opacity(0.06)),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSolo ? .isSelected : [])
        .help(label)
    }

    private func expandDrawerButton(
        isExpanded: Bool,
        identifier: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text("更多")
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
    }

    private func inlineNoticeRow(
        icon: String,
        tint: Color,
        text: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.caption)
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Button(buttonTitle, action: action)
                .buttonStyle(.bordered)
                .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: - 5. Slim Bottom Export Bar

    private func exportBar(_ project: SingeeCore.ProjectSummary) -> some View {
        let isProcessingThis = store.isProcessing(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId

        return HStack(spacing: 10) {
            Text("导出格式")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Picker("导出格式", selection: exportFormatBinding) {
                ForEach(MacExportFormat.allCases, id: \.self) { format in
                    Text(format.shortLabel).tag(format)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 160)
            .disabled(isProcessingThis || store.isExporting)

            Spacer(minLength: 8)

            if let notice = store.lastExportNotice {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                    Text(notice)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if store.lastExportedURL != nil {
                        Button("在访达中显示") {
                            store.revealLastExportInFinder()
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    }
                }
                .frame(minWidth: 0)
            }

            Button {
                Task { await store.exportSelectedProject(format: store.selectedExportFormat) }
            } label: {
                HStack(spacing: 5) {
                    if isExportingThis {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Text(isExportingThis ? "导出中…" : "导出作品")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(isProcessingThis || store.isExporting)
            .accessibilityIdentifier("btn-export")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .mixCardSurface()
    }

    // MARK: - Helpers & Bindings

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

    private func beginRename(_ project: SingeeCore.ProjectSummary) {
        guard store.exportingProjectID != project.projectId else { return }
        renameDraft = SingeeSessionStore.projectTitle(project)
        pendingRenameProject = project
    }

    private func syncProjectViewState(for project: SingeeCore.ProjectSummary?) {
        isScrubbing = false
        scrubDraftTime = 0
        showVocalDetails = false
        showBgmDetails = false
        showPolishDetails = false
        pendingDeleteProject = nil
        pendingRenameProject = nil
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

    private static func compactDate(_ isoString: String) -> String {
        let full = SingeeSessionStore.formatCreatedAt(isoString)
        // `formatCreatedAt` returns `MM-dd HH:mm:ss`; trim trailing seconds for cleaner metadata lines.
        if full.count == 14 {
            return String(full.prefix(11))
        }
        return full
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

    private var bgmInstrumentalModeBinding: Binding<Bool> {
        Binding(
            get: { store.mixOriginalVocalMix <= 0.05 },
            set: { useInstrumental in
                store.updateMixOriginalVocalMix(useInstrumental ? 0.0 : 1.0)
            }
        )
    }

    private var exportFormatBinding: Binding<MacExportFormat> {
        Binding(
            get: { store.selectedExportFormat },
            set: { store.selectedExportFormat = $0 }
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
