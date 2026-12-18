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
        Section("Platform & Core") {
            LabeledContent("Platform", value: capabilities.platform.displayName)
            LabeledContent("Core Version", value: coreVersion)
            LabeledContent("Core Bridge") {
                statusBadge(
                    capabilities.bridgeBacking == .uniffi ? "UniFFI Linked" : "Phase 0 Stub",
                    tint: capabilities.bridgeBacking == .uniffi ? .green : .orange
                )
            }
            LabeledContent("Adapter Package", value: SingeeAppleAdapterInfo.version)
            LabeledContent(
                "Internal Format",
                value: "\(capabilities.internalSampleRateHz / 1_000) kHz / 32-bit float"
            )
            LabeledContent("Core Recording") {
                statusBadge(
                    capabilities.supportsCoreRecordingWithoutModelPacks
                        ? "Zero Model Packs Required"
                        : "Requires Model Packs",
                    tint: .blue
                )
            }
            #if os(iOS)
            LabeledContent(
                "RemoteIO Target Buffer",
                value: String(format: "%.1f ms", IOSAudioSessionDefaults.preferredBufferDuration * 1_000)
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
            Text("Accompaniment Modes")
        } footer: {
            Text("Non-destructive capture preserves vocal_raw.wav (and bgm_raw.wav when captured) after recording.")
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
                                statusBadge("RT-Safe", tint: .teal)
                            }
                        }
                        Text(adapter.role)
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
            Text("Apple 27 Native ML")
        } footer: {
            Text("Phase 0 verifies SDK framework linkage only. Hardware ML acceptance runs separately.")
        }
    }

    private func adapterFootnote(_ adapter: AppleMLAdapterDescriptor) -> String {
        let packNote = adapter.requiresModelPack ? "Optional model pack" : "Built into OS"
        return "Target: Phase \(adapter.targetPhase) · \(packNote)"
    }

    private func readinessBadge(for readiness: AppleMLReadiness) -> some View {
        switch readiness {
        case .frameworkLinked:
            statusBadge("SDK Linked", tint: .green)
        case .planned:
            statusBadge("Planned", tint: .secondary)
        case .unavailableInSimulator:
            statusBadge("Device Only", tint: .orange)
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
