// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Final D10 editor section summarizing the active export format and launching the Export & Share sheet.
struct IOSExportSection: View {
    let store: IOSSessionStore
    let project: SingeeCore.ProjectSummary
    let onOpenExportSheet: (IOSExportSheetTab) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let minTouchTarget: CGFloat = SingeeSpacing.xxl + SingeeSpacing.m // 44pt

    var body: some View {
        let isBusy = store.isProcessing(projectID: project.projectId)

        let vinylButton = Button {
            onOpenExportSheet(.vinylVideo)
        } label: {
            Label(L10n.tr("editor.vinyl.title"), systemImage: "opticaldisc.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.singeeSecondary)
        .disabled(isBusy)

        let exportButton = Button {
            onOpenExportSheet(.audio)
        } label: {
            Label(L10n.tr("ios.export.title"), systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.singeePrimary)
        .disabled(isBusy)

        return VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader(SingeeEditorSection.export.title) {
                Menu {
                    ForEach(IOSExportFormat.allCases) { format in
                        Button {
                            store.selectedExportFormat = format
                        } label: {
                            if store.selectedExportFormat == format {
                                Label(format.title, systemImage: "checkmark")
                            } else {
                                Text(format.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: SingeeSpacing.xs) {
                        Text(store.selectedExportFormat.shortLabel)
                            .singeeTextStyle(.captionEmphasized)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, SingeeSpacing.m)
                    .padding(.vertical, SingeeSpacing.xs)
                    .frame(minHeight: SingeeSpacing.xxl)
                    .background(SingeeColor.stageInset, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(SingeeColor.stageBorder, lineWidth: 1)
                    )
                    .frame(minHeight: Self.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel(L10n.tr("settings.default_export_format"))
                .accessibilityValue(store.selectedExportFormat.title)
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: SingeeSpacing.s) {
                    exportButton
                    vinylButton
                }
            } else {
                HStack(spacing: SingeeSpacing.s) {
                    vinylButton
                    exportButton
                }
            }

            if let notice = store.lastExportNotice {
                SingeeStatusBadge(notice, kind: .success, systemImage: "checkmark.circle.fill")
            }
        }
        .singeeStageSurface(.card, padding: SingeeSpacing.m)
    }
}
#endif
