// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Single-screen segmented studio workspace panels on iOS 27.
enum IOSStudioPanel: String, CaseIterable, Identifiable, Hashable, Sendable {
    case mix
    case ai
    case polish
    case export

    var id: Self { self }

    var title: String {
        switch self {
        case .mix: "混音"
        case .ai: "AI 净声"
        case .polish: "修音"
        case .export: "导出"
        }
    }
}

/// Touch-first iOS 27 project studio featuring a pinned multi-track waveform deck,
/// 4-segment single-screen workspace (Mix / AI / Polish / Export), searchable take library sheet,
/// and piano-roll style manual note tuning.
struct IOSProjectsView: View {
    let store: IOSSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var activePanel: IOSStudioPanel = .mix
    @State private var showTakeLibrarySheet = false
    @State private var librarySearchQuery = ""
    @State private var isScrubbing = false
    @State private var scrubDraftTime: Double = 0
    @State private var pendingRenameProject: SingeeCore.ProjectSummary?
    @State private var renameDraft = ""
    @State private var pendingDeleteProject: SingeeCore.ProjectSummary?

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var selectedTitle: String {
        if let project = store.selectedProject {
            return IOSSessionStore.projectTitle(project)
        }
        return "作品"
    }

    private var displayedFormattedTitle: String {
        SingeeProjectTitleFormatter.displayTitle(selectedTitle)
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.projects.isEmpty {
                    emptyStateView
                } else if let project = store.selectedProject {
                    VStack(spacing: 0) {
                        pinnedStudioHeader(project)

                        Divider()

                        ScrollView {
                            VStack(spacing: 12) {
                                activePanelContent(project)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    .background(SingeePalette.canvasBackground(colorScheme))
                } else {
                    emptyStateView
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if store.projects.isEmpty {
                        Text("作品")
                            .font(.headline)
                    } else {
                        Button {
                            showTakeLibrarySheet = true
                        } label: {
                            HStack(spacing: 5) {
                                Text(displayedFormattedTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(SingeePalette.insetBackground(colorScheme), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("切换作品")
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let project = store.selectedProject {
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

                            Divider()
                        }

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

                        Button {
                            store.reloadProjects()
                        } label: {
                            Label("刷新作品列表", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "ellipsis.circle")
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
            }
            .onChange(of: store.selectedProjectID) { _, _ in
                isScrubbing = false
                scrubDraftTime = 0
            }
            .sheet(isPresented: $showTakeLibrarySheet) {
                IOSTakeLibrarySheet(
                    store: store,
                    searchQuery: $librarySearchQuery
                )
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

    // MARK: - Empty State

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("暂无作品", systemImage: "waveform")
        } description: {
            Text("完成一次录制后，作品会自动保存在这里，支持一键 AI 处理、修音润色与导出分享。")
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

    // MARK: - Pinned Top Waveform, Transport Deck & Panel Switch

    private func pinnedStudioHeader(_ project: SingeeCore.ProjectSummary) -> some View {
        let displayedTime = isScrubbing ? scrubDraftTime : store.playbackTime
        let safeDuration = max(store.playbackDuration, 0.1)
        let vocalMuted = (store.soloTrack == .none) ? store.mixVocalMuted : (store.soloTrack != .vocal)
        let bgmMuted = !project.hasBgm
            || ((store.soloTrack == .none) ? store.mixBgmMuted : (store.soloTrack != .bgm))

        return VStack(spacing: 10) {
            VStack(spacing: 8) {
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

                HStack(spacing: 6) {
                    Button {
                        store.seekPlayback(to: max(0, displayedTime - 5))
                    } label: {
                        Image(systemName: "gobackward.5")
                            .font(.caption.weight(.semibold))
                            .frame(width: 30, height: 30)
                            .background(SingeePalette.insetBackground(colorScheme), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("后退 5 秒")

                    Button {
                        store.togglePlayback()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                                .font(.caption.weight(.bold))
                            if !(store.polishConfig.enabled && project.hasPolishedVocal) {
                                Text(store.isPlaying ? "暂停" : "试听")
                                    .font(.caption.weight(.semibold))
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, (store.polishConfig.enabled && project.hasPolishedVocal) ? 14 : 12)
                        .frame(height: 32)
                        .background(SingeePalette.vocalAccent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(store.isPlaying ? "暂停" : "播放试听")

                    Button {
                        store.stopPlayback()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 30, height: 30)
                            .background(SingeePalette.insetBackground(colorScheme), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("停止播放")

                    Button {
                        store.seekPlayback(to: min(safeDuration, displayedTime + 5))
                    } label: {
                        Image(systemName: "goforward.5")
                            .font(.caption.weight(.semibold))
                            .frame(width: 30, height: 30)
                            .background(SingeePalette.insetBackground(colorScheme), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("前进 5 秒")

                    Spacer(minLength: 4)

                    Text(
                        "\(IOSSessionStore.formatDuration(seconds: displayedTime)) / \(IOSSessionStore.formatDuration(seconds: store.playbackDuration))"
                    )
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                    if store.polishConfig.enabled && project.hasPolishedVocal {
                        Button {
                            store.setComparingDryVocal(!store.isComparingDryVocal)
                        } label: {
                            Text("原声对比")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(store.isComparingDryVocal ? Color.white : SingeePalette.warnAmber)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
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
            .studioCard(cornerRadius: 14, padding: 10)

            SlidingCapsuleSwitch(
                options: IOSStudioPanel.allCases.map { (title: $0.title, value: $0) },
                selection: $activePanel,
                accent: SingeePalette.vocalAccent,
                isEnabled: true,
                accessibilityId: "ios-studio-panel-switch"
            )
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(SingeePalette.canvasBackground(colorScheme))
    }

    private func activeBgmTrackURL(for project: SingeeCore.ProjectSummary) -> URL? {
        guard project.hasBgm else { return nil }
        let bundleURL = URL(fileURLWithPath: project.bundlePath, isDirectory: true)
        if project.hasBgmInstrumental && store.mixOriginalVocalMix < 0.5 {
            return bundleURL.appendingPathComponent("render_cache/bgm_inst.wav")
        }
        return bundleURL.appendingPathComponent("bgm_raw.wav")
    }

    // MARK: - Active Panel Router

    @ViewBuilder
    private func activePanelContent(_ project: SingeeCore.ProjectSummary) -> some View {
        switch activePanel {
        case .mix:
            mixPanel(project)
        case .ai:
            aiPanel(project)
        case .polish:
            polishPanel
        case .export:
            exportPanel(project)
        }
    }

    // MARK: - Panel 1: Mix (混音)

    @ViewBuilder
    private func mixPanel(_ project: SingeeCore.ProjectSummary) -> some View {
        vocalChannelCard(project)

        if project.hasBgm {
            bgmChannelCard(project)
            alignmentCard
        }

        if store.hasUnsavedMixChanges {
            Button {
                store.saveSelectedProjectMix()
            } label: {
                Label("保存当前混音参数", systemImage: "square.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(SingeePalette.okGreen)
        }
    }

    private func vocalChannelCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(SingeePalette.vocalAccent)
                    .frame(width: 9, height: 9)

                Text("人声轨")
                    .font(.subheadline.weight(.semibold))

                if store.polishConfig.enabled && project.hasPolishedVocal && !store.isComparingDryVocal {
                    Text("已修音")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(SingeePalette.vocalAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(SingeePalette.vocalAccent.opacity(0.14), in: Capsule())
                }

                Spacer()

                Text(IOSSessionStore.formatSignedDb(store.mixVocalGainDb))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)

                soloMuteButtons(
                    isSolo: store.soloTrack == .vocal,
                    isMuted: store.mixVocalMuted,
                    onSolo: { store.toggleSolo(.vocal) },
                    onMute: { store.toggleVocalMute() }
                )
            }

            if project.hasCleanVocal {
                SlidingCapsuleSwitch(
                    options: [(title: "原始", value: false), (title: "净声", value: true)],
                    selection: Binding(
                        get: { store.mixUseCleanVocal },
                        set: { store.updateMixUseCleanVocal($0) }
                    ),
                    accent: SingeePalette.vocalAccent,
                    isEnabled: !store.isExporting,
                    accessibilityId: "ios-vocal-source-switch"
                )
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
                isEnabled: true,
                accessibilityId: "ios-slider-vocal-gain",
                accessibilityTitle: "人声轨音量"
            )
        }
        .studioCard(cornerRadius: 14, padding: 14)
    }

    private func bgmChannelCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(SingeePalette.bgmAccent)
                    .frame(width: 9, height: 9)

                Text("伴奏轨")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Text(IOSSessionStore.formatSignedDb(store.mixBgmGainDb))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)

                soloMuteButtons(
                    isSolo: store.soloTrack == .bgm,
                    isMuted: store.mixBgmMuted,
                    onSolo: { store.toggleSolo(.bgm) },
                    onMute: { store.toggleBgmMute() }
                )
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
                isEnabled: true,
                accessibilityId: "ios-slider-bgm-gain",
                accessibilityTitle: "伴奏轨音量"
            )

            if project.hasBgmInstrumental {
                Divider()
                    .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("原唱比例")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((store.mixOriginalVocalMix * 100).rounded()))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(SingeePalette.bgmAccent)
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
        }
        .studioCard(cornerRadius: 14, padding: 14)
    }

    private var alignmentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("人声与伴奏对齐", systemImage: "arrow.left.and.right")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(IOSSessionStore.formatSignedMs(store.mixAlignmentOffsetMs))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(SingeePalette.bgmAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(SingeePalette.bgmAccent.opacity(0.14), in: Capsule())
            }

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
                Button {
                    store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs - 10, immediate: true)
                } label: {
                    Text("-10 ms")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    store.updateMixAlignmentOffsetMs(0, immediate: true)
                } label: {
                    Text("归零")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs + 10, immediate: true)
                } label: {
                    Text("+10 ms")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .studioCard(cornerRadius: 14, padding: 14)
    }

    private func soloMuteButtons(
        isSolo: Bool,
        isMuted: Bool,
        onSolo: @escaping () -> Void,
        onMute: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Button("S", action: onSolo)
                .font(.caption.weight(.bold))
                .frame(width: 28, height: 28)
                .foregroundStyle(isSolo ? Color.white : Color.primary)
                .background(
                    isSolo ? SingeePalette.warnAmber : SingeePalette.insetBackground(colorScheme),
                    in: Circle()
                )
                .buttonStyle(.plain)
                .accessibilityLabel("独奏")

            Button("M", action: onMute)
                .font(.caption.weight(.bold))
                .frame(width: 28, height: 28)
                .foregroundStyle(isMuted ? Color.white : Color.primary)
                .background(
                    isMuted ? SingeePalette.dangerRed : SingeePalette.insetBackground(colorScheme),
                    in: Circle()
                )
                .buttonStyle(.plain)
                .accessibilityLabel("静音")
        }
    }

    // MARK: - Panel 2: AI Clean Studio (AI 净声)

    @ViewBuilder
    private func aiPanel(_ project: SingeeCore.ProjectSummary) -> some View {
        oneTapAIStudioCard(project)

        if project.hasBgm {
            aiActionCard(
                title: "去伴奏原唱",
                subtitle: "离线分离伴奏与原唱人声，完成后可在混音页自由调节原唱比例。",
                icon: "waveform.badge.minus",
                accent: SingeePalette.bgmAccent,
                badgeText: project.hasBgmInstrumental ? "已生成纯伴奏" : nil,
                badgeColor: SingeePalette.okGreen,
                actionTitle: project.hasBgmInstrumental ? "重新分离" : "开始分离",
                isDisabled: store.isSeparatingStem || store.isExporting,
                action: { store.separateSelectedProjectBgm() }
            )
        }

        aiActionCard(
            title: "人声净声提取",
            subtitle: project.hasBgm
                ? "声学回声消除 + AI 净噪，剥离外放伴奏串音与环境底噪。"
                : "48 kHz AI 人声深度净噪，保留清晰干声质感。",
            icon: "sparkles",
            accent: SingeePalette.vocalAccent,
            badgeText: cleanVocalBadgeText(for: project),
            badgeColor: SingeePalette.okGreen,
            actionTitle: project.hasCleanVocal ? "重新提取" : "提取净声",
            isDisabled: store.isCancellingEcho || store.isExporting,
            action: { store.extractCleanVocalForSelectedProject() }
        )

        HStack(spacing: 12) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.title3)
                .foregroundStyle(SingeePalette.bgmAccent)
                .frame(width: 36, height: 36)
                .background(SingeePalette.bgmAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("离线 AI 模型管理")
                        .font(.subheadline.weight(.semibold))
                    if store.pendingLicensePackCount > 0 {
                        Text("\(store.pendingLicensePackCount) 待确认")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(SingeePalette.warnAmber)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(SingeePalette.warnAmber.opacity(0.14), in: Capsule())
                    }
                }
                Text("管理去原唱与净噪本地模型包、许可与署名")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button("管理") {
                store.openModelPackSheet()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .studioCard(cornerRadius: 14, padding: 14)
    }

    private func oneTapAIStudioCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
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
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.stars")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(SingeePalette.vocalAccent)
                        .frame(width: 38, height: 38)
                        .background(SingeePalette.vocalAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("一键 AI 全处理")
                            .font(.subheadline.weight(.bold))
                        Text("去原唱 · 净声 · 自动修音配平")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                Button {
                    store.processAllAIForSelectedProject()
                } label: {
                    Label("开始一键 AI 全处理", systemImage: "wand.and.stars")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .disabled(store.isExporting)
            }
        }
        .studioCard(cornerRadius: 14, padding: 14)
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

    private func cleanVocalBadgeText(for project: SingeeCore.ProjectSummary) -> String? {
        if let echoRes = store.selectedProjectEchoResult, echoRes.detectedBleed {
            return String(format: "串音 -%.1f dB", echoRes.erleDb)
        }
        return project.hasCleanVocal ? "已生成净声" : nil
    }

    private func aiActionCard(
        title: String,
        subtitle: String,
        icon: String,
        accent: Color,
        badgeText: String?,
        badgeColor: Color,
        actionTitle: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(accent)
                .frame(width: 36, height: 36)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    if let badgeText {
                        Text(badgeText)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badgeColor.opacity(0.14), in: Capsule())
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button(actionTitle, action: action)
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDisabled)
        }
        .studioCard(cornerRadius: 14, padding: 14)
    }

    // MARK: - Panel 3: Vocal Auto-Tune & Studio Polish (修音)

    @ViewBuilder
    private var polishPanel: some View {
        let cfg = store.polishConfig
        let currentKeyLabel = IOSSessionStore.formatKeyLabel(
            root: cfg.keyRoot ?? store.selectedProjectPolishResult?.detectedKeyRootPitchClass,
            scale: cfg.keyManual ? cfg.scale : (store.selectedProjectPolishResult?.detectedScale ?? cfg.scale)
        )
        let presets: [(title: String, icon: String, preset: SingeeCore.VocalPolishPreset?)] = [
            ("原声", "waveform", nil),
            ("自然微修", "leaf.fill", .natural),
            ("流行 KTV", "music.mic", .popKtv),
            ("录音棚", "headphones", .studio),
            ("温暖民谣", "guitars.fill", .warmFolk),
            ("轻电音", "bolt.fill", .lightElectro),
        ]

        // 2x3 Tactile Preset Tile Grid
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("人声修音风格", systemImage: "tuningfork")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if store.isPolishingSelectedProject {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("渲染中…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else if cfg.enabled && cfg.preset == .custom {
                    Text("自定义参数")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(SingeePalette.vocalAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(SingeePalette.vocalAccent.opacity(0.14), in: Capsule())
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
                        VStack(spacing: 6) {
                            Image(systemName: item.icon)
                                .font(.body.weight(.semibold))
                            Text(item.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background(
                            isSelected ? SingeePalette.vocalAccent : SingeePalette.insetBackground(colorScheme),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    isSelected ? SingeePalette.vocalAccent : SingeePalette.cardBorder(colorScheme),
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isExporting)
                }
            }
        }
        .studioCard(cornerRadius: 14, padding: 14)

        // Key selector pill + Auto-balance & Manual Note Tuning
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("歌曲调性")
                        .font(.subheadline.weight(.semibold))
                    if let res = store.selectedProjectPolishResult {
                        Text(
                            String(
                                format: "音准偏差 %.0f¢ → %.0f¢",
                                res.medianAbsCentsBefore,
                                res.medianAbsCentsAfter
                            )
                        )
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(SingeePalette.okGreen)
                    }
                }

                Spacer()

                Menu {
                    Button("自动识别") {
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
                    HStack(spacing: 5) {
                        Text(cfg.keyManual ? currentKeyLabel : "自动 · \(currentKeyLabel)")
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(SingeePalette.insetBackground(colorScheme), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
                    )
                }
            }

            HStack(spacing: 10) {
                Button {
                    store.autoBalanceSelectedProjectLoudness()
                } label: {
                    Label("智能配平音量", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.bordered)
                .disabled(store.isPolishingSelectedProject || store.isExporting)

                Button {
                    store.openNoteTuningSheet()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "music.note.list")
                        Text(cfg.noteEdits.isEmpty ? "手动微调音符" : "微调音符(\(cfg.noteEdits.count))")
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.bordered)
                .tint(SingeePalette.vocalAccent)
                .disabled(store.isExporting)
            }
        }
        .studioCard(cornerRadius: 14, padding: 14)

        // 6 Polish Fader Sliders when enabled
        if cfg.enabled {
            VStack(alignment: .leading, spacing: 14) {
                polishFaderRow(
                    title: "修音强度",
                    accessibilityId: "ios-slider-pitch-amount",
                    value: Binding(
                        get: { Double(cfg.pitchAmount) },
                        set: { store.updatePolishSliders(pitchAmount: Float($0)) }
                    )
                )
                polishFaderRow(
                    title: "修音速度",
                    accessibilityId: "ios-slider-pitch-speed",
                    value: Binding(
                        get: { Double(cfg.pitchSpeed) },
                        set: { store.updatePolishSliders(pitchSpeed: Float($0)) }
                    )
                )
                polishFaderRow(
                    title: "清晰度与通透感",
                    accessibilityId: "ios-slider-clarity",
                    value: Binding(
                        get: { Double(cfg.clarity) },
                        set: { store.updatePolishSliders(clarity: Float($0)) }
                    )
                )
                polishFaderRow(
                    title: "人声空间混响",
                    accessibilityId: "ios-slider-polish-reverb",
                    value: Binding(
                        get: { Double(cfg.reverb) },
                        set: { store.updatePolishSliders(reverb: Float($0)) }
                    )
                )
                polishFaderRow(
                    title: "高音支撑",
                    subtitle: "高音发虚时自动托举音量并补充胸声厚度",
                    tint: SingeePalette.vocalAccent,
                    accessibilityId: "ios-slider-high-note-support",
                    value: Binding(
                        get: { Double(store.polishConfig.highNoteSupport) },
                        set: { store.updatePolishSliders(highNoteSupport: Float($0)) }
                    )
                )
                polishFaderRow(
                    title: "房间除闷",
                    subtitle: "剥离室内反射并动态消除 200–700 Hz 闷罐驻波",
                    tint: SingeePalette.bgmAccent,
                    accessibilityId: "ios-slider-room-clarity",
                    value: Binding(
                        get: { Double(store.polishConfig.roomClarity) },
                        set: { store.updatePolishSliders(roomClarity: Float($0)) }
                    )
                )
            }
            .studioCard(cornerRadius: 14, padding: 14)
        }
    }

    private func polishFaderRow(
        title: String,
        subtitle: String? = nil,
        tint: Color = SingeePalette.vocalAccent,
        accessibilityId: String,
        value: Binding<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int((value.wrappedValue * 100).rounded()))%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.primary)
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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

    // MARK: - Panel 4: Export & Share (导出)

    @ViewBuilder
    private func exportPanel(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导出格式")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 10) {
                exportFormatTile(
                    format: .m4a,
                    icon: "paperplane.fill",
                    subtitle: "AAC · 推荐分享"
                )
                exportFormatTile(
                    format: .wav,
                    icon: "waveform.circle.fill",
                    subtitle: "48 kHz 无损母带"
                )
            }

            HStack(spacing: 8) {
                exportSummaryChip(
                    label: "人声",
                    value: exportVocalStateLabel(for: project),
                    tint: SingeePalette.vocalAccent
                )
                if project.hasBgm {
                    exportSummaryChip(
                        label: "伴奏",
                        value: exportBgmStateLabel(for: project),
                        tint: SingeePalette.bgmAccent
                    )
                }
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
                .padding(.vertical, 5)
            }
            .buttonStyle(.borderedProminent)
            .tint(SingeePalette.vocalAccent)
            .disabled(store.isProcessing(projectID: project.projectId) || store.isExporting)

            if let notice = store.lastExportNotice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(SingeePalette.okGreen)
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .studioInset(cornerRadius: 10, padding: 10)
            }
        }
        .studioCard(cornerRadius: 14, padding: 14)

        if let exportedURL = store.lastExportedFileURL {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.badge.arrow.up.fill")
                        .font(.title3)
                        .foregroundStyle(SingeePalette.okGreen)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("导出文件已就绪")
                            .font(.subheadline.weight(.semibold))
                        Text(exportedURL.lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }

                ShareLink(item: exportedURL) {
                    Label("分享 / 存储导出文件", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.okGreen)
            }
            .studioCard(cornerRadius: 14, padding: 14)
        }
    }

    private func exportFormatTile(
        format: IOSExportFormat,
        icon: String,
        subtitle: String
    ) -> some View {
        let isSelected = store.selectedExportFormat == format
        return Button {
            store.selectedExportFormat = format
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isSelected ? SingeePalette.vocalAccent : Color.secondary)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(isSelected ? SingeePalette.vocalAccent : Color.secondary.opacity(0.45))
                }
                Text(format.shortLabel)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                isSelected
                    ? SingeePalette.vocalAccent.opacity(colorScheme == .dark ? 0.18 : 0.10)
                    : SingeePalette.insetBackground(colorScheme),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? SingeePalette.vocalAccent : SingeePalette.cardBorder(colorScheme),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(store.isExporting)
    }

    private func exportSummaryChip(label: String, value: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text("\(label)：\(value)")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(SingeePalette.insetBackground(colorScheme), in: Capsule())
    }

    private func exportVocalStateLabel(for project: SingeeCore.ProjectSummary) -> String {
        if store.mixVocalMuted { return "已静音" }
        if store.polishConfig.enabled && project.hasPolishedVocal { return "修音润色" }
        if store.mixUseCleanVocal && project.hasCleanVocal { return "净声提取" }
        return "原始干声"
    }

    private func exportBgmStateLabel(for project: SingeeCore.ProjectSummary) -> String {
        if store.mixBgmMuted { return "已静音" }
        if project.hasBgmInstrumental {
            let pct = Int((store.mixOriginalVocalMix * 100).rounded())
            return pct == 0 ? "纯伴奏" : "原唱 \(pct)%"
        }
        return "原伴奏"
    }
}

/// Searchable medium/large sheet displaying formatted take cards with swipe-to-rename and swipe-to-delete.
private struct IOSTakeLibrarySheet: View {
    let store: IOSSessionStore
    @Binding var searchQuery: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var pendingRenameProject: SingeeCore.ProjectSummary?
    @State private var renameDraft = ""
    @State private var pendingDeleteProject: SingeeCore.ProjectSummary?

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var filteredProjects: [SingeeCore.ProjectSummary] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.projects }
        return store.projects.filter { project in
            let raw = IOSSessionStore.projectTitle(project)
            let formatted = SingeeProjectTitleFormatter.displayTitle(raw)
            return raw.localizedCaseInsensitiveContains(query)
                || formatted.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filteredProjects.isEmpty {
                    ContentUnavailableView.search(text: searchQuery)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(SingeePalette.canvasBackground(colorScheme))
                } else {
                    List {
                        ForEach(filteredProjects, id: \.projectId) { project in
                            takeRow(project)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14))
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
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(SingeePalette.canvasBackground(colorScheme))
                }
            }
            .searchable(
                text: $searchQuery,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索作品名称…"
            )
            .navigationTitle("作品库（\(store.projects.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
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
        .preferredColorScheme(currentAppearance.preferredColorScheme)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func takeRow(_ project: SingeeCore.ProjectSummary) -> some View {
        let isSelected = store.selectedProjectID == project.projectId
        let displayTitle = SingeeProjectTitleFormatter.displayTitle(IOSSessionStore.projectTitle(project))
        let durationText = IOSSessionStore.formatDuration(ms: max(project.vocalDurationMs, project.bgmDurationMs))

        return Button {
            store.selectProject(id: project.projectId, reloadPlayer: true)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(SingeePalette.vocalAccent)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(durationText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(IOSSessionStore.formatCreatedAt(project.createdAt))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(project.accompanimentMode.iosShortLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if project.hasBgmInstrumental
                        || project.hasCleanVocal
                        || (project.hasPolishedVocal && project.usePolishedVocal)
                    {
                        HStack(spacing: 5) {
                            if project.hasBgmInstrumental {
                                takeBadge("纯伴奏", tint: SingeePalette.bgmAccent)
                            }
                            if project.hasCleanVocal {
                                takeBadge("净声", tint: SingeePalette.okGreen)
                            }
                            if project.hasPolishedVocal && project.usePolishedVocal {
                                takeBadge("已修音", tint: SingeePalette.vocalAccent)
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .studioCard(cornerRadius: 12, padding: 12)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? SingeePalette.vocalAccent : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func takeBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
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
