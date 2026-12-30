// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SwiftUI
import UniformTypeIdentifiers

/// Root touch-first iOS 27 workspace with native tabs for recording and project studio,
/// system/light/studio-dark appearance support, top status toast, and modal sheets.
struct IOSMainView: View {
    @State private var store = IOSSessionStore()
    @State private var localeController = SingeeLocaleController.shared
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var activeTabBinding: Binding<IOSWorkspaceTab> {
        Binding(
            get: { store.activeTab },
            set: { store.selectTab($0) }
        )
    }

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: activeTabBinding) {
                Tab(IOSWorkspaceTab.record.title, systemImage: IOSWorkspaceTab.record.systemImage, value: IOSWorkspaceTab.record) {
                    IOSRecordView(store: store)
                }

                Tab(IOSWorkspaceTab.projects.title, systemImage: IOSWorkspaceTab.projects.systemImage, value: IOSWorkspaceTab.projects) {
                    IOSProjectsView(store: store)
                }

                Tab(IOSWorkspaceTab.settings.title, systemImage: IOSWorkspaceTab.settings.systemImage, value: IOSWorkspaceTab.settings) {
                    IOSSettingsView(store: store)
                }
                .badge(store.pendingLicensePackCount)
            }
            .tint(SingeePalette.vocalAccent)

            if let message = store.bannerMessage {
                IOSToastBannerView(
                    message: message,
                    isError: store.bannerIsError,
                    onDismiss: { store.dismissBanner() }
                )
                .padding(.horizontal, 14)
                .padding(.top, 52)
                .zIndex(100)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: store.bannerMessage)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .sheet(
            isPresented: Binding(
                get: { store.showModelPackSheet },
                set: { if !$0 { store.dismissModelPackSheet() } }
            )
        ) {
            IOSModelPackSheet(store: store)
                .environment(\.locale, localeController.activeLocale)
        }
        .sheet(
            isPresented: Binding(
                get: { store.showNoteTuningSheet },
                set: { store.showNoteTuningSheet = $0 }
            )
        ) {
            IOSNoteTuningSheet(store: store)
                .environment(\.locale, localeController.activeLocale)
        }
        .environment(\.locale, localeController.activeLocale)
        .onChange(of: localeController.revision) { _, _ in
            store.refreshLocalizedIdleStrings()
        }
        .task {
            await store.bootstrap()
        }
    }
}

/// Studio-styled floating status toast inheriting the resolved Light / Studio Dark color scheme.
/// Clears the inline navigation bar and supports tap, 44x44 close button, and swipe-up dismissal.
private struct IOSToastBannerView: View {
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var statusColor: Color {
        isError ? SingeePalette.dangerRed : SingeePalette.okGreen
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(statusColor)
                .font(.subheadline.weight(.semibold))

            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("ios.toast.dismiss"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(
            SingeePalette.cardBackground(colorScheme),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(statusColor.opacity(colorScheme == .dark ? 0.55 : 0.38), lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.12),
            radius: 10,
            y: 4
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            onDismiss()
        }
        .gesture(
            DragGesture(minimumDistance: 10)
                .onEnded { value in
                    if value.translation.height < -8 {
                        onDismiss()
                    }
                }
        )
    }
}

private struct IOSLicenseReviewRequest: Identifiable {
    let id = UUID()
    let entries: [ModelPackCatalogEntry]
}

/// Shared touch-first Offline Studio AI manager (Decision 2A: 3 capabilities with unified
/// VoxGlue v4 Smart Mix + expandable sub-weights, single license confirmation sheet, and
/// top-right overflow menu for advanced local file import & pre-staged folder scanning).
struct IOSOfflineModelsContentView: View {
    let store: IOSSessionStore
    let isModalSheet: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var importTargetPackID: String?
    @State private var showFileImporter = false
    @State private var isScanning = false
    @State private var showVoxGlueSubweights = false
    @State private var showAdvancedDetails = false
    @State private var licenseReviewRequest: IOSLicenseReviewRequest?

