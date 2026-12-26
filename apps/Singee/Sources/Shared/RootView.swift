// SPDX-License-Identifier: Apache-2.0

import SingeeApple
import SwiftUI

struct RootView: View {
    private let coreVersion: String
    private let capabilities: PlatformCapabilities
    private let mlCapabilities: AppleMLCapabilities

    init(
        bridge: any UniffiBridge = UniffiCoreBridge(),
        platform: TargetPlatform = .current,
        mlCapabilities: AppleMLCapabilities = .current
    ) {
        self.coreVersion = bridge.coreVersion()
        self.capabilities = bridge.platformCapabilities(for: platform)
        self.mlCapabilities = mlCapabilities
    }

    var body: some View {
        NavigationStack {
            List {
                overviewSection
                accompanimentModesSection
                appleMLSection
            }
            .navigationTitle("Singee")
            #if os(iOS)
            .listStyle(.insetGrouped)
            #else
            .listStyle(.inset)
            #endif
        }
    }

    private var overviewSection: some View {
        Section(L10n.tr("root.section.platform_core")) {
            LabeledContent(L10n.tr("root.label.platform"), value: capabilities.platform.displayName)
            LabeledContent(L10n.tr("root.label.core_version"), value: coreVersion)
            LabeledContent(L10n.tr("root.label.core_bridge")) {
                statusBadge(
                    capabilities.bridgeBacking == .uniffi
                        ? L10n.tr("root.badge.uniffi_linked")
                        : L10n.tr("root.badge.phase0_stub"),
                    tint: capabilities.bridgeBacking == .uniffi ? .green : .orange
                )
            }
            LabeledContent(L10n.tr("root.label.adapter_package"), value: SingeeAppleAdapterInfo.version)
            LabeledContent(
                L10n.tr("root.label.internal_format"),
                value: L10n.fmt("root.value.internal_format", capabilities.internalSampleRateHz / 1_000)
            )
            LabeledContent(L10n.tr("root.label.core_recording")) {
                statusBadge(
                    capabilities.supportsCoreRecordingWithoutModelPacks
                        ? L10n.tr("root.badge.zero_model_packs_required")
                        : L10n.tr("root.badge.requires_model_packs"),
                    tint: .blue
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
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(mode.title)
                            .font(.headline)
                        Spacer()
                        if let tag = mode.technicalTag {
                            Text(tag)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(mode.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text(L10n.tr("root.section.accompaniment_modes"))
        } footer: {
            Text(L10n.tr("root.footer.accompaniment_modes"))
        }
    }

    private var appleMLSection: some View {
        Section {
            ForEach(mlCapabilities.adapters) { adapter in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(adapter.framework.rawValue)
                                .font(.headline)
                            if adapter.isRealTimeSafe {
                                statusBadge(L10n.tr("root.badge.rt_safe"), tint: .teal)
                            }
                        }
                        Text(localizedAdapterRole(adapter))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(adapterFootnote(adapter))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 8)
                    readinessBadge(for: adapter.readiness)
                }
                .padding(.vertical, 2)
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
        case "bnns-graph-rt":
            L10n.tr("root.ml.role.bnns_graph_rt")
        case "speech-lyrics":
            L10n.tr("root.ml.role.speech_lyrics")
        case "foundation-models-presets":
            L10n.tr("root.ml.role.foundation_models_presets")
        default:
            adapter.role
        }
    }

    private func adapterFootnote(_ adapter: AppleMLAdapterDescriptor) -> String {
        let packNote = adapter.requiresModelPack
            ? L10n.tr("root.ml.pack_optional")
            : L10n.tr("root.ml.built_into_os")
        return L10n.fmt("root.ml.target_phase_footnote", adapter.targetPhase, packNote)
    }

    private func readinessBadge(for readiness: AppleMLReadiness) -> some View {
        switch readiness {
        case .frameworkLinked:
            statusBadge(L10n.tr("root.ml.readiness.sdk_linked"), tint: .green)
        case .planned:
            statusBadge(L10n.tr("root.ml.readiness.planned"), tint: .secondary)
        case .unavailableInSimulator:
            statusBadge(L10n.tr("root.ml.readiness.device_only"), tint: .orange)
        }
    }

    private func statusBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
    }
}
