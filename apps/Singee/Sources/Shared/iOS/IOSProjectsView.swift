// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Touch-first iOS 27 projects tab: root displays a clean searchable take list directly,
/// and tapping any take (or finishing a recording) pushes into a unified single-screen editor subpage.
struct IOSProjectsView: View {
    let store: IOSSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var librarySearchQuery = ""
    @State private var isScrubbing = false
    @State private var scrubDraftTime: Double = 0
    @State private var showFineTunePolish = false
    @State private var showAlignmentFineTune = false
    @State private var showExportSheet = false
    @State private var pendingRenameProject: SingeeCore.ProjectSummary?
    @State private var renameDraft = ""
    @State private var pendingDeleteProject: SingeeCore.ProjectSummary?

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var editorPathBinding: Binding<[String]> {
        Binding(
            get: { store.projectEditorPath },
            set: { store.projectEditorPath = $0 }
        )
    }

    private var filteredProjects: [SingeeCore.ProjectSummary] {
        let query = librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.projects }
        return store.projects.filter { project in
            let raw = IOSSessionStore.projectTitle(project)
            let formatted = SingeeProjectTitleFormatter.displayTitle(raw)
            return raw.localizedCaseInsensitiveContains(query)
                || formatted.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack(path: editorPathBinding) {
            Group {
                if store.projects.isEmpty {
                    emptyStateView
                } else if filteredProjects.isEmpty {
                    ContentUnavailableView.search(text: librarySearchQuery)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(SingeePalette.canvasBackground(colorScheme))
                } else {
                    projectListContent
                }
            }
            .navigationTitle("作品")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $librarySearchQuery,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "搜索作品…"
            )
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    listMoreToolbarMenu
                }
            }
            .navigationDestination(for: String.self) { projectID in
                projectEditorDestination(projectID: projectID)
            }
            .onChange(of: store.selectedProjectID) { _, _ in
                isScrubbing = false
                scrubDraftTime = 0
                showFineTunePolish = false
                showAlignmentFineTune = false
            }
            .onChange(of: store.projectEditorPath) { _, newPath in
                if newPath.isEmpty {
                    store.flushPendingMixSaveIfNeeded()
                    if store.isPlaying {
                        store.stopPlayback()
                    }
                }
            }
            .sheet(isPresented: $showExportSheet) {
                IOSExportShareSheet(store: store)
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
                Text("仅修改作品显示名称，原始录音文件保持不变。")
            }
            .alert(
                "删除作品？",
                isPresented: Binding(
                    get: { pendingDeleteProject != nil },
                    set: { if !$0 { pendingDeleteProject = nil } }
                ),
                presenting: pendingDeleteProject
            ) { project in
                Button("删除", role: .destructive) {
                    store.deleteProject(id: project.projectId)
                    pendingDeleteProject = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeleteProject = nil
                }
            } message: { project in
                Text("将移除「\(SingeeProjectTitleFormatter.displayTitle(IOSSessionStore.projectTitle(project)))」及其录音文件，此操作不可撤销。")
            }
        }
    }

    // MARK: - Clean Root Project List

    private var listMoreToolbarMenu: some View {
        Menu {
            Button {
                store.openModelPackSheet()
            } label: {
                Label(
                    store.pendingLicensePackCount > 0
                        ? "离线 AI 模型管理（\(store.pendingLicensePackCount) 待确认）"
                        : "离线 AI 模型管理",
                    systemImage: "sparkles.rectangle.stack"
                )
            }

            Menu {
                ForEach(SingeeAppearanceMode.allCases) { mode in
                    Button {
                        appearanceRaw = mode.rawValue
                    } label: {
                        if currentAppearance == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Label(mode.title, systemImage: mode.iconName)
                        }
                    }
                }
            } label: {
                Label("外观模式", systemImage: currentAppearance.iconName)
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis.circle")
                    .font(.body.weight(.medium))
                if store.pendingLicensePackCount > 0 {
                    Circle()
                        .fill(SingeePalette.warnAmber)
                        .frame(width: 7, height: 7)
                        .offset(x: 2, y: -2)
                }
            }
        }
        .accessibilityLabel("更多选项")
    }

    private var projectListContent: some View {
        List {
            ForEach(filteredProjects, id: \.projectId) { project in
                projectListRow(project)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                    .listRowBackground(Color.clear)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDeleteProject = project
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        .disabled(store.isProcessing(projectID: project.projectId))

                        Button {
                            renameDraft = IOSSessionStore.projectTitle(project)
                            pendingRenameProject = project
                        } label: {
                            Label("重命名", systemImage: "pencil")
                        }
                        .tint(SingeePalette.bgmAccent)
                    }
                    .contextMenu {
                        Button {
                            store.openProjectEditor(id: project.projectId)
                        } label: {
                            Label("打开编辑", systemImage: "slider.horizontal.3")
                        }

                        Button {
                            renameDraft = IOSSessionStore.projectTitle(project)
                            pendingRenameProject = project
                        } label: {
                            Label("重命名作品", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            pendingDeleteProject = project
                        } label: {
                            Label("删除作品", systemImage: "trash")
                        }
                        .disabled(store.isProcessing(projectID: project.projectId))
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(SingeePalette.canvasBackground(colorScheme))
        .refreshable {
            store.reloadProjects()
        }
    }

    private func projectListRow(_ project: SingeeCore.ProjectSummary) -> some View {
        let displayTitle = SingeeProjectTitleFormatter.displayTitle(IOSSessionStore.projectTitle(project))
        let durationText = IOSSessionStore.formatDuration(ms: max(project.vocalDurationMs, project.bgmDurationMs))
        let isBusy = store.isProcessing(projectID: project.projectId)
        let statusTag: (String, Color)? = if project.hasPolishedVocal && project.usePolishedVocal {
            ("已修音", SingeePalette.vocalAccent)
        } else if project.hasCleanVocal || project.hasBgmInstrumental {
            ("已净声", SingeePalette.okGreen)
        } else {
            nil
        }

        return Button {
            store.openProjectEditor(id: project.projectId)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(displayTitle)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Text(durationText)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: 6) {
                    Text("\(IOSSessionStore.formatCreatedAt(project.createdAt)) · \(project.accompanimentMode.iosShortLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 4)

                    if isBusy {
                        ProgressView()
                            .controlSize(.mini)
                    } else if let (tag, tint) = statusTag {
                        Text(tag)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tint.opacity(0.12), in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(
                SingeePalette.cardBackground(colorScheme),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .shadow(
                color: colorScheme == .light ? Color.black.opacity(0.03) : Color.clear,
                radius: 6,
                x: 0,
                y: 2
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Unified Single-Screen Project Editor Subpage

    @ViewBuilder
    private func projectEditorDestination(projectID: String) -> some View {
        if let project = store.projects.first(where: { $0.projectId == projectID }) {
            let formattedTitle = SingeeProjectTitleFormatter.displayTitle(IOSSessionStore.projectTitle(project))

            ScrollView {
                VStack(spacing: 12) {
                    playerSection(project)
                    smartOptimizeRow(project)
                    vocalStyleSection
                    mixAndAlignmentSection(project)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle(formattedTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showExportSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(store.isProcessing(projectID: project.projectId))
                    .accessibilityLabel("导出与分享")

                    Menu {
                        Button {
                            renameDraft = IOSSessionStore.projectTitle(project)
                            pendingRenameProject = project
                        } label: {
                            Label("重命名作品", systemImage: "pencil")
                        }

                        if project.hasCleanVocal {
                            Button {
                                store.updateMixUseCleanVocal(!store.mixUseCleanVocal)
                            } label: {
                                Label(
                                    store.mixUseCleanVocal ? "切换为原始干声" : "使用 AI 净声干声",
                                    systemImage: "waveform"
                                )
                            }
                            .disabled(store.isExporting)
                        }

                        Button {
                            store.autoBalanceSelectedProjectLoudness()
                        } label: {
                            Label("智能配平人声与伴奏音量", systemImage: "slider.horizontal.3")
                        }
                        .disabled(store.isPolishingSelectedProject || store.isExporting)

                        Divider()

                        if project.hasBgm {
                            Button {
                                store.separateSelectedProjectBgm()
                            } label: {
                                Label("单独去伴奏原唱", systemImage: "waveform.badge.minus")
                            }
                            .disabled(store.isSeparatingStem || store.isExporting)
                        }

                        Button {
                            store.extractCleanVocalForSelectedProject()
                        } label: {
                            Label("单独提取人声净声", systemImage: "sparkles")
                        }
                        .disabled(store.isCancellingEcho || store.isExporting)

                        Button {
                            store.openModelPackSheet()
                        } label: {
                            Label(
                                store.pendingLicensePackCount > 0
                                    ? "离线 AI 模型管理（\(store.pendingLicensePackCount) 待确认）"
                                    : "离线 AI 模型管理",
                                systemImage: "sparkles.rectangle.stack"
                            )
                        }

                        Divider()

                        Button(role: .destructive) {
                            pendingDeleteProject = project
                        } label: {
                            Label("删除作品", systemImage: "trash")
                        }
                        .disabled(store.isProcessing(projectID: project.projectId))
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("作品选项")
                }
            }
            .onAppear {
                if store.selectedProjectID != projectID {
                    store.selectProject(id: projectID, reloadPlayer: true)
                }
            }
        } else {
            emptyStateView
                .navigationTitle("作品")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("暂无作品", systemImage: "waveform")
        } description: {
            Text("完成录制后，作品会自动保存在这里。")
        } actions: {
            Button("前往录音") {
                store.selectTab(.record)
            }
            .buttonStyle(.borderedProminent)
            .tint(SingeePalette.vocalAccent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SingeePalette.canvasBackground(colorScheme))
    }

    // MARK: - Editor Section 1: Clean Waveform Player

    private func playerSection(_ project: SingeeCore.ProjectSummary) -> some View {
        let displayedTime = isScrubbing ? scrubDraftTime : store.playbackTime
        let safeDuration = max(store.playbackDuration, 0.1)
        let vocalMuted = (store.soloTrack == .none) ? store.mixVocalMuted : (store.soloTrack != .vocal)
        let bgmMuted = !project.hasBgm
            || ((store.soloTrack == .none) ? store.mixBgmMuted : (store.soloTrack != .bgm))

        return VStack(spacing: 10) {
            MultiTrackWaveformTimeline(
                vocalURL: store.activeVocalTrackURL(for: project),
                bgmURL: activeBgmTrackURL(for: project),
                currentTime: displayedTime,
                duration: safeDuration,
                alignmentOffsetMs: store.mixAlignmentOffsetMs,
                vocalMuted: vocalMuted,
                bgmMuted: bgmMuted,
                isComparingDry: store.isComparingDryVocal,
                isEnabled: true,
                compact: true,
                seekAccessibilityId: "ios-slider-seek",
                onScrub: { newTime in
                    isScrubbing = true
                    scrubDraftTime = newTime
                },
                onCommit: { committedTime in
                    isScrubbing = false
                    scrubDraftTime = committedTime
                    store.seekPlayback(to: committedTime)
                }
            )

            HStack(spacing: 12) {
                Button {
                    store.togglePlayback()
                } label: {
                    Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(SingeePalette.vocalAccent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.isPlaying ? "暂停" : "播放试听")

                Text(
                    "\(IOSSessionStore.formatDuration(seconds: displayedTime)) / \(IOSSessionStore.formatDuration(seconds: store.playbackDuration))"
                )
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if store.polishConfig.enabled && project.hasPolishedVocal {
                    Button {
                        store.setComparingDryVocal(!store.isComparingDryVocal)
                    } label: {
                        Text(store.isComparingDryVocal ? "原声中" : "对比原声")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(store.isComparingDryVocal ? Color.white : SingeePalette.warnAmber)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                store.isComparingDryVocal
                                    ? SingeePalette.warnAmber
                                    : SingeePalette.warnAmber.opacity(0.14),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(SingeePalette.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func activeBgmTrackURL(for project: SingeeCore.ProjectSummary) -> URL? {
        guard project.hasBgm else { return nil }
        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        if project.hasBgmInstrumental && store.mixOriginalVocalMix < 0.5 {
            return bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
        }
        return bundleURL.appendingPathComponent("bgm_raw.wav")
    }

    // MARK: - Editor Section 2: One-Tap AI Optimization Bar

    private func smartOptimizeRow(_ project: SingeeCore.ProjectSummary) -> some View {
        let alreadyProcessed = project.hasBgmInstrumental || project.hasCleanVocal || project.hasPolishedVocal

        return Group {
            if store.isAnyAIBusyForSelectedProject {
                let stageInfo = activeAIStageInfo(for: project.projectId)
                AIStageStepperBar(
                    activeStageIndex: stageInfo.index,
                    progress: stageInfo.progress,
                    statusText: store.selectedProjectAIStatusText,
                    cancelAccessibilityId: "ios-ai-cancel",
                    onCancel: { store.cancelAllAIForSelectedProject() }
                )
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "wand.and.stars")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(SingeePalette.vocalAccent)
                        .frame(width: 34, height: 34)
                        .background(SingeePalette.vocalAccent.opacity(0.12), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text("智能优化")
                            .font(.subheadline.weight(.semibold))
                        Text("一键去原唱 · 净噪 · 自动修音配平")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Button(alreadyProcessed ? "重新优化" : "一键优化") {
                        store.processAllAIForSelectedProject()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(alreadyProcessed ? SingeePalette.bgmAccent : SingeePalette.vocalAccent)
                    .controlSize(.small)
                    .disabled(store.isExporting)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    SingeePalette.cardBackground(colorScheme),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
        }
    }

    private func activeAIStageInfo(for projectID: String) -> (index: Int, progress: Double?) {
        if store.separatingProjectID == projectID {
            return (0, store.stemProgress)
        }
        if store.echoProjectID == projectID {
            return (1, store.echoProgress)
        }
        return (2, nil)
    }

    // MARK: - Editor Section 3: Vocal Style & Collapsible Fine-Tuning

    private var vocalStyleSection: some View {
        let cfg = store.polishConfig
        let currentKeyLabel = IOSSessionStore.formatKeyLabel(
            root: cfg.keyRoot ?? store.selectedProjectPolishResult?.detectedKeyRootPitchClass,
            scale: cfg.keyManual ? cfg.scale : (store.selectedProjectPolishResult?.detectedScale ?? cfg.scale)
        )
        let presets: [(title: String, preset: SingeeCore.VocalPolishPreset?)] = [
            ("原声", nil),
            ("自然微修", .natural),
            ("流行 KTV", .popKtv),
            ("录音棚", .studio),
            ("温暖民谣", .warmFolk),
            ("轻电音", .lightElectro),
        ]

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("修音风格")
                    .font(.subheadline.weight(.semibold))

                if store.isPolishingSelectedProject {
                    ProgressView()
                        .controlSize(.mini)
                }

                Spacer(minLength: 4)

                Menu {
                    Button("自动识别调性") {
                        store.updatePolishKey(root: nil, scale: .major, manual: false)
                    }
                    Button("半音阶（不限调）") {
                        store.updatePolishKey(root: nil, scale: .chromatic, manual: true)
                    }
                    Divider()
                    Menu("大调") {
                        ForEach(0..<12, id: \.self) { root in
                            Button("\(IOSSessionStore.pitchClassNames[root]) 大调") {
                                store.updatePolishKey(root: UInt8(root), scale: .major, manual: true)
                            }
                        }
                    }
                    Menu("小调") {
                        ForEach(0..<12, id: \.self) { root in
                            Button("\(IOSSessionStore.pitchClassNames[root]) 小调") {
                                store.updatePolishKey(root: UInt8(root), scale: .minor, manual: true)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(cfg.keyManual ? currentKeyLabel : "自动 · \(currentKeyLabel)")
                            .font(.caption2.weight(.medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(SingeePalette.insetBackground(colorScheme), in: Capsule())
                }
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                ],
                spacing: 8
            ) {
                ForEach(presets, id: \.title) { item in
                    let isSelected: Bool = if let preset = item.preset {
                        cfg.enabled && cfg.preset == preset
                    } else {
                        !cfg.enabled
                    }
                    Button {
                        if let preset = item.preset {
                            store.applyPolishPreset(preset)
                        } else {
                            store.setPolishDisabled()
                        }
                    } label: {
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .background(
                                isSelected ? SingeePalette.vocalAccent : SingeePalette.insetBackground(colorScheme),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isExporting)
                }
            }

            HStack(spacing: 10) {
                Button {
                    store.openNoteTuningSheet()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "music.note.list")
                            .font(.caption2)
                        Text(cfg.noteEdits.isEmpty ? "微调音符" : "微调音符 (\(cfg.noteEdits.count))")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(SingeePalette.vocalAccent)
                }
                .buttonStyle(.plain)
                .disabled(store.isExporting)

                Spacer()

                if cfg.enabled {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showFineTunePolish.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("精调参数")
                                .font(.caption.weight(.medium))
                            Image(systemName: showFineTunePolish ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 2)

            if cfg.enabled && showFineTunePolish {
                Divider()
                    .padding(.vertical, 2)

                VStack(spacing: 12) {
                    compactPolishSlider(
                        title: "修音强度",
                        accessibilityId: "ios-slider-pitch-amount",
                        value: Binding(
                            get: { Double(cfg.pitchAmount) },
                            set: { store.updatePolishSliders(pitchAmount: Float($0)) }
                        )
                    )
                    compactPolishSlider(
                        title: "修音速度",
                        accessibilityId: "ios-slider-pitch-speed",
                        value: Binding(
                            get: { Double(cfg.pitchSpeed) },
                            set: { store.updatePolishSliders(pitchSpeed: Float($0)) }
                        )
                    )
                    compactPolishSlider(
                        title: "清晰通透",
                        accessibilityId: "ios-slider-clarity",
                        value: Binding(
                            get: { Double(cfg.clarity) },
                            set: { store.updatePolishSliders(clarity: Float($0)) }
                        )
                    )
                    compactPolishSlider(
                        title: "空间混响",
                        accessibilityId: "ios-slider-polish-reverb",
                        value: Binding(
                            get: { Double(cfg.reverb) },
                            set: { store.updatePolishSliders(reverb: Float($0)) }
                        )
                    )
                    compactPolishSlider(
                        title: "高音支撑",
                        tint: SingeePalette.vocalAccent,
                        accessibilityId: "ios-slider-high-note-support",
                        value: Binding(
                            get: { Double(store.polishConfig.highNoteSupport) },
                            set: { store.updatePolishSliders(highNoteSupport: Float($0)) }
                        )
                    )
                    compactPolishSlider(
                        title: "房间除闷",
                        tint: SingeePalette.bgmAccent,
                        accessibilityId: "ios-slider-room-clarity",
                        value: Binding(
                            get: { Double(store.polishConfig.roomClarity) },
                            set: { store.updatePolishSliders(roomClarity: Float($0)) }
                        )
                    )
                    compactPolishSlider(
                        title: "伴奏融合度",
                        tint: SingeePalette.bgmAccent,
                        accessibilityId: "ios-slider-mix-glue",
                        value: Binding(
                            get: { Double(store.polishConfig.mixGlue) },
                            set: { store.updatePolishSliders(mixGlue: Float($0)) }
                        )
                    )
                }
            }
        }
        .padding(14)
        .background(SingeePalette.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func compactPolishSlider(
        title: String,
        tint: Color = SingeePalette.vocalAccent,
        accessibilityId: String,
        value: Binding<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
            }
            StudioFaderSlider(
                value: value,
                range: 0...1,
                defaultMark: nil,
                snapEpsilon: 0,
                tint: tint,
                isEnabled: !store.isExporting,
                accessibilityId: accessibilityId,
                accessibilityTitle: title
            )
        }
    }

    // MARK: - Editor Section 4: Clean Volume & Alignment (Auto-Saved)

    private func mixAndAlignmentSection(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("音量与对齐")
                .font(.subheadline.weight(.semibold))

            // Vocal volume row (tap icon to mute/unmute)
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Button {
                        store.toggleVocalMute()
                    } label: {
                        Image(systemName: store.mixVocalMuted ? "mic.slash.fill" : "mic.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(store.mixVocalMuted ? SingeePalette.dangerRed : SingeePalette.vocalAccent)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(store.mixVocalMuted ? "取消人声静音" : "人声静音")

                    Text("人声")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(store.mixVocalMuted ? .secondary : .primary)

                    Spacer()

                    Text(store.mixVocalMuted ? "已静音" : IOSSessionStore.formatSignedDb(store.mixVocalGainDb))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                StudioFaderSlider(
                    value: Binding(
                        get: { min(max(store.mixVocalGainDb, IOSSessionStore.minMixGainDb), IOSSessionStore.maxMixGainDb) },
                        set: { store.updateMixVocalGainDb($0) }
                    ),
                    range: IOSSessionStore.minMixGainDb...IOSSessionStore.maxMixGainDb,
                    defaultMark: 0.0,
                    snapEpsilon: 0.5,
                    tint: SingeePalette.vocalAccent,
                    isEnabled: !store.mixVocalMuted,
                    accessibilityId: "ios-slider-vocal-gain",
                    accessibilityTitle: "人声轨音量"
                )
            }

            if project.hasBgm {
                // BGM volume row
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        Button {
                            store.toggleBgmMute()
                        } label: {
                            Image(systemName: store.mixBgmMuted ? "speaker.slash.fill" : "music.note")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(store.mixBgmMuted ? SingeePalette.dangerRed : SingeePalette.bgmAccent)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(store.mixBgmMuted ? "取消伴奏静音" : "伴奏静音")

                        Text("伴奏")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(store.mixBgmMuted ? .secondary : .primary)

                        Spacer()

                        Text(store.mixBgmMuted ? "已静音" : IOSSessionStore.formatSignedDb(store.mixBgmGainDb))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    StudioFaderSlider(
                        value: Binding(
                            get: { min(max(store.mixBgmGainDb, IOSSessionStore.minMixGainDb), IOSSessionStore.maxMixGainDb) },
                            set: { store.updateMixBgmGainDb($0) }
                        ),
                        range: IOSSessionStore.minMixGainDb...IOSSessionStore.maxMixGainDb,
                        defaultMark: 0.0,
                        snapEpsilon: 0.5,
                        tint: SingeePalette.bgmAccent,
                        isEnabled: !store.mixBgmMuted,
                        accessibilityId: "ios-slider-bgm-gain",
                        accessibilityTitle: "伴奏轨音量"
                    )
                }

                if project.hasBgmInstrumental {
                    VStack(spacing: 4) {
                        HStack {
                            Text("保留原唱")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int((store.mixOriginalVocalMix * 100).rounded()))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        StudioFaderSlider(
                            value: Binding(
                                get: { store.mixOriginalVocalMix },
                                set: { store.updateMixOriginalVocalMix($0) }
                            ),
                            range: 0...1,
                            defaultMark: 0.0,
                            snapEpsilon: 0.03,
                            tint: SingeePalette.bgmAccent,
                            isEnabled: true,
                            accessibilityId: "ios-slider-original-vocal-mix",
                            accessibilityTitle: "原唱比例"
                        )
                    }
                }

                Divider()

                // Compact single-row alignment control with expandable fine-tune
                HStack(spacing: 8) {
                    Text("人声对齐")
                        .font(.caption.weight(.medium))

                    Text(IOSSessionStore.formatSignedMs(store.mixAlignmentOffsetMs))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(SingeePalette.bgmAccent)

                    Spacer(minLength: 4)

                    Button {
                        Task {
                            await store.autoAlignSelectedProject()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if store.isAutoAligning {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "wand.and.stars")
                                    .font(.caption2)
                            }
                            Text("智能对齐")
                                .font(.caption2.weight(.semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(SingeePalette.bgmAccent)
                    .controlSize(.mini)
                    .disabled(store.isAutoAligning || store.isExporting)

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showAlignmentFineTune.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text("微调")
                                .font(.caption2.weight(.medium))
                            Image(systemName: showAlignmentFineTune ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }

                if showAlignmentFineTune {
                    VStack(spacing: 8) {
                        StudioFaderSlider(
                            value: Binding(
                                get: {
                                    min(
                                        max(store.mixAlignmentOffsetMs, IOSSessionStore.minAlignmentOffsetMs),
                                        IOSSessionStore.maxAlignmentOffsetMs
                                    )
                                },
                                set: { store.updateMixAlignmentOffsetMs($0) }
                            ),
                            range: IOSSessionStore.minAlignmentOffsetMs...IOSSessionStore.maxAlignmentOffsetMs,
                            defaultMark: 0.0,
                            snapEpsilon: 3.0,
                            tint: SingeePalette.bgmAccent,
                            isEnabled: true,
                            accessibilityId: "ios-slider-alignment",
                            accessibilityTitle: "人声与伴奏对齐",
                            onEditingEnded: { finalMs in
                                store.updateMixAlignmentOffsetMs(finalMs, immediate: true)
                            }
                        )

                        HStack(spacing: 8) {
                            Button("-10 ms") {
                                store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs - 10, immediate: true)
                            }
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("归零") {
                                store.updateMixAlignmentOffsetMs(0, immediate: true)
                            }
                            .font(.caption2.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("+10 ms") {
                                store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs + 10, immediate: true)
                            }
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(SingeePalette.cardBackground(colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Clean half-sheet for exporting & sharing the active take (replaces the old 4th Export tab).
private struct IOSExportShareSheet: View {
    let store: IOSSessionStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    formatTile(format: .m4a, subtitle: "AAC · 推荐分享")
                    formatTile(format: .wav, subtitle: "48 kHz 无损")
                }

                Button {
                    let format = store.selectedExportFormat
                    Task {
                        await store.exportSelectedProject(format: format)
                    }
                } label: {
                    HStack(spacing: 8) {
                        if store.isExporting {
                            ProgressView().controlSize(.small)
                            Text("正在导出 \(store.selectedExportFormat.shortLabel)…")
                        } else {
                            Image(systemName: "square.and.arrow.down")
                            Text("导出 \(store.selectedExportFormat.shortLabel)")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .disabled(store.isExporting || (store.selectedProjectID.map { store.isProcessing(projectID: $0) } ?? true))

                if let notice = store.lastExportNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let exportedURL = store.lastExportedFileURL {
                    ShareLink(item: exportedURL) {
                        Label("分享导出的音频", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.okGreen)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle("导出与分享")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(currentAppearance.preferredColorScheme)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func formatTile(format: IOSExportFormat, subtitle: String) -> some View {
        let isSelected = store.selectedExportFormat == format
        return Button {
            store.selectedExportFormat = format
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(format.shortLabel)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(isSelected ? SingeePalette.vocalAccent : Color.secondary.opacity(0.4))
                }
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                isSelected
                    ? SingeePalette.vocalAccent.opacity(colorScheme == .dark ? 0.16 : 0.10)
                    : SingeePalette.cardBackground(colorScheme),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? SingeePalette.vocalAccent : Color.clear,
                        lineWidth: 1.5
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(store.isExporting)
    }
}

/// Touch-friendly iOS 27 note tuning sheet with mini piano-roll pitch offset visualization,
/// scrollable note capsules, semitone nudges, mode cycling, audition, undo/redo, and reset.
struct IOSNoteTuningSheet: View {
    let store: IOSSessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var selectedNoteID: UInt32?

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var notes: [SingeeCore.DetectedVocalNote] {
        store.selectedProjectPolishResult?.notes ?? []
    }

    private var selectedNote: SingeeCore.DetectedVocalNote? {
        guard let id = selectedNoteID else { return notes.first }
        return notes.first { $0.noteId == id } ?? notes.first
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                summaryHeader
                Divider()
                noteCapsulesArea
                Divider()
                bottomControlBar
            }
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle("手动微调音符")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 12) {
                        Button {
                            store.undoNoteEdit()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .disabled(!store.canUndoNoteEdit)
                        .accessibilityLabel("撤销")

                        Button {
                            store.redoNoteEdit()
                        } label: {
                            Image(systemName: "arrow.uturn.forward")
                        }
                        .disabled(!store.canRedoNoteEdit)
                        .accessibilityLabel("重做")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        store.showNoteTuningSheet = false
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .preferredColorScheme(currentAppearance.preferredColorScheme)
        .onAppear {
            if selectedNoteID == nil {
                selectedNoteID = notes.first?.noteId
            }
        }
        .onDisappear {
            NotePreviewTonePlayer.shared.stop()
        }
        .onChange(of: notes.first?.noteId) { _, firstID in
            if selectedNoteID == nil {
                selectedNoteID = firstID
            }
        }
    }

    private var summaryHeader: some View {
        HStack {
            if let res = store.selectedProjectPolishResult {
                let keyText = IOSSessionStore.formatKeyLabel(
                    root: res.detectedKeyRootPitchClass,
                    scale: res.detectedScale
                )
                Text(
                    String(
                        format: "%@ · 音准 %.0f¢ → %.0f¢ · %d 音符",
                        keyText,
                        res.medianAbsCentsBefore,
                        res.medianAbsCentsAfter,
                        notes.count
                    )
                )
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
            } else {
                Text("点击音符胶囊选中，下方可切换模式或微调半音")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if store.isPolishingSelectedProject {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(SingeePalette.cardBackground(colorScheme))
    }

    @ViewBuilder
    private var noteCapsulesArea: some View {
        if notes.isEmpty && store.isPolishingSelectedProject {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在分析音高与音符切片…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SingeePalette.stageBackground(colorScheme))
        } else if notes.isEmpty {
            ContentUnavailableView(
                "未检测到明显旋律音符",
                systemImage: "waveform.path",
                description: Text("请确认录音包含清晰人声后再试。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SingeePalette.stageBackground(colorScheme))
        } else {
            let targetValues = notes.map { Double(liveEffectiveTargetMidi(for: $0)) }
            let referenceValues = notes.compactMap { validReferenceMidi(for: $0).map(Double.init) }
            let allPitchValues = targetValues + referenceValues
            let minMidi = allPitchValues.min() ?? 60.0
            let maxMidi = allPitchValues.max() ?? 72.0
            let midMidi = 0.5 * (minMidi + maxMidi)
            let effectiveSpan = max(maxMidi - minMidi, 4.0)

            GeometryReader { geo in
                let maxTravel = max(0, min(geo.size.height - 164, 130))

                ZStack {
                    // Subtle piano-roll pitch reference lanes
                    VStack(spacing: 0) {
                        ForEach(0..<5, id: \.self) { index in
                            if index > 0 {
                                Divider()
                                    .opacity(colorScheme == .dark ? 0.25 : 0.45)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.vertical, 24)

                    ScrollView(.horizontal, showsIndicators: true) {
                        LazyHStack(spacing: 10) {
                            ForEach(notes, id: \.noteId) { note in
                                let targetMidi = Double(liveEffectiveTargetMidi(for: note))
                                let yOffset = CGFloat((midMidi - targetMidi) / effectiveSpan) * maxTravel
                                let cardWidth = noteCardWidth(for: note)
                                let refYOffset: CGFloat? = validReferenceMidi(for: note).map { refMidi in
                                    CGFloat((midMidi - Double(refMidi)) / effectiveSpan) * maxTravel
                                }

                                ZStack {
                                    if let refYOffset {
                                        Capsule()
                                            .fill(Color.cyan.opacity(0.42))
                                            .frame(width: cardWidth, height: 2.5)
                                            .offset(y: refYOffset)
                                            .allowsHitTesting(false)
                                    }

                                    noteCapsuleCard(note)
                                        .offset(y: yOffset)

                                    if let refYOffset {
                                        HStack(spacing: 0) {
                                            Capsule()
                                                .fill(Color.cyan)
                                                .frame(width: 7, height: 3)
                                            Spacer(minLength: 0)
                                            Capsule()
                                                .fill(Color.cyan)
                                                .frame(width: 7, height: 3)
                                        }
                                        .frame(width: cardWidth + 4)
                                        .shadow(color: Color.cyan.opacity(0.35), radius: 2, y: 0)
                                        .offset(y: refYOffset)
                                        .allowsHitTesting(false)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: geo.size.height)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .background(SingeePalette.stageBackground(colorScheme))
        }
    }

    private func noteCapsuleCard(_ note: SingeeCore.DetectedVocalNote) -> some View {
        let isSelected = selectedNote?.noteId == note.noteId
        let effectiveMode = liveMode(for: note)
        let effectiveTargetMidi = liveEffectiveTargetMidi(for: note)
        let tint = capsuleColor(for: note, mode: effectiveMode)
        let targetName = IOSSessionStore.formatMidiNoteName(effectiveTargetMidi)
        let diffCents = Int(((Double(effectiveTargetMidi) - Double(note.medianMidi)) * 100.0).rounded())
        let centText = "\(diffCents >= 0 ? "+" : "")\(diffCents)¢"
        let cardWidth = noteCardWidth(for: note)
        let refNoteName = referenceNoteName(for: note)

        return Button {
            selectedNoteID = note.noteId
        } label: {
            VStack(spacing: 4) {
                Text(modeShortLabel(effectiveMode))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.22), in: Capsule())

                Text(targetName)
                    .font(.title3.weight(.bold).monospacedDigit())

                if let refNoteName {
                    Text("原唱 \(refNoteName)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.cyan)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.black.opacity(0.28), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.cyan.opacity(0.55), lineWidth: 0.75)
                        )
                }

                Text(centText)
                    .font(.caption.monospacedDigit())
                    .opacity(0.92)

                Text(IOSSessionStore.formatDuration(ms: UInt64(max(0, note.startMs))))
                    .font(.caption2.monospacedDigit())
                    .opacity(0.76)
            }
            .foregroundStyle(.white)
            .frame(width: cardWidth, height: 118)
            .background(
                tint.opacity(isSelected ? 0.96 : 0.72),
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(isSelected ? Color.white : Color.clear, lineWidth: 2.5)
            )
            .shadow(
                color: isSelected ? tint.opacity(0.45) : Color.black.opacity(0.14),
                radius: isSelected ? 8 : 3,
                y: 2
            )
            .scaleEffect(isSelected ? 1.05 : 1.0)
            .animation(.snappy(duration: 0.16), value: isSelected)
        }
        .buttonStyle(.plain)
    }

    private var bottomControlBar: some View {
        VStack(spacing: 10) {
            if let note = selectedNote {
                let currentOffset = liveSemitoneOffset(for: note)
                let currentMode = liveMode(for: note)
                let effectiveTargetMidi = liveEffectiveTargetMidi(for: note)
                let diffCents = Int(((Double(effectiveTargetMidi) - Double(note.medianMidi)) * 100.0).rounded())

                HStack(spacing: 8) {
                    Text("目标音高")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    Text(IOSSessionStore.formatMidiNoteName(effectiveTargetMidi))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)

                    if let refNoteName = referenceNoteName(for: note) {
                        Text("原唱 \(refNoteName)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.cyan)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Color.cyan.opacity(colorScheme == .dark ? 0.18 : 0.14),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.cyan.opacity(0.45), lineWidth: 0.75)
                            )
                    }

                    Spacer(minLength: 4)

                    Text("\(diffCents >= 0 ? "+" : "")\(diffCents)¢")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button {
                        let nextOffset = max(-24, currentOffset - 1)
                        let nextMode: SingeeCore.NoteEditMode = currentMode == .bypass ? .auto : currentMode
                        let newTargetMidi = max(24, min(108, note.autoTargetMidi + nextOffset))
                        NotePreviewTonePlayer.shared.play(midi: newTargetMidi)
                        store.updateNoteEdit(noteId: note.noteId, semitoneOffset: nextOffset, mode: nextMode)
                    } label: {
                        Label("-1 半音", systemImage: "minus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        store.cycleNoteMode(noteId: note.noteId)
                    } label: {
                        Text(modeLongLabel(currentMode))
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(capsuleColor(for: note, mode: currentMode))

                    Button {
                        let nextOffset = min(24, currentOffset + 1)
                        let nextMode: SingeeCore.NoteEditMode = currentMode == .bypass ? .auto : currentMode
                        let newTargetMidi = max(24, min(108, note.autoTargetMidi + nextOffset))
                        NotePreviewTonePlayer.shared.play(midi: newTargetMidi)
                        store.updateNoteEdit(noteId: note.noteId, semitoneOffset: nextOffset, mode: nextMode)
                    } label: {
                        Label("+1 半音", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                HStack(spacing: 10) {
                    Button {
                        NotePreviewTonePlayer.shared.stop()
                        store.seekAndAudition(at: max(0, (note.startMs - 150) / 1_000.0))
                    } label: {
                        Label(
                            store.isPlaying ? "暂停" : "从此处试听",
                            systemImage: store.isPlaying ? "pause.fill" : "play.fill"
                        )
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(SingeePalette.vocalAccent)

                    Button("重置全部", role: .destructive) {
                        store.resetAllNoteEdits()
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .disabled(store.polishConfig.noteEdits.isEmpty)
                }
            } else {
                Text("暂无可编辑音符")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .studioCard(cornerRadius: 14, padding: 14)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(SingeePalette.canvasBackground(colorScheme))
    }

    private func liveSemitoneOffset(for note: SingeeCore.DetectedVocalNote) -> Int32 {
        if let edit = store.polishConfig.noteEdits.last(where: { $0.noteId == note.noteId }) {
            return max(-24, min(24, edit.semitoneOffset))
        }
        return 0
    }

    private func liveEffectiveTargetMidi(for note: SingeeCore.DetectedVocalNote) -> Int32 {
        max(24, min(108, note.autoTargetMidi + liveSemitoneOffset(for: note)))
    }

    private func liveMode(for note: SingeeCore.DetectedVocalNote) -> SingeeCore.NoteEditMode {
        if let edit = store.polishConfig.noteEdits.last(where: { $0.noteId == note.noteId }) {
            return edit.mode
        }
        return .auto
    }

    private func validReferenceMidi(for note: SingeeCore.DetectedVocalNote) -> Float? {
        guard let ref = note.referenceMidi, ref.isFinite else { return nil }
        return ref
    }

    private func referenceNoteName(for note: SingeeCore.DetectedVocalNote) -> String? {
        guard let ref = validReferenceMidi(for: note) else { return nil }
        let roundedMidi = Int32(min(max(ref.rounded(), 0), 127))
        return IOSSessionStore.formatMidiNoteName(roundedMidi)
    }

    private func noteCardWidth(for note: SingeeCore.DetectedVocalNote) -> CGFloat {
        let durationMs = max(0, note.endMs - note.startMs)
        return min(max(CGFloat(durationMs / 12.0), 82), 146)
    }

    private func capsuleColor(
        for note: SingeeCore.DetectedVocalNote,
        mode: SingeeCore.NoteEditMode
    ) -> Color {
        switch mode {
        case .auto:
            return note.chromaticPreserved ? SingeePalette.bgmAccent : SingeePalette.vocalAccent
        case .flatten:
            return .purple
        case .bypass:
            return .gray
        }
    }

    private func modeShortLabel(_ mode: SingeeCore.NoteEditMode) -> String {
        switch mode {
        case .auto: "自动"
        case .flatten: "拉平"
        case .bypass: "保留原味"
        }
    }

    private func modeLongLabel(_ mode: SingeeCore.NoteEditMode) -> String {
        switch mode {
        case .auto: "自动修准"
        case .flatten: "拉平稳音"
        case .bypass: "保留原味"
        }
    }
}
#endif
