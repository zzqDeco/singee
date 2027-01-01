// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

struct MacExportSection: View {
    let store: SingeeSessionStore
    let project: SingeeCore.ProjectSummary
    @Binding var showVinylExportSheet: Bool

    var body: some View {
        let isProcessing = store.isProcessing(projectID: project.instanceKey)
        let isExportingThis = store.exportingProjectID == project.instanceKey

        let formatPickerGroup = HStack(alignment: .center, spacing: SingeeSpacing.s) {
            Text(L10n.tr("mac.projects.export.format_picker"))
                .singeeTextStyle(.captionEmphasized)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Menu {
                ForEach(MacExportFormat.allCases, id: \.self) { format in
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
                let formatShape = RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                HStack(spacing: SingeeSpacing.s) {
                    Text(store.selectedExportFormat.title)
                        .singeeTextStyle(.captionEmphasized)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, SingeeSpacing.m)
                .frame(minHeight: 32)
                .background(SingeeColor.stageInset, in: formatShape)
                .overlay(formatShape.strokeBorder(SingeeColor.stageBorder, lineWidth: 1))
                .contentShape(formatShape)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(isProcessing || store.isExporting)
            .accessibilityLabel(L10n.tr("mac.projects.export.format_picker"))
            .accessibilityValue(store.selectedExportFormat.title)
        }
        .fixedSize(horizontal: true, vertical: false)

        let exportActionButtonsGroup = HStack(alignment: .center, spacing: SingeeSpacing.s) {
            Button {
                showVinylExportSheet = true
            } label: {
                Label(L10n.tr("editor.vinyl.title"), systemImage: "opticaldisc.fill")
            }
            .buttonStyle(.singeeSecondary)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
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
            .fixedSize(horizontal: true, vertical: false)
            .disabled(isProcessing || store.isExporting || store.isExportingVinylVideo)
            .accessibilityIdentifier("btn-export")
        }
        .fixedSize(horizontal: true, vertical: false)

        return VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader(SingeeEditorSection.export.title)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: SingeeSpacing.m) {
                    formatPickerGroup
                    Spacer(minLength: SingeeSpacing.s)
                    exportActionButtonsGroup
                }

                VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                    HStack(alignment: .center, spacing: SingeeSpacing.s) {
                        formatPickerGroup
                        Spacer(minLength: 0)
                    }
                    HStack(alignment: .center, spacing: SingeeSpacing.s) {
                        Spacer(minLength: 0)
                        exportActionButtonsGroup
                    }
                }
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
