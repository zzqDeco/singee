// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import PhotosUI
import SingeeApple
import SwiftUI

/// Sheet for exporting and sharing the active take as Audio (M4A/WAV) or Spinning Vinyl MP4 Video.
struct IOSExportShareSheet: View {
    private enum ExportTab: Int {
        case audio
        case vinylVideo
    }

    let store: IOSSessionStore

    @Environment(\.dismiss) private var dismiss
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var selectedTab: ExportTab = .audio
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var coverImageData: Data?

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var songTitle: String {
        guard let project = store.selectedProject else { return "Singee" }
        return SingeeProjectTitleFormatter.displayTitle(IOSSessionStore.projectTitle(project))
    }

    var body: some View {
        SingeeSheetScaffold(
            title: L10n.tr("ios.export.title"),
            content: {
                ScrollView {
                    VStack(alignment: .leading, spacing: SingeeSpacing.l) {
                        if let issue = store.feedback.issues.first(where: { $0.id == "export_failed" || $0.id == "general_error" }) {
                            SingeeInlineIssue(
                                issue,
                                onAction: { store.handleRecoveryAction($0) },
                                onDismiss: { store.feedback.resolve(issueID: issue.id) }
                            )
                        }

                        Picker(L10n.tr("ios.export.title"), selection: $selectedTab) {
                            Text(L10n.tr("shared.vinyl.export_tab_audio")).tag(ExportTab.audio)
                            Text(L10n.tr("editor.vinyl.title")).tag(ExportTab.vinylVideo)
                        }
                        .pickerStyle(.segmented)
                        .disabled(store.isExporting || store.isExportingVinylVideo)

                        if selectedTab == .audio {
                            audioExportContent
                        } else {
                            vinylVideoExportContent
                        }
                    }
                    .padding(SingeeSpacing.l)
                }
            },
            primary: SingeeSheetAction(L10n.tr("action.done")) {
                if store.isExportingVinylVideo {
                    store.cancelVinylVideoExport()
                }
                dismiss()
            }
        )
        .singeeToastHost(store.feedback)
        .preferredColorScheme(currentAppearance.preferredColorScheme)
        .environment(\.locale, SingeeLocaleController.shared.activeLocale)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(store.isExporting || store.isExportingVinylVideo)
        .onDisappear {
            if store.isExportingVinylVideo {
                store.cancelVinylVideoExport()
            }
        }
        .onChange(of: pickedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    coverImageData = data
                }
            }
        }
    }

    private var audioExportContent: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.l) {
            HStack(spacing: SingeeSpacing.m) {
                formatTile(format: .m4a, subtitle: L10n.tr("ios.export.m4a_subtitle"))
                formatTile(format: .wav, subtitle: L10n.tr("ios.export.wav_subtitle"))
            }

            Button {
                let format = store.selectedExportFormat
                Task {
                    await store.exportSelectedProject(format: format)
                }
            } label: {
                HStack(spacing: SingeeSpacing.s) {
                    if store.isExporting {
                        ProgressView().controlSize(.small)
                        Text(L10n.fmt("ios.export.exporting", store.selectedExportFormat.shortLabel))
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .accessibilityHidden(true)
                        Text(L10n.fmt("ios.export.export_button", store.selectedExportFormat.shortLabel))
                    }
                }
                .singeeTextStyle(.bodyEmphasized)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.singeePrimary)
            .disabled(store.isExporting || (store.selectedProjectID.map { store.isProcessing(projectID: $0) } ?? true))

            if let notice = store.lastExportNotice {
                SingeeStatusBadge(notice, kind: .success, systemImage: "checkmark.circle.fill")
            }

            if let exportedURL = store.lastExportedFileURL {
                ShareLink(item: exportedURL) {
                    Label(L10n.tr("ios.export.share_audio"), systemImage: "square.and.arrow.up")
                        .singeeTextStyle(.bodyEmphasized)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var vinylVideoExportContent: some View {
        VStack(spacing: SingeeSpacing.l) {
            SpinningVinylPreviewView(
                coverImageData: coverImageData,
                title: songTitle,
                isSpinning: true,
                size: 210
            )

            Text(L10n.tr("shared.vinyl.subtitle"))
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            let hasCover = coverImageData != nil
            HStack(spacing: SingeeSpacing.m) {
                PhotosPicker(selection: $pickedPhotoItem, matching: .images) {
                    Label(
                        L10n.tr(hasCover ? "shared.vinyl.change_cover" : "shared.vinyl.pick_cover"),
                        systemImage: "photo.on.rectangle"
                    )
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(store.isExportingVinylVideo)

                if hasCover {
                    Button(L10n.tr("shared.vinyl.reset_cover")) {
                        pickedPhotoItem = nil
                        coverImageData = nil
                    }
                    .frame(minHeight: 44)
                    .buttonStyle(.bordered)
                    .disabled(store.isExportingVinylVideo)
                }
            }

            if store.isExportingVinylVideo {
                VStack(spacing: SingeeSpacing.s) {
                    ProgressView(value: min(max(store.vinylExportProgress, 0), 1))
                    HStack {
                        Text(
                            L10n.fmt(
                                "shared.vinyl.exporting_progress",
                                String(Int((store.vinylExportProgress * 100).rounded()))
                            )
                        )
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                        Spacer()

                        Button(L10n.tr("action.cancel"), role: .destructive) {
                            store.cancelVinylVideoExport()
                        }
                        .frame(minHeight: 44)
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                Button {
                    Task {
                        _ = await store.exportVinylVideoForSelectedProject(coverImageData: coverImageData)
                    }
                } label: {
                    Label(L10n.tr("shared.vinyl.export_action"), systemImage: "opticaldisc.fill")
                        .singeeTextStyle(.bodyEmphasized)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.singeePrimary)
                .disabled(store.isExporting || (store.selectedProjectID.map { store.isProcessing(projectID: $0) } ?? true))
            }

            if let vinylURL = store.lastExportedVinylURL, !store.isExportingVinylVideo {
                ShareLink(item: vinylURL) {
                    Label(L10n.tr("shared.vinyl.share_video"), systemImage: "square.and.arrow.up")
                        .singeeTextStyle(.bodyEmphasized)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func formatTile(format: IOSExportFormat, subtitle: String) -> some View {
        let isSelected = store.selectedExportFormat == format
        return Button {
            store.selectedExportFormat = format
        } label: {
            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                HStack {
                    Text(format.shortLabel)
                        .singeeTextStyle(.sectionTitle)
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(isSelected ? SingeeColor.brand : Color.secondary.opacity(SingeeOpacity.strong))
                        .accessibilityHidden(true)
                }
                Text(subtitle)
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(SingeeSpacing.m)
            .background(
                isSelected
                    ? SingeeColor.brand.opacity(SingeeOpacity.subtle)
                    : Color.secondary.opacity(SingeeOpacity.subtle),
                in: RoundedRectangle(cornerRadius: SingeeRadius.large, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SingeeRadius.large, style: .continuous)
                    .strokeBorder(
                        isSelected ? SingeeColor.brand : Color.clear,
                        lineWidth: 1.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: SingeeRadius.large, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(store.isExporting)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
