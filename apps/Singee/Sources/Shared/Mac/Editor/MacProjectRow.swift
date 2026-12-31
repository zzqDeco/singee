// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

struct MacProjectRow: View {
    let store: SingeeSessionStore
    let project: SingeeCore.ProjectSummary
    let isHovered: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    private var rawTitle: String {
        SingeeSessionStore.projectTitle(project)
    }

    private var displayTitle: String {
        SingeeProjectTitleFormatter.displayTitle(rawTitle)
    }

    private var isSelected: Bool {
        store.selectedProjectID == project.projectId
    }

    private var statusBadge: (label: String, kind: SingeeStatusBadge.Kind)? {
        if project.hasPolishedVocal && project.usePolishedVocal {
            return (L10n.tr("editor.badge.tuned"), .vocal)
        }
        if project.hasCleanVocal {
            return (L10n.tr("editor.badge.cleaned"), .brand)
        }
        if project.hasBgmInstrumental {
            return (L10n.tr("record.badge.instrumental"), .success)
        }
        return nil
    }

    var body: some View {
        let totalMs = max(project.vocalDurationMs, project.bgmDurationMs)
        let processing = store.isProcessing(projectID: project.projectId)

        HStack(alignment: .center, spacing: SingeeSpacing.xs) {
            Capsule()
                .fill(isSelected ? SingeeColor.brand : Color.clear)
                .frame(width: SingeeSpacing.xxs + 1)
                .padding(.vertical, SingeeSpacing.xxs)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: SingeeSpacing.xs) {
                    Text(displayTitle)
                        .singeeTextStyle(.bodyEmphasized)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: SingeeSpacing.xs)

                    Text(SingeeSessionStore.formatDuration(ms: totalMs))
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: SingeeSpacing.xs) {
                    Text("\(MacEditorFormatting.compactDate(project.createdAt)) · \(project.accompanimentMode.localizedShortLabel)")
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: SingeeSpacing.xxs)

                    if processing {
                        ProgressView()
                            .controlSize(.mini)
                    } else if let statusBadge {
                        SingeeStatusBadge(statusBadge.label, kind: statusBadge.kind)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Menu {
                MacProjectRowMenuItems(
                    store: store,
                    project: project,
                    onRename: onRename,
                    onDelete: onDelete
                )
            } label: {
                Image(systemName: "ellipsis")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: SingeeSpacing.xl, height: SingeeSpacing.xl)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isHovered || isSelected ? 1 : 0)
            .allowsHitTesting(isHovered || isSelected)
            .accessibilityLabel(L10n.tr("mac.projects.row.more_actions"))
        }
        .padding(.horizontal, SingeeSpacing.s)
        .padding(.vertical, SingeeSpacing.s)
        .background(
            isSelected
                ? SingeeColor.brand.opacity(SingeeOpacity.muted)
                : (isHovered ? Color.primary.opacity(SingeeOpacity.subtle) : Color.clear),
            in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                .strokeBorder(
                    isSelected ? SingeeColor.brand.opacity(SingeeOpacity.medium) : Color.clear,
                    lineWidth: 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous))
        .onTapGesture {
            onSelect()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-row-\(project.projectId)")
        .accessibilityLabel(displayTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct MacProjectRowMenuItems: View {
    let store: SingeeSessionStore
    let project: SingeeCore.ProjectSummary
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(L10n.tr("mac.projects.action.rename")) {
            onRename()
        }
        .disabled(store.exportingProjectID == project.projectId)

        Button(L10n.tr("mac.projects.action.reveal_in_finder")) {
            store.revealProjectInFinder(id: project.projectId)
        }

        Divider()

        Button(L10n.tr("mac.projects.action.move_to_trash"), role: .destructive) {
            onDelete()
        }
        .disabled(store.isProcessing(projectID: project.projectId))
    }
}
#endif