    private var voxGlueEntries: [ModelPackCatalogEntry] {
        [store.voxglueGeneralPackEntry, store.voxglueDfnet3PackEntry]
    }

    private var readySummaryText: String {
        if store.modelsStorageBytes > 0 {
            return L10n.fmt(
                "shared.models.summary.ready_with_size",
                store.readyCapabilityCount,
                5,
                SingeeDiskUsage.formatBytes(store.modelsStorageBytes)
            )
        }
        return L10n.fmt("shared.models.summary.ready_count", store.readyCapabilityCount, 5)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                summaryBannerCard

                if let errorMessage = store.modelPackErrorMessage {
                    errorBanner(errorMessage)
                }

                singleCapabilityCard(
                    entry: store.stemPackEntry,
                    state: store.stemPackState,
                    meta: store.stemPackMetadata,
                    iconName: "waveform.path.ecg.rectangle",
                    iconTint: SingeePalette.vocalAccent
                )

                singleCapabilityCard(
                    entry: store.denoisePackEntry,
                    state: store.denoisePackState,
                    meta: store.denoisePackMetadata,
                    iconName: "ear.and.waveform",
                    iconTint: SingeePalette.bgmAccent
                )

                singleCapabilityCard(
                    entry: store.fcpePackEntry,
                    state: store.fcpePackState,
                    meta: store.fcpePackMetadata,
                    iconName: "tuningfork",
                    iconTint: SingeePalette.okGreen
                )

                singleCapabilityCard(
                    entry: store.voxtunePackEntry,
                    state: store.voxtunePackState,
                    meta: store.voxtunePackMetadata,
                    iconName: "waveform.path.ecg",
                    iconTint: SingeePalette.vocalAccent
                )

                voxGlueBundleCard

                advancedDisclosureCard
            }
            .padding(16)
        }
        .background(SingeePalette.canvasBackground(colorScheme))
        .navigationTitle(L10n.tr("shared.settings.section.offline_ai"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button {
                        isScanning = true
                        Task {
                            await store.scanPreStagedModelPacks()
                            isScanning = false
                        }
                    } label: {
                        Label(
                            isScanning ? L10n.tr("ios.model_pack.scanning") : L10n.tr("ios.model_pack.scan_button"),
                            systemImage: "folder.badge.gearshape"
                        )
                    }
                    .disabled(isScanning || store.isImportingModelPack)

                    Divider()

                    ForEach(ModelPackCatalog.all) { entry in
                        Button {
                            importTargetPackID = entry.id
                            showFileImporter = true
                        } label: {
                            Label(
                                L10n.fmt("ios.model_pack.import_pack_item", entry.displayName),
                                systemImage: "square.and.arrow.down"
                            )
                        }
                        .disabled(store.isImportingModelPack)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .accessibilityLabel(L10n.tr("ios.model_pack.advanced_menu"))
                }

                if isModalSheet {
                    Button(L10n.tr("ios.common.done")) {
                        store.dismissModelPackSheet()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(store.isImportingModelPack)
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item, .folder]
        ) { result in
            guard let targetID = importTargetPackID else { return }
            importTargetPackID = nil
            switch result {
            case let .success(url):
                Task {
                    await store.importModelPack(packID: targetID, from: url)
                }
            case .failure:
                break
            }
        }
        .sheet(item: $licenseReviewRequest) { request in
            IOSModelLicenseReviewSheet(
                store: store,
                entries: request.entries,
                onDismiss: { licenseReviewRequest = nil }
            )
        }
        .onAppear {
            store.refreshModelPackState()
        }
    }

    // MARK: - Top Summary & Batch Actions

    private var summaryBannerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(SingeePalette.bgmAccent)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("ios.model_pack.core_independence_title"))
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 4)
                        statusPill(
                            text: readySummaryText,
                            tint: store.readyCapabilityCount == 5 ? SingeePalette.okGreen : .secondary,
                            isNeutral: store.readyCapabilityCount != 5
                        )
                    }
                    Text(L10n.tr("shared.models.core_independent_short"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if store.isImportingModelPack {
                Button(role: .destructive) {
                    store.cancelModelPackDownload()
                } label: {
                    Text(L10n.tr("ios.model_pack.cancel_download"))
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else if !store.pendingLicensePackEntries.isEmpty {
                Button {
                    licenseReviewRequest = IOSLicenseReviewRequest(entries: store.pendingLicensePackEntries)
                } label: {
                    Text(L10n.tr("shared.models.action.review_all_licenses"))
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.warnAmber)
            } else if store.hasDownloadableMissingPacks {
                Button {
                    store.downloadAllMissingModelPacks()
                } label: {
                    Label(L10n.tr("shared.models.action.download_all"), systemImage: "icloud.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14, padding: 14)
    }

    private func errorBanner(_ errorMessage: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(SingeePalette.dangerRed)
                .padding(.top, 1)
            Text(errorMessage)
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(
            SingeePalette.dangerRed.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(SingeePalette.dangerRed.opacity(0.32), lineWidth: 1)
        )
    }

    // MARK: - Single Capability Card (Stem / Denoise)

    private func singleCapabilityCard(
        entry: ModelPackCatalogEntry,
        state: ModelPackInstallState,
        meta: InstalledModelPackMeta?,
        iconName: String,
        iconTint: Color
    ) -> some View {
        let sizeText = SingeeDiskUsage.formatBytes(meta?.sizeBytes ?? entry.descriptor.sizeBytes)
        let licenseTag = entry.descriptor.nonCommercialOnly
            ? L10n.tr("ios.model_pack.non_commercial")
            : L10n.tr("mac.model.license.permissive")

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(iconTint.opacity(0.14))
                        .frame(width: 32, height: 32)
                    Image(systemName: iconName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(iconTint)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.displayName)
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 4)
                        packStatusPill(for: state)
                    }

                    Text(entry.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        Text("v\(meta?.version ?? entry.descriptor.version)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text("·").font(.caption2).foregroundStyle(.tertiary)
                        Text(sizeText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text("·").font(.caption2).foregroundStyle(.tertiary)
                        Text(licenseTag)
                            .font(.caption2)
                            .foregroundStyle(entry.descriptor.nonCommercialOnly ? SingeePalette.warnAmber : .secondary)
                    }
                }
            }

            singlePackActionRow(entry: entry, state: state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14, padding: 14)
    }

    @ViewBuilder
    private func singlePackActionRow(
        entry: ModelPackCatalogEntry,
        state: ModelPackInstallState
    ) -> some View {
        switch state {
        case .notInstalled, .failed:
            HStack(spacing: 10) {
                if entry.downloadURL != nil {
                    Button {
                        store.downloadModelPack(packID: entry.id)
                    } label: {
                        Label(L10n.tr("ios.model_pack.download_button"), systemImage: "icloud.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.vocalAccent)
                    .disabled(store.isImportingModelPack)
                }
                if case .failed = state {
                    Button(L10n.tr("ios.model_pack.remove_short"), role: .destructive) {
                        store.removeModelPack(packID: entry.id)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            }

        case .installedPendingLicense:
            HStack(spacing: 10) {
                Button {
                    licenseReviewRequest = IOSLicenseReviewRequest(entries: [entry])
                } label: {
                    Text(L10n.tr("shared.models.action.review_license"))
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.warnAmber)
                .disabled(store.isImportingModelPack)

                Button(L10n.tr("ios.model_pack.remove_short"), role: .destructive) {
                    store.removeModelPack(packID: entry.id)
                }
                .buttonStyle(.bordered)
                .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
            }

        case .ready:
            HStack {
                Label(L10n.tr("ios.model_pack.ready_offline"), systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(SingeePalette.okGreen)
                Spacer()
                Button(L10n.tr("ios.model_pack.remove_pack"), role: .destructive) {
                    store.removeModelPack(packID: entry.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
            }

        case let .downloading(progress):
            HStack(spacing: 10) {
                ProgressView(value: min(max(progress, 0), 1), total: 1.0)
                    .tint(SingeePalette.bgmAccent)
                Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Unified VoxGlue v4 Capability Card (Decision 2A)

    private var voxGlueCombinedSizeText: String {
        let genSize = store.voxglueGeneralPackMetadata?.sizeBytes ?? store.voxglueGeneralPackEntry.descriptor.sizeBytes
        let dfSize = store.voxglueDfnet3PackMetadata?.sizeBytes ?? store.voxglueDfnet3PackEntry.descriptor.sizeBytes
        return SingeeDiskUsage.formatBytes(genSize + dfSize)
    }

    private var voxGlueDownloadingProgress: Double? {
        if case let .downloading(p) = store.voxglueGeneralPackState {
            return store.voxglueDfnet3PackState.isInstalled ? p : (p * 0.5)
        }
        if case let .downloading(p) = store.voxglueDfnet3PackState {
            return store.voxglueGeneralPackState.isInstalled ? (0.5 + p * 0.5) : p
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

    private var voxGlueStatusBadge: some View {
        if voxGlueDownloadingProgress != nil {
            return statusPill(text: L10n.tr("ios.model_pack.status.downloading"), tint: SingeePalette.bgmAccent, isNeutral: false)
        }
        if voxGlueReadyCount == 2 {
            return statusPill(text: L10n.tr("ios.model_pack.status.ready"), tint: SingeePalette.okGreen, isNeutral: false)
        }
        if !voxGluePendingEntries.isEmpty {
            return statusPill(text: L10n.tr("ios.model_pack.status.pending_license"), tint: SingeePalette.warnAmber, isNeutral: false)
        }
        if voxGlueReadyCount == 1 {
            return statusPill(
                text: L10n.fmt("shared.models.voxglue_bundle.partial_status", 1),
                tint: SingeePalette.bgmAccent,
                isNeutral: false
            )
        }
        return statusPill(text: L10n.tr("ios.model_pack.status.not_installed"), tint: .secondary, isNeutral: true)
    }

    private var voxGlueBundleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(SingeePalette.okGreen.opacity(0.14))
                        .frame(width: 32, height: 32)
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SingeePalette.okGreen)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("shared.models.voxglue_bundle.name"))
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 4)
                        voxGlueStatusBadge
                    }

                    Text(L10n.tr("shared.models.voxglue_bundle.summary"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        Text(voxGlueCombinedSizeText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text("·").font(.caption2).foregroundStyle(.tertiary)
                        Text("CC BY-NC-SA 4.0 · \(L10n.tr("ios.model_pack.non_commercial"))")
                            .font(.caption2)
                            .foregroundStyle(SingeePalette.warnAmber)
                    }
                }
            }

            if let progress = voxGlueDownloadingProgress {
                HStack(spacing: 10) {
                    ProgressView(value: min(max(progress, 0), 1), total: 1.0)
                        .tint(SingeePalette.bgmAccent)
                    Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else if !voxGluePendingEntries.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        licenseReviewRequest = IOSLicenseReviewRequest(entries: voxGluePendingEntries)
                    } label: {
                        Text(L10n.tr("shared.models.action.review_license"))
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SingeePalette.warnAmber)
                    .disabled(store.isImportingModelPack)

                    Button(L10n.tr("ios.model_pack.remove_short"), role: .destructive) {
                        store.removeVoxGlueBundle()
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            } else if voxGlueMissingExists {
                Button {
                    store.downloadVoxGlueBundle()
                } label: {
                    Label(L10n.tr("ios.model_pack.download_button"), systemImage: "icloud.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(SingeePalette.vocalAccent)
                .disabled(store.isImportingModelPack)
            } else if voxGlueAnyInstalled {
                HStack {
                    Label(L10n.tr("ios.model_pack.ready_offline"), systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(SingeePalette.okGreen)
                    Spacer()
                    Button(L10n.tr("ios.model_pack.remove_pack"), role: .destructive) {
                        store.removeVoxGlueBundle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14, padding: 14)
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
            packStatusPill(for: state)
        }
        .studioInset(cornerRadius: 8, padding: 8)
    }

    // MARK: - Collapsed Advanced: Local Import, Pre-Staged Scan & Checksums

    private var advancedDisclosureCard: some View {
        DisclosureGroup(
            L10n.tr("shared.models.action.advanced_import_checksums"),
            isExpanded: $showAdvancedDetails
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.tr("ios.model_pack.scan_description"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    isScanning = true
                    Task {
                        await store.scanPreStagedModelPacks()
                        isScanning = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isScanning {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "folder.badge.gearshape")
                        }
                        Text(isScanning ? L10n.tr("ios.model_pack.scanning") : L10n.tr("ios.model_pack.scan_button"))
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isScanning || store.isImportingModelPack)

                ForEach(ModelPackCatalog.all) { entry in
                    let meta = store.metadata(for: entry.id)
                    let state = store.state(for: entry.id)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Button(L10n.tr("ios.model_pack.import_button")) {
                                importTargetPackID = entry.id
                                showFileImporter = true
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
        .studioCard(cornerRadius: 14, padding: 14)
    }

    private func packStatusPill(for state: ModelPackInstallState) -> some View {
        let (label, tint, isNeutral): (String, Color, Bool) = switch state {
        case .ready:
            (L10n.tr("ios.model_pack.status.ready"), SingeePalette.okGreen, false)
        case .installedPendingLicense:
            (L10n.tr("ios.model_pack.status.pending_license"), SingeePalette.warnAmber, false)
        case .notInstalled:
            (L10n.tr("ios.model_pack.status.not_installed"), .secondary, true)
        case .downloading:
            (L10n.tr("ios.model_pack.status.downloading"), SingeePalette.bgmAccent, false)
        case .failed:
            (L10n.tr("ios.model_pack.status.failed"), SingeePalette.dangerRed, false)
        }
        return statusPill(text: label, tint: tint, isNeutral: isNeutral)
    }

    private func statusPill(text: String, tint: Color, isNeutral: Bool) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                isNeutral ? SingeePalette.insetBackground(colorScheme) : tint.opacity(0.14),
                in: Capsule()
            )
    }
}

/// Single clean license & attribution review sheet shown before enabling offline AI packs on iOS 27.
private struct IOSModelLicenseReviewSheet: View {
    let store: IOSSessionStore
    let entries: [ModelPackCatalogEntry]
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var hasNonCommercial: Bool {
        entries.contains { $0.descriptor.nonCommercialOnly }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.tr("shared.models.license.sheet_intro"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if hasNonCommercial {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(SingeePalette.warnAmber)
                            Text(L10n.tr("shared.models.license.non_commercial_warning"))
                                .font(.caption.weight(.medium))
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(SingeePalette.warnAmber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    ForEach(entries) { entry in
                        let meta = store.metadata(for: entry.id)
                        let licenseText = (meta?.weightsLicense.isEmpty == false)
                            ? (meta?.weightsLicense ?? entry.descriptor.weightsLicense)
                            : entry.descriptor.weightsLicense
                        let attributionText = (meta?.attribution.isEmpty == false)
                            ? (meta?.attribution ?? entry.descriptor.attribution)
                            : entry.descriptor.attribution

                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.displayName)
                                .font(.subheadline.weight(.semibold))
                            Text("\(L10n.tr("ios.model_pack.weights_license")): \(licenseText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(L10n.tr("ios.model_pack.attribution")): \(attributionText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .studioCard(cornerRadius: 12, padding: 12)
                    }
                }
                .padding(16)
            }
            .background(SingeePalette.canvasBackground(colorScheme))
            .navigationTitle(L10n.tr("shared.models.license.sheet_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("ios.common.cancel")) {
                        onDismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("shared.models.action.accept_all_enable")) {
                        store.acceptModelPackLicenses(ids: entries.map(\.id))
                        onDismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

/// Modal sheet wrapper presented when Record or Projects triggers an offline AI pack check on iOS 27.
struct IOSModelPackSheet: View {
    let store: IOSSessionStore
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        NavigationStack {
            IOSOfflineModelsContentView(store: store, isModalSheet: true)
        }
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .interactiveDismissDisabled(store.isImportingModelPack)
    }
}
#endif
