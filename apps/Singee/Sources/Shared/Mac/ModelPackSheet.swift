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
            "models.summary.ready_count",
            String(store.readyCapabilityCount),
            "5"
        )
    }

    var body: some View {
        Form {
            Section {
                summaryHeaderRow
            }

            if let errorMessage = store.modelPackErrorMessage {
                Section {
                    SingeeInlineIssue(
                        SingeeIssue(
                            id: "model_pack_error",
                            severity: .error,
                            title: errorMessage,
                            message: nil,
                            recovery: nil
                        ),
                        onAction: { _ in }
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                singleCapabilityRow(
                    entry: store.stemPackEntry,
                    state: store.stemPackState,
                    meta: store.stemPackMetadata,
                    iconName: "waveform.path.ecg.rectangle",
                    rowId: "row-capability-stem"
                )

                singleCapabilityRow(
                    entry: store.denoisePackEntry,
                    state: store.denoisePackState,
                    meta: store.denoisePackMetadata,
                    iconName: "ear.and.waveform",
                    rowId: "row-capability-denoise"
                )

                singleCapabilityRow(
                    entry: store.fcpePackEntry,
                    state: store.fcpePackState,
                    meta: store.fcpePackMetadata,
                    iconName: "tuningfork",
                    rowId: "row-capability-fcpe"
                )

                singleCapabilityRow(
                    entry: store.voxtunePackEntry,
                    state: store.voxtunePackState,
                    meta: store.voxtunePackMetadata,
                    iconName: "waveform.path.ecg",
                    rowId: "row-capability-voxtune"
                )

                voxGlueBundleRow
            }

            Section {
                advancedDisclosureRow
            }
        }
        .formStyle(.grouped)
        .sheet(item: $licenseReviewRequest) { request in
            MacModelLicenseReviewSheet(
                store: store,
                entries: request.entries,
                onDismiss: { licenseReviewRequest = nil }
            )
            .preferredColorScheme(
                (SingeeAppearanceMode(
                    rawValue: UserDefaults.standard.string(forKey: SingeeAppearanceMode.storageKey) ?? ""
                ) ?? .system).preferredColorScheme
            )
            .environment(\.locale, SingeeLocaleController.shared.activeLocale)
        }
    }

    // MARK: - Top Summary & Batch Action

    private var summaryHeaderRow: some View {
        HStack(alignment: .center, spacing: SingeeSpacing.m) {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(SingeeColor.brand)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                HStack(spacing: SingeeSpacing.s) {
                    Text(L10n.tr("settings.section.offline_ai"))
                        .singeeTextStyle(.sectionTitle)
                    SingeeStatusBadge(
                        readySummaryText,
                        kind: store.readyCapabilityCount == 5 ? .success : .neutral,
                        systemImage: store.readyCapabilityCount == 5 ? "checkmark.circle.fill" : "shippingbox"
                    )
                }
                Text(L10n.tr("shared.models.core_independent_short"))
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: SingeeSpacing.s)

            if store.isImportingModelPack {
                Button(L10n.tr("models.action.cancel_download"), role: .destructive) {
                    store.cancelModelPackDownload()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("btn-cancel-model-download")
            } else if !store.pendingLicensePackEntries.isEmpty {
                Button(L10n.tr("shared.models.action.review_all_licenses")) {
                    licenseReviewRequest = MacLicenseReviewRequest(entries: store.pendingLicensePackEntries)
                }
                .buttonStyle(.singeePrimary)
                .controlSize(.small)
                .accessibilityIdentifier("btn-review-all-licenses")
            } else if store.hasDownloadableMissingPacks {
                Button {
                    store.downloadAllMissingModelPacks()
                } label: {
                    Label(L10n.tr("shared.models.action.download_all"), systemImage: "icloud.and.arrow.down")
                }
                .buttonStyle(.singeePrimary)
                .controlSize(.small)
                .accessibilityIdentifier("btn-download-model-pack")
            }
        }
        .padding(.vertical, SingeeSpacing.xxs)
    }

    // MARK: - Single Capability Row

    private func singleCapabilityRow(
        entry: ModelPackCatalogEntry,
        state: ModelPackInstallState,
        meta: InstalledModelPackMeta?,
        iconName: String,
        rowId: String
    ) -> some View {
        let sizeBytes = meta?.sizeBytes ?? entry.descriptor.sizeBytes
        let sizeText = SingeeDiskUsage.formatBytes(sizeBytes)
        let licenseTag = entry.descriptor.nonCommercialOnly
            ? L10n.tr("models.license.non_commercial")
            : L10n.tr("mac.model.license.permissive")

        return VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            HStack(alignment: .center, spacing: SingeeSpacing.m) {
                Image(systemName: iconName)
                    .font(.body.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(SingeeColor.brand)
                    .frame(width: SingeeSpacing.xl, height: SingeeSpacing.xl)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    HStack(spacing: SingeeSpacing.s) {
                        Text(entry.displayName)
                            .singeeTextStyle(.bodyEmphasized)
                            .lineLimit(2)
                        packStatusBadge(state)
                    }

                    Text(entry.summary)
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: SingeeSpacing.s) {
                        Text(sizeText)
                            .singeeTextStyle(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                        Text("·")
                            .singeeTextStyle(.footnote)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Text(licenseTag)
                            .singeeTextStyle(.footnote)
                            .foregroundStyle(entry.descriptor.nonCommercialOnly ? SingeeColor.warningText : .secondary)
                    }
                }

                Spacer(minLength: SingeeSpacing.s)

                singlePackTrailingAction(entry: entry, state: state)
            }

            if case let .downloading(progress) = state {
                let clamped = min(max(progress, 0), 1)
                SingeeParameterRow(
                    L10n.tr("models.status.downloading"),
                    value: "\(Int((clamped * 100).rounded()))%"
                ) {
                    ProgressView(value: clamped, total: 1.0)
                }
            }
        }
        .padding(.vertical, SingeeSpacing.xxs)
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
                .buttonStyle(.singeePrimary)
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
            .buttonStyle(.singeePrimary)
            .controlSize(.small)
            .disabled(store.isImportingModelPack)

        case .ready:
            Button(L10n.tr("models.action.remove"), role: .destructive) {
                store.removeModelPack(id: entry.id)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)

        case let .downloading(progress):
            Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                .singeeTextStyle(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Unified VoxGlue v4 Capability Row (Decision 2A)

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

    private var voxGlueStatusBadgeView: SingeeStatusBadge {
        if voxGlueDownloadingProgress != nil {
            return SingeeStatusBadge(
                L10n.tr("models.status.downloading"),
                kind: .brand,
                systemImage: "arrow.down.circle"
            )
        }
        if voxGlueReadyCount == 2 {
            return SingeeStatusBadge(L10n.tr("models.status.ready"), kind: .success)
        }
        if !voxGluePendingEntries.isEmpty {
            return SingeeStatusBadge(L10n.tr("models.status.pending_license"), kind: .warning)
        }
        if voxGlueReadyCount == 1 {
            return SingeeStatusBadge(
                L10n.fmt("shared.models.voxglue_bundle.partial_status", "1"),
                kind: .brand,
                systemImage: "circle.lefthalf.filled"
            )
        }
        return SingeeStatusBadge(
            L10n.tr("models.status.not_installed"),
            kind: .neutral,
            systemImage: "circle.dashed"
        )
    }

    private var voxGlueBundleRow: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            HStack(alignment: .center, spacing: SingeeSpacing.m) {
                Image(systemName: "slider.horizontal.3")
                    .font(.body.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(SingeeColor.brand)
                    .frame(width: SingeeSpacing.xl, height: SingeeSpacing.xl)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    HStack(spacing: SingeeSpacing.s) {
                        Text(L10n.tr("shared.models.voxglue_bundle.name"))
                            .singeeTextStyle(.bodyEmphasized)
                            .lineLimit(1)
                        voxGlueStatusBadgeView
                    }

                    Text(L10n.tr("shared.models.voxglue_bundle.summary"))
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: SingeeSpacing.s) {
                        Text(voxGlueCombinedSizeText)
                            .singeeTextStyle(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                        Text("·")
                            .singeeTextStyle(.footnote)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Text("CC BY-NC-SA 4.0 · \(L10n.tr("models.license.non_commercial"))")
                            .singeeTextStyle(.footnote)
                            .foregroundStyle(SingeeColor.warningText)
                    }
                }

                Spacer(minLength: SingeeSpacing.s)

                if let progress = voxGlueDownloadingProgress {
                    Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else if !voxGluePendingEntries.isEmpty {
                    Button(L10n.tr("shared.models.action.review_license")) {
                        licenseReviewRequest = MacLicenseReviewRequest(entries: voxGluePendingEntries)
                    }
                    .buttonStyle(.singeePrimary)
                    .controlSize(.small)
                    .disabled(store.isImportingModelPack)
                } else if voxGlueMissingExists {
                    Button(L10n.tr("ios.model_pack.download_button")) {
                        store.downloadVoxGlueBundle()
                    }
                    .buttonStyle(.singeePrimary)
                    .controlSize(.small)
                    .disabled(store.isImportingModelPack)
                } else if voxGlueAnyInstalled {
                    Button(L10n.tr("models.action.remove"), role: .destructive) {
                        store.removeVoxGlueBundle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            }

            if let progress = voxGlueDownloadingProgress {
                let clamped = min(max(progress, 0), 1)
                SingeeParameterRow(
                    L10n.tr("models.status.downloading"),
                    value: "\(Int((clamped * 100).rounded()))%"
                ) {
                    ProgressView(value: clamped, total: 1.0)
                }
            }

            DisclosureGroup(
                L10n.tr("shared.models.voxglue_bundle.subweights"),
                isExpanded: $showVoxGlueSubweights
            ) {
                VStack(spacing: SingeeSpacing.s) {
                    subweightRow(
                        label: L10n.tr("shared.models.voxglue_bundle.general_label"),
                        entry: store.voxglueGeneralPackEntry,
                        state: store.voxglueGeneralPackState,
                        meta: store.voxglueGeneralPackMetadata
                    )
                    Divider()
                    subweightRow(
                        label: L10n.tr("shared.models.voxglue_bundle.dfnet3_label"),
                        entry: store.voxglueDfnet3PackEntry,
                        state: store.voxglueDfnet3PackState,
                        meta: store.voxglueDfnet3PackMetadata
                    )
                }
                .padding(.top, SingeeSpacing.s)
            }
            .singeeTextStyle(.captionEmphasized)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, SingeeSpacing.xxs)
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
        return HStack(spacing: SingeeSpacing.s) {
            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                Text(label)
                    .singeeTextStyle(.captionEmphasized)
                    .foregroundStyle(.primary)
                Text("v\(meta?.version ?? entry.descriptor.version) · \(sizeText)")
                    .singeeTextStyle(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: SingeeSpacing.s)
            packStatusBadge(state)
        }
        .padding(.vertical, SingeeSpacing.xxs)
    }

    // MARK: - Collapsed Advanced: Local Import & Checksums

    private var advancedDisclosureRow: some View {
        DisclosureGroup(
            L10n.tr("shared.models.action.advanced_import_checksums"),
            isExpanded: $showAdvancedDetails
        ) {
            VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                ForEach(Array(ModelPackCatalog.all.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        Divider()
                    }
                    let state = store.state(for: entry.id)
                    let meta = store.metadata(for: entry.id)
                    VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                        HStack(spacing: SingeeSpacing.s) {
                            Text(entry.displayName)
                                .singeeTextStyle(.captionEmphasized)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: SingeeSpacing.s)
                            Button(L10n.tr("mac.model.action.import_local")) {
                                Task { await store.importLocalModelPack(for: entry.id) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(store.isImportingModelPack)
                        }

                        if state.isInstalled, let meta {
                            Text("\(L10n.tr("mac.model.meta.sha256")): \(meta.sha256)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .textSelection(.enabled)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, SingeeSpacing.xxs)
                }
            }
            .padding(.top, SingeeSpacing.s)
        }
        .singeeTextStyle(.captionEmphasized)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("disclosure-advanced-models")
    }

    // MARK: - Badges

    private func packStatusBadge(_ state: ModelPackInstallState) -> SingeeStatusBadge {
        switch state {
        case .ready:
            SingeeStatusBadge(L10n.tr("models.status.ready"), kind: .success)
        case .installedPendingLicense:
            SingeeStatusBadge(L10n.tr("models.status.pending_license"), kind: .warning)
        case .notInstalled:
            SingeeStatusBadge(
                L10n.tr("models.status.not_installed"),
                kind: .neutral,
                systemImage: "circle.dashed"
            )
        case .downloading:
            SingeeStatusBadge(
                L10n.tr("models.status.downloading"),
                kind: .brand,
                systemImage: "arrow.down.circle"
            )
        case .failed:
            SingeeStatusBadge(L10n.tr("models.status.error"), kind: .danger)
        }
    }
}

/// Explicit, user-visible license and attribution confirmation modal before enabling any
/// downloaded or locally imported offline model pack(s).
private struct MacModelLicenseReviewSheet: View {
    let store: SingeeSessionStore
    let entries: [ModelPackCatalogEntry]
    let onDismiss: () -> Void

    private var hasNonCommercial: Bool {
        entries.contains { $0.descriptor.nonCommercialOnly }
    }

    var body: some View {
        SingeeSheetScaffold(
            title: L10n.tr("shared.models.license.sheet_title"),
            content: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: SingeeSpacing.m) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(SingeeColor.warning)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                            Text(L10n.tr("shared.models.license.sheet_title"))
                                .singeeTextStyle(.sectionTitle)
                            Text(L10n.tr("shared.models.license.sheet_intro"))
                                .singeeTextStyle(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, SingeeSpacing.l)
                    .padding(.top, SingeeSpacing.l)
                    .padding(.bottom, SingeeSpacing.s)

                    Form {
                        if hasNonCommercial {
                            Section {
                                SingeeInlineIssue(
                                    SingeeIssue(
                                        id: "license_non_commercial_warning",
                                        severity: .warning,
                                        title: L10n.tr("shared.models.license.non_commercial_warning"),
                                        message: nil,
                                        recovery: nil
                                    ),
                                    onAction: { _ in }
                                )
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                            }
                        }

                        Section {
                            ForEach(entries) { entry in
                                let meta = store.metadata(for: entry.id)
                                let licenseText = (meta?.weightsLicense.isEmpty == false)
                                    ? (meta?.weightsLicense ?? entry.descriptor.weightsLicense)
                                    : entry.descriptor.weightsLicense
                                let attributionText = (meta?.attribution.isEmpty == false)
                                    ? (meta?.attribution ?? entry.descriptor.attribution)
                                    : entry.descriptor.attribution

                                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                                    HStack(spacing: SingeeSpacing.s) {
                                        Text(entry.displayName)
                                            .singeeTextStyle(.bodyEmphasized)
                                        Spacer(minLength: SingeeSpacing.s)
                                        SingeeStatusBadge(
                                            entry.descriptor.nonCommercialOnly
                                                ? L10n.tr("models.license.non_commercial")
                                                : L10n.tr("mac.model.license.permissive"),
                                            kind: entry.descriptor.nonCommercialOnly ? .warning : .success
                                        )
                                    }
                                    Text("\(L10n.tr("models.license.weights")): \(licenseText)")
                                        .singeeTextStyle(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    Text("\(L10n.tr("models.license.attribution")): \(attributionText)")
                                        .singeeTextStyle(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, SingeeSpacing.xxs)
                            }
                        }
                    }
                    .formStyle(.grouped)
                    .frame(minHeight: 200, maxHeight: 300)
                }
            },
            primary: SingeeSheetAction(
                L10n.tr("shared.models.action.accept_all_enable"),
                accessibilityIdentifier: "btn-accept-model-license"
            ) {
                store.acceptModelPackLicenses(ids: entries.map(\.id))
                onDismiss()
            },
            onCancel: onDismiss
        )
        .frame(width: 540)
    }
}

/// Modal sheet presented from Record or Projects when an offline AI action requires
/// installing or accepting the license of optional CoreAI model packs.
struct ModelPackSheet: View {
    let store: SingeeSessionStore

    var body: some View {
        SingeeSheetScaffold(title: "") {
            VStack(spacing: 0) {
                MacOfflineModelsManagerView(store: store, isEmbeddedInSettings: false)
                    .frame(minHeight: 540, idealHeight: 620, maxHeight: 680)

                Divider()

                HStack(spacing: SingeeSpacing.s) {
                    Text(L10n.tr("mac.model.remove_safe_note"))
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: SingeeSpacing.s)
                    Button(L10n.tr("action.done")) {
                        store.dismissModelPackSheet()
                    }
                    .buttonStyle(.singeePrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.isImportingModelPack)
                    .accessibilityIdentifier("btn-close-model-sheet")
                }
                .padding(.horizontal, SingeeSpacing.l)
                .padding(.vertical, SingeeSpacing.m)
            }
        }
        .frame(minWidth: 620, idealWidth: 640)
        .singeeToastHost(store.feedback)
        .interactiveDismissDisabled(store.isImportingModelPack)
        .onExitCommand {
            if !store.isImportingModelPack {
                store.dismissModelPackSheet()
            }
        }
    }
}
#endif
