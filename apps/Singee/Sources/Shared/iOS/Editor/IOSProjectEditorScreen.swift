// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Single-screen iOS project editor ordered canonically by `SingeeEditorSection` (D10):
/// playbackStage → quickOptimize → vocal → accompaniment → export.
struct IOSProjectEditorScreen: View {
    let store: IOSSessionStore
    let project: SingeeCore.ProjectSummary

    @Binding var isScrubbing: Bool
    @Binding var scrubDraftTime: Double
    @Binding var isTrimMode: Bool
    @Binding var showFineTunePolish: Bool
    @Binding var showAlignmentFineTune: Bool

    let onOpenExportSheet: (IOSExportSheetTab) -> Void
    let onRequestRename: () -> Void
    let onRequestDelete: () -> Void

    private var formattedTitle: String {
        SingeeProjectTitleFormatter.displayTitle(IOSSessionStore.projectTitle(project))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SingeeSpacing.m) {
                ForEach(SingeeEditorSection.allCases) { section in
                    sectionView(for: section)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SingeeSpacing.m)
            .padding(.top, SingeeSpacing.s)
            .padding(.bottom, SingeeSpacing.xl)
        }
        .background(SingeeColor.stageCanvas)
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle(formattedTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    onOpenExportSheet(.audio)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(store.isProcessing(projectID: project.projectId))
                .accessibilityLabel(L10n.tr("ios.export.title"))

                overflowMenu
            }
        }
        .onAppear {
            if store.selectedProjectID != project.projectId {
                store.selectProject(id: project.projectId, reloadPlayer: true)
            }
        }
    }

    @ViewBuilder
    private func sectionView(for section: SingeeEditorSection) -> some View {
        switch section {
        case .playbackStage:
            IOSPlaybackStageSection(
                store: store,
                project: project,
                isScrubbing: $isScrubbing,
                scrubDraftTime: $scrubDraftTime,
                isTrimMode: $isTrimMode
            )
        case .quickOptimize:
            IOSQuickOptimizeSection(store: store, project: project)
        case .vocal:
            IOSVocalSection(
                store: store,
                project: project,
                showFineTunePolish: $showFineTunePolish
            )
        case .accompaniment:
            if project.hasBgm {
                IOSAccompanimentSection(
                    store: store,
                    project: project,
                    showAlignmentFineTune: $showAlignmentFineTune
                )
            }
        case .export:
            IOSExportSection(
                store: store,
                project: project,
                onOpenExportSheet: onOpenExportSheet
            )
        }
    }

    private var overflowMenu: some View {
        Menu {
            Button {
                onRequestRename()
            } label: {
                Label(L10n.tr("editor.project.rename_title"), systemImage: "pencil")
            }

            if project.hasCleanVocal {
                Button {
                    store.updateMixUseCleanVocal(!store.mixUseCleanVocal)
                } label: {
                    Label(
                        store.mixUseCleanVocal
                            ? L10n.tr("ios.editor.menu.use_raw_vocal")
                            : L10n.tr("ios.editor.menu.use_clean_vocal"),
                        systemImage: "waveform"
                    )
                }
                .disabled(store.isExporting)
            }

            Button {
                store.autoBalanceSelectedProjectLoudness()
            } label: {
                Label(L10n.tr("ios.editor.menu.auto_balance"), systemImage: "slider.horizontal.3")
            }
            .disabled(store.isPolishingSelectedProject || store.isExporting)

            Divider()

            if project.hasBgm && store.supportsCoreAI {
                Button {
                    store.separateSelectedProjectBgm()
                } label: {
                    Label(L10n.tr("ios.editor.menu.separate_bgm"), systemImage: "waveform.badge.minus")
                }
                .disabled(store.isSeparatingStem || store.isExporting || store.isExportingVinylVideo || store.isRecording)
            }

            if project.hasBgm || store.supportsCoreAI {
                Button {
                    store.extractCleanVocalForSelectedProject()
                } label: {
                    Label(L10n.tr("ios.editor.menu.extract_clean_vocal"), systemImage: "sparkles")
                }
                .disabled(store.isCancellingEcho || store.isExporting || store.isExportingVinylVideo || store.isRecording)
            }

            Divider()

            Button(role: .destructive) {
                onRequestDelete()
            } label: {
                Label(L10n.tr("ios.projects.action.delete_project"), systemImage: "trash")
            }
            .disabled(store.isProcessing(projectID: project.projectId))
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(L10n.tr("ios.editor.menu_a11y"))
    }
}
#endif
