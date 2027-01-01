// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

struct MacAccompanimentSection: View {
    let store: SingeeSessionStore
    let project: SingeeCore.ProjectSummary
    @Binding var showBgmDetails: Bool

    @Environment(\.locale) private var locale

    private var bgmDbBinding: Binding<Double> {
        Binding(
            get: { min(max(store.mixBgmGainDb, -60.0), 18.0) },
            set: { store.updateMixBgmGainDb($0) }
        )
    }

    private var origVocalMixBinding: Binding<Double> {
        Binding(
            get: { min(max(store.mixOriginalVocalMix, 0.0), 1.0) },
            set: { store.updateMixOriginalVocalMix($0) }
        )
    }

    private var bgmInstrumentalModeBinding: Binding<Bool> {
        Binding(
            get: { store.mixOriginalVocalMix <= 0.05 },
            set: { useInstrumental in
                store.updateMixOriginalVocalMix(useInstrumental ? 0.0 : 1.0)
            }
        )
    }

    var body: some View {
        let isSep = store.isSeparating(projectID: project.instanceKey)
        let isSolo = store.soloTrack == .bgm
        let isMuted = store.mixBgmMuted
        let isAudible = (store.soloTrack == .none) ? !isMuted : isSolo

        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader(SingeeEditorSection.accompaniment.title) {
                headerTrailing
            }

            HStack(alignment: .center, spacing: SingeeSpacing.s) {
                SingeeTrackLabel(.bgm)
                    .frame(width: MacEditorLayout.trackLabelColumnWidth(for: locale), alignment: .leading)

                MacTrackMuteButton(
                    isMuted: isMuted,
                    identifier: "btn-mute-bgm",
                    label: isMuted ? L10n.tr("mac.tracks.unmute_bgm") : L10n.tr("mac.tracks.mute_bgm")
                ) {
                    store.toggleBgmMute()
                }

                MacTrackSoloButton(
                    isSolo: isSolo,
                    identifier: "btn-solo-bgm",
                    label: isSolo ? L10n.tr("mac.tracks.unsolo_bgm") : L10n.tr("mac.tracks.solo_bgm")
                ) {
                    store.toggleSolo(.bgm)
                }

                StudioFaderSlider(
                    value: bgmDbBinding,
                    range: -60.0...18.0,
                    defaultMark: 0.0,
                    snapEpsilon: 0.4,
                    tint: SingeeColor.bgm,
                    isEnabled: true,
                    accessibilityId: nil,
                    accessibilityTitle: L10n.tr("editor.mix.bgm_volume_a11y")
                )
                .frame(minWidth: 120)
                .opacity(isAudible ? 1.0 : SingeeOpacity.disabled)

                Text(SingeeSessionStore.formatSignedDb(store.mixBgmGainDb))
                    .singeeTextStyle(.stageValue)
                    .foregroundStyle(isAudible ? .primary : .secondary)
                    .lineLimit(1)
                    .frame(width: 64, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        store.updateMixBgmGainDb(0)
                    }
                    .help(L10n.tr("mac.tracks.double_click_reset_db"))
            }

            if isSep {
                separationProgressBar
            }

            if project.hasBgmInstrumental || store.supportsCoreAI {
                SingeeDisclosureDrawer(
                    L10n.tr("editor.accompaniment.advanced_parameters"),
                    isExpanded: $showBgmDetails,
                    accessibilityIdentifier: "btn-expand-bgm"
                ) {
                    bgmDetailsContent
                }
            }
        }
        .singeeStageSurface(.card, padding: SingeeSpacing.m)
    }

    @ViewBuilder
    private var headerTrailing: some View {
        HStack(alignment: .center, spacing: SingeeSpacing.s) {
            if project.hasBgmInstrumental && store.mixOriginalVocalMix <= 0.05 {
                SingeeStatusBadge(L10n.tr("record.badge.instrumental"), kind: .success)
            }

            if store.soloTrack == .bgm {
                HStack(spacing: SingeeSpacing.xs) {
                    SingeeStatusBadge(L10n.tr("mac.tracks.solo_active_badge"), kind: .warning)
                    Button {
                        store.toggleSolo(.none)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(SingeeColor.warningText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("mac.tracks.cancel_solo"))
                    .help(L10n.tr("mac.tracks.cancel_solo"))
                }
            }
        }
    }

    private var separationProgressBar: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
            HStack(spacing: SingeeSpacing.s) {
                Text(
                    store.stemStatusText.isEmpty
                        ? L10n.tr("mac.tracks.bgm_separating_default")
                        : store.stemStatusText
                )
                .singeeTextStyle(.stageValue)
                .foregroundStyle(.secondary)

                Spacer(minLength: SingeeSpacing.s)

                Button(L10n.tr("action.cancel")) {
                    store.cancelStemSeparation()
                }
                .buttonStyle(.singeeSecondary)
                .controlSize(.mini)
            }
            ProgressView(value: store.stemProgress, total: 1.0)
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.s)
    }

    @ViewBuilder
    private var bgmDetailsContent: some View {
        let isSep = store.isSeparating(projectID: project.instanceKey)
        let isProcessingThis = store.isProcessing(projectID: project.instanceKey)
        let isExportingThis = store.exportingProjectID == project.instanceKey

        Group {
            if project.hasBgmInstrumental {
                let pct = Int((store.mixOriginalVocalMix * 100.0).rounded())
                let mixLabel: String = if pct <= 0 {
                    L10n.tr("mac.tracks.orig_vocal_mix_zero")
                } else if pct >= 100 {
                    L10n.tr("mac.tracks.orig_vocal_mix_full")
                } else {
                    "\(pct)%"
                }
                VStack(alignment: .leading, spacing: SingeeSpacing.s) {
                    HStack(spacing: SingeeSpacing.s) {
                        Text(L10n.tr("mac.tracks.orig_vocal_retain"))
                            .singeeTextStyle(.stageLabel)
                            .foregroundStyle(.secondary)

                        Text(mixLabel)
                            .singeeTextStyle(.stageValue)
                            .foregroundStyle(.primary)

                        Spacer(minLength: SingeeSpacing.xs)

                        SlidingCapsuleSwitch(
                            options: [
                                (title: L10n.tr("record.badge.instrumental"), value: true),
                                (title: L10n.tr("record.track.original"), value: false),
                            ],
                            selection: bgmInstrumentalModeBinding,
                            accent: SingeeColor.brand,
                            isEnabled: !(isExportingThis || isSep),
                            accessibilityId: nil
                        )
                        .frame(width: 164)

                        if store.supportsCoreAI {
                            Button(L10n.tr("mac.tracks.reseparate_bgm")) {
                                store.requestSeparateSelectedProjectBgm()
                            }
                            .buttonStyle(.singeeSecondary)
                            .controlSize(.small)
                            .disabled(store.isSeparatingStem || isExportingThis)
                            .accessibilityIdentifier("btn-separate-bgm")
                        }

                        Button(L10n.tr("mac.common.clear")) {
                            store.clearSelectedProjectStemCache()
                        }
                        .buttonStyle(.borderless)
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                        .disabled(isProcessingThis)
                    }

                    StudioFaderSlider(
                        value: origVocalMixBinding,
                        range: 0.0...1.0,
                        defaultMark: 0.0,
                        snapEpsilon: 0.02,
                        tint: SingeeColor.bgm,
                        isEnabled: !(isExportingThis || isSep),
                        accessibilityId: "slider-orig-vocal-mix",
                        accessibilityTitle: L10n.tr("mac.tracks.orig_vocal_slider")
                    )
                    .frame(minWidth: 120)
                }
            } else if store.supportsCoreAI {
                HStack(spacing: SingeeSpacing.s) {
                    Text(L10n.tr("mac.tracks.offline_ai_separate"))
                        .singeeTextStyle(.stageLabel)
                        .foregroundStyle(.secondary)

                    if case .installedPendingLicense = store.stemPackState {
                        SingeeStatusBadge(L10n.tr("models.status.pending_license"), kind: .warning)
                    } else if case .notInstalled = store.stemPackState {
                        SingeeStatusBadge(L10n.tr("mac.tracks.needs_model_badge"), kind: .neutral)
                    } else if case .failed = store.stemPackState {
                        SingeeStatusBadge(L10n.tr("mac.tracks.model_error_badge"), kind: .danger)
                    }

                    Spacer(minLength: SingeeSpacing.xs)

                    Button(L10n.tr("mac.tracks.separate_bgm_only")) {
                        store.requestSeparateSelectedProjectBgm()
                    }
                    .buttonStyle(.singeeSecondary)
                    .controlSize(.small)
                    .disabled(store.isSeparatingStem || isExportingThis)
                    .accessibilityIdentifier("btn-separate-bgm")
                    .help(
                        store.isSeparatingStem
                            ? L10n.tr("mac.tracks.separate_busy_help")
                            : L10n.tr("mac.tracks.separate_help")
                    )
                }
            } else {
                Text(L10n.tr("mac.tracks.coreai_unsupported"))
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.m)
    }
}
#endif
