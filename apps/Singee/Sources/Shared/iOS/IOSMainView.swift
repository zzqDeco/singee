// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SwiftUI
import UniformTypeIdentifiers

/// Root touch-first iOS 27 workspace with native tabs for recording and project studio,
/// system/light/studio-dark appearance support, D9 feedback hosts, and modal sheets.
struct IOSMainView: View {
    @State private var store = IOSSessionStore()
    @State private var localeController = SingeeLocaleController.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        .safeAreaInset(edge: .top, spacing: 0) {
            if !store.feedback.issues.isEmpty {
                VStack(spacing: SingeeSpacing.s) {
                    ForEach(store.feedback.issues) { issue in
                        SingeeInlineIssue(
                            issue,
                            onAction: { action in
                                store.handleRecoveryAction(action)
                            },
                            onDismiss: {
                                store.feedback.resolve(issueID: issue.id)
                            }
                        )
                    }
                }
                .padding(.horizontal, SingeeSpacing.m)
                .padding(.vertical, SingeeSpacing.xs)
                .background(.bar)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(
            reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.22),
            value: store.feedback.issues
        )
        .singeeToastHost(store.feedback)
        .singeeFatalAlertHost(store.feedback)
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

private struct IOSLicenseReviewRequest: Identifiable {
    let id = UUID()
    let entries: [ModelPackCatalogEntry]
}

/// Shared touch-first Offline Studio AI manager rendered with native grouped Form sections.
struct IOSOfflineModelsContentView: View {
    let store: IOSSessionStore
    let isModalSheet: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue
    @State private var importTargetPackID: String?
    @State private var showFileImporter = false
    @State private var isScanning = false
    @State private var showVoxGlueSubweights = false
    @State private var showAdvancedDetails = false
    @State private var licenseReviewRequest: IOSLicenseReviewRequest?

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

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
        return L10n.fmt("models.summary.ready_count", store.readyCapabilityCount, 5)
    }

    var body: some View {
        Form {
            summarySection

            if let errorMessage = store.modelPackErrorMessage {
                Section {
                    SingeeInlineIssue(
                        SingeeIssue(
                            id: "model_pack_error",
                            severity: .error,
                            title: errorMessage
                        ),
                        onAction: { action in
                            store.handleRecoveryAction(action)
                        }
                    )
                    .listRowInsets(EdgeInsets(
                        top: SingeeSpacing.xs,
                        leading: SingeeSpacing.m,
                        bottom: SingeeSpacing.xs,
                        trailing: SingeeSpacing.m
                    ))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                singleCapabilityRow(
                    entry: store.stemPackEntry,
                    state: store.stemPackState,
                    meta: store.stemPackMetadata,
                    iconName: "waveform.path.ecg.rectangle"
                )

                singleCapabilityRow(
                    entry: store.denoisePackEntry,
                    state: store.denoisePackState,
                    meta: store.denoisePackMetadata,
                    iconName: "ear.and.waveform"
                )

                singleCapabilityRow(
                    entry: store.fcpePackEntry,
                    state: store.fcpePackState,
                    meta: store.fcpePackMetadata,
                    iconName: "tuningfork"
                )

                singleCapabilityRow(
                    entry: store.voxtunePackEntry,
                    state: store.voxtunePackState,
                    meta: store.voxtunePackMetadata,
                    iconName: "waveform.path.ecg"
                )

                voxGlueBundleRow
            }

            advancedDisclosureSection
        }
        .formStyle(.grouped)
        .navigationTitle(L10n.tr("settings.section.offline_ai"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: isModalSheet ? .topBarLeading : .topBarTrailing) {
                advancedMenu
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
            .preferredColorScheme(appearanceMode.preferredColorScheme)
            .environment(\.locale, SingeeLocaleController.shared.activeLocale)
        }
        .onAppear {
            store.refreshModelPackState()
        }
    }

    private var advancedMenu: some View {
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
    }

    // MARK: - Top Summary & Batch Actions

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                HStack(alignment: .top, spacing: SingeeSpacing.s) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(SingeeColor.brand)
                        .font(.title3)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                                Text(L10n.tr("ios.model_pack.core_independence_title"))
                                    .singeeTextStyle(.bodyEmphasized)
                                    .fixedSize(horizontal: false, vertical: true)
                                SingeeStatusBadge(
                                    readySummaryText,
                                    kind: store.readyCapabilityCount == 5 ? .success : .neutral
                                )
                            }
                        } else {
                            HStack(spacing: SingeeSpacing.s) {
                                Text(L10n.tr("ios.model_pack.core_independence_title"))
                                    .singeeTextStyle(.bodyEmphasized)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: SingeeSpacing.xs)
                                SingeeStatusBadge(
                                    readySummaryText,
                                    kind: store.readyCapabilityCount == 5 ? .success : .neutral
                                )
                            }
                        }
                        Text(L10n.tr("shared.models.core_independent_short"))
                            .singeeTextStyle(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if store.isImportingModelPack {
                    Button(role: .destructive) {
                        store.cancelModelPackDownload()
                    } label: {
                        Text(L10n.tr("models.action.cancel_download"))
                            .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.bordered)
                } else if !store.pendingLicensePackEntries.isEmpty {
                    Button {
                        licenseReviewRequest = IOSLicenseReviewRequest(entries: store.pendingLicensePackEntries)
                    } label: {
                        Text(L10n.tr("shared.models.action.review_all_licenses"))
                            .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.singeePrimary)
                } else if store.hasDownloadableMissingPacks {
                    Button {
                        store.downloadAllMissingModelPacks()
                    } label: {
                        Label(L10n.tr("shared.models.action.download_all"), systemImage: "icloud.and.arrow.down")
                            .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.singeePrimary)
                }
            }
            .padding(.vertical, SingeeSpacing.xs)
        }
    }

    // MARK: - Single Capability Row

    private func singleCapabilityRow(
        entry: ModelPackCatalogEntry,
        state: ModelPackInstallState,
        meta: InstalledModelPackMeta?,
        iconName: String
    ) -> some View {
        let sizeText = SingeeDiskUsage.formatBytes(meta?.sizeBytes ?? entry.descriptor.sizeBytes)
        let licenseTag = entry.descriptor.nonCommercialOnly
            ? L10n.tr("models.license.non_commercial")
            : L10n.tr("mac.model.license.permissive")

        return VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            HStack(alignment: .top, spacing: SingeeSpacing.s) {
                ZStack {
                    RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                        .fill(SingeeColor.brand.opacity(SingeeOpacity.subtle))
                        .frame(width: SingeeSpacing.xxl, height: SingeeSpacing.xxl)
                    Image(systemName: iconName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SingeeColor.brand)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                            Text(entry.displayName)
                                .singeeTextStyle(.bodyEmphasized)
                            packStatusBadge(for: state)
                        }
                    } else {
                        HStack(spacing: SingeeSpacing.s) {
                            Text(entry.displayName)
                                .singeeTextStyle(.bodyEmphasized)
                            Spacer(minLength: SingeeSpacing.xs)
                            packStatusBadge(for: state)
                        }
                    }

                    Text(entry.summary)
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: SingeeSpacing.xs) {
                            Text("v\(meta?.version ?? entry.descriptor.version)")
                                .singeeTextStyle(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                            Text("·").singeeTextStyle(.footnote).foregroundStyle(.tertiary)
                            Text(sizeText)
                                .singeeTextStyle(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                            Text("·").singeeTextStyle(.footnote).foregroundStyle(.tertiary)
                            Text(licenseTag)
                                .singeeTextStyle(.footnote)
                                .foregroundStyle(entry.descriptor.nonCommercialOnly ? SingeeColor.warningText : .secondary)
                        }

                        VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                            Text("v\(meta?.version ?? entry.descriptor.version) · \(sizeText)")
                                .singeeTextStyle(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                            Text(licenseTag)
                                .singeeTextStyle(.footnote)
                                .foregroundStyle(entry.descriptor.nonCommercialOnly ? SingeeColor.warningText : .secondary)
                        }
                    }
                }
            }

            singlePackActionRow(entry: entry, state: state)
        }
        .padding(.vertical, SingeeSpacing.xs)
    }

    @ViewBuilder
    private func singlePackActionRow(
        entry: ModelPackCatalogEntry,
        state: ModelPackInstallState
    ) -> some View {
        switch state {
        case .notInstalled, .failed:
            HStack(spacing: SingeeSpacing.s) {
                if entry.downloadURL != nil {
                    Button {
                        store.downloadModelPack(packID: entry.id)
                    } label: {
                        Label(L10n.tr("ios.model_pack.download_button"), systemImage: "icloud.and.arrow.down")
                            .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.singeePrimary)
                    .disabled(store.isImportingModelPack)
                }
                if case .failed = state {
                    Button(role: .destructive) {
                        store.removeModelPack(packID: entry.id)
                    } label: {
                        Text(L10n.tr("ios.model_pack.remove_short"))
                            .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            }

        case .installedPendingLicense:
            HStack(spacing: SingeeSpacing.s) {
                Button {
                    licenseReviewRequest = IOSLicenseReviewRequest(entries: [entry])
                } label: {
                    Text(L10n.tr("shared.models.action.review_license"))
                        .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                }
                .buttonStyle(.singeePrimary)
                .disabled(store.isImportingModelPack)

                Button(role: .destructive) {
                    store.removeModelPack(packID: entry.id)
                } label: {
                    Text(L10n.tr("ios.model_pack.remove_short"))
                        .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                }
                .buttonStyle(.bordered)
                .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
            }

        case .ready:
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                    Label(L10n.tr("ios.model_pack.ready_offline"), systemImage: "checkmark.circle.fill")
                        .singeeTextStyle(.captionEmphasized)
                        .foregroundStyle(SingeeColor.successText)
                    Button(role: .destructive) {
                        store.removeModelPack(packID: entry.id)
                    } label: {
                        Text(L10n.tr("models.action.remove"))
                            .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            } else {
                HStack {
                    Label(L10n.tr("ios.model_pack.ready_offline"), systemImage: "checkmark.circle.fill")
                        .singeeTextStyle(.captionEmphasized)
                        .foregroundStyle(SingeeColor.successText)
                    Spacer()
                    Button(role: .destructive) {
                        store.removeModelPack(packID: entry.id)
                    } label: {
                        Text(L10n.tr("models.action.remove"))
                            .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            }

        case let .downloading(progress):
            HStack(spacing: SingeeSpacing.s) {
                ProgressView(value: min(max(progress, 0), 1), total: 1.0)
                Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                    .singeeTextStyle(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Unified VoxGlue v4 Capability Row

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
            return SingeeStatusBadge(L10n.tr("models.status.downloading"), kind: .brand, systemImage: "arrow.down.circle.fill")
        }
        if voxGlueReadyCount == 2 {
            return SingeeStatusBadge(L10n.tr("models.status.ready"), kind: .success)
        }
        if !voxGluePendingEntries.isEmpty {
            return SingeeStatusBadge(L10n.tr("models.status.pending_license"), kind: .warning)
        }
        if voxGlueReadyCount == 1 {
            return SingeeStatusBadge(
                L10n.fmt("shared.models.voxglue_bundle.partial_status", 1),
                kind: .brand,
                systemImage: "circle.lefthalf.filled"
            )
        }
        return SingeeStatusBadge(L10n.tr("models.status.not_installed"), kind: .neutral)
    }

    private var voxGlueBundleRow: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            HStack(alignment: .top, spacing: SingeeSpacing.s) {
                ZStack {
                    RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                        .fill(SingeeColor.brand.opacity(SingeeOpacity.subtle))
                        .frame(width: SingeeSpacing.xxl, height: SingeeSpacing.xxl)
                    Image(systemName: "slider.horizontal.3")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SingeeColor.brand)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                            Text(L10n.tr("shared.models.voxglue_bundle.name"))
                                .singeeTextStyle(.bodyEmphasized)
                            voxGlueStatusBadge
                        }
                    } else {
                        HStack(spacing: SingeeSpacing.s) {
                            Text(L10n.tr("shared.models.voxglue_bundle.name"))
                                .singeeTextStyle(.bodyEmphasized)
                            Spacer(minLength: SingeeSpacing.xs)
                            voxGlueStatusBadge
                        }
                    }

                    Text(L10n.tr("shared.models.voxglue_bundle.summary"))
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: SingeeSpacing.xs) {
                            Text(voxGlueCombinedSizeText)
                                .singeeTextStyle(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                            Text("·").singeeTextStyle(.footnote).foregroundStyle(.tertiary)
                            Text("CC BY-NC-SA 4.0 · \(L10n.tr("models.license.non_commercial"))")
                                .singeeTextStyle(.footnote)
                                .foregroundStyle(SingeeColor.warningText)
                        }

                        VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                            Text(voxGlueCombinedSizeText)
                                .singeeTextStyle(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                            Text("CC BY-NC-SA 4.0 · \(L10n.tr("models.license.non_commercial"))")
                                .singeeTextStyle(.footnote)
                                .foregroundStyle(SingeeColor.warningText)
                        }
                    }
                }
            }

            if let progress = voxGlueDownloadingProgress {
                HStack(spacing: SingeeSpacing.s) {
                    ProgressView(value: min(max(progress, 0), 1), total: 1.0)
                    Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } else if !voxGluePendingEntries.isEmpty {
                HStack(spacing: SingeeSpacing.s) {
                    Button {
                        licenseReviewRequest = IOSLicenseReviewRequest(entries: voxGluePendingEntries)
                    } label: {
                        Text(L10n.tr("shared.models.action.review_license"))
                            .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.singeePrimary)
                    .disabled(store.isImportingModelPack)

                    Button(role: .destructive) {
                        store.removeVoxGlueBundle()
                    } label: {
                        Text(L10n.tr("ios.model_pack.remove_short"))
                            .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                }
            } else if voxGlueMissingExists {
                Button {
                    store.downloadVoxGlueBundle()
                } label: {
                    Label(L10n.tr("ios.model_pack.download_button"), systemImage: "icloud.and.arrow.down")
                        .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                }
                .buttonStyle(.singeePrimary)
                .disabled(store.isImportingModelPack)
            } else if voxGlueAnyInstalled {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                        Label(L10n.tr("ios.model_pack.ready_offline"), systemImage: "checkmark.circle.fill")
                            .singeeTextStyle(.captionEmphasized)
                            .foregroundStyle(SingeeColor.successText)
                        Button(role: .destructive) {
                            store.removeVoxGlueBundle()
                        } label: {
                            Text(L10n.tr("models.action.remove"))
                                .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                    }
                } else {
                    HStack {
                        Label(L10n.tr("ios.model_pack.ready_offline"), systemImage: "checkmark.circle.fill")
                            .singeeTextStyle(.captionEmphasized)
                            .foregroundStyle(SingeeColor.successText)
                        Spacer()
                        Button(role: .destructive) {
                            store.removeVoxGlueBundle()
                        } label: {
                            Text(L10n.tr("models.action.remove"))
                                .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isBusyProcessingAudio || store.isImportingModelPack)
                    }
                }
            }

            SingeeDisclosureDrawer(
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
                    subweightRow(
                        label: L10n.tr("shared.models.voxglue_bundle.dfnet3_label"),
                        entry: store.voxglueDfnet3PackEntry,
                        state: store.voxglueDfnet3PackState,
                        meta: store.voxglueDfnet3PackMetadata
                    )
                }
            }
        }
        .padding(.vertical, SingeeSpacing.xs)
    }

    private func subweightRow(
        label: String,
        entry: ModelPackCatalogEntry,
        state: ModelPackInstallState,
        meta: InstalledModelPackMeta?
    ) -> some View {
        let sizeText = SingeeDiskUsage.formatBytes(meta?.sizeBytes ?? entry.descriptor.sizeBytes)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    Text(label)
                        .singeeTextStyle(.captionEmphasized)
                        .foregroundStyle(.primary)
                    Text("v\(meta?.version ?? entry.descriptor.version) · \(sizeText)")
                        .singeeTextStyle(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                    packStatusBadge(for: state)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: SingeeSpacing.s) {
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
                    packStatusBadge(for: state)
                }
            }
        }
        .padding(SingeeSpacing.s)
        .background(
            Color.primary.opacity(SingeeOpacity.subtle),
            in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
        )
    }

    // MARK: - Collapsed Advanced: Local Import, Pre-Staged Scan & Checksums

    private var advancedDisclosureSection: some View {
        Section {
            DisclosureGroup(
                L10n.tr("shared.models.action.advanced_import_checksums"),
                isExpanded: $showAdvancedDetails
            ) {
                VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                    Text(L10n.tr("ios.model_pack.scan_description"))
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        isScanning = true
                        Task {
                            await store.scanPreStagedModelPacks()
                            isScanning = false
                        }
                    } label: {
                        HStack(spacing: SingeeSpacing.s) {
                            if isScanning {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "folder.badge.gearshape")
                            }
                            Text(isScanning ? L10n.tr("ios.model_pack.scanning") : L10n.tr("ios.model_pack.scan_button"))
                        }
                        .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isScanning || store.isImportingModelPack)

                    ForEach(ModelPackCatalog.all) { entry in
                        let meta = store.metadata(for: entry.id)
                        let state = store.state(for: entry.id)
                        VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                            if dynamicTypeSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                                    Text(entry.displayName)
                                        .singeeTextStyle(.captionEmphasized)
                                        .foregroundStyle(.primary)
                                    Button {
                                        importTargetPackID = entry.id
                                        showFileImporter = true
                                    } label: {
                                        Text(L10n.tr("ios.model_pack.import_button"))
                                            .frame(maxWidth: .infinity, minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(store.isImportingModelPack)
                                }
                            } else {
                                HStack {
                                    Text(entry.displayName)
                                        .singeeTextStyle(.captionEmphasized)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: SingeeSpacing.s)
                                    Button {
                                        importTargetPackID = entry.id
                                        showFileImporter = true
                                    } label: {
                                        Text(L10n.tr("ios.model_pack.import_button"))
                                            .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(store.isImportingModelPack)
                                }
                            }
                            if state.isInstalled, let meta {
                                Text("\(L10n.tr("mac.model.meta.sha256")): \(meta.sha256)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .textSelection(.enabled)
                                    .lineLimit(2)
                            }
                        }
                        .padding(SingeeSpacing.s)
                        .background(
                            Color.primary.opacity(SingeeOpacity.subtle),
                            in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                        )
                    }
                }
                .padding(.top, SingeeSpacing.s)
            }
        }
    }

    private func packStatusBadge(for state: ModelPackInstallState) -> some View {
        switch state {
        case .ready:
            SingeeStatusBadge(L10n.tr("models.status.ready"), kind: .success)
        case .installedPendingLicense:
            SingeeStatusBadge(L10n.tr("models.status.pending_license"), kind: .warning)
        case .notInstalled:
            SingeeStatusBadge(L10n.tr("models.status.not_installed"), kind: .neutral)
        case .downloading:
            SingeeStatusBadge(L10n.tr("models.status.downloading"), kind: .brand, systemImage: "arrow.down.circle.fill")
        case .failed:
            SingeeStatusBadge(L10n.tr("models.status.error"), kind: .danger)
        }
    }
}

