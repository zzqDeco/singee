// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AppKit
import Foundation
import SingeeApple
import SwiftUI

private struct MacLicenseReviewRequest: Identifiable {
    let id = UUID()
    let entries: [ModelPackCatalogEntry]
}

/// Capability-oriented offline CoreAI model manager shared between the native macOS
/// Settings window ("Offline AI" tab) and the modal sheet opened from Record/Projects.
///
/// Implements Decision 2A: groups `mix-voxglue-v4` (`General`) and `mix-voxglue-dfnet3-v4`
/// (`DFNet3`) into one user-facing "VoxGlue v4 Smart Mix" capability with an expandable
/// sub-weights breakdown, unified download/license/remove actions, and collapsed advanced
/// local import & SHA-256 checksums.
struct MacOfflineModelsManagerView: View {
    let store: SingeeSessionStore
    let isEmbeddedInSettings: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var showVoxGlueSubweights = false
    @State private var showAdvancedDetails = false
    @State private var licenseReviewRequest: MacLicenseReviewRequest?

    private var voxGlueEntries: [ModelPackCatalogEntry] {
        [store.voxglueGeneralPackEntry, store.voxglueDfnet3PackEntry]
    }

    private var readySummaryText: String {
        if store.modelsStorageBytes > 0 {
            return L10n.fmt(
                "shared.models.summary.ready_with_size",
                String(store.readyCapabilityCount),
                "5",
                SingeeDiskUsage.formatBytes(store.modelsStorageBytes)
            )
        }
        return L10n.fmt(
            "shared.models.summary.ready_count",
            String(store.readyCapabilityCount),
            "5"
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            summaryHeaderCard

            if let errorMessage = store.modelPackErrorMessage {
                errorBanner(errorMessage)
            }

            VStack(spacing: 10) {
                singleCapabilityCard(
                    entry: store.stemPackEntry,
                    state: store.stemPackState,
                    meta: store.stemPackMetadata,
                    iconName: "waveform.path.ecg.rectangle",
                    iconTint: SingeePalette.vocalAccent,
                    rowId: "row-capability-stem"
                )

                singleCapabilityCard(
                    entry: store.denoisePackEntry,
                    state: store.denoisePackState,
                    meta: store.denoisePackMetadata,
                    iconName: "ear.and.waveform",
                    iconTint: SingeePalette.bgmAccent,
                    rowId: "row-capability-denoise"
                )

                singleCapabilityCard(
                    entry: store.fcpePackEntry,
                    state: store.fcpePackState,
                    meta: store.fcpePackMetadata,
                    iconName: "tuningfork",
                    iconTint: SingeePalette.okGreen,
                    rowId: "row-capability-fcpe"
                )

                singleCapabilityCard(
                    entry: store.voxtunePackEntry,
                    state: store.voxtunePackState,
                    meta: store.voxtunePackMetadata,
                    iconName: "waveform.path.ecg",
                    iconTint: SingeePalette.vocalAccent,
                    rowId: "row-capability-voxtune"
                )

                voxGlueBundleCard
            }

            advancedDisclosureCard
        }
        .sheet(item: $licenseReviewRequest) { request in
            MacModelLicenseReviewSheet(
                store: store,
                entries: request.entries,
                onDismiss: { licenseReviewRequest = nil }
            )
        }
    }

    // MARK: - Top Summary & Batch Action

