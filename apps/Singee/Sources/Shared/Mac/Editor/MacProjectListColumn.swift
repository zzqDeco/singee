// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

struct MacProjectListColumn: View {
    let store: SingeeSessionStore
    @Binding var searchQuery: String
    let filteredProjects: [SingeeCore.ProjectSummary]
    let onRename: (SingeeCore.ProjectSummary) -> Void
    let onDelete: (SingeeCore.ProjectSummary) -> Void

    @State private var hoveredProjectID: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: SingeeSpacing.s) {
                HStack(spacing: SingeeSpacing.s) {
                    Text(L10n.tr("nav.projects"))
                        .singeeTextStyle(.sectionTitle)
                        .foregroundStyle(.primary)

                    if !store.projects.isEmpty {
                        Text("\(store.projects.count)")
                            .singeeTextStyle(.captionEmphasized)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, SingeeSpacing.s)
                            .padding(.vertical, SingeeSpacing.xxs)
                            .background(Color.primary.opacity(SingeeOpacity.subtle), in: Capsule())
                    }

                    Spacer(minLength: SingeeSpacing.xs)

                    Button {
                        store.reloadProjects()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .help(L10n.tr("mac.projects.list.refresh_help"))
                }

                HStack(spacing: SingeeSpacing.s) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)

                    TextField(L10n.tr("editor.projects.search_prompt"), text: $searchQuery)
                        .textFieldStyle(.plain)
                        .singeeTextStyle(.caption)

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
                .padding(.horizontal, SingeeSpacing.s)
                .padding(.vertical, SingeeSpacing.xs)
                .background(
                    Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                )
            }
            .padding(.horizontal, SingeeSpacing.m)
            .padding(.vertical, SingeeSpacing.s)

            Divider()

            if store.projects.isEmpty {
                SingeeEmptyState(
                    L10n.tr("editor.projects.empty_title"),
                    systemImage: "waveform",
                    description: L10n.tr("mac.projects.empty.description")
                ) {
                    Button(L10n.tr("editor.projects.empty_action")) {
                        store.selectTab(.record)
                    }
                    .buttonStyle(.singeePrimary)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredProjects.isEmpty {
                SingeeEmptyState(
                    L10n.tr("mac.projects.search_empty.title"),
                    systemImage: "magnifyingglass"
                ) {
                    Button(L10n.tr("mac.projects.list.clear_search")) {
                        searchQuery = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: SingeeSpacing.xxs) {
                        ForEach(filteredProjects, id: \.projectId) { project in
                            MacProjectRow(
                                store: store,
                                project: project,
                                isHovered: hoveredProjectID == project.projectId,
                                onSelect: {
                                    if project.projectId != store.selectedProjectID {
                                        store.selectProject(id: project.projectId, reloadPlayer: true)
                                    }
                                },
                                onRename: { onRename(project) },
                                onDelete: { onDelete(project) }
                            )
                            .onHover { hovering in
                                if hovering {
                                    hoveredProjectID = project.projectId
                                } else if hoveredProjectID == project.projectId {
                                    hoveredProjectID = nil
                                }
                            }
                            .contextMenu {
                                MacProjectRowMenuItems(
                                    store: store,
                                    project: project,
                                    onRename: { onRename(project) },
                                    onDelete: { onDelete(project) }
                                )
                            }
                        }
                    }
                    .padding(SingeeSpacing.s)
                }
                .accessibilityIdentifier("project-list")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
#endif
