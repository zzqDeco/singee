// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeApple
import SwiftUI

/// Modal sheet for importing, accepting license/attribution for, and removing optional
/// offline CoreAI model packs (`stem-mdx-inst-hq-3` and `denoise-dfnet3`).
struct ModelPackSheet: View {
    let store: SingeeSessionStore

    @Environment(\.colorScheme) private var colorScheme
    @State private var didCopyCommand = false

    private var entry: ModelPackCatalogEntry {
        store.activeModelSheetEntry
    }

    private var meta: InstalledModelPackMeta? {
        store.activeModelSheetMetadata
    }

    private var packState: ModelPackInstallState {
        store.activeModelSheetState
    }

    private var activePackIDBinding: Binding<String> {
        Binding(
            get: { store.activeModelSheetPackID },
            set: { newID in
                store.activeModelSheetPackID = newID
                store.modelPackErrorMessage = nil
                didCopyCommand = false
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SlidingCapsuleSwitch(
                options: [
                    (title: L10n.tr("mac.model.tab.stem"), value: store.stemPackEntry.id),
                    (title: L10n.tr("mac.model.tab.denoise"), value: store.denoisePackEntry.id),
                    (title: L10n.tr("mac.model.tab.voxglue_general"), value: store.voxglueGeneralPackEntry.id),
                    (title: L10n.tr("mac.model.tab.voxglue_dfnet3"), value: store.voxglueDfnet3PackEntry.id),
                ],
                selection: activePackIDBinding,
                accent: SingeePalette.vocalAccent,
                isEnabled: !store.isImportingModelPack,
                accessibilityId: "picker-model-pack"
            )

            headerSection

            Text(entry.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            licenseCard

            if let errorMessage = store.modelPackErrorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(SingeePalette.dangerRed)
                        .font(.callout)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    SingeePalette.dangerRed.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(SingeePalette.dangerRed.opacity(0.28), lineWidth: 1)
                )
            }

            stateSpecificBody

            Divider()

            footerActions
        }
        .padding(18)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .background(SingeePalette.canvasBackground(colorScheme))
        .interactiveDismissDisabled(store.isImportingModelPack)
        .task(id: didCopyCommand) {
            guard didCopyCommand else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled {
                didCopyCommand = false
            }
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(SingeePalette.vocalAccent.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.title3)
                    .foregroundStyle(SingeePalette.vocalAccent)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.displayName)
                    .font(.headline)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    Text("v\(meta?.version ?? entry.descriptor.version)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())

                    statusPill
                }
            }

