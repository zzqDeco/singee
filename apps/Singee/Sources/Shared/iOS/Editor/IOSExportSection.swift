// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Final D10 editor section summarizing the active export format and launching the Export & Share sheet.
struct IOSExportSection: View {
    let store: IOSSessionStore
    let project: SingeeCore.ProjectSummary
    let onOpenExportSheet: () -> Void

    var body: some View {
        let isBusy = store.isProcessing(projectID: project.projectId)

        VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            SingeeSectionHeader(SingeeEditorSection.export.title) {
                SingeeStatusBadge(
                    store.selectedExportFormat.shortLabel,
                    kind: store.lastExportedFileURL != nil ? .success : .neutral,
                    systemImage: store.lastExportedFileURL != nil ? "checkmark.circle.fill" : "square.and.arrow.up"
                )
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.m) {
                Text(L10n.fmt("editor.ios.export_summary", store.selectedExportFormat.shortLabel))
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    onOpenExportSheet()
                } label: {
                    Label(L10n.tr("ios.export.title"), systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy)
            }
            .singeeStageSurface(.card)
        }
    }
}
#endif
