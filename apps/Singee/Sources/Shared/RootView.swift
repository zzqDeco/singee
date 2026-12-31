// SPDX-License-Identifier: Apache-2.0

import SingeeApple
import SwiftUI

struct RootView: View {
    private let coreVersion: String
    private let capabilities: PlatformCapabilities
    private let mlCapabilities: AppleMLCapabilities
    private let embedsInNavigationStack: Bool

    init(
        bridge: any UniffiBridge = UniffiCoreBridge(),
        platform: TargetPlatform = .current,
        mlCapabilities: AppleMLCapabilities = .current,
        embedsInNavigationStack: Bool = true
    ) {
        self.coreVersion = bridge.coreVersion()
        self.capabilities = bridge.platformCapabilities(for: platform)
        self.mlCapabilities = mlCapabilities
        self.embedsInNavigationStack = embedsInNavigationStack
    }

    private var activeAdapters: [AppleMLAdapterDescriptor] {
        mlCapabilities.adapters.filter { $0.readiness == .frameworkLinked }
    }

    var body: some View {
        if embedsInNavigationStack {
            NavigationStack {
                diagnosticsList
            }
        } else {
            diagnosticsList
        }
    }

    private var diagnosticsList: some View {
        List {
            overviewSection
            accompanimentModesSection
            if !activeAdapters.isEmpty {
                appleMLSection
            }
        }
        .navigationTitle(L10n.tr("shared.settings.diagnostics.title"))
        #if os(iOS)
        .listStyle(.insetGrouped)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .listStyle(.inset)
        #endif
    }

    private var overviewSection: some View {
        Section(L10n.tr("root.section.platform_core")) {
            LabeledContent(L10n.tr("root.label.platform"), value: capabilities.platform.displayName)
            LabeledContent(L10n.tr("settings.core_version"), value: coreVersion)
            if capabilities.bridgeBacking == .uniffi {
                LabeledContent(L10n.tr("root.label.core_bridge")) {
                    SingeeStatusBadge(L10n.tr("root.badge.uniffi_linked"), kind: .success)
                }
            }
            LabeledContent(L10n.tr("root.label.adapter_package"), value: SingeeAppleAdapterInfo.version)
            LabeledContent(
                L10n.tr("root.label.internal_format"),
                value: L10n.fmt("root.value.internal_format", capabilities.internalSampleRateHz / 1_000)
            )
            #if os(iOS)
            LabeledContent(L10n.tr("root.label.ios_internal_capture"), value: "iOS 27 ScreenCaptureKit")
            #endif
            LabeledContent(L10n.tr("root.label.core_recording")) {
                SingeeStatusBadge(
                    capabilities.supportsCoreRecordingWithoutModelPacks
                        ? L10n.tr("root.badge.zero_model_packs_required")
                        : L10n.tr("root.badge.requires_model_packs"),
                    kind: capabilities.supportsCoreRecordingWithoutModelPacks ? .brand : .warning
                )
            }
            #if os(iOS)
            LabeledContent(
                L10n.tr("root.label.remote_io_target_buffer"),
                value: L10n.fmt(
                    "root.value.ms",
                    String(format: "%.1f", IOSAudioSessionDefaults.preferredBufferDuration * 1_000)
                )
            )
            #endif
        }
    }

    private var accompanimentModesSection: some View {
        Section {
            ForEach(capabilities.supportedAccompanimentModes) { mode in
                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(mode.title)
                            .singeeTextStyle(.sectionTitle)
                        Spacer()
                        if let tag = mode.technicalTag {
                            Text(tag)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(mode.subtitle)
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, SingeeSpacing.xxs)
            }
        } header: {
            Text(L10n.tr("root.section.accompaniment_modes"))
        } footer: {
            Text(L10n.tr("root.footer.accompaniment_modes"))
        }
    }

    private var appleMLSection: some View {
        Section {
            ForEach(activeAdapters) { adapter in
                HStack(alignment: .top, spacing: SingeeSpacing.m) {
                    VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                        HStack(spacing: SingeeSpacing.s) {
                            Text(adapter.framework.rawValue)
                                .singeeTextStyle(.sectionTitle)
                            if adapter.isRealTimeSafe {
                                SingeeStatusBadge(L10n.tr("root.badge.rt_safe"), kind: .brand, systemImage: "bolt.shield.fill")
                            }
                        }
                        Text(localizedAdapterRole(adapter))
                            .singeeTextStyle(.caption)
                            .foregroundStyle(.secondary)
                        Text(adapterFootnote(adapter))
                            .singeeTextStyle(.footnote)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: SingeeSpacing.s)
                    SingeeStatusBadge(L10n.tr("root.ml.readiness.sdk_linked"), kind: .success)
                }
                .padding(.vertical, SingeeSpacing.xxs)
            }
        } header: {
            Text(L10n.tr("root.section.apple_ml"))
        } footer: {
            Text(L10n.tr("root.footer.apple_ml"))
        }
    }

    private func localizedAdapterRole(_ adapter: AppleMLAdapterDescriptor) -> String {
        switch adapter.id {
        case "music-understanding":
            L10n.tr("root.ml.role.music_understanding")
        case "core-ai-offline":
            L10n.tr("root.ml.role.core_ai_offline")
        default:
            adapter.role
        }
    }

    private func adapterFootnote(_ adapter: AppleMLAdapterDescriptor) -> String {
        adapter.requiresModelPack
            ? L10n.tr("root.ml.pack_optional")
            : L10n.tr("root.ml.built_into_os")
    }
}
