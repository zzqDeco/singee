// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Track-centric non-destructive mix preview, multi-track waveform timeline,
/// concurrent AI pipeline, vocal auto-tune & polish studio, and export workspace.
struct MixExportView: View {
    let store: SingeeSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var searchQuery = ""
    @State private var hoveredProjectID: String?
    @State private var hoveredPresetID: String?
    @State private var isScrubbing = false
    @State private var scrubDraftTime: Double = 0
    @State private var showVocalDetails = false
    @State private var showBgmDetails = false
    @State private var showPolishDetails = false
    @State private var wideAlignmentRange = false
    @State private var pendingDeleteProject: SingeeCore.ProjectSummary?
    @State private var pendingRenameProject: SingeeCore.ProjectSummary?
    @State private var renameDraft = ""

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var filteredProjects: [SingeeCore.ProjectSummary] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return store.projects }
        return store.projects.filter { project in
            let raw = SingeeSessionStore.projectTitle(project)
            let friendly = SingeeProjectTitleFormatter.displayTitle(raw)
            return raw.localizedCaseInsensitiveContains(trimmed)
                || friendly.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            projectListColumn
                .frame(width: 256)

            Divider()

            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(SingeePalette.canvasBackground(colorScheme))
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
            Text("「\(SingeeProjectTitleFormatter.displayTitle(SingeeSessionStore.projectTitle(project)))」的原始干声与伴奏将被移至废纸篓，可随时从废纸篓恢复。")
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
                .preferredColorScheme(appearanceMode.preferredColorScheme)
        }
    }

    // MARK: - Left Project Library

    private var projectListColumn: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text("已录制作品")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    if !store.projects.isEmpty {
                        Text("\(store.projects.count)")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }

                    Spacer()

                    Button {
                        store.reloadProjects()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .help("刷新作品列表")
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextField("搜索作品…", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(.caption)

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("清空搜索")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    SingeePalette.insetBackground(colorScheme),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 10)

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
            } else if filteredProjects.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("没有找到匹配的作品")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Button("清空搜索") {
                        searchQuery = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredProjects, id: \.projectId) { project in
                            projectRowContainer(project)
                        }
                    }
                    .padding(8)
                }
                .accessibilityIdentifier("project-list")
            }
        }
        .background(SingeePalette.stageBackground(colorScheme))
    }

    private func projectRowContainer(_ project: SingeeCore.ProjectSummary) -> some View {
        let isSelected = store.selectedProjectID == project.projectId
        let isHovered = hoveredProjectID == project.projectId
        let rawTitle = SingeeSessionStore.projectTitle(project)
        let displayTitle = SingeeProjectTitleFormatter.displayTitle(rawTitle)

        return HStack(alignment: .center, spacing: 6) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(isSelected ? SingeePalette.vocalAccent : Color.clear)
                .frame(width: 3, height: 34)
                .accessibilityHidden(true)

            Button {
                store.selectProject(id: project.projectId, reloadPlayer: true)
            } label: {
                projectRowContent(project, title: displayTitle, isSelected: isSelected)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("project-row-\(project.projectId)")
            .accessibilityLabel(displayTitle)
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
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isSelected
                        ? SingeePalette.vocalAccent.opacity(colorScheme == .dark ? 0.18 : 0.11)
                        : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? SingeePalette.vocalAccent.opacity(0.45) : Color.clear,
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
                    .foregroundStyle(isSelected ? SingeePalette.vocalAccent : Color.primary)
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

            if project.hasBgmInstrumental || project.hasCleanVocal || project.hasPolishedVocal {
                HStack(spacing: 4) {
                    if project.hasBgmInstrumental {
                        compactBadge("纯伴奏", tint: SingeePalette.okGreen)
                    }
                    if project.hasCleanVocal {
                        compactBadge("净声", tint: SingeePalette.bgmAccent)
                    }
                    if project.hasPolishedVocal {
                        compactBadge("已修音", tint: SingeePalette.vocalAccent)
                    }
                }
            }
        }
    }

    // MARK: - Right Studio Workspace

    private var detailColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let message = store.bannerMessage {
                    statusBanner(message: message, isError: store.bannerIsError)
                }

                if let project = store.selectedProject {
                    projectHeader(project)
                    playbackStageCard(project)
                    if project.hasBgm {
                        aiSummaryBar(project)
                    }
                    tracksCard(project)
                    vocalPolishCard(project)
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
        let tint = isError ? SingeePalette.dangerRed : SingeePalette.vocalAccent
        return HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
            Text(message)
                .font(.callout)
            Spacer(minLength: 8)
            Button {
                store.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            tint.opacity(0.10),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - 1. Studio Header

    private func projectHeader(_ project: SingeeCore.ProjectSummary) -> some View {
        let rawTitle = SingeeSessionStore.projectTitle(project)
        let displayTitle = SingeeProjectTitleFormatter.displayTitle(rawTitle)
        let totalMs = max(project.vocalDurationMs, project.bgmDurationMs)
        let isProcessing = store.isProcessing(projectID: project.projectId)
        let detectedKeyLabel: String? = {
            if let res = store.selectedProjectPolishResult {
                return SingeeSessionStore.formatKeyLabel(
                    root: res.detectedKeyRootPitchClass,
                    scale: res.detectedScale
                )
            }
            if let root = store.polishConfig.keyRoot {
                return SingeeSessionStore.formatKeyLabel(root: root, scale: store.polishConfig.scale)
            }
            return nil
        }()

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(displayTitle)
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

                HStack(spacing: 6) {
                    Text("\(Self.compactDate(project.createdAt)) · \(SingeeSessionStore.formatDuration(ms: totalMs))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    compactBadge("\(project.sampleRateHz / 1_000) kHz", tint: .secondary)
                    compactBadge(project.hasBgm ? "双轨" : "仅人声", tint: SingeePalette.bgmAccent)

                    if let detectedKeyLabel {
                        compactBadge(detectedKeyLabel, tint: SingeePalette.vocalAccent)
                    }
                }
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
            .tint(SingeePalette.vocalAccent)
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

    // MARK: - 2. Hero Multi-Track Waveform & Transport Stage Card

    private func playbackStageCard(_ project: SingeeCore.ProjectSummary) -> some View {
        let total = max(store.playbackDuration.isFinite ? store.playbackDuration : 0, 0)
        let displayedTime = min(max(isScrubbing ? scrubDraftTime : store.playbackTime, 0), max(total, 0))
        let vocalAudible = (store.soloTrack == .none) ? !store.mixVocalMuted : (store.soloTrack == .vocal)
        let bgmAudible = project.hasBgm
            && ((store.soloTrack == .none) ? !store.mixBgmMuted : (store.soloTrack == .bgm))

        return VStack(alignment: .leading, spacing: 10) {
            MultiTrackWaveformTimeline(
                vocalURL: store.activeVocalTrackURL(for: project),
                bgmURL: activeBgmTrackURL(for: project),
                currentTime: isScrubbing ? scrubDraftTime : store.playbackTime,
                duration: total,
                alignmentOffsetMs: store.mixAlignmentOffsetMs,
                vocalMuted: !vocalAudible,
                bgmMuted: !bgmAudible,
                isComparingDry: store.isComparingDryVocal,
                isEnabled: total > 0.01,
                compact: false,
                seekAccessibilityId: "slider-seek",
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

            HStack(spacing: 8) {
                Button {
                    store.togglePlayback()
                } label: {
                    Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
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

                Spacer(minLength: 8)

                if store.isComparingDryVocal {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(SingeePalette.warnAmber)
                            .frame(width: 6, height: 6)
                        Text("正在对比未修干声")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(SingeePalette.warnAmber)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(SingeePalette.warnAmber.opacity(0.14), in: Capsule())
                }

                Text(
                    "\(SingeeSessionStore.formatDuration(seconds: displayedTime)) / \(SingeeSessionStore.formatDuration(seconds: total))"
                )
                .font(.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 92, alignment: .trailing)
                .accessibilityIdentifier("label-playback-time")
            }
        }
        .studioCard(cornerRadius: 14, padding: 14)
    }

    // MARK: - 3. One-Click AI Pipeline Card

    private func aiSummaryBar(_ project: SingeeCore.ProjectSummary) -> some View {
        let isSep = store.isSeparating(projectID: project.projectId)
        let isEcho = store.isCancellingEcho(projectID: project.projectId)
        let isPolishing = store.isPolishing(projectID: project.projectId)

        return Group {
            if isSep || isEcho || isPolishing {
                let activeStageIndex: Int = if isSep {
                    0
                } else if isEcho {
                    1
                } else {
                    2
                }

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

                AIStageStepperBar(
                    activeStageIndex: activeStageIndex,
                    progress: combinedProgress,
                    statusText: statusText,
                    cancelAccessibilityId: "btn-ai-cancel-all",
                    onCancel: {
                        store.cancelAllAIForSelectedProject()
                    }
                )
            } else {
                let hasInst = project.hasBgmInstrumental
                let hasClean = project.hasCleanVocal
                let bothDone = (hasInst || !store.supportsCoreAI) && hasClean
                let otherAIBusy = store.isSeparatingStem || store.isCancellingEcho
                let caption: String = if bothDone {
                    store.supportsCoreAI
                        ? "已完成去原唱与人声提取（可在下方混音轨道单独微调）"
                        : "已完成人声提取（可在下方混音轨道单独微调）"
                } else if hasInst {
                    "已完成去原唱，还可继续提取干净人声"
                } else if hasClean {
                    store.supportsCoreAI ? "已完成人声提取，还可离线去除伴奏原唱" : "已完成人声提取"
                } else {
                    store.supportsCoreAI
                        ? "一键去原唱、提取人声，并自动修音润色与响度配平"
                        : "一键提取干净人声，并自动修音润色与响度配平"
                }

                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill((bothDone ? SingeePalette.okGreen : SingeePalette.vocalAccent).opacity(0.14))
                            .frame(width: 30, height: 30)
                        Image(systemName: bothDone ? "checkmark.circle.fill" : "sparkles")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(bothDone ? SingeePalette.okGreen : SingeePalette.vocalAccent)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("智能后期管线")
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
                        .buttonStyle(.bordered)
                        .controlSize(.small)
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
        .studioCard(cornerRadius: 14, padding: 12)
    }

    @ViewBuilder
    private func processAllButton(bothDone: Bool, disabled: Bool, otherAIBusy: Bool) -> some View {
        let label = bothDone ? "重新全部处理" : "一键全部处理"
        let tip = otherAIBusy ? "其他作品正在处理中，请稍候" : "同时去除伴奏原唱、提取干净人声并自动修音"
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
            .tint(SingeePalette.vocalAccent)
            .controlSize(.small)
            .disabled(disabled)
            .accessibilityIdentifier("btn-ai-process-all")
            .help(tip)
        }
    }

    // MARK: - 4. Dual Channel Mixer Card

    private func tracksCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Label("混音轨道", systemImage: "slider.horizontal.3")
                    .font(.headline)

                Spacer()

                if store.soloTrack != .none {
                    HStack(spacing: 5) {
                        Text("独奏中（仅影响试听）")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(SingeePalette.warnAmber)
                        Button {
                            store.toggleSolo(.none)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(SingeePalette.warnAmber)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("取消独奏")
                        .help("取消独奏")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(SingeePalette.warnAmber.opacity(0.15), in: Capsule())
                }
            }

            vocalTrackRow(project)

            if project.hasBgm {
                Divider()
                    .opacity(0.55)
                bgmTrackRow(project)
            }
        }
        .studioCard(cornerRadius: 14, padding: 14)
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
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(SingeePalette.vocalAccent)
                        .frame(width: 3.5, height: 18)
                        .accessibilityHidden(true)

                    Label("我的人声", systemImage: "mic.fill")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .frame(width: 82, alignment: .leading)

                if project.hasCleanVocal {
                    SlidingCapsuleSwitch(
                        options: [(title: "原始", value: false), (title: "净声", value: true)],
                        selection: useCleanVocalBinding,
                        accent: SingeePalette.vocalAccent,
                        isEnabled: !(isEcho || isExportingThis),
                        accessibilityId: "picker-vocal-source"
                    )
                    .frame(width: 112)
                } else if project.hasBgmInstrumental {
                    Color.clear
                        .frame(width: 112, height: 1)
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

                StudioFaderSlider(
                    value: vocalDbBinding,
                    range: -60.0...18.0,
                    defaultMark: 0.0,
                    snapEpsilon: 0.4,
                    tint: SingeePalette.vocalAccent,
                    isEnabled: true,
                    accessibilityId: nil,
                    accessibilityTitle: "人声音量"
                )
                .frame(minWidth: 72)
                .opacity(isAudible ? 1.0 : 0.42)

                Text(SingeeSessionStore.formatSignedDb(store.mixVocalGainDb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isAudible ? .primary : .secondary)
                    .frame(width: 50, alignment: .trailing)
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

            if durationDeltaMs > 1_500 {
                let estimatedOffset = Double(bgmMs - vocalMs) - 180.0
                inlineNoticeRow(
                    icon: "exclamationmark.triangle.fill",
                    tint: SingeePalette.warnAmber,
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
                    tint: SingeePalette.vocalAccent,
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

        return VStack(alignment: .leading, spacing: 9) {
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
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 60, alignment: .center)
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

            HStack(spacing: 10) {
                StudioFaderSlider(
                    value: clampedAlignmentBinding,
                    range: alignmentRange,
                    defaultMark: 0.0,
                    snapEpsilon: wideAlignmentRange ? 15.0 : 4.0,
                    tint: SingeePalette.vocalAccent,
                    isEnabled: true,
                    accessibilityId: "slider-alignment",
                    accessibilityTitle: "人声对齐偏移",
                    onEditingEnded: { finalValue in
                        store.updateMixAlignmentOffsetMs(finalValue, immediate: true)
                    }
                )
                .frame(minWidth: 120)

                Toggle("大范围 ±10s", isOn: $wideAlignmentRange)
                    .toggleStyle(.button)
                    .controlSize(.mini)
            }

            Divider()
                .opacity(0.55)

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
                            compactBadge("已启用本机声学模型", tint: SingeePalette.okGreen)
                        } else {
                            compactBadge("自动前奏自学习", tint: .secondary)
                        }
                        Spacer(minLength: 4)
                        Button("本机采样标定") {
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
        .studioInset(cornerRadius: 10, padding: 10)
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
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(SingeePalette.bgmAccent)
                        .frame(width: 3.5, height: 18)
                        .accessibilityHidden(true)

                    Label("伴奏", systemImage: "music.note")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .frame(width: 82, alignment: .leading)

                if project.hasBgmInstrumental {
                    SlidingCapsuleSwitch(
                        options: [(title: "纯伴奏", value: true), (title: "原曲", value: false)],
                        selection: bgmInstrumentalModeBinding,
                        accent: SingeePalette.bgmAccent,
                        isEnabled: !(isSep || isExportingThis),
                        accessibilityId: nil
                    )
                    .frame(width: 112)
                } else if project.hasCleanVocal {
                    Color.clear
                        .frame(width: 112, height: 1)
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

                StudioFaderSlider(
                    value: bgmDbBinding,
                    range: -60.0...18.0,
                    defaultMark: 0.0,
                    snapEpsilon: 0.4,
                    tint: SingeePalette.bgmAccent,
                    isEnabled: true,
                    accessibilityId: nil,
                    accessibilityTitle: "伴奏音量"
                )
                .frame(minWidth: 72)
                .opacity(isAudible ? 1.0 : 0.42)

                Text(SingeeSessionStore.formatSignedDb(store.mixBgmGainDb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isAudible ? .primary : .secondary)
                    .frame(width: 50, alignment: .trailing)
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
                VStack(alignment: .leading, spacing: 8) {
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

                    StudioFaderSlider(
                        value: origVocalMixBinding,
                        range: 0.0...1.0,
                        defaultMark: 0.0,
                        snapEpsilon: 0.02,
                        tint: SingeePalette.bgmAccent,
                        isEnabled: true,
                        accessibilityId: "slider-orig-vocal-mix",
                        accessibilityTitle: "原唱音量"
                    )
                    .frame(minWidth: 120)
                }
            } else if store.supportsCoreAI {
                HStack(spacing: 8) {
                    Text("离线 AI 去原唱")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if case .installedPendingLicense = store.stemPackState {
                        compactBadge("待确认许可", tint: SingeePalette.warnAmber)
                    } else if case .notInstalled = store.stemPackState {
                        compactBadge("需安装模型", tint: .secondary)
                    } else if case .failed = store.stemPackState {
                        compactBadge("模型异常", tint: SingeePalette.dangerRed)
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
        .studioInset(cornerRadius: 10, padding: 10)
    }

    // MARK: - 5. Dedicated Vocal Polish & Auto-Tune Card

    private func vocalPolishCard(_ project: SingeeCore.ProjectSummary) -> some View {
        let isEcho = store.isCancellingEcho(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId
        let isDisabled = isEcho || isExportingThis
        let cfg = store.polishConfig
        let isPolishing = store.isPolishing(projectID: project.projectId)
        let isComparing = store.isComparingDryVocal
        let keyLabel = SingeeSessionStore.formatKeyLabel(
            root: cfg.keyRoot ?? store.selectedProjectPolishResult?.detectedKeyRootPitchClass,
            scale: cfg.keyManual ? cfg.scale : (store.selectedProjectPolishResult?.detectedScale ?? cfg.scale)
        )
        let presets: [(title: String, id: String, icon: String, sub: String, preset: SingeeCore.VocalPolishPreset?)] = [
            ("原声", "btn-preset-off", "waveform", "关闭修音", nil),
            ("自然微修", "btn-preset-natural", "leaf", "保留原味", .natural),
            ("流行 KTV", "btn-preset-pop-ktv", "mic.fill", "清亮稳音", .popKtv),
            ("录音棚", "btn-preset-studio", "slider.vertical.3", "细腻通透", .studio),
            ("温暖民谣", "btn-preset-warm-folk", "guitars", "柔润贴耳", .warmFolk),
            ("轻电音", "btn-preset-light-electro", "bolt.fill", "紧致吸附", .lightElectro),
        ]

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Text("修音与音色")
                    .font(.headline)
                    .lineLimit(1)
                    .fixedSize()

                if cfg.enabled && cfg.preset == .custom {
                    compactBadge("自定义", tint: SingeePalette.vocalAccent)
                }

                if isPolishing {
                    ProgressView()
                        .controlSize(.mini)
                }

                if let res = store.selectedProjectPolishResult, cfg.enabled {
                    compactBadge(
                        String(format: "音准 %.0f¢ → %.0f¢", res.medianAbsCentsBefore, res.medianAbsCentsAfter),
                        tint: SingeePalette.okGreen
                    )
                }

                Spacer(minLength: 4)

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
                    HStack(spacing: 3) {
                        Image(systemName: "music.quarternote.3")
                            .font(.system(size: 10))
                        Text(cfg.keyManual ? keyLabel : "自动 · \(keyLabel)")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(SingeePalette.insetBackground(colorScheme), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
                    )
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
                        .lineLimit(1)
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .disabled(isDisabled || !cfg.enabled || !project.hasPolishedVocal)
                .accessibilityIdentifier("btn-ab-dry-compare")
                .help("即时切换试听未修音人声，零延迟不中断播放")

                Button {
                    store.autoBalanceSelectedProjectLoudness()
                } label: {
                    Text("配平音量")
                        .font(.caption2)
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDisabled || isPolishing)
                .accessibilityIdentifier("btn-auto-balance")
                .help("按伴奏响度自动将人声配平到 +2.5 dB 领先位置")

                Button {
                    showPolishDetails.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Text("调音参数")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                        Image(systemName: showPolishDetails ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityIdentifier("btn-expand-polish")
            }

            HStack(spacing: 6) {
                ForEach(presets, id: \.id) { item in
                    let active: Bool = if let preset = item.preset {
                        cfg.enabled && cfg.preset == preset
                    } else {
                        !cfg.enabled
                    }
                    let isHovered = hoveredPresetID == item.id

                    Button {
                        if let preset = item.preset {
                            store.applyPolishPreset(preset)
                        } else {
                            store.setPolishDisabled()
                        }
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.icon)
                                .font(.system(size: 14, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? SingeePalette.vocalAccent : Color.secondary)

                            Text(item.title)
                                .font(.caption.weight(active ? .semibold : .medium))
                                .foregroundStyle(active ? Color.primary : Color.primary.opacity(0.88))
                                .lineLimit(1)

                            Text(item.sub)
                                .font(.caption2)
                                .foregroundStyle(active ? SingeePalette.vocalAccent.opacity(0.9) : Color.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .padding(.horizontal, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(
                                    active
                                        ? SingeePalette.vocalAccent.opacity(colorScheme == .dark ? 0.22 : 0.12)
                                        : (isHovered
                                            ? Color.primary.opacity(0.06)
                                            : SingeePalette.insetBackground(colorScheme))
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    active
                                        ? SingeePalette.vocalAccent.opacity(0.75)
                                        : SingeePalette.cardBorder(colorScheme),
                                    lineWidth: active ? 1.5 : 1
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                    .onHover { hovering in
                        if hovering {
                            hoveredPresetID = item.id
                        } else if hoveredPresetID == item.id {
                            hoveredPresetID = nil
                        }
                    }
                    .accessibilityIdentifier(item.id)
                    .accessibilityLabel("\(item.title)，\(item.sub)")
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }

            if showPolishDetails {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        polishSliderCell(
                            title: "修音强度",
                            value: Double(cfg.pitchAmount),
                            identifier: "slider-polish-amount",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(pitchAmount: Float($0)) }

                        polishSliderCell(
                            title: "过渡速度",
                            value: Double(cfg.pitchSpeed),
                            identifier: "slider-polish-speed",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(pitchSpeed: Float($0)) }
                    }

                    HStack(spacing: 14) {
                        polishSliderCell(
                            title: "高音支撑",
                            value: Double(cfg.highNoteSupport),
                            identifier: "slider-polish-high-note",
                            tooltip: "高音发虚或响度不够时自动托举音量并补充胸声厚度",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(highNoteSupport: Float($0)) }

                        polishSliderCell(
                            title: "房间除闷",
                            value: Double(cfg.roomClarity),
                            identifier: "slider-polish-room-clarity",
                            tooltip: "剥离卧室/桌面反射并动态消除 200–700 Hz 闷罐驻波",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(roomClarity: Float($0)) }
                    }

                    HStack(spacing: 14) {
                        polishSliderCell(
                            title: "高频通透",
                            value: Double(cfg.clarity),
                            identifier: "slider-polish-clarity",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(clarity: Float($0)) }

                        polishSliderCell(
                            title: "空间混响",
                            value: Double(cfg.reverb),
                            identifier: "slider-polish-reverb",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(reverb: Float($0)) }
                    }

                    polishSliderCell(
                        title: "伴奏融合度",
                        value: Double(cfg.mixGlue),
                        identifier: "slider-polish-mix-glue",
                        tooltip: "伴奏中置频段动态让位、音色冷暖匹配、段落响度跟随与总线胶水融合强度。",
                        disabled: isDisabled || !cfg.enabled
                    ) { store.updatePolishSliders(mixGlue: Float($0)) }

                    Divider()
                        .opacity(0.55)

                    HStack(spacing: 8) {
                        Image(systemName: cfg.pitchSpeed < 0.85 ? "checkmark.shield" : "bolt.circle")
                            .font(.caption)
                            .foregroundStyle(cfg.pitchSpeed < 0.85 ? SingeePalette.okGreen : SingeePalette.vocalAccent)

                        Text(cfg.pitchSpeed < 0.85 ? "已开启自由发挥保护（半音即兴 + 滑音退让 + 自然颤音）" : "当前为强吸附模式（轻电音）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 6)

                        Button {
                            store.openNoteTuningSheet()
                        } label: {
                            Label("手动微调音符…", systemImage: "pianokeys")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isDisabled)
                        .accessibilityIdentifier("btn-open-note-editor")
                    }
                }
                .studioInset(cornerRadius: 10, padding: 12)
            }
        }
        .studioCard(cornerRadius: 14, padding: 14)
    }

    @ViewBuilder
    private func polishSliderCell(
        title: String,
        value: Double,
        identifier: String,
        tooltip: String? = nil,
        disabled: Bool,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        let cell = VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((min(max(value, 0), 1) * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(disabled ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.primary)
            }

            StudioFaderSlider(
                value: Binding(
                    get: { min(max(value, 0), 1) },
                    set: { onChange($0) }
                ),
                range: 0.0...1.0,
                defaultMark: nil,
                snapEpsilon: 0.0,
                tint: SingeePalette.vocalAccent,
                isEnabled: !disabled,
                accessibilityId: identifier,
                accessibilityTitle: title
            )
        }
        .frame(maxWidth: .infinity)

        if let tooltip {
            cell.help(tooltip)
        } else {
            cell
        }
    }

    // MARK: - 6. Export Card

    private func exportBar(_ project: SingeeCore.ProjectSummary) -> some View {
        let isProcessingThis = store.isProcessing(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId

        return HStack(spacing: 10) {
            Text("导出格式")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            Picker("导出格式", selection: exportFormatBinding) {
                ForEach(MacExportFormat.allCases, id: \.self) { format in
                    Text(format.title).tag(format)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 210)
            .disabled(isProcessingThis || store.isExporting)

            Spacer(minLength: 8)

            if let notice = store.lastExportNotice {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(SingeePalette.okGreen)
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
            .tint(SingeePalette.vocalAccent)
            .controlSize(.regular)
            .disabled(isProcessingThis || store.isExporting)
            .accessibilityIdentifier("btn-export")
        }
        .studioCard(cornerRadius: 14, padding: 12)
    }

    // MARK: - Controls & Helpers

    private func muteButton(
        isMuted: Bool,
        identifier: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2")
                .font(.caption.weight(.medium))
                .foregroundStyle(isMuted ? SingeePalette.dangerRed : Color.secondary)
                .frame(width: 26, height: 22)
                .background(
                    (isMuted ? SingeePalette.dangerRed.opacity(0.16) : SingeePalette.insetBackground(colorScheme)),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isMuted ? SingeePalette.dangerRed.opacity(0.45) : SingeePalette.cardBorder(colorScheme),
                            lineWidth: 1
                        )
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
                .foregroundStyle(isSolo ? SingeePalette.warnAmber : Color.secondary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    (isSolo ? SingeePalette.warnAmber.opacity(0.18) : SingeePalette.insetBackground(colorScheme)),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isSolo ? SingeePalette.warnAmber.opacity(0.45) : SingeePalette.cardBorder(colorScheme),
                            lineWidth: 1
                        )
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
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func compactBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.13),
                in: Capsule()
            )
    }

    private func activeBgmTrackURL(for project: SingeeCore.ProjectSummary) -> URL? {
        guard project.hasBgm else { return nil }
        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        if project.hasBgmInstrumental && store.mixOriginalVocalMix < 0.5 {
            return bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
        }
        return bundleURL.appendingPathComponent("bgm_raw.wav")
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
        if full.count == 14 {
            return String(full.prefix(11))
        }
        return full
    }

    // MARK: - Bindings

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
#endif
