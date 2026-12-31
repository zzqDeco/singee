// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Accompaniment section: backing track mute/solo/gain fader, Smart Align trigger,
/// and progressive-disclosure drawer for manual alignment nudges, original vocal mix, and stem separation.
struct IOSAccompanimentSection: View {
    let store: IOSSessionStore
    let project: SingeeCore.ProjectSummary

    @Binding var showAlignmentFineTune: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            SingeeSectionHeader(SingeeEditorSection.accompaniment.title)

            VStack(alignment: .leading, spacing: SingeeSpacing.m) {
                bgmTrackControlRow
                smartAlignRow

                Divider()

                SingeeDisclosureDrawer(
                    L10n.tr("editor.ios.accompaniment_advanced"),
                    isExpanded: $showAlignmentFineTune
                ) {
                    advancedAccompanimentControls
                }
            }
            .singeeStageSurface(.card)
        }
    }

    private var bgmTrackControlRow: some View {
        let isSolo = store.soloTrack == .bgm
        let bgmName = L10n.tr("track.bgm")

        return VStack(spacing: SingeeSpacing.xs) {
            HStack(spacing: SingeeSpacing.xs) {
                SingeeTrackLabel(.bgm)

                Spacer(minLength: SingeeSpacing.xs)

                Text(store.mixBgmMuted ? L10n.tr("ios.mix.muted") : IOSSessionStore.formatSignedDb(store.mixBgmGainDb))
                    .singeeTextStyle(.stageValue)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Button {
                    store.toggleBgmMute()
                } label: {
                    Image(systemName: store.mixBgmMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(store.mixBgmMuted ? SingeeColor.dangerText : Color.primary)
                        .frame(width: 28, height: 28)
                        .background(
                            store.mixBgmMuted
                                ? SingeeColor.danger.opacity(SingeeOpacity.muted)
                                : SingeeColor.stageSurface,
                            in: RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                                .strokeBorder(
                                    store.mixBgmMuted ? SingeeColor.dangerText : SingeeColor.stageBorder,
                                    lineWidth: 1
                                )
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.isExporting || store.isAutoAligning)
                .accessibilityLabel(store.mixBgmMuted ? L10n.tr("ios.mix.unmute_bgm_a11y") : L10n.tr("ios.mix.mute_bgm_a11y"))
                .accessibilityAddTraits(store.mixBgmMuted ? .isSelected : [])

                Button {
                    store.toggleSolo(.bgm)
                } label: {
                    Text(verbatim: "S")
                        .singeeTextStyle(.captionEmphasized)
                        .foregroundStyle(isSolo ? SingeeColor.onWarning : Color.primary)
                        .frame(width: 28, height: 28)
                        .background(
                            isSolo ? SingeeColor.warning : SingeeColor.stageSurface,
                            in: RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                                .strokeBorder(isSolo ? SingeeColor.warning : SingeeColor.stageBorder, lineWidth: 1)
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.isExporting || store.isAutoAligning)
                .accessibilityLabel(
                    isSolo
                        ? L10n.fmt("editor.ios.unsolo_track_a11y", bgmName)
                        : L10n.fmt("editor.ios.solo_track_a11y", bgmName)
                )
                .accessibilityAddTraits(isSolo ? .isSelected : [])
            }

            StudioFaderSlider(
                value: Binding(
                    get: { min(max(store.mixBgmGainDb, IOSSessionStore.minMixGainDb), IOSSessionStore.maxMixGainDb) },
                    set: { store.updateMixBgmGainDb($0) }
                ),
                range: IOSSessionStore.minMixGainDb...IOSSessionStore.maxMixGainDb,
                defaultMark: 0.0,
                snapEpsilon: 0.5,
                tint: SingeeColor.bgm,
                isEnabled: !store.mixBgmMuted && !store.isExporting && !store.isAutoAligning,
                accessibilityId: "ios-slider-bgm-gain",
                accessibilityTitle: L10n.tr("editor.mix.bgm_volume_a11y")
            )
        }
        .singeeStageSurface(.inset)
    }

    private var smartAlignRow: some View {
        HStack(spacing: SingeeSpacing.s) {
            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                Text(L10n.tr("ios.mix.vocal_alignment"))
                    .singeeTextStyle(.body)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(IOSSessionStore.formatSignedMs(store.mixAlignmentOffsetMs))
                    .singeeTextStyle(.stageValue)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: SingeeSpacing.xs)

            Button {
                Task {
                    await store.autoAlignSelectedProject()
                }
            } label: {
                HStack(spacing: SingeeSpacing.xs) {
                    if store.isAutoAligning {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "wand.and.stars")
                            .font(.caption)
                            .accessibilityHidden(true)
                    }
                    Text(L10n.tr("ios.mix.smart_align"))
                        .singeeTextStyle(.captionEmphasized)
                        .lineLimit(1)
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(store.isAutoAligning || store.isExporting)
        }
    }

    private var advancedAccompanimentControls: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeParameterRow(
                L10n.tr("ios.mix.vocal_alignment"),
                value: IOSSessionStore.formatSignedMs(store.mixAlignmentOffsetMs)
            ) {
                VStack(spacing: SingeeSpacing.s) {
                    StudioFaderSlider(
                        value: Binding(
                            get: {
                                min(
                                    max(store.mixAlignmentOffsetMs, IOSSessionStore.minAlignmentOffsetMs),
                                    IOSSessionStore.maxAlignmentOffsetMs
                                )
                            },
                            set: { store.updateMixAlignmentOffsetMs($0) }
                        ),
                        range: IOSSessionStore.minAlignmentOffsetMs...IOSSessionStore.maxAlignmentOffsetMs,
                        defaultMark: 0.0,
                        snapEpsilon: 3.0,
                        tint: SingeeColor.brand,
                        isEnabled: !(store.isExporting || store.isAutoAligning),
                        accessibilityId: "ios-slider-alignment",
                        accessibilityTitle: L10n.tr("ios.mix.alignment_slider_a11y"),
                        onEditingEnded: { finalMs in
                            store.updateMixAlignmentOffsetMs(finalMs, immediate: true)
                        }
                    )

                    HStack(spacing: SingeeSpacing.s) {
                        Button {
                            store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs - 10, immediate: true)
                        } label: {
                            Text("-10 ms")
                                .monospacedDigit()
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isExporting || store.isAutoAligning)

                        Button {
                            store.updateMixAlignmentOffsetMs(0, immediate: true)
                        } label: {
                            Text(L10n.tr("action.reset"))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isExporting || store.isAutoAligning)

                        Button {
                            store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs + 10, immediate: true)
                        } label: {
                            Text("+10 ms")
                                .monospacedDigit()
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isExporting || store.isAutoAligning)
                    }
                }
            }

            if project.hasBgmInstrumental {
                SingeeParameterRow(
                    L10n.tr("ios.mix.keep_original_vocal"),
                    value: "\(Int((store.mixOriginalVocalMix * 100).rounded()))%"
                ) {
                    StudioFaderSlider(
                        value: Binding(
                            get: { store.mixOriginalVocalMix },
                            set: { store.updateMixOriginalVocalMix($0) }
                        ),
                        range: 0...1,
                        defaultMark: 0.0,
                        snapEpsilon: 0.03,
                        tint: SingeeColor.brand,
                        isEnabled: !(store.isExporting || store.isAutoAligning),
                        accessibilityId: "ios-slider-original-vocal-mix",
                        accessibilityTitle: L10n.tr("ios.mix.original_vocal_ratio_a11y")
                    )
                }
            }

            if store.supportsCoreAI {
                Button {
                    store.separateSelectedProjectBgm()
                } label: {
                    Label(L10n.tr("ios.editor.menu.separate_bgm"), systemImage: "waveform.badge.minus")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(store.isSeparatingStem || store.isExporting || store.isExportingVinylVideo || store.isRecording)
            }
        }
    }
}
#endif