/// Single clean license & attribution review sheet wrapped in `SingeeSheetScaffold`.
private struct IOSModelLicenseReviewSheet: View {
    let store: IOSSessionStore
    let entries: [ModelPackCatalogEntry]
    let onDismiss: () -> Void

    private var hasNonCommercial: Bool {
        entries.contains { $0.descriptor.nonCommercialOnly }
    }

    var body: some View {
        SingeeSheetScaffold(
            title: L10n.tr("shared.models.license.sheet_title"),
            content: {
                Form {
                    Section {
                        Text(L10n.tr("shared.models.license.sheet_intro"))
                            .singeeTextStyle(.footnote)
                            .foregroundStyle(.secondary)

                        if hasNonCommercial {
                            HStack(spacing: SingeeSpacing.s) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundStyle(SingeeColor.warningText)
                                    .accessibilityHidden(true)
                                Text(L10n.tr("shared.models.license.non_commercial_warning"))
                                    .singeeTextStyle(.captionEmphasized)
                            }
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
                                Text(entry.displayName)
                                    .singeeTextStyle(.bodyEmphasized)
                                Text("\(L10n.tr("models.license.weights")): \(licenseText)")
                                    .singeeTextStyle(.caption)
                                    .foregroundStyle(.secondary)
                                Text("\(L10n.tr("models.license.attribution")): \(attributionText)")
                                    .singeeTextStyle(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, SingeeSpacing.xs)
                        }
                    }
                }
                .formStyle(.grouped)
            },
            primary: SingeeSheetAction(L10n.tr("shared.models.action.accept_all_enable")) {
                store.acceptModelPackLicenses(ids: entries.map(\.id))
                onDismiss()
            },
            onCancel: onDismiss
        )
    }
}

/// Modal sheet wrapper presented when Record or Projects triggers an offline AI pack check on iOS 27.
struct IOSModelPackSheet: View {
    let store: IOSSessionStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    private var appearanceMode: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        SingeeSheetScaffold(
            title: L10n.tr("settings.section.offline_ai"),
            content: {
                IOSOfflineModelsContentView(store: store, isModalSheet: true)
            },
            primary: SingeeSheetAction(
                L10n.tr("action.done"),
                isEnabled: !store.isImportingModelPack
            ) {
                store.dismissModelPackSheet()
                dismiss()
            }
        )
        .singeeToastHost(store.feedback)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
        .interactiveDismissDisabled(store.isImportingModelPack)
    }
}
#endif
