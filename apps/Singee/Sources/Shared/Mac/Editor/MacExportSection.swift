// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

struct MacExportSection: View {
    let store: SingeeSessionStore
    let project: SingeeCore.ProjectSummary
    @Binding var showVinylExportSheet: Bool

    private var exportFormatBinding: Binding<MacExportFormat> {
        Binding(
            get: { store.selectedExportFormat },
            set: { store.selectedExportFormat = $0 }
        )
    }

    var body: some View {
        let isProcessing = store.isProcessing(projectID: project.instanceKey)
        let isExportingThis = store.exportingProjectID == project.instanceKey

        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader(SingeeEditorSection.export.title)

            Divider()

            HStack(spacing: SingeeSpacing.s) {
                Picker(L10n.tr("mac.projects.export.format_picker"), selection: exportFormatBinding) {
                    ForEach(MacExportFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format)
                    }
                }
                .controlSize(.small)
                .frame(maxWidth: 260)
                .disabled(isProcessing || store.isExporting)

                Spacer(minLength: SingeeSpacing.s)

                Button {
                    showVinylExportSheet = true
                } label: {
                    Label(L10n.tr("editor.vinyl.title"), systemImage: "opticaldisc.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(isProcessing || store.isExporting || store.isExportingVinylVideo)
                .accessibilityIdentifier("btn-open-vinyl-export")

                Button {
                    Task { await store.exportSelectedProject(format: store.selectedExportFormat) }
                } label: {
                    HStack(spacing: SingeeSpacing.xs) {
                        if isExportingThis {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Text(
                            isExportingThis
                                ? L10n.tr("mac.projects.export.exporting")
                                : L10n.tr("action.export")
                        )
                    }
                }
                .buttonStyle(.singeePrimary)
                .controlSize(.regular)
                .disabled(isProcessing || store.isExporting || store.isExportingVinylVideo)
                .accessibilityIdentifier("btn-export")
            }

            if let notice = store.lastExportNotice {
                HStack(spacing: SingeeSpacing.s) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(SingeeColor.successText)
                        .font(.caption)
                        .accessibilityHidden(true)

                    Text(notice)
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if store.lastExportedURL != nil {
                        Button(L10n.tr("mac.projects.action.reveal_in_finder")) {
                            store.revealLastExportInFinder()
                        }
                        .buttonStyle(.link)
                        .singeeTextStyle(.caption)
                    }
                }
            }
        }
        .singeeStageSurface(.card, padding: SingeeSpacing.m)
    }
}
#endif