            Spacer(minLength: 0)
        }
    }

    private var statusPill: some View {
        let (label, tint): (String, Color) = switch packState {
        case .ready:
            (L10n.tr("mac.model.status.ready"), SingeePalette.okGreen)
        case .installedPendingLicense:
            (L10n.tr("mac.model.status.pending_license"), SingeePalette.warnAmber)
        case .notInstalled:
            (L10n.tr("mac.model.status.not_installed"), .secondary)
        case .downloading:
            (L10n.tr("mac.model.status.downloading"), SingeePalette.vocalAccent)
        case .failed:
            (L10n.tr("mac.model.status.failed"), SingeePalette.dangerRed)
        }

        return Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.14),
                in: Capsule()
            )
    }

    private var licenseCard: some View {
        let licenseText = (meta?.weightsLicense.isEmpty == false)
            ? (meta?.weightsLicense ?? entry.descriptor.weightsLicense)
            : entry.descriptor.weightsLicense
        let attributionText = (meta?.attribution.isEmpty == false)
            ? (meta?.attribution ?? entry.descriptor.attribution)
            : entry.descriptor.attribution

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(L10n.tr("mac.model.license.section_title"))
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                if entry.descriptor.nonCommercialOnly {
                    Text(L10n.tr("mac.model.license.non_commercial"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(SingeePalette.warnAmber)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(SingeePalette.warnAmber.opacity(0.14), in: Capsule())
                } else {
                    Text(L10n.tr("mac.model.license.permissive"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(SingeePalette.okGreen)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(SingeePalette.okGreen.opacity(0.14), in: Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("mac.model.license.weights_license"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
                Text(licenseText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("mac.model.license.attribution"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
                Text(attributionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if packState.isInstalled, let meta {
                Divider()
                    .opacity(0.55)

                HStack(spacing: 8) {
                    Text(L10n.tr("mac.model.meta.size"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: meta.sizeBytes, countStyle: .file))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("mac.model.meta.sha256"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(meta.sha256)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .studioCard(cornerRadius: 12, padding: 12)
    }

    @ViewBuilder
    private var stateSpecificBody: some View {
        switch packState {
        case .notInstalled:
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("mac.model.not_installed.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Text(entry.convertHintCommand)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button(didCopyCommand ? L10n.tr("mac.common.copied") : L10n.tr("mac.model.copy_command")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.convertHintCommand, forType: .string)
                        didCopyCommand = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .studioInset(cornerRadius: 10, padding: 10)
            }

        case .installedPendingLicense:
            Text(L10n.tr("mac.model.pending_license.notice"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .studioInset(cornerRadius: 10, padding: 10)

        case .ready:
            EmptyView()

        case let .downloading(progress):
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    L10n.fmt(
                        "mac.model.downloading_progress",
                        String(Int((min(max(progress, 0), 1) * 100).rounded()))
                    )
                )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                ProgressView(value: min(max(progress, 0), 1), total: 1.0)
            }
            .studioInset(cornerRadius: 10, padding: 10)

        case let .failed(message):
            Text(message.isEmpty ? L10n.tr("mac.model.failed.fallback") : message)
                .font(.caption)
                .foregroundStyle(SingeePalette.dangerRed)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var footerActions: some View {
        switch packState {
        case .notInstalled:
            HStack(spacing: 8) {
                importButton
                Spacer()
                Button(L10n.tr("mac.common.close")) {
                    store.dismissModelPackSheet()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(store.isImportingModelPack)
                .accessibilityIdentifier("btn-close-model-sheet")
            }

        case .installedPendingLicense:
            HStack(spacing: 8) {
                Button(L10n.tr("mac.model.action.remove"), role: .destructive) {
                    store.removeActiveModelPack()
                }
                .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)

                Spacer()

                Button(L10n.tr("mac.common.cancel")) {
                    store.dismissModelPackSheet()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("btn-close-model-sheet")

                Button(L10n.tr("mac.model.action.accept_license")) {
                    store.acceptActiveModelPackLicense()
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("btn-accept-model-license")
            }

        case .ready:
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Button(L10n.tr("mac.model.action.remove"), role: .destructive) {
                        store.removeActiveModelPack()
                    }
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)

                    Text(L10n.tr("mac.model.remove_safe_note"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(L10n.tr("mac.common.done")) {
                    store.dismissModelPackSheet()
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("btn-close-model-sheet")
            }

        case .downloading:
            HStack {
                Spacer()
                Button(L10n.tr("mac.common.close")) {
                    store.dismissModelPackSheet()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("btn-close-model-sheet")
            }

        case .failed:
            HStack(spacing: 8) {
                importButton
                Button(L10n.tr("mac.model.action.remove"), role: .destructive) {
                    store.removeActiveModelPack()
                }
                .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                Spacer()
                Button(L10n.tr("mac.common.close")) {
                    store.dismissModelPackSheet()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(store.isImportingModelPack)
                .accessibilityIdentifier("btn-close-model-sheet")
            }
        }
    }

    private var importButton: some View {
        Button {
            Task { await store.importLocalActiveModelPack() }
        } label: {
            HStack(spacing: 6) {
                if store.isImportingModelPack {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(
                    store.isImportingModelPack
                        ? L10n.tr("mac.model.action.importing")
                        : L10n.tr("mac.model.action.import_local")
                )
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(SingeePalette.vocalAccent)
        .disabled(store.isImportingModelPack)
        .accessibilityIdentifier("btn-import-model-pack")
    }
}
#endif
