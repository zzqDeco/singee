// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI
import UIKit

/// Touch-first iOS 27 project library, non-destructive mixer, one-tap AI studio,
/// vocal polish controls, and native export/share workspace.
struct IOSProjectsView: View {
    let store: IOSSessionStore

    @State private var isScrubbing = false
    @State private var scrubDraftTime: Double = 0
    @State private var showAlignmentControls = false
    @State private var showPolishSection = true
    @State private var pendingRenameProject: SingeeCore.ProjectSummary?
    @State private var renameDraft = ""
    @State private var pendingDeleteProject: SingeeCore.ProjectSummary?

    var body: some View {
        NavigationStack {
            Group {
                if store.projects.isEmpty {
                    emptyStateView
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            projectSelectorStrip

                            if let project = store.selectedProject {
                                playbackBarCard(project)
                                oneTapAIBar(project)
                                vocalMixerCard(project)
                                if project.hasBgm {
                                    bgmMixerCard(project)
                                }
                                if store.hasUnsavedMixChanges {
                                    saveMixBar
                                }
                                polishSectionCard(project)
                                individualAIAndModelsCard(project)
                                exportCard(project)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .background(Color(uiColor: .systemGroupedBackground))
                }
            }
            .navigationTitle(selectedTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
                            Label("离线 AI 模型管理", systemImage: "sparkles.rectangle.stack")
                        }

                        Button {
                            store.reloadProjects()
                        } label: {
                            Label("刷新作品列表", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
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
                Text("将移除「\(IOSSessionStore.projectTitle(project))」及其录音文件，此操作不可撤销。")
            }
        }
    }

    private var selectedTitle: String {
        if let project = store.selectedProject {
            return IOSSessionStore.projectTitle(project)
        }
        return "作品"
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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: - Horizontal 1-Tap Project Selector

    private var projectSelectorStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(store.projects, id: \.projectId) { project in
                    let isSelected = store.selectedProjectID == project.projectId
                    Button {
                        store.selectProject(id: project.projectId, reloadPlayer: true)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(IOSSessionStore.projectTitle(project))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(IOSSessionStore.formatDuration(ms: max(project.vocalDurationMs, project.bgmDurationMs)))
                                    .font(.caption2.monospacedDigit())
                                Text("·")
                                Text(project.accompanimentMode.iosShortLabel)
                                    .font(.caption2)
                            }
                            .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background(
                            isSelected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Playback & Scrubber Bar

    private func playbackBarCard(_ project: SingeeCore.ProjectSummary) -> some View {
        let displayedTime = isScrubbing ? scrubDraftTime : store.playbackTime
        let safeDuration = max(store.playbackDuration, 0.1)

        return VStack(spacing: 10) {
            Slider(
                value: Binding(
                    get: { min(max(displayedTime, 0), safeDuration) },
                    set: { scrubDraftTime = $0 }
                ),
                in: 0...safeDuration,
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing {
                        store.seekPlayback(to: scrubDraftTime)
                    }
                }
            )

            HStack {
                Text(IOSSessionStore.formatDuration(seconds: displayedTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(IOSSessionStore.formatDuration(seconds: store.playbackDuration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                Button {
                    store.togglePlayback()
                } label: {
                    Label(store.isPlaying ? "暂停" : "试听", systemImage: store.isPlaying ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    store.stopPlayback()
                } label: {
                    Image(systemName: "stop.fill")
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("停止播放")

                if store.polishConfig.enabled && project.hasPolishedVocal {
                    Toggle(
                        isOn: Binding(
                            get: { store.isComparingDryVocal },
                            set: { store.setComparingDryVocal($0) }
                        )
                    ) {
                        Text("原声对比")
                            .font(.caption.weight(.semibold))
                    }
                    .toggleStyle(.button)
                    .tint(.orange)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - One-Tap AI Bar

    private func oneTapAIBar(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.isAnyAIBusyForSelectedProject {
                HStack {
                    Text(store.selectedProjectAIStatusText)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Button("取消") {
                        store.cancelAllAIForSelectedProject()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                }
                if store.isPolishingSelectedProject {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ProgressView(value: store.selectedProjectAIProgress, total: 1.0)
                }
            } else {
                Button {
                    store.processAllAIForSelectedProject()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "wand.and.stars")
                        Text("一键 AI 处理（去原唱 · 净声 · 修音配平）")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isExporting)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Vocal & BGM Mixer Cards

    private func vocalMixerCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("人声轨", systemImage: "mic.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(IOSSessionStore.formatSignedDb(store.mixVocalGainDb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                soloMuteButtons(
                    isSolo: store.soloTrack == .vocal,
                    isMuted: store.mixVocalMuted,
                    onSolo: { store.toggleSolo(.vocal) },
                    onMute: { store.toggleVocalMute() }
                )
            }

            Slider(
                value: Binding(
                    get: { min(max(store.mixVocalGainDb, IOSSessionStore.minMixGainDb), IOSSessionStore.maxMixGainDb) },
                    set: { store.updateMixVocalGainDb($0) }
                ),
                in: IOSSessionStore.minMixGainDb...IOSSessionStore.maxMixGainDb,
                step: 0.5
            )

            if project.hasCleanVocal {
                Toggle(
                    "使用净声提取人声",
                    isOn: Binding(
                        get: { store.mixUseCleanVocal },
                        set: { store.updateMixUseCleanVocal($0) }
                    )
                )
                .font(.footnote)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func bgmMixerCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("伴奏轨", systemImage: "music.note")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(IOSSessionStore.formatSignedDb(store.mixBgmGainDb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                soloMuteButtons(
                    isSolo: store.soloTrack == .bgm,
                    isMuted: store.mixBgmMuted,
                    onSolo: { store.toggleSolo(.bgm) },
                    onMute: { store.toggleBgmMute() }
                )
            }

            Slider(
                value: Binding(
                    get: { min(max(store.mixBgmGainDb, IOSSessionStore.minMixGainDb), IOSSessionStore.maxMixGainDb) },
                    set: { store.updateMixBgmGainDb($0) }
                ),
                in: IOSSessionStore.minMixGainDb...IOSSessionStore.maxMixGainDb,
                step: 0.5
            )

            if project.hasBgmInstrumental {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("伴奏原唱比例")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((store.mixOriginalVocalMix * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.mixOriginalVocalMix },
                            set: { store.updateMixOriginalVocalMix($0) }
                        ),
                        in: 0...1
                    )
                }
            }

            DisclosureGroup(
                "人声与伴奏对齐（\(IOSSessionStore.formatSignedMs(store.mixAlignmentOffsetMs))）",
                isExpanded: $showAlignmentControls
            ) {
                VStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: {
                                min(
                                    max(store.mixAlignmentOffsetMs, IOSSessionStore.minAlignmentOffsetMs),
                                    IOSSessionStore.maxAlignmentOffsetMs
                                )
                            },
                            set: { store.updateMixAlignmentOffsetMs($0) }
                        ),
                        in: IOSSessionStore.minAlignmentOffsetMs...IOSSessionStore.maxAlignmentOffsetMs,
                        step: 1
                    )

                    HStack(spacing: 10) {
                        Button("-10 ms") {
                            store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs - 10, immediate: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("归零") {
                            store.updateMixAlignmentOffsetMs(0, immediate: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("+10 ms") {
                            store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs + 10, immediate: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.top, 6)
            }
            .font(.footnote)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
                .background(isSolo ? Color.orange : Color(uiColor: .tertiarySystemFill), in: Circle())
                .buttonStyle(.plain)

            Button("M", action: onMute)
                .font(.caption.weight(.bold))
                .frame(width: 28, height: 28)
                .foregroundStyle(isMuted ? Color.white : Color.primary)
                .background(isMuted ? Color.red : Color(uiColor: .tertiarySystemFill), in: Circle())
                .buttonStyle(.plain)
        }
    }

    private var saveMixBar: some View {
        Button {
            store.saveSelectedProjectMix()
        } label: {
            Label("保存当前混音参数", systemImage: "square.and.arrow.down")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.green)
    }

    // MARK: - Vocal Auto-Tune & Studio Polish Section

    private func polishSectionCard(_ project: SingeeCore.ProjectSummary) -> some View {
        let cfg = store.polishConfig
        let currentKeyLabel = IOSSessionStore.formatKeyLabel(
            root: cfg.keyRoot ?? store.selectedProjectPolishResult?.detectedKeyRootPitchClass,
            scale: cfg.keyManual ? cfg.scale : (store.selectedProjectPolishResult?.detectedScale ?? cfg.scale)
        )
        let presets: [(String, SingeeCore.VocalPolishPreset?)] = [
            ("原声", nil),
            ("自然微修", .natural),
            ("流行 KTV", .popKtv),
            ("录音棚", .studio),
            ("温暖民谣", .warmFolk),
            ("轻电音", .lightElectro),
        ]

        return DisclosureGroup(isExpanded: $showPolishSection) {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(presets, id: \.0) { label, preset in
                            let selected: Bool = if let preset {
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
                                Text(label)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .background(
                                        selected ? Color.accentColor : Color(uiColor: .tertiarySystemFill),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isExporting)
                        }
                    }
                }

                HStack {
                    Text("歌曲调性")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
                        HStack(spacing: 4) {
                            Text(cfg.keyManual ? currentKeyLabel : "自动（\(currentKeyLabel)）")
                                .font(.footnote.weight(.medium))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                }

                if cfg.enabled {
                    polishSliderRow(
                        title: "修音强度",
                        value: Binding(
                            get: { Double(cfg.pitchAmount) },
                            set: { store.updatePolishSliders(pitchAmount: Float($0)) }
                        )
                    )
                    polishSliderRow(
                        title: "修音速度",
                        value: Binding(
                            get: { Double(cfg.pitchSpeed) },
                            set: { store.updatePolishSliders(pitchSpeed: Float($0)) }
                        )
                    )
                    polishSliderRow(
                        title: "清晰度与通透感",
                        value: Binding(
                            get: { Double(cfg.clarity) },
                            set: { store.updatePolishSliders(clarity: Float($0)) }
                        )
                    )
                    polishSliderRow(
                        title: "人声空间混响",
                        value: Binding(
                            get: { Double(cfg.reverb) },
                            set: { store.updatePolishSliders(reverb: Float($0)) }
                        )
                    )
                }

                HStack(spacing: 10) {
                    Button {
                        store.autoBalanceSelectedProjectLoudness()
                    } label: {
                        Label("智能配平音量", systemImage: "slider.horizontal.3")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isPolishingSelectedProject || store.isExporting)

                    Button {
                        store.openNoteTuningSheet()
                    } label: {
                        Label("手动微调音符", systemImage: "music.note.list")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isExporting)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack {
                Label("修音与音色", systemImage: "tuningfork")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if cfg.enabled {
                    Text(currentKeyLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func polishSliderRow(title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: 0...1)
        }
    }

    // MARK: - Individual AI & Model Pack Buttons

    private func individualAIAndModelsCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("单独处理与模型管理")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 8) {
                if project.hasBgm {
                    Button {
                        store.separateSelectedProjectBgm()
                    } label: {
                        Text("去伴奏原唱")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isSeparatingStem || store.isExporting)
                }

                Button {
                    store.extractCleanVocalForSelectedProject()
                } label: {
                    Text("人声净声提取")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(store.isCancellingEcho || store.isExporting)

                Button {
                    store.openModelPackSheet()
                } label: {
                    Text(store.pendingLicensePackCount > 0 ? "模型(待确认)" : "模型管理")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Export & Native ShareLink Card

    private func exportCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导出与分享")
                .font(.subheadline.weight(.semibold))

            Picker(
                "导出格式",
                selection: Binding(
                    get: { store.selectedExportFormat },
                    set: { store.selectedExportFormat = $0 }
                )
            ) {
                ForEach(IOSExportFormat.allCases) { format in
                    Text(format.title).tag(format)
                }
            }
            .pickerStyle(.segmented)
            .disabled(store.isExporting)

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
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isProcessing(projectID: project.projectId) || store.isExporting)

            if let notice = store.lastExportNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let exportedURL = store.lastExportedFileURL {
                ShareLink(item: exportedURL) {
                    Label("分享 / 存储导出文件", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Touch-friendly iOS 27 note tuning sheet: scrollable note capsules with name & cent deviation,
/// plus bottom controls to cycle `自动 / 拉平 / 保留原味`, nudge `-1 / +1` semitone, audition, or reset.
struct IOSNoteTuningSheet: View {
    let store: IOSSessionStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedNoteID: UInt32?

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
            .background(Color(uiColor: .systemGroupedBackground))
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

                        Button {
                            store.redoNoteEdit()
                        } label: {
                            Image(systemName: "arrow.uturn.forward")
                        }
                        .disabled(!store.canRedoNoteEdit)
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
        .onAppear {
            if selectedNoteID == nil {
                selectedNoteID = notes.first?.noteId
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
                .font(.caption.monospacedDigit())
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
        } else if notes.isEmpty {
            ContentUnavailableView(
                "未检测到明显旋律音符",
                systemImage: "waveform.path",
                description: Text("请确认录音包含清晰人声后再试。")
            )
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 10) {
                    ForEach(notes, id: \.noteId) { note in
                        noteCapsuleCard(note)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func noteCapsuleCard(_ note: SingeeCore.DetectedVocalNote) -> some View {
        let isSelected = selectedNote?.noteId == note.noteId
        let tint = capsuleColor(for: note)
        let targetName = IOSSessionStore.formatMidiNoteName(note.effectiveTargetMidi)
        let diffCents = Int(((Double(note.effectiveTargetMidi) - Double(note.medianMidi)) * 100.0).rounded())
        let centText = "\(diffCents >= 0 ? "+" : "")\(diffCents)¢"
        let durationMs = max(0, note.endMs - note.startMs)
        let cardWidth = min(max(CGFloat(durationMs / 12.0), 76), 150)

        return Button {
            selectedNoteID = note.noteId
        } label: {
            VStack(spacing: 6) {
                Text(modeShortLabel(note.mode))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.22), in: Capsule())

                Text(targetName)
                    .font(.title3.weight(.bold).monospacedDigit())

                Text(centText)
                    .font(.caption.monospacedDigit())
                    .opacity(0.9)

                Text(IOSSessionStore.formatDuration(ms: UInt64(max(0, note.startMs))))
                    .font(.caption2.monospacedDigit())
                    .opacity(0.75)
            }
            .foregroundStyle(.white)
            .frame(width: cardWidth, height: 118)
            .background(tint.opacity(isSelected ? 0.95 : 0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isSelected ? Color.primary : Color.clear, lineWidth: 2.5)
            )
            .scaleEffect(isSelected ? 1.04 : 1.0)
            .animation(.snappy(duration: 0.16), value: isSelected)
        }
        .buttonStyle(.plain)
    }

    private var bottomControlBar: some View {
        VStack(spacing: 12) {
            if let note = selectedNote {
                let currentOffset = note.effectiveTargetMidi - note.autoTargetMidi

                HStack(spacing: 10) {
                    Button {
                        let nextOffset = max(-24, currentOffset - 1)
                        let nextMode: SingeeCore.NoteEditMode = note.mode == .bypass ? .auto : note.mode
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
                        Text(modeLongLabel(note.mode))
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(capsuleColor(for: note))

                    Button {
                        let nextOffset = min(24, currentOffset + 1)
                        let nextMode: SingeeCore.NoteEditMode = note.mode == .bypass ? .auto : note.mode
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
                        store.seekAndAudition(at: max(0, (note.startMs - 150) / 1_000.0))
                    } label: {
                        Label(store.isPlaying ? "暂停" : "从此处试听", systemImage: store.isPlaying ? "pause.fill" : "play.fill")
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button("重置全部", role: .destructive) {
                        store.resetAllNoteEdits()
                    }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.bordered)
                    .disabled(store.polishConfig.noteEdits.isEmpty)
                }
            } else {
                Text("暂无可编辑音符")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private func capsuleColor(for note: SingeeCore.DetectedVocalNote) -> Color {
        switch note.mode {
        case .auto:
            return note.chromaticPreserved ? .teal : .accentColor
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
