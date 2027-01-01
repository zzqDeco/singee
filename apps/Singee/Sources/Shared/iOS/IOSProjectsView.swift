// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Touch-first iOS 27 projects tab: root displays a native searchable take list,
/// and tapping any take (or finishing a recording) pushes into the unified D10 editor subpage.
struct IOSProjectsView: View {
    let store: IOSSessionStore

    @State private var librarySearchQuery = ""
    @State private var isScrubbing = false
    @State private var scrubDraftTime: Double = 0
    @State private var isTrimMode = false
    @State private var showFineTunePolish = false
    @State private var showAlignmentFineTune = false
    @State private var showExportSheet = false
    @State private var exportSheetInitialTab: IOSExportSheetTab = .audio
    @State private var pendingRenameProject: SingeeCore.ProjectSummary?
    @State private var renameDraft = ""
    @State private var pendingDeleteProject: SingeeCore.ProjectSummary?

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
                } else {
                    IOSProjectListView(
                        store: store,
                        projects: filteredProjects,
                        onOpenProject: { project in
                            store.openProjectEditor(id: project.projectId)
                        },
                        onRequestRename: { project in
                            renameDraft = IOSSessionStore.projectTitle(project)
                            pendingRenameProject = project
                        },
                        onRequestDelete: { project in
                            pendingDeleteProject = project
                        }
                    )
                }
            }
            .navigationTitle(L10n.tr("nav.projects"))
            .navigationBarTitleDisplayMode(.inline)
            .conditionalProjectsSearchable(
                enabled: !store.projects.isEmpty,
                text: $librarySearchQuery,
                prompt: L10n.tr("editor.projects.search_prompt")
            )
            .navigationDestination(for: String.self) { projectID in
                if let project = store.projects.first(where: { $0.projectId == projectID }) {
                    IOSProjectEditorScreen(
                        store: store,
                        project: project,
                        isScrubbing: $isScrubbing,
                        scrubDraftTime: $scrubDraftTime,
                        isTrimMode: $isTrimMode,
                        showFineTunePolish: $showFineTunePolish,
                        showAlignmentFineTune: $showAlignmentFineTune,
                        onOpenExportSheet: { tab in
                            exportSheetInitialTab = tab
                            showExportSheet = true
                        },
                        onRequestRename: {
                            renameDraft = IOSSessionStore.projectTitle(project)
                            pendingRenameProject = project
                        },
                        onRequestDelete: {
                            pendingDeleteProject = project
                        }
                    )
                } else {
                    emptyStateView
                        .navigationTitle(L10n.tr("nav.projects"))
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            .onChange(of: store.selectedProjectID) { _, _ in
                isScrubbing = false
                scrubDraftTime = 0
                isTrimMode = false
                showFineTunePolish = false
                showAlignmentFineTune = false
                showExportSheet = false
            }
            .onChange(of: store.projectEditorPath) { _, newPath in
                if newPath.isEmpty {
                    isScrubbing = false
                    scrubDraftTime = 0
                    isTrimMode = false
                    showFineTunePolish = false
                    showAlignmentFineTune = false
                    showExportSheet = false
                    store.flushPendingMixSaveIfNeeded()
                    if store.isPlaying {
                        store.stopPlayback()
                    }
                }
            }
            .sheet(isPresented: $showExportSheet) {
                IOSExportShareSheet(store: store, initialTab: exportSheetInitialTab)
                    .id("\(store.selectedProjectID ?? "none")-\(exportSheetInitialTab.rawValue)")
            }
            .alert(
                L10n.tr("editor.project.rename_title"),
                isPresented: Binding(
                    get: { pendingRenameProject != nil },
                    set: { if !$0 { pendingRenameProject = nil } }
                ),
                presenting: pendingRenameProject
            ) { project in
                TextField(L10n.tr("ios.projects.rename.placeholder"), text: $renameDraft)
                Button(L10n.tr("action.save")) {
                    if store.renameProject(id: project.projectId, newName: renameDraft) {
                        pendingRenameProject = nil
                    }
                }
                Button(L10n.tr("action.cancel"), role: .cancel) {
                    pendingRenameProject = nil
                }
            } message: { _ in
                Text(L10n.tr("ios.projects.rename.message"))
            }
            .alert(
                L10n.tr("ios.projects.delete.title"),
                isPresented: Binding(
                    get: { pendingDeleteProject != nil },
                    set: { if !$0 { pendingDeleteProject = nil } }
                ),
                presenting: pendingDeleteProject
            ) { project in
                Button(L10n.tr("ios.projects.action.delete_project"), role: .destructive) {
                    store.deleteProject(id: project.projectId)
                    pendingDeleteProject = nil
                }
                Button(L10n.tr("action.cancel"), role: .cancel) {
                    pendingDeleteProject = nil
                }
            } message: { project in
                Text(
                    L10n.fmt(
                        "ios.projects.delete.message",
                        SingeeProjectTitleFormatter.displayTitle(IOSSessionStore.projectTitle(project))
                    )
                )
            }
        }
    }

    private var emptyStateView: some View {
        SingeeEmptyState(
            L10n.tr("editor.projects.empty_title"),
            systemImage: "waveform",
            description: L10n.tr("ios.projects.empty.description")
        ) {
            Button(L10n.tr("editor.projects.empty_action")) {
                store.selectTab(.record)
            }
            .buttonStyle(.singeePrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension View {
    @ViewBuilder
    func conditionalProjectsSearchable(
        enabled: Bool,
        text: Binding<String>,
        prompt: String
    ) -> some View {
        if enabled {
            self.searchable(
                text: text,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: prompt
            )
        } else {
            self
        }
    }
}
#endif
