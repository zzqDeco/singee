// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

struct MacEditorDetail: View {
    let store: SingeeSessionStore
    @Binding var isScrubbing: Bool
    @Binding var scrubDraftTime: Double
    @Binding var showPolishDetails: Bool
    @Binding var showVocalDetails: Bool
    @Binding var showBgmDetails: Bool
    @Binding var wideAlignmentRange: Bool
    @Binding var isTrimMode: Bool
    @Binding var showVinylExportSheet: Bool
    let onRename: (SingeeCore.ProjectSummary) -> Void
    let onDelete: (SingeeCore.ProjectSummary) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SingeeSpacing.m) {
                if let project = store.selectedProject {
                    projectTitleHeader(project)

                    ForEach(SingeeEditorSection.allCases) { section in
                        sectionView(for: section, project: project)
                    }
                } else {
                    SingeeEmptyState(
                        L10n.tr("mac.projects.select_empty.title"),
                        systemImage: "music.note",
                        description: L10n.tr("mac.projects.select_empty.description")
                    )
                    .frame(maxWidth: .infinity, minHeight: 420)
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, SingeeSpacing.xl)
            .padding(.vertical, SingeeSpacing.l)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .id(store.selectedProject?.instanceKey ?? "empty")
        .background(SingeeColor.stageCanvas)
    }

    private func projectTitleHeader(_ project: SingeeCore.ProjectSummary) -> some View {
        let rawTitle = SingeeSessionStore.projectTitle(project)
        let displayTitle = SingeeProjectTitleFormatter.displayTitle(rawTitle)
        let totalMs = max(project.vocalDurationMs, project.bgmDurationMs)
        let isProcessing = store.isProcessing(projectID: project.instanceKey)
        let isExportingThis = store.exportingProjectID == project.instanceKey
        let metadataParts: [String] = [
            MacEditorFormatting.compactDate(project.createdAt),
            SingeeSessionStore.formatDuration(ms: totalMs),
            "\(project.sampleRateHz / 1_000) kHz",
            MacEditorFormatting.detectedKeyLabel(store: store),
        ].compactMap { $0 }

        return HStack(alignment: .center, spacing: SingeeSpacing.s) {
            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                HStack(spacing: SingeeSpacing.s) {
                    Text(displayTitle)
                        .singeeTextStyle(.screenTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("label-project-title")
                        .onTapGesture(count: 2) {
                            onRename(project)
                        }
                        .help(L10n.tr("mac.projects.header.double_click_rename"))

                    Button {
                        onRename(project)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .disabled(isExportingThis)
                    .accessibilityIdentifier("btn-rename-project")
                    .accessibilityLabel(L10n.tr("editor.project.rename_title"))
                    .help(L10n.tr("editor.project.rename_title"))
                }

                Text(metadataParts.joined(separator: " · "))
                    .singeeTextStyle(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, alignment: .leading)

            Spacer(minLength: SingeeSpacing.s)

            Button {
                store.revealProjectInFinder(id: project.instanceKey)
            } label: {
                Image(systemName: "folder")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: SingeeSpacing.xl, height: SingeeSpacing.xl)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.tr("mac.projects.action.reveal_in_finder"))
            .help(L10n.tr("mac.projects.header.reveal_bundle_help"))

            Button(role: .destructive) {
                onDelete(project)
            } label: {
                Image(systemName: "trash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: SingeeSpacing.xl, height: SingeeSpacing.xl)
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
        }
        .padding(.horizontal, SingeeSpacing.xxs)
        .padding(.bottom, SingeeSpacing.xxs)
    }

    @ViewBuilder
    private func sectionView(
        for section: SingeeEditorSection,
        project: SingeeCore.ProjectSummary
    ) -> some View {
        switch section {
        case .playbackStage:
            MacPlaybackStageSection(
                store: store,
                project: project,
                isScrubbing: $isScrubbing,
                scrubDraftTime: $scrubDraftTime,
                isTrimMode: $isTrimMode
            )
        case .quickOptimize:
            if project.hasBgm {
                MacQuickOptimizeSection(store: store, project: project)
            }
        case .vocal:
            MacVocalSection(
                store: store,
                project: project,
                showPolishDetails: $showPolishDetails,
                showVocalDetails: $showVocalDetails,
                wideAlignmentRange: $wideAlignmentRange
            )
        case .accompaniment:
            if project.hasBgm {
                MacAccompanimentSection(
                    store: store,
                    project: project,
                    showBgmDetails: $showBgmDetails
                )
            }
        case .export:
            MacExportSection(
                store: store,
                project: project,
                showVinylExportSheet: $showVinylExportSheet
            )
        }
    }
}
#endif
