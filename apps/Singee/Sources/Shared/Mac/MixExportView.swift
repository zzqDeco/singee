// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Unified macOS 27 project studio: native sidebar take list on the left and
/// D10-ordered editor sections on the right (`Mac/Editor/*`).
struct MixExportView: View {
    let store: SingeeSessionStore

    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var searchQuery = ""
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
            MacProjectListColumn(
                store: store,
                searchQuery: $searchQuery,
                filteredProjects: filteredProjects,
                onRename: beginRename,
                onDelete: { pendingDeleteProject = $0 }
            )
            .frame(width: 248)

            Divider()

            MacEditorDetail(
                store: store,
                isScrubbing: $isScrubbing,
                scrubDraftTime: $scrubDraftTime,
                showPolishDetails: $showPolishDetails,
                showVocalDetails: $showVocalDetails,
                showBgmDetails: $showBgmDetails,
                wideAlignmentRange: $wideAlignmentRange,
                isTrimMode: $isTrimMode,
                showVinylExportSheet: $showVinylExportSheet,
                onRename: beginRename,
                onDelete: { pendingDeleteProject = $0 }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(L10n.tr("mac.projects.nav_title"))
        .toolbar {
            if let project = store.selectedProject {
                let isProcessing = store.isProcessing(projectID: project.projectId)
                let isExportingThis = store.exportingProjectID == project.projectId
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await store.exportSelectedProject(format: store.selectedExportFormat) }
                    } label: {
                        if isExportingThis {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label(L10n.tr("mac.projects.export.action"), systemImage: "square.and.arrow.up")
                        }
                    }
                    .disabled(isProcessing || store.isExporting || store.isExportingVinylVideo)
                    .accessibilityIdentifier("btn-export-toolbar")
                    .accessibilityLabel(
                        isExportingThis
                            ? L10n.tr("mac.projects.export.exporting")
                            : L10n.tr("mac.projects.export.action")
                    )
                    .help(L10n.tr("mac.projects.export.action"))
                }
            }
        }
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
            MacVinylExportSheet(store: store)
                .preferredColorScheme(appearanceMode.preferredColorScheme)
                .environment(\.locale, SingeeLocaleController.shared.activeLocale)
        }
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
}
#endif
