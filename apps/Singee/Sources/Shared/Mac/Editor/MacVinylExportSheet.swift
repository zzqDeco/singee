// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI
import UniformTypeIdentifiers

struct MacVinylExportSheet: View {
    let store: SingeeSessionStore

    @Environment(\.dismiss) private var dismiss
    @State private var coverImageData: Data? = nil
    @State private var isDropTargeted = false

    private var songTitle: String {
        guard let project = store.selectedProject else { return "Singee" }
        return SingeeProjectTitleFormatter.displayTitle(SingeeSessionStore.projectTitle(project))
    }

    private var hasExportedVideo: Bool {
        store.lastExportedVinylURL != nil && !store.isExportingVinylVideo
    }

    private var primaryAction: SingeeSheetAction? {
        guard !store.isExportingVinylVideo else { return nil }
        if hasExportedVideo {
            return SingeeSheetAction(
                L10n.tr("action.done"),
                accessibilityIdentifier: "btn-vinyl-done"
            ) {
                dismiss()
            }
        }
        return SingeeSheetAction(
            L10n.tr("shared.vinyl.export_action"),
            accessibilityIdentifier: "btn-vinyl-export"
        ) {
            Task {
                _ = await store.exportVinylVideoForSelectedProject(
                    coverImageData: coverImageData,
                    promptForDestination: true
                )
            }
        }
    }

    var body: some View {
        SingeeSheetScaffold(
            title: L10n.tr("shared.vinyl.export_title"),
            content: {
                VStack(spacing: SingeeSpacing.l) {
                    if let issue = store.feedback.issues.first(where: { $0.id == "export_failed" || $0.id == "general_error" }) {
                        SingeeInlineIssue(
                            issue,
                            onAction: { store.handleRecoveryAction($0) },
                            onDismiss: { store.feedback.resolve(issueID: issue.id) }
                        )
                    }

                    Text(L10n.tr("shared.vinyl.subtitle"))
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)

                    SpinningVinylPreviewView(
                        coverImageData: coverImageData,
                        title: songTitle,
                        isSpinning: true,
                        size: 248
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: SingeeRadius.large, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? SingeeColor.brand : Color.clear,
                                style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                            )
                    )
                    .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
                        handleImageDrop(providers)
                    }

                    Text(L10n.tr("shared.vinyl.drop_cover_hint"))
                        .singeeTextStyle(.footnote)
                        .foregroundStyle(.secondary)

                    HStack(spacing: SingeeSpacing.s) {
                        Button {
                            pickCoverImage()
                        } label: {
                            Label(
                                L10n.tr(coverImageData == nil ? "shared.vinyl.pick_cover" : "shared.vinyl.change_cover"),
                                systemImage: "photo.on.rectangle"
                            )
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isExportingVinylVideo)

                        if coverImageData != nil {
                            Button(L10n.tr("shared.vinyl.reset_cover")) {
                                coverImageData = nil
                            }
                            .buttonStyle(.bordered)
                            .disabled(store.isExportingVinylVideo)
                        }
                    }

                    if store.isExportingVinylVideo {
                        VStack(spacing: SingeeSpacing.s) {
                            ProgressView(value: min(max(store.vinylExportProgress, 0), 1))
                            HStack(spacing: SingeeSpacing.s) {
                                Text(
                                    L10n.fmt(
                                        "shared.vinyl.exporting_progress",
                                        String(Int((store.vinylExportProgress * 100).rounded()))
                                    )
                                )
                                .singeeTextStyle(.stageValue)
                                .foregroundStyle(.secondary)

                                Spacer(minLength: SingeeSpacing.s)

                                Button(L10n.tr("action.cancel"), role: .destructive) {
                                    store.cancelVinylVideoExport()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    if let vinylURL = store.lastExportedVinylURL, !store.isExportingVinylVideo {
                        HStack(spacing: SingeeSpacing.s) {
                            ShareLink(item: vinylURL) {
                                Label(L10n.tr("shared.vinyl.share_video"), systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.singeePrimary)
                            .accessibilityIdentifier("btn-vinyl-share")

                            Button(L10n.tr("mac.projects.action.reveal_in_finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([vinylURL])
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("btn-vinyl-reveal")

                            Button(L10n.tr("shared.vinyl.export_action")) {
                                Task {
                                    _ = await store.exportVinylVideoForSelectedProject(
                                        coverImageData: coverImageData,
                                        promptForDestination: true
                                    )
                                }
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("btn-vinyl-reexport")
                        }
                    }
                }
                .padding(SingeeSpacing.l)
            },
            primary: primaryAction,
            onCancel: hasExportedVideo ? nil : {
                if store.isExportingVinylVideo {
                    store.cancelVinylVideoExport()
                }
                dismiss()
            },
            cancelAccessibilityIdentifier: "btn-vinyl-cancel"
        )
        .frame(width: 440)
        .singeeToastHost(store.feedback)
        .interactiveDismissDisabled(store.isExportingVinylVideo)
        .onDisappear {
            if store.isExportingVinylVideo {
                store.cancelVinylVideoExport()
            }
        }
    }

    private func pickCoverImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            coverImageData = data
        }
    }

    private func handleImageDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL? = if let data = item as? Data {
                    URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    item as? URL
                }
                if let url, let bytes = try? Data(contentsOf: url) {
                    Task { @MainActor in
                        self.coverImageData = bytes
                    }
                }
            }
            return true
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                if let data {
                    Task { @MainActor in
                        self.coverImageData = data
                    }
                }
            }
            return true
        }
        return false
    }
}
#endif
