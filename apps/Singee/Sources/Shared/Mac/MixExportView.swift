// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI
import UniformTypeIdentifiers

/// Unified, calm macOS 27 project studio: compact searchable take list on the left,
/// centered single-flow editor on the right (Header & Export -> Waveform Player ->
/// One-Tap Smart Optimize -> Vocal Style -> Volume & Alignment, with automatic mix saving).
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
    @State private var isTrimMode = false
    @State private var showVinylExportSheet = false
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
                .frame(width: 248)

            Divider()

            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(SingeePalette.canvasBackground(colorScheme))
        .navigationTitle(L10n.tr("mac.projects.nav_title"))
        .onAppear {
            syncProjectViewState(for: store.selectedProject)
        }
        .onChange(of: store.selectedProjectID) { _, _ in
            syncProjectViewState(for: store.selectedProject)
        }
        .alert(
            L10n.tr("mac.projects.delete_alert.title"),
            isPresented: Binding(
                get: { pendingDeleteProject != nil },
                set: { if !$0 { pendingDeleteProject = nil } }
            ),
            presenting: pendingDeleteProject
        ) { project in
            Button(L10n.tr("mac.projects.action.move_to_trash"), role: .destructive) {
                store.deleteProject(id: project.projectId)
                pendingDeleteProject = nil
            }
            Button(L10n.tr("mac.common.cancel"), role: .cancel) {
                pendingDeleteProject = nil
            }
        } message: { project in
            Text(
                L10n.fmt(
                    "mac.projects.delete_alert.message",
                    SingeeProjectTitleFormatter.displayTitle(SingeeSessionStore.projectTitle(project))
                )
            )
        }
        .alert(
            L10n.tr("mac.projects.rename_alert.title"),
            isPresented: Binding(
                get: { pendingRenameProject != nil },
                set: { if !$0 { pendingRenameProject = nil } }
            ),
            presenting: pendingRenameProject
        ) { project in
            TextField(L10n.tr("mac.projects.rename_alert.placeholder"), text: $renameDraft)
            Button(L10n.tr("mac.common.save")) {
                if store.renameProject(id: project.projectId, newName: renameDraft) {
                    pendingRenameProject = nil
                }
            }
            Button(L10n.tr("mac.common.cancel"), role: .cancel) {
                pendingRenameProject = nil
            }
        } message: { _ in
            Text(L10n.tr("mac.projects.rename_alert.message"))
        }
        .sheet(
            isPresented: Binding(
                get: { store.showNoteTuningSheet },
                set: { store.showNoteTuningSheet = $0 }
            )
        ) {
            NoteTuningSheet(store: store)
                .preferredColorScheme(appearanceMode.preferredColorScheme)
                .environment(\.locale, SingeeLocaleController.shared.activeLocale)
        }
        .sheet(isPresented: $showVinylExportSheet) {
            MacVinylVideoExportSheet(store: store)
                .preferredColorScheme(appearanceMode.preferredColorScheme)
                .environment(\.locale, SingeeLocaleController.shared.activeLocale)
        }
    }

    // MARK: - Left Project Library

    private var projectListColumn: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text(L10n.tr("mac.tab.projects"))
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
                    .help(L10n.tr("mac.projects.list.refresh_help"))
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextField(L10n.tr("mac.projects.list.search_placeholder"), text: $searchQuery)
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
                        .help(L10n.tr("mac.projects.list.clear_search"))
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
                    Label(L10n.tr("mac.projects.empty.title"), systemImage: "waveform")
                } description: {
                    Text(L10n.tr("mac.projects.empty.description"))
                } actions: {
                    Button(L10n.tr("mac.projects.empty.go_record")) {
                        store.selectTab(.record)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.vocalAccent)
                    .controlSize(.small)
                }
            } else if filteredProjects.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("mac.projects.search_empty.title"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Button(L10n.tr("mac.projects.list.clear_search")) {
                        searchQuery = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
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
                .frame(width: 3, height: 30)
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
            .accessibilityLabel(L10n.tr("mac.projects.row.more_actions"))
        }
        .padding(.leading, 5)
        .padding(.trailing, 5)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isSelected
                        ? SingeePalette.vocalAccent.opacity(colorScheme == .dark ? 0.16 : 0.10)
                        : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? SingeePalette.vocalAccent.opacity(0.38) : Color.clear,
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
        Button(L10n.tr("mac.projects.action.rename")) {
            beginRename(project)
        }
        .disabled(store.exportingProjectID == project.projectId)

        Button(L10n.tr("mac.projects.action.reveal_in_finder")) {
            store.revealProjectInFinder(id: project.projectId)
        }

        Divider()

        Button(L10n.tr("mac.projects.action.move_to_trash"), role: .destructive) {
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
        let statusTag: (String, Color)? = if project.hasPolishedVocal && project.usePolishedVocal {
            (L10n.tr("mac.projects.badge.polished"), SingeePalette.vocalAccent)
        } else if project.hasCleanVocal {
            (L10n.tr("mac.projects.badge.cleaned"), SingeePalette.bgmAccent)
        } else if project.hasBgmInstrumental {
            (L10n.tr("mac.bgm.instrumental_badge"), SingeePalette.okGreen)
        } else {
            nil
        }

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? SingeePalette.vocalAccent : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Text(SingeeSessionStore.formatDuration(ms: totalMs))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 5) {
                Text("\(Self.compactDate(project.createdAt)) · \(project.accompanimentMode.localizedShortLabel)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 2)

                if processing {
                    ProgressView()
                        .controlSize(.mini)
                } else if let (label, tint) = statusTag {
                    compactBadge(label, tint: tint)
                }
            }
        }
    }

    // MARK: - Right Unified Project Studio

    private var detailColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let project = store.selectedProject {
                    projectHeader(project)
                    playbackStageCard(project)
                    if project.hasBgm {
                        aiSummaryBar(project)
                    }
                    vocalPolishCard(project)
                    tracksCard(project)
                } else {
                    ContentUnavailableView(
                        L10n.tr("mac.projects.select_empty.title"),
                        systemImage: "music.note",
                        description: Text(L10n.tr("mac.projects.select_empty.description"))
                    )
                    .frame(maxWidth: .infinity, minHeight: 420)
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    // MARK: - Header Toolbar (Title, Metadata & Integrated Export)

    private func projectHeader(_ project: SingeeCore.ProjectSummary) -> some View {
        let rawTitle = SingeeSessionStore.projectTitle(project)
        let displayTitle = SingeeProjectTitleFormatter.displayTitle(rawTitle)
        let totalMs = max(project.vocalDurationMs, project.bgmDurationMs)
        let isProcessing = store.isProcessing(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId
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

        let metadataParts: [String] = [
            Self.compactDate(project.createdAt),
            SingeeSessionStore.formatDuration(ms: totalMs),
            "\(project.sampleRateHz / 1_000) kHz",
            detectedKeyLabel,
        ].compactMap { $0 }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(displayTitle)
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityIdentifier("label-project-title")
                            .onTapGesture(count: 2) {
                                beginRename(project)
                            }
                            .help(L10n.tr("mac.projects.header.double_click_rename"))

                        Button {
                            beginRename(project)
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .disabled(isExportingThis)
                        .accessibilityIdentifier("btn-rename-project")
                        .accessibilityLabel(L10n.tr("mac.projects.rename_alert.title"))
                        .help(L10n.tr("mac.projects.rename_alert.title"))
                    }

                    Text(metadataParts.joined(separator: " · "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(minWidth: 0, alignment: .leading)

                Spacer(minLength: 8)

                Button {
                    store.revealProjectInFinder(id: project.projectId)
                } label: {
                    Image(systemName: "folder")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L10n.tr("mac.projects.action.reveal_in_finder"))
                .help(L10n.tr("mac.projects.header.reveal_bundle_help"))

                Button(role: .destructive) {
                    pendingDeleteProject = project
                } label: {
                    Image(systemName: "trash")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.borderless)
                .disabled(isProcessing)
                .accessibilityIdentifier("btn-delete-project")
                .accessibilityLabel(L10n.tr("mac.projects.action.move_to_trash"))
                .help(
                    isProcessing
                        ? L10n.tr("mac.projects.header.delete_busy_help")
                        : L10n.tr("mac.projects.header.delete_help")
                )

                Divider()
                    .frame(height: 18)

                Picker(L10n.tr("mac.projects.export.format_picker"), selection: exportFormatBinding) {
                    ForEach(MacExportFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 176)
                .disabled(isProcessing || store.isExporting)

                Button {
                    showVinylExportSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "opticaldisc.fill")
                        Text(L10n.tr("shared.vinyl.button"))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(isProcessing || store.isExporting || store.isExportingVinylVideo)
                .accessibilityIdentifier("btn-open-vinyl-export")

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
                        Text(
                            isExportingThis
                                ? L10n.tr("mac.projects.export.exporting")
                                : L10n.tr("mac.projects.export.action")
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .controlSize(.regular)
                .disabled(isProcessing || store.isExporting || store.isExportingVinylVideo)
                .accessibilityIdentifier("btn-export")
            }

            if let notice = store.lastExportNotice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(SingeePalette.okGreen)
                        .font(.caption)
                    Text(notice)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if store.lastExportedURL != nil {
                        Button(L10n.tr("mac.projects.action.reveal_in_finder")) {
                            store.revealLastExportInFinder()
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    }
                }
            }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    // MARK: - Section 1: Clean Waveform Player Card

    private func playbackStageCard(_ project: SingeeCore.ProjectSummary) -> some View {
        let total = max(store.playbackDuration.isFinite ? store.playbackDuration : 0, 0)
        let displayedTime = min(max(isScrubbing ? scrubDraftTime : store.playbackTime, 0), max(total, 0))
        let vocalAudible = (store.soloTrack == .none) ? !store.mixVocalMuted : (store.soloTrack == .vocal)
        let bgmAudible = project.hasBgm
            && ((store.soloTrack == .none) ? !store.mixBgmMuted : (store.soloTrack == .bgm))
        let isEcho = store.isCancellingEcho(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId
        let abEnabled = !(isEcho || isExportingThis) && store.polishConfig.enabled && project.hasPolishedVocal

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
                trimStartSec: store.mixTrimStartSec,
                trimEndSec: store.mixTrimEndSec,
                isTrimEditing: isTrimMode,
                onChangeTrim: { startSec, endSec in
                    store.updateTrimRange(startSec: startSec, endSec: endSec, commit: false)
                },
                onCommitTrim: { startSec, endSec in
                    store.updateTrimRange(startSec: startSec, endSec: endSec, commit: true)
                },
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

            HStack(spacing: 10) {
                Button {
                    store.togglePlayback()
                } label: {
                    Image(systemName: store.isPlaying ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(SingeePalette.vocalAccent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("btn-play-toggle")
                .accessibilityLabel(store.isPlaying ? L10n.tr("mac.common.pause") : L10n.tr("mac.common.play"))
                .help(store.isPlaying ? L10n.tr("mac.common.pause") : L10n.tr("mac.common.play"))

                Button {
                    isScrubbing = false
                    scrubDraftTime = 0
                    store.stopPlayback()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(SingeePalette.insetBackground(colorScheme), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!store.isPlaying && displayedTime <= 0.01)
                .opacity((!store.isPlaying && displayedTime <= 0.01) ? 0.42 : 1.0)
                .accessibilityIdentifier("btn-stop-playback")
                .accessibilityLabel(L10n.tr("mac.common.stop"))
                .help(L10n.tr("mac.playback.stop_help"))

                Text(
                    "\(SingeeSessionStore.formatDuration(seconds: displayedTime)) / \(SingeeSessionStore.formatDuration(seconds: total))"
                )
                .font(.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("label-playback-time")

                if store.hasActiveTrim && !isTrimMode {
                    let clipDur = max(0, store.effectiveTrimEndSec - store.mixTrimStartSec)
                    Text(L10n.fmt("shared.trim.badge_active", SingeeSessionStore.formatDuration(seconds: clipDur)))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(SingeePalette.warnAmber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(SingeePalette.warnAmber.opacity(0.14), in: Capsule())
                }

                Spacer(minLength: 8)

                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        isTrimMode.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "scissors")
                            .font(.caption2.weight(.semibold))
                        Text(isTrimMode ? L10n.tr("shared.trim.done") : L10n.tr("shared.trim.button"))
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(
                        isTrimMode
                            ? Color.white
                            : (store.hasActiveTrim ? SingeePalette.warnAmber : Color.secondary)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        isTrimMode
                            ? SingeePalette.warnAmber
                            : (store.hasActiveTrim
                                ? SingeePalette.warnAmber.opacity(0.14)
                                : SingeePalette.insetBackground(colorScheme)),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(total <= 0.25 || isExportingThis || store.isExportingVinylVideo)
                .accessibilityIdentifier("btn-toggle-trim")

                Button {
                    store.setComparingDryVocal(!store.isComparingDryVocal)
                } label: {
                    HStack(spacing: 4) {
                        if store.isComparingDryVocal {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 5.5, height: 5.5)
                        }
                        Text(
                            store.isComparingDryVocal
                                ? L10n.tr("mac.projects.ab.comparing")
                                : L10n.tr("mac.projects.ab.compare")
                        )
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(
                        store.isComparingDryVocal
                            ? Color.white
                            : (abEnabled ? SingeePalette.warnAmber : Color.secondary)
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        store.isComparingDryVocal
                            ? SingeePalette.warnAmber
                            : (abEnabled
                                ? SingeePalette.warnAmber.opacity(0.14)
                                : SingeePalette.insetBackground(colorScheme)),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(!abEnabled)
                .opacity(abEnabled ? 1.0 : 0.45)
                .accessibilityIdentifier("btn-ab-dry-compare")
                .help(L10n.tr("mac.projects.ab.help"))
            }

            if isTrimMode && total > 0.25 {
                let effectiveEnd = store.effectiveTrimEndSec
                let clipDur = max(0, effectiveEnd - store.mixTrimStartSec)
                HStack(spacing: 8) {
                    Text("\(L10n.tr("shared.trim.start_label")) \(SingeeSessionStore.formatDuration(seconds: store.mixTrimStartSec))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("→")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text("\(L10n.tr("shared.trim.end_label")) \(SingeeSessionStore.formatDuration(seconds: effectiveEnd))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("· \(L10n.tr("shared.trim.duration_label")) \(SingeeSessionStore.formatDuration(seconds: clipDur))")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(SingeePalette.warnAmber)

                    Spacer(minLength: 6)

                    Button(L10n.tr("shared.trim.set_start")) {
                        let newStart = min(displayedTime, max(0, effectiveEnd - 0.25))
                        store.updateTrimRange(startSec: newStart, endSec: store.mixTrimEndSec, commit: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button(L10n.tr("shared.trim.set_end")) {
                        let newEnd = max(displayedTime, min(total, store.mixTrimStartSec + 0.25))
                        store.updateTrimRange(startSec: store.mixTrimStartSec, endSec: newEnd, commit: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button(L10n.tr("shared.trim.preview")) {
                        store.previewTrimRange()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button(L10n.tr("shared.trim.reset")) {
                        store.resetTrimRange()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!store.hasActiveTrim)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    SingeePalette.insetBackground(colorScheme),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }
        }
        .studioCard(cornerRadius: 16, padding: 14)
    }

    // MARK: - Section 2: One-Tap Smart Optimize Bar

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
                        return (
                            L10n.fmt("mac.projects.ai.both_progress", String(sepPct), String(echoPct)),
                            (store.stemProgress + store.echoProgress) / 2.0
                        )
                    } else if isSep {
                        return (
                            store.stemStatusText.isEmpty
                                ? L10n.tr("mac.projects.ai.separating_default")
                                : store.stemStatusText,
                            store.stemProgress
                        )
                    } else if isEcho {
                        return (
                            store.echoStatusText.isEmpty
                                ? L10n.tr("mac.projects.ai.extracting_default")
                                : store.echoStatusText,
                            store.echoProgress
                        )
                    } else {
                        return (L10n.tr("mac.projects.ai.polishing_default"), nil)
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
                let alreadyProcessed = project.hasBgmInstrumental || project.hasCleanVocal || project.hasPolishedVocal
                let otherAIBusy = store.isSeparatingStem || store.isCancellingEcho

                HStack(spacing: 12) {
                    Image(systemName: "wand.and.stars")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(SingeePalette.vocalAccent)
                        .frame(width: 34, height: 34)
                        .background(SingeePalette.vocalAccent.opacity(0.12), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("mac.projects.ai.title"))
                            .font(.subheadline.weight(.semibold))
                        Text(
                            store.supportsCoreAI
                                ? L10n.tr("mac.projects.ai.subtitle_coreai")
                                : L10n.tr("mac.projects.ai.subtitle_dsp")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button(
                        alreadyProcessed
                            ? L10n.tr("mac.projects.ai.reoptimize")
                            : L10n.tr("mac.projects.ai.optimize")
                    ) {
                        store.requestProcessAllAIForSelectedProject()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(alreadyProcessed ? SingeePalette.bgmAccent : SingeePalette.vocalAccent)
                    .controlSize(.small)
                    .disabled(store.exportingProjectID == project.projectId || otherAIBusy)
                    .accessibilityIdentifier("btn-ai-process-all")
                    .help(
                        otherAIBusy
                            ? L10n.tr("mac.projects.ai.other_busy_help")
                            : L10n.tr("mac.projects.ai.optimize_help")
                    )
                }
            }
        }
        .studioCard(cornerRadius: 16, padding: 13)
    }

    // MARK: - Section 3: Clean Vocal Style & Collapsible Fine-Tuning

    private func vocalPolishCard(_ project: SingeeCore.ProjectSummary) -> some View {
        let isEcho = store.isCancellingEcho(projectID: project.projectId)
        let isExportingThis = store.exportingProjectID == project.projectId
        let isDisabled = isEcho || isExportingThis
        let cfg = store.polishConfig
        let isPolishing = store.isPolishing(projectID: project.projectId)
        let detectedRoot = cfg.keyRoot ?? store.selectedProjectPolishResult?.detectedKeyRootPitchClass
        let detectedScale = cfg.keyManual
            ? cfg.scale
            : (store.selectedProjectPolishResult?.detectedScale ?? cfg.scale)
        let keyLabel = SingeeSessionStore.formatKeyLabel(
            root: detectedRoot,
            scale: detectedScale
        )
        let isAutoPending = (detectedScale != .chromatic && detectedRoot == nil)
        let presets: [(title: String, id: String, preset: SingeeCore.VocalPolishPreset?)] = [
            (L10n.tr("mac.polish.preset.off"), "btn-preset-off", nil),
            (L10n.tr("mac.polish.preset.natural"), "btn-preset-natural", .natural),
            (L10n.tr("mac.polish.preset.pop_ktv"), "btn-preset-pop-ktv", .popKtv),
            (L10n.tr("mac.polish.preset.studio"), "btn-preset-studio", .studio),
            (L10n.tr("mac.polish.preset.warm_folk"), "btn-preset-warm-folk", .warmFolk),
            (L10n.tr("mac.polish.preset.light_electro"), "btn-preset-light-electro", .lightElectro),
        ]

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(L10n.tr("mac.polish.title"))
                    .font(.subheadline.weight(.semibold))

                if cfg.enabled && cfg.preset == .custom {
                    compactBadge(L10n.tr("mac.polish.custom_badge"), tint: SingeePalette.vocalAccent)
                }

                if isPolishing {
                    ProgressView()
                        .controlSize(.mini)
                }

                if let res = store.selectedProjectPolishResult, cfg.enabled {
                    compactBadge(
                        L10n.fmt(
                            "mac.polish.pitch_stats",
                            String(format: "%.0f", res.medianAbsCentsBefore),
                            String(format: "%.0f", res.medianAbsCentsAfter)
                        ),
                        tint: SingeePalette.okGreen
                    )
                }

                Spacer(minLength: 4)

                let keyMenuTitle: String = if cfg.keyManual {
                    keyLabel
                } else if isAutoPending {
                    L10n.tr("mac.polish.key.auto_detect_short")
                } else {
                    L10n.fmt("mac.polish.key.auto_prefix", keyLabel)
                }

                HStack(spacing: 4) {
                    Menu {
                        Button(L10n.tr("mac.polish.key.auto_detect")) {
                            store.updatePolishKey(root: nil, scale: .major, manual: false)
                        }
                        Button(L10n.tr("mac.polish.key.chromatic_unlimited")) {
                            store.updatePolishKey(root: 0, scale: .chromatic, manual: true)
                        }
                        Divider()
                        Menu(L10n.tr("mac.polish.key.major_menu")) {
                            ForEach(0..<12, id: \.self) { pc in
                                Button(L10n.fmt("mac.polish.key.major_name", SingeeSessionStore.pitchClassNames[pc])) {
                                    store.updatePolishKey(root: UInt8(pc), scale: .major, manual: true)
                                }
                            }
                        }
                        Menu(L10n.tr("mac.polish.key.minor_menu")) {
                            ForEach(0..<12, id: \.self) { pc in
                                Button(L10n.fmt("mac.polish.key.minor_name", SingeeSessionStore.pitchClassNames[pc])) {
                                    store.updatePolishKey(root: UInt8(pc), scale: .minor, manual: true)
                                }
                            }
                        }
                    } label: {
                        Text(keyMenuTitle)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(isDisabled)
                    .accessibilityIdentifier("menu-polish-key")
                    .help(L10n.tr("mac.polish.key.help"))

                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(SingeePalette.insetBackground(colorScheme), in: Capsule())

                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        showPolishDetails.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.tr("mac.polish.fine_tune"))
                            .font(.caption.weight(.medium))
                        Image(systemName: showPolishDetails ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityIdentifier("btn-expand-polish")
            }

            HStack(spacing: 8) {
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
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .padding(.horizontal, 4)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .foregroundStyle(active ? Color.white : Color.primary)
                            .background(
                                active
                                    ? SingeePalette.vocalAccent
                                    : (isHovered
                                        ? Color.primary.opacity(0.08)
                                        : SingeePalette.insetBackground(colorScheme)),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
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
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }

            HStack(spacing: 12) {
                Button {
                    store.openNoteTuningSheet()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "music.note.list")
                            .font(.caption2)
                        Text(
                            cfg.noteEdits.isEmpty
                                ? L10n.tr("mac.polish.edit_notes")
                                : L10n.fmt("mac.polish.edit_notes_count", String(cfg.noteEdits.count))
                        )
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(SingeePalette.vocalAccent)
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .accessibilityIdentifier("btn-open-note-editor")

                Spacer()

                Button {
                    store.autoBalanceSelectedProjectLoudness()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption2)
                        Text(L10n.tr("mac.polish.auto_balance"))
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(isDisabled || isPolishing)
                .accessibilityIdentifier("btn-auto-balance")
                .help(L10n.tr("mac.polish.auto_balance_help"))
            }

            if showPolishDetails {
                Divider()
                    .opacity(0.55)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 16) {
                        polishSliderCell(
                            title: L10n.tr("mac.polish.slider.pitch_amount"),
                            value: Double(cfg.pitchAmount),
                            identifier: "slider-polish-amount",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(pitchAmount: Float($0)) }

                        polishSliderCell(
                            title: L10n.tr("mac.polish.slider.pitch_speed"),
                            value: Double(cfg.pitchSpeed),
                            identifier: "slider-polish-speed",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(pitchSpeed: Float($0)) }
                    }

                    HStack(spacing: 16) {
                        polishSliderCell(
                            title: L10n.tr("mac.polish.slider.high_note_support"),
                            value: Double(cfg.highNoteSupport),
                            identifier: "slider-polish-high-note",
                            tooltip: L10n.tr("mac.polish.slider.high_note_support_help"),
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(highNoteSupport: Float($0)) }

                        polishSliderCell(
                            title: L10n.tr("mac.polish.slider.room_clarity"),
                            value: Double(cfg.roomClarity),
                            identifier: "slider-polish-room-clarity",
                            tint: SingeePalette.bgmAccent,
                            tooltip: L10n.tr("mac.polish.slider.room_clarity_help"),
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(roomClarity: Float($0)) }
                    }

                    HStack(spacing: 16) {
                        polishSliderCell(
                            title: L10n.tr("mac.polish.slider.clarity"),
                            value: Double(cfg.clarity),
                            identifier: "slider-polish-clarity",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(clarity: Float($0)) }

                        polishSliderCell(
                            title: L10n.tr("mac.polish.slider.reverb"),
                            value: Double(cfg.reverb),
                            identifier: "slider-polish-reverb",
                            disabled: isDisabled || !cfg.enabled
                        ) { store.updatePolishSliders(reverb: Float($0)) }
                    }

                    polishSliderCell(
                        title: L10n.tr("mac.polish.slider.mix_glue"),
                        value: Double(cfg.mixGlue),
                        identifier: "slider-polish-mix-glue",
                        tint: SingeePalette.bgmAccent,
                        tooltip: L10n.tr("mac.polish.slider.mix_glue_help"),
                        disabled: isDisabled || !cfg.enabled
                    ) { store.updatePolishSliders(mixGlue: Float($0)) }
                }
                .padding(.top, 2)
            }
        }
        .studioCard(cornerRadius: 16, padding: 14)
    }

    @ViewBuilder
    private func polishSliderCell(
        title: String,
        value: Double,
        identifier: String,
        tint: Color = SingeePalette.vocalAccent,
        tooltip: String? = nil,
        disabled: Bool,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        let cell = VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((min(max(value, 0), 1) * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(disabled ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.secondary)
            }

            StudioFaderSlider(
                value: Binding(
                    get: { min(max(value, 0), 1) },
                    set: { onChange($0) }
                ),
                range: 0.0...1.0,
                defaultMark: nil,
                snapEpsilon: 0.0,
                tint: tint,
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

    // MARK: - Section 4: Clean Volume & Alignment Card (Auto-Saved)

    private func tracksCard(_ project: SingeeCore.ProjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(L10n.tr("mac.tracks.title"))
                    .font(.subheadline.weight(.semibold))

                Spacer()

                if store.soloTrack != .none {
                    HStack(spacing: 5) {
                        Text(L10n.tr("mac.tracks.solo_active_badge"))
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
                        .accessibilityLabel(L10n.tr("mac.tracks.cancel_solo"))
                        .help(L10n.tr("mac.tracks.cancel_solo"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(SingeePalette.warnAmber.opacity(0.14), in: Capsule())
                }
            }

            vocalTrackRow(project)

            if project.hasBgm {
                Divider()
                    .opacity(0.55)
                bgmTrackRow(project)
            }
        }
        .studioCard(cornerRadius: 16, padding: 14)
    }

    private func vocalTrackRow(_ project: SingeeCore.ProjectSummary) -> some View {
        let isEcho = store.isCancellingEcho(projectID: project.projectId)
        let isSolo = store.soloTrack == .vocal
        let isMuted = store.mixVocalMuted
        let isAudible = (store.soloTrack == .none) ? !isMuted : isSolo
        let isExpanded = showVocalDetails || isEcho
        let vocalMs = Int64(clamping: project.vocalDurationMs)
        let bgmMs = Int64(clamping: project.bgmDurationMs)
        let durationDeltaMs = project.hasBgm ? abs(vocalMs - bgmMs) : 0

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isMuted ? SingeePalette.dangerRed : SingeePalette.vocalAccent)
                        .frame(width: 14)

                    Text(L10n.tr("mac.audio.vocal"))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)

                    if project.hasCleanVocal && store.mixUseCleanVocal {
                        compactBadge(L10n.tr("mac.tracks.clean_vocal_badge"), tint: SingeePalette.vocalAccent)
                    }
                }
                .frame(width: 196, alignment: .leading)

                muteButton(
                    isMuted: isMuted,
                    identifier: "btn-mute-vocal",
                    label: isMuted ? L10n.tr("mac.tracks.unmute_vocal") : L10n.tr("mac.tracks.mute_vocal")
                ) {
                    store.toggleVocalMute()
                }

                if project.hasBgm {
                    soloButton(
                        isSolo: isSolo,
                        identifier: "btn-solo-vocal",
                        label: isSolo ? L10n.tr("mac.tracks.unsolo_vocal") : L10n.tr("mac.tracks.solo_vocal")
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
                    accessibilityTitle: L10n.tr("mac.tracks.vocal_volume")
                )
                .frame(minWidth: 120)
                .opacity(isAudible ? 1.0 : 0.42)

                Text(SingeeSessionStore.formatSignedDb(store.mixVocalGainDb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isAudible ? .primary : .secondary)
                    .frame(width: 52, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        store.updateMixVocalGainDb(0)
                    }
                    .help(L10n.tr("mac.tracks.double_click_reset_db"))

                if project.hasBgm {
                    expandDrawerButton(
                        isExpanded: isExpanded,
                        identifier: "btn-expand-vocal",
                        label: isExpanded
                            ? L10n.tr("mac.tracks.collapse_vocal_details")
                            : L10n.tr("mac.tracks.expand_vocal_details")
                    ) {
                        withAnimation(.snappy(duration: 0.18)) {
                            showVocalDetails.toggle()
                        }
                    }
                }
            }

            if durationDeltaMs > 1_500 {
                let estimatedOffset = Double(bgmMs - vocalMs) - 180.0
                inlineNoticeRow(
                    icon: "exclamationmark.triangle.fill",
                    tint: SingeePalette.warnAmber,
                    text: L10n.fmt(
                        "mac.tracks.duration_mismatch",
                        String(format: "%.1f", Double(durationDeltaMs) / 1_000.0)
                    ),
                    buttonTitle: L10n.tr("mac.tracks.estimate_alignment")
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
                    text: L10n.fmt(
                        "mac.tracks.echo_delay_notice",
                        String(format: "%+.0f", echo.estimatedDelayMs),
                        String(format: "%.1f", echo.erleDb)
                    ),
                    buttonTitle: L10n.tr("mac.tracks.apply_alignment")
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

        return VStack(alignment: .leading, spacing: 10) {
            if project.hasCleanVocal {
                HStack(spacing: 8) {
                    Text(L10n.tr("mac.tracks.vocal_source"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    SlidingCapsuleSwitch(
                        options: [
                            (title: L10n.tr("mac.tracks.source_raw"), value: false),
                            (title: L10n.tr("mac.tracks.source_clean"), value: true),
                        ],
                        selection: useCleanVocalBinding,
                        accent: SingeePalette.vocalAccent,
                        isEnabled: !(isEcho || isExportingThis),
                        accessibilityId: "picker-vocal-source"
                    )
                    .frame(width: 196)
                }

                Divider().opacity(0.55)
            }

            HStack(spacing: 4) {
                Text(L10n.tr("mac.tracks.alignment"))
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

                Button(L10n.tr("mac.common.reset")) {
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
                    accessibilityTitle: L10n.tr("mac.tracks.alignment_offset"),
                    onEditingEnded: { finalValue in
                        store.updateMixAlignmentOffsetMs(finalValue, immediate: true)
                    }
                )
                .frame(minWidth: 120)

                Toggle(L10n.tr("mac.tracks.wide_alignment_range"), isOn: $wideAlignmentRange)
                    .toggleStyle(.button)
                    .controlSize(.mini)
            }

            Divider()
                .opacity(0.55)

            if isEcho {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(
                            store.echoStatusText.isEmpty
                                ? L10n.tr("mac.projects.ai.extracting_default")
                                : store.echoStatusText
                        )
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.tr("mac.common.cancel")) {
                            store.cancelEchoCancellation()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    ProgressView(value: store.echoProgress, total: 1.0)
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(L10n.tr("mac.tracks.speaker_cleanup"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        if store.activeAcousticProfile != nil {
                            compactBadge(L10n.tr("mac.tracks.acoustic_profile_badge"), tint: SingeePalette.okGreen)
                        }
                        Spacer(minLength: 4)

                        Button(
                            project.hasCleanVocal
                                ? L10n.tr("mac.tracks.reextract_vocal")
                                : L10n.tr("mac.tracks.extract_vocal_only")
                        ) {
                            store.extractCleanVocalForSelectedProject()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isCancellingEcho || isExportingThis)
                        .accessibilityIdentifier("btn-extract-vocal")
                        .help(
                            store.isCancellingEcho
                                ? L10n.tr("mac.tracks.extract_busy_help")
                                : L10n.tr("mac.tracks.extract_help")
                        )

                        if project.hasCleanVocal {
                            Button(L10n.tr("mac.common.clear")) {
                                store.clearSelectedProjectCleanVocalCache()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .disabled(isProcessingThis)
                        }
                    }

                    if let echo = store.selectedProjectEchoResult {
                        if echo.detectedBleed {
                            let erleText = String(format: "%.1f", echo.erleDb)
                            let delayText = String(format: "%+.1f", echo.estimatedDelayMs)
                            let summaryText: String = if store.selectedProjectEchoUsedAI && store.selectedProjectEchoUsedDFNet3 {
                                L10n.fmt("mac.tracks.echo_result_triple_ai", erleText, delayText)
                            } else if store.selectedProjectEchoUsedDFNet3 {
                                L10n.fmt("mac.tracks.echo_result_dfnet3", erleText, delayText)
                            } else if store.selectedProjectEchoUsedAI {
                                L10n.fmt("mac.tracks.echo_result_ai", erleText, delayText)
                            } else {
                                L10n.fmt("mac.tracks.echo_result_dsp", erleText, delayText)
                            }
                            Text(summaryText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else if store.selectedProjectEchoUsedDFNet3 {
                            Text(L10n.tr("mac.tracks.echo_no_bleed_dfnet3"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(L10n.tr("mac.tracks.echo_no_bleed"))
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
        let isSolo = store.soloTrack == .bgm
        let isMuted = store.mixBgmMuted
        let isAudible = (store.soloTrack == .none) ? !isMuted : isSolo
        let isExpanded = showBgmDetails || isSep

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "music.note")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isMuted ? SingeePalette.dangerRed : SingeePalette.bgmAccent)
                        .frame(width: 14)

                    Text(L10n.tr("mac.audio.bgm"))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)

                    if project.hasBgmInstrumental && store.mixOriginalVocalMix <= 0.05 {
                        compactBadge(L10n.tr("mac.bgm.instrumental_badge"), tint: SingeePalette.okGreen)
                    }
                }
                .frame(width: 196, alignment: .leading)

                muteButton(
                    isMuted: isMuted,
                    identifier: "btn-mute-bgm",
                    label: isMuted ? L10n.tr("mac.tracks.unmute_bgm") : L10n.tr("mac.tracks.mute_bgm")
                ) {
                    store.toggleBgmMute()
                }

                soloButton(
                    isSolo: isSolo,
                    identifier: "btn-solo-bgm",
                    label: isSolo ? L10n.tr("mac.tracks.unsolo_bgm") : L10n.tr("mac.tracks.solo_bgm")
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
                    accessibilityTitle: L10n.tr("mac.tracks.bgm_volume")
                )
                .frame(minWidth: 120)
                .opacity(isAudible ? 1.0 : 0.42)

                Text(SingeeSessionStore.formatSignedDb(store.mixBgmGainDb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isAudible ? .primary : .secondary)
                    .frame(width: 52, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        store.updateMixBgmGainDb(0)
                    }
                    .help(L10n.tr("mac.tracks.double_click_reset_db"))

                expandDrawerButton(
                    isExpanded: isExpanded,
                    identifier: "btn-expand-bgm",
                    label: isExpanded
                        ? L10n.tr("mac.tracks.collapse_bgm_details")
                        : L10n.tr("mac.tracks.expand_bgm_details")
                ) {
                    withAnimation(.snappy(duration: 0.18)) {
                        showBgmDetails.toggle()
                    }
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
                        Text(
                            store.stemStatusText.isEmpty
                                ? L10n.tr("mac.tracks.bgm_separating_default")
                                : store.stemStatusText
                        )
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.tr("mac.common.cancel")) {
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
                    L10n.tr("mac.tracks.orig_vocal_mix_zero")
                } else if pct >= 100 {
                    L10n.tr("mac.tracks.orig_vocal_mix_full")
                } else {
                    "\(pct)%"
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(L10n.tr("mac.tracks.orig_vocal_retain"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(mixLabel)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)

                        SlidingCapsuleSwitch(
                            options: [
                                (title: L10n.tr("mac.bgm.instrumental_badge"), value: true),
                                (title: L10n.tr("mac.bgm.original_track"), value: false),
                            ],
                            selection: bgmInstrumentalModeBinding,
                            accent: SingeePalette.bgmAccent,
                            isEnabled: !isExportingThis,
                            accessibilityId: nil
                        )
                        .frame(width: 164)

                        if store.supportsCoreAI {
                            Button(L10n.tr("mac.tracks.reseparate_bgm")) {
                                store.requestSeparateSelectedProjectBgm()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isSeparatingStem || isExportingThis)
                            .accessibilityIdentifier("btn-separate-bgm")
                        }
                        Button(L10n.tr("mac.common.clear")) {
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
                        accessibilityTitle: L10n.tr("mac.tracks.orig_vocal_slider")
                    )
                    .frame(minWidth: 120)
                }
            } else if store.supportsCoreAI {
                HStack(spacing: 8) {
                    Text(L10n.tr("mac.tracks.offline_ai_separate"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if case .installedPendingLicense = store.stemPackState {
                        compactBadge(L10n.tr("mac.model.status.pending_license"), tint: SingeePalette.warnAmber)
                    } else if case .notInstalled = store.stemPackState {
                        compactBadge(L10n.tr("mac.tracks.needs_model_badge"), tint: .secondary)
                    } else if case .failed = store.stemPackState {
                        compactBadge(L10n.tr("mac.tracks.model_error_badge"), tint: SingeePalette.dangerRed)
                    }
                    Spacer(minLength: 4)
                    Button(L10n.tr("mac.tracks.separate_bgm_only")) {
                        store.requestSeparateSelectedProjectBgm()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isSeparatingStem || isExportingThis)
                    .accessibilityIdentifier("btn-separate-bgm")
                    .help(
                        store.isSeparatingStem
                            ? L10n.tr("mac.tracks.separate_busy_help")
                            : L10n.tr("mac.tracks.separate_help")
                    )
                }
            } else {
                Text(L10n.tr("mac.tracks.coreai_unsupported"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .studioInset(cornerRadius: 10, padding: 10)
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
                    (isMuted ? SingeePalette.dangerRed.opacity(0.15) : SingeePalette.insetBackground(colorScheme)),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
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
            Text(L10n.tr("mac.common.solo"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isSolo ? SingeePalette.warnAmber : Color.secondary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    (isSolo ? SingeePalette.warnAmber.opacity(0.16) : SingeePalette.insetBackground(colorScheme)),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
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
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
        .help(label)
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
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.12),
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
        isTrimMode = false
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
}

private struct MacVinylVideoExportSheet: View {
    let store: SingeeSessionStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var coverImageData: Data? = nil
    @State private var isDropTargeted = false

    private var songTitle: String {
        guard let project = store.selectedProject else { return "Singee" }
        return SingeeProjectTitleFormatter.displayTitle(SingeeSessionStore.projectTitle(project))
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("shared.vinyl.export_title"))
                        .font(.headline)
                    Text(L10n.tr("shared.vinyl.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("mac.common.done")) {
                    if store.isExportingVinylVideo {
                        store.cancelVinylVideoExport()
                    }
                    dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            SpinningVinylPreviewView(
                coverImageData: coverImageData,
                title: songTitle,
                isSpinning: true,
                size: 248
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? SingeePalette.vocalAccent : Color.clear,
                        style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                    )
            )
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
                handleImageDrop(providers)
            }

            Text(L10n.tr("shared.vinyl.drop_cover_hint"))
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    pickCoverImage()
                } label: {
                    Label(
                        L10n.tr(coverImageData == nil ? "shared.vinyl.pick_cover" : "shared.vinyl.change_cover"),
                        systemImage: "photo.on.rectangle"
                    )
                }
                .buttonStyle(.bordered)
                .disabled(store.isExportingVinylVideo)

                if coverImageData != nil {
                    Button(L10n.tr("shared.vinyl.reset_cover")) {
                        coverImageData = nil
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isExportingVinylVideo)
                }
            }

            if store.isExportingVinylVideo {
                VStack(spacing: 8) {
                    ProgressView(value: min(max(store.vinylExportProgress, 0), 1))
                        .tint(SingeePalette.vocalAccent)
                    HStack {
                        Text(
                            L10n.fmt(
                                "shared.vinyl.exporting_progress",
                                String(Int((store.vinylExportProgress * 100).rounded()))
                            )
                        )
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.tr("mac.common.cancel"), role: .destructive) {
                            store.cancelVinylVideoExport()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Button {
                        Task {
                            _ = await store.exportVinylVideoForSelectedProject(
                                coverImageData: coverImageData,
                                promptForDestination: true
                            )
                        }
                    } label: {
                        Label(L10n.tr("shared.vinyl.export_action"), systemImage: "film")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.vocalAccent)
                    .controlSize(.large)
                }
            }

            if let vinylURL = store.lastExportedVinylURL, !store.isExportingVinylVideo {
                HStack(spacing: 10) {
                    ShareLink(item: vinylURL) {
                        Label(L10n.tr("shared.vinyl.share_video"), systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.okGreen)

                    Button(L10n.tr("mac.projects.action.reveal_in_finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([vinylURL])
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(SingeePalette.canvasBackground(colorScheme))
    }

    private func pickCoverImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            coverImageData = data
        }
    }

    private func handleImageDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL? = if let data = item as? Data {
                    URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    item as? URL
                }
                if let url, let bytes = try? Data(contentsOf: url) {
                    Task { @MainActor in
                        self.coverImageData = bytes
                    }
                }
            }
            return true
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                if let data {
                    Task { @MainActor in
                        self.coverImageData = data
                    }
                }
            }
            return true
        }
        return false
    }
}
#endif