    private var summaryHeaderCard: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(SingeePalette.vocalAccent.opacity(0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SingeePalette.vocalAccent)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(L10n.tr("shared.settings.section.offline_ai"))
                        .font(.subheadline.weight(.semibold))
                    statusBadge(
                        readySummaryText,
                        tint: store.readyCapabilityCount == 5 ? SingeePalette.okGreen : .secondary
                    )
                }
                Text(L10n.tr("shared.models.core_independent_short"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if store.isImportingModelPack {
                Button(L10n.tr("mac.model.action.cancel_download"), role: .destructive) {
                    store.cancelModelPackDownload()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("btn-cancel-model-download")
            } else if !store.pendingLicensePackEntries.isEmpty {
                Button(L10n.tr("shared.models.action.review_all_licenses")) {
                    licenseReviewRequest = MacLicenseReviewRequest(entries: store.pendingLicensePackEntries)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.warnAmber)
                .controlSize(.small)
                .accessibilityIdentifier("btn-review-all-licenses")
            } else if store.hasDownloadableMissingPacks {
                Button {
                    store.downloadAllMissingModelPacks()
                } label: {
                    Label(L10n.tr("shared.models.action.download_all"), systemImage: "icloud.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .controlSize(.small)
                .accessibilityIdentifier("btn-download-model-pack")
            }
        }
        .studioCard(cornerRadius: 12, padding: 12)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(SingeePalette.dangerRed)
                .font(.callout)
            Text(message)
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

    // MARK: - Single Capability Card (Stem / Denoise)

    private func singleCapabilityCard(
        entry: ModelPackCatalogEntry,
        state: ModelPackInstallState,
        meta: InstalledModelPackMeta?,
        iconName: String,
        iconTint: Color,
        rowId: String
    ) -> some View {
        let sizeBytes = meta?.sizeBytes ?? entry.descriptor.sizeBytes
        let sizeText = SingeeDiskUsage.formatBytes(sizeBytes)
        let licenseTag = entry.descriptor.nonCommercialOnly
            ? L10n.tr("mac.model.license.non_commercial")
            : L10n.tr("mac.model.license.permissive")

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(iconTint.opacity(0.13))
                        .frame(width: 30, height: 30)
                    Image(systemName: iconName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(iconTint)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        packStatusBadge(state)
                    }

                    Text(entry.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Text(sizeText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(licenseTag)
                            .font(.caption2)
                            .foregroundStyle(entry.descriptor.nonCommercialOnly ? SingeePalette.warnAmber : .secondary)
                    }
                }

                Spacer(minLength: 8)

                singlePackTrailingAction(entry: entry, state: state)
            }

            if case let .downloading(progress) = state {
                ProgressView(value: min(max(progress, 0), 1), total: 1.0)
                    .tint(SingeePalette.vocalAccent)
            }
        }
        .studioCard(cornerRadius: 12, padding: 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(rowId)
    }

    @ViewBuilder
    private func singlePackTrailingAction(
        entry: ModelPackCatalogEntry,
        state: ModelPackInstallState
    ) -> some View {
        switch state {
        case .notInstalled, .failed:
            if entry.downloadURL != nil {
                Button(L10n.tr("ios.model_pack.download_button")) {
                    store.downloadModelPacks(ids: [entry.id])
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .controlSize(.small)
                .disabled(store.isImportingModelPack)
            } else {
                Button(L10n.tr("mac.model.action.import_local")) {
                    Task { await store.importLocalModelPack(for: entry.id) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isImportingModelPack)
            }

        case .installedPendingLicense:
            Button(L10n.tr("shared.models.action.review_license")) {
                licenseReviewRequest = MacLicenseReviewRequest(entries: [entry])
            }
            .buttonStyle(.borderedProminent)
            .tint(SingeePalette.warnAmber)
            .controlSize(.small)
            .disabled(store.isImportingModelPack)

        case .ready:
            Button(L10n.tr("mac.model.action.remove"), role: .destructive) {
                store.removeModelPack(id: entry.id)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)

        case let .downloading(progress):
            Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Unified VoxGlue v4 Capability Card (Decision 2A)

    private var voxGlueCombinedSizeText: String {
        let genSize = store.voxglueGeneralPackMetadata?.sizeBytes ?? store.voxglueGeneralPackEntry.descriptor.sizeBytes
        let dfSize = store.voxglueDfnet3PackMetadata?.sizeBytes ?? store.voxglueDfnet3PackEntry.descriptor.sizeBytes
        return SingeeDiskUsage.formatBytes(genSize + dfSize)
    }

    private var voxGlueDownloadingProgress: Double? {
        let gen = store.voxglueGeneralPackState
        let df = store.voxglueDfnet3PackState
        if case let .downloading(p) = gen {
            return df.isInstalled ? p : (p * 0.5)
        }
        if case let .downloading(p) = df {
            return gen.isInstalled ? (0.5 + p * 0.5) : p
        }
        return nil
    }

    private var voxGlueReadyCount: Int {
        (store.voxglueGeneralPackState.isReady ? 1 : 0) + (store.voxglueDfnet3PackState.isReady ? 1 : 0)
    }

    private var voxGluePendingEntries: [ModelPackCatalogEntry] {
        voxGlueEntries.filter { store.state(for: $0.id) == .installedPendingLicense }
    }

    private var voxGlueMissingExists: Bool {
        voxGlueEntries.contains { !store.state(for: $0.id).isInstalled }
    }

    private var voxGlueAnyInstalled: Bool {
        voxGlueEntries.contains { store.state(for: $0.id).isInstalled }
    }

    private var voxGlueStatusBadgeView: some View {
        if voxGlueDownloadingProgress != nil {
            return statusBadge(L10n.tr("mac.model.status.downloading"), tint: SingeePalette.vocalAccent)
        }
        if voxGlueReadyCount == 2 {
            return statusBadge(L10n.tr("mac.model.status.ready"), tint: SingeePalette.okGreen)
        }
        if !voxGluePendingEntries.isEmpty {
            return statusBadge(L10n.tr("mac.model.status.pending_license"), tint: SingeePalette.warnAmber)
        }
        if voxGlueReadyCount == 1 {
            return statusBadge(L10n.fmt("shared.models.voxglue_bundle.partial_status", "1"), tint: SingeePalette.bgmAccent)
        }
        return statusBadge(L10n.tr("mac.model.status.not_installed"), tint: .secondary)
    }

    private var voxGlueBundleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SingeePalette.okGreen.opacity(0.14))
                        .frame(width: 30, height: 30)
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SingeePalette.okGreen)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("shared.models.voxglue_bundle.name"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        voxGlueStatusBadgeView
                    }

                    Text(L10n.tr("shared.models.voxglue_bundle.summary"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Text(voxGlueCombinedSizeText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text("CC BY-NC-SA 4.0 · \(L10n.tr("mac.model.license.non_commercial"))")
                            .font(.caption2)
                            .foregroundStyle(SingeePalette.warnAmber)
                    }
                }

                Spacer(minLength: 8)

                if let progress = voxGlueDownloadingProgress {
                    Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if !voxGluePendingEntries.isEmpty {
                    Button(L10n.tr("shared.models.action.review_license")) {
                        licenseReviewRequest = MacLicenseReviewRequest(entries: voxGluePendingEntries)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.warnAmber)
                    .controlSize(.small)
                    .disabled(store.isImportingModelPack)
                } else if voxGlueMissingExists {
                    Button(L10n.tr("ios.model_pack.download_button")) {
                        store.downloadVoxGlueBundle()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.vocalAccent)
                    .controlSize(.small)
                    .disabled(store.isImportingModelPack)
                } else if voxGlueAnyInstalled {
                    Button(L10n.tr("mac.model.action.remove"), role: .destructive) {
                        store.removeVoxGlueBundle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            }

            if let progress = voxGlueDownloadingProgress {
                ProgressView(value: min(max(progress, 0), 1), total: 1.0)
                    .tint(SingeePalette.vocalAccent)
            }

            DisclosureGroup(
                L10n.tr("shared.models.voxglue_bundle.subweights"),
                isExpanded: $showVoxGlueSubweights
            ) {
                VStack(spacing: 6) {
                    subweightRow(
                        label: L10n.tr("shared.models.voxglue_bundle.general_label"),
                        entry: store.voxglueGeneralPackEntry,
                        state: store.voxglueGeneralPackState,
                        meta: store.voxglueGeneralPackMetadata
                    )
                    subweightRow(
                        label: L10n.tr("shared.models.voxglue_bundle.dfnet3_label"),
                        entry: store.voxglueDfnet3PackEntry,
                        state: store.voxglueDfnet3PackState,
                        meta: store.voxglueDfnet3PackMetadata
                    )
                }
                .padding(.top, 6)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .studioCard(cornerRadius: 12, padding: 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("row-capability-voxglue")
    }

    private func subweightRow(
        label: String,
        entry: ModelPackCatalogEntry,
        state: ModelPackInstallState,
        meta: InstalledModelPackMeta?
    ) -> some View {
        let sizeText = SingeeDiskUsage.formatBytes(meta?.sizeBytes ?? entry.descriptor.sizeBytes)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                Text("v\(meta?.version ?? entry.descriptor.version) · \(sizeText)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 6)
            packStatusBadge(state)
        }
        .studioInset(cornerRadius: 8, padding: 8)
    }

    // MARK: - Collapsed Advanced: Local Import & Checksums

    private var advancedDisclosureCard: some View {
        DisclosureGroup(
            L10n.tr("shared.models.action.advanced_import_checksums"),
            isExpanded: $showAdvancedDetails
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(ModelPackCatalog.all) { entry in
                    let state = store.state(for: entry.id)
                    let meta = store.metadata(for: entry.id)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(entry.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Button(L10n.tr("mac.model.action.import_local")) {
                                Task { await store.importLocalModelPack(for: entry.id) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(store.isImportingModelPack)
                        }

                        if state.isInstalled, let meta {
                            Text("\(L10n.tr("mac.model.meta.sha256")): \(meta.sha256)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .textSelection(.enabled)
                                .lineLimit(2)
                        }
                    }
                    .studioInset(cornerRadius: 8, padding: 8)
                }
            }
            .padding(.top, 8)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .studioCard(cornerRadius: 12, padding: 12)
        .accessibilityIdentifier("disclosure-advanced-models")
    }

    // MARK: - Badges

    private func packStatusBadge(_ state: ModelPackInstallState) -> some View {
        let (label, tint): (String, Color) = switch state {
        case .ready:
            (L10n.tr("mac.model.status.ready"), SingeePalette.okGreen)
        case .installedPendingLicense:
            (L10n.tr("mac.model.status.pending_license"), SingeePalette.warnAmber)
        case .notInstalled:
            (L10n.tr("mac.model.status.not_installed"), .secondary)
        case .downloading:
            (L10n.tr("mac.model.status.downloading"), SingeePalette.vocalAccent)
        case .failed:
            (L10n.tr("mac.model.status.error_short"), SingeePalette.dangerRed)
        }
        return statusBadge(label, tint: tint)
    }

    private func statusBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                tint == .secondary ? Color.primary.opacity(0.07) : tint.opacity(0.14),
                in: Capsule()
            )
    }
}

/// Explicit, user-visible license and attribution confirmation modal before enabling any
/// downloaded or locally imported offline model pack(s).
private struct MacModelLicenseReviewSheet: View {
    let store: SingeeSessionStore
    let entries: [ModelPackCatalogEntry]
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var hasNonCommercial: Bool {
        entries.contains { $0.descriptor.nonCommercialOnly }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(SingeePalette.warnAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("shared.models.license.sheet_title"))
                        .font(.headline)
                    Text(L10n.tr("shared.models.license.sheet_intro"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if hasNonCommercial {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(SingeePalette.warnAmber)
                    Text(L10n.tr("shared.models.license.non_commercial_warning"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SingeePalette.warnAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entries) { entry in
                        let meta = store.metadata(for: entry.id)
                        let licenseText = (meta?.weightsLicense.isEmpty == false)
                            ? (meta?.weightsLicense ?? entry.descriptor.weightsLicense)
                            : entry.descriptor.weightsLicense
                        let attributionText = (meta?.attribution.isEmpty == false)
                            ? (meta?.attribution ?? entry.descriptor.attribution)
                            : entry.descriptor.attribution

                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(entry.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(
                                    entry.descriptor.nonCommercialOnly
                                        ? L10n.tr("mac.model.license.non_commercial")
                                        : L10n.tr("mac.model.license.permissive")
                                )
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(entry.descriptor.nonCommercialOnly ? SingeePalette.warnAmber : SingeePalette.okGreen)
                            }
                            Text("\(L10n.tr("mac.model.license.weights_license")): \(licenseText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Text("\(L10n.tr("mac.model.license.attribution")): \(attributionText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .studioInset(cornerRadius: 9, padding: 10)
                    }
                }
            }
            .frame(maxHeight: 260)

            Divider()

            HStack {
                Button(L10n.tr("mac.common.cancel")) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(L10n.tr("shared.models.action.accept_all_enable")) {
                    store.acceptModelPackLicenses(ids: entries.map(\.id))
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("btn-accept-model-license")
            }
        }
        .padding(18)
        .frame(width: 520)
        .background(SingeePalette.canvasBackground(colorScheme))
    }
}

/// Modal sheet presented from Record or Projects when an offline AI action requires
/// installing or accepting the license of optional CoreAI model packs.
struct ModelPackSheet: View {
    let store: SingeeSessionStore

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                MacOfflineModelsManagerView(store: store, isEmbeddedInSettings: false)
                    .padding(18)
            }
            .frame(maxHeight: 500)

            Divider()

            HStack {
                Text(L10n.tr("mac.model.remove_safe_note"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("mac.common.done")) {
                    store.dismissModelPackSheet()
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .keyboardShortcut(.defaultAction)
                .disabled(store.isImportingModelPack)
                .accessibilityIdentifier("btn-close-model-sheet")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(SingeePalette.stageBackground(colorScheme))
        }
        .frame(width: 580)
        .background(SingeePalette.canvasBackground(colorScheme))
        .interactiveDismissDisabled(store.isImportingModelPack)
    }
}
#endif
