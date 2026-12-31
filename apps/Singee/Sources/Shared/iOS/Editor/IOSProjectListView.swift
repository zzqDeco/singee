// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Native shell `List` for recorded takes with swipe actions, context menu, and pull-to-refresh.
struct IOSProjectListView: View {
    let store: IOSSessionStore
    let projects: [SingeeCore.ProjectSummary]
    let onOpenProject: (SingeeCore.ProjectSummary) -> Void
    let onRequestRename: (SingeeCore.ProjectSummary) -> Void
    let onRequestDelete: (SingeeCore.ProjectSummary) -> Void

    var body: some View {
        List {
            ForEach(projects, id: \.projectId) { project in
                IOSProjectRow(
                    project: project,
                    isBusy: store.isProcessing(projectID: project.projectId),
                    onOpen: { onOpenProject(project) }
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        onRequestDelete(project)
                    } label: {
                        Label(L10n.tr("ios.common.delete"), systemImage: "trash")
                    }
                    .disabled(store.isProcessing(projectID: project.projectId))

                    Button {
                        onRequestRename(project)
                    } label: {
                        Label(L10n.tr("ios.projects.action.rename"), systemImage: "pencil")
                    }
                }
                .contextMenu {
                    Button {
                        onOpenProject(project)
                    } label: {
                        Label(L10n.tr("ios.projects.action.open_editor"), systemImage: "slider.horizontal.3")
                    }

                    Button {
                        onRequestRename(project)
                    } label: {
                        Label(L10n.tr("ios.projects.action.rename_project"), systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        onRequestDelete(project)
                    } label: {
                        Label(L10n.tr("ios.projects.action.delete_project"), systemImage: "trash")
                    }
                    .disabled(store.isProcessing(projectID: project.projectId))
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            store.reloadProjects()
        }
    }
}
#endif
