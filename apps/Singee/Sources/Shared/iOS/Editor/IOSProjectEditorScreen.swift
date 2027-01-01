// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Native iOS 27 project editor with a pinned top playback stage (scrolls cleanly at
/// accessibility sizes), 3 grouped control cards (quickOptimize → vocal → accompaniment),
/// and Liquid Glass navigation bar actions for Vinyl Video, Export/Share, and overflow tools.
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

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var formattedTitle: String {
        SingeeProjectTitleFormatter.displayTitle(IOSSessionStore.projectTitle(project))
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView {
                    VStack(alignment: .leading, spacing: SingeeSpacing.m) {
                        playbackStageCard
                        editorControlCards
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SingeeSpacing.l)
                    .padding(.top, SingeeSpacing.s)
                    .padding(.bottom, SingeeSpacing.xl)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                VStack(spacing: 0) {
                    playbackStageCard
                        .padding(.horizontal, SingeeSpacing.l)
                        .padding(.top, SingeeSpacing.s)
                        .padding(.bottom, SingeeSpacing.s)

                    ScrollView {
                        editorControlCards
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, SingeeSpacing.l)
                            .padding(.top, SingeeSpacing.xs)
                            .padding(.bottom, SingeeSpacing.xl)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .background(SingeeColor.iosGroupedCanvas)
        .navigationTitle(formattedTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    onOpenExportSheet(.vinylVideo)
                } label: {
                    Image(systemName: "opticaldisc")
                }
                .disabled(store.isProcessing(projectID: project.projectId))
                .accessibilityLabel(L10n.tr("editor.vinyl.title"))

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

    private var playbackStageCard: some View {
        IOSPlaybackStageSection(
            store: store,
            project: project,
            isScrubbing: $isScrubbing,
            scrubDraftTime: $scrubDraftTime,
            isTrimMode: $isTrimMode
        )
    }

    private var editorControlCards: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            IOSQuickOptimizeSection(store: store, project: project)

            IOSVocalSection(
                store: store,
                project: project,
                showFineTunePolish: $showFineTunePolish
            )

            if project.hasBgm {
                IOSAccompanimentSection(
                    store: store,
                    project: project,
                    showAlignmentFineTune: $showAlignmentFineTune
                )
            }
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
