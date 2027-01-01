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

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var showAlignmentFineTune: Bool

    private static let minTouchTarget: CGFloat = SingeeSpacing.xxl + SingeeSpacing.m // 44pt

    private var bgmInstrumentalModeBinding: Binding<Bool> {
        Binding(
            get: { store.mixOriginalVocalMix <= 0.05 },
            set: { useInstrumental in
                store.updateMixOriginalVocalMix(useInstrumental ? 0.0 : 1.0)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            accompanimentHeader

            bgmTrackControlRow

            Rectangle()
                .fill(SingeeColor.iosSeparator.opacity(0.3))
                .frame(height: 0.5)

            smartAlignRow

            SingeeDisclosureDrawer(
                L10n.tr("editor.ios.accompaniment_advanced"),
                isExpanded: $showAlignmentFineTune
            ) {
                advancedAccompanimentControls
            }
        }
        .singeeStageSurface(.card)
    }

    @ViewBuilder
    private var accompanimentHeader: some View {
        let showInst = project.hasBgmInstrumental && store.mixOriginalVocalMix <= 0.05
        let showOffset = abs(store.mixAlignmentOffsetMs) >= 0.5
        let hasBadges = showInst || showOffset

        let badges = HStack(alignment: .center, spacing: SingeeSpacing.xs) {
            if showInst {
                SingeeStatusBadge(L10n.tr("record.badge.instrumental"), kind: .success)
                    .fixedSize()
            }
            if showOffset {
                SingeeStatusBadge(
                    IOSSessionStore.formatSignedMs(store.mixAlignmentOffsetMs),
                    kind: .neutral,
                    systemImage: "arrow.left.and.right"
                )
                .fixedSize()
            }
        }

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                SingeeSectionHeader(SingeeEditorSection.accompaniment.title)
                if showInst {
                    SingeeStatusBadge(L10n.tr("record.badge.instrumental"), kind: .success)
                }
                if showOffset {
                    SingeeStatusBadge(
                        IOSSessionStore.formatSignedMs(store.mixAlignmentOffsetMs),
                        kind: .neutral,
                        systemImage: "arrow.left.and.right"
                    )
                }
            }
        } else if hasBadges {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: SingeeSpacing.s) {
                    Text(SingeeEditorSection.accompaniment.title)
                        .singeeTextStyle(.sectionTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: SingeeSpacing.s)
                    badges
                }

                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    SingeeSectionHeader(SingeeEditorSection.accompaniment.title)
                    badges
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            SingeeSectionHeader(SingeeEditorSection.accompaniment.title)
        }
    }

    private var bgmTrackControlRow: some View {
        let isSolo = store.soloTrack == .bgm
        let isMuted = store.mixBgmMuted
        let isAudible = (store.soloTrack == .none) ? !isMuted : isSolo
        let bgmName = L10n.tr("track.bgm")

        let dbReadout = Text(isMuted ? L10n.tr("ios.mix.muted") : IOSSessionStore.formatSignedDb(store.mixBgmGainDb))
            .singeeTextStyle(.stageValue)
            .monospacedDigit()
            .foregroundStyle(isAudible ? .primary : .secondary)
            .onTapGesture(count: 2) {
                store.updateMixBgmGainDb(0)
            }

        let muteButton = Button {
            store.toggleBgmMute()
        } label: {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isMuted ? SingeeColor.dangerText : Color.primary)
                .frame(width: SingeeSpacing.xxl + SingeeSpacing.s, height: SingeeSpacing.xxl)
                .background(
                    isMuted
                        ? SingeeColor.danger.opacity(SingeeOpacity.muted)
                        : SingeeColor.iosPillFill,
                    in: Capsule()
                )
                .frame(minWidth: Self.minTouchTarget, minHeight: Self.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.isExporting || store.isAutoAligning)
        .accessibilityLabel(isMuted ? L10n.tr("ios.mix.unmute_bgm_a11y") : L10n.tr("ios.mix.mute_bgm_a11y"))
        .accessibilityAddTraits(isMuted ? .isSelected : [])

        let soloButton = Button {
            store.toggleSolo(.bgm)
        } label: {
            Text(L10n.tr("action.solo"))
                .singeeTextStyle(.captionEmphasized)
                .lineLimit(1)
                .foregroundStyle(isSolo ? SingeeColor.warningText : Color.secondary)
                .padding(.horizontal, SingeeSpacing.m)
                .frame(minWidth: Self.minTouchTarget, minHeight: SingeeSpacing.xxl)
                .background(
                    isSolo
                        ? SingeeColor.warning.opacity(SingeeOpacity.muted)
                        : SingeeColor.iosPillFill,
                    in: Capsule()
                )
                .frame(minHeight: Self.minTouchTarget)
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

        return VStack(spacing: SingeeSpacing.xs) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    HStack(spacing: SingeeSpacing.xs) {
                        SingeeTrackLabel(.bgm)
                        Spacer(minLength: SingeeSpacing.xs)
                        dbReadout
                    }
                    HStack(spacing: SingeeSpacing.s) {
                        muteButton
                        soloButton
                        Spacer(minLength: 0)
                    }
                }
            } else {
                HStack(spacing: SingeeSpacing.xs) {
                    SingeeTrackLabel(.bgm)
                    Spacer(minLength: SingeeSpacing.xs)
                    dbReadout
                    muteButton
                    soloButton
                }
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
                isEnabled: !isMuted && !store.isExporting && !store.isAutoAligning,
                accessibilityId: "ios-slider-bgm-gain",
                accessibilityTitle: L10n.tr("editor.mix.bgm_volume_a11y")
            )
            .opacity(isAudible ? 1.0 : SingeeOpacity.disabled)
        }
    }

    private var smartAlignRow: some View {
        HStack(spacing: SingeeSpacing.s) {
            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                Text(L10n.tr("ios.mix.vocal_alignment"))
                    .singeeTextStyle(.captionEmphasized)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(IOSSessionStore.formatSignedMs(store.mixAlignmentOffsetMs))
                    .singeeTextStyle(.stageValue)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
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
                }
            }
            .buttonStyle(.singeeSecondary)
            .controlSize(.small)
            .frame(minHeight: Self.minTouchTarget)
            .contentShape(Rectangle())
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
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.singeeSecondary)
                        .controlSize(.small)
                        .frame(minHeight: Self.minTouchTarget)
                        .contentShape(Rectangle())
                        .disabled(store.isExporting || store.isAutoAligning)

                        Button {
                            store.updateMixAlignmentOffsetMs(0, immediate: true)
                        } label: {
                            Text(L10n.tr("action.reset"))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.singeeSecondary)
                        .controlSize(.small)
                        .frame(minHeight: Self.minTouchTarget)
                        .contentShape(Rectangle())
                        .disabled(store.isExporting || store.isAutoAligning)

                        Button {
                            store.updateMixAlignmentOffsetMs(store.mixAlignmentOffsetMs + 10, immediate: true)
                        } label: {
                            Text("+10 ms")
                                .monospacedDigit()
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.singeeSecondary)
                        .controlSize(.small)
                        .frame(minHeight: Self.minTouchTarget)
                        .contentShape(Rectangle())
                        .disabled(store.isExporting || store.isAutoAligning)
                    }
                }
            }

            if project.hasBgmInstrumental {
                SingeeParameterRow(
                    L10n.tr("ios.mix.keep_original_vocal"),
                    value: "\(Int((store.mixOriginalVocalMix * 100).rounded()))%"
                ) {
                    VStack(spacing: SingeeSpacing.s) {
                        SlidingCapsuleSwitch(
                            options: [
                                (title: L10n.tr("record.badge.instrumental"), value: true),
                                (title: L10n.tr("record.track.original"), value: false),
                            ],
                            selection: bgmInstrumentalModeBinding,
                            accent: SingeeColor.brand,
                            isEnabled: !(store.isExporting || store.isAutoAligning)
                        )

                        StudioFaderSlider(
                            value: Binding(
                                get: { store.mixOriginalVocalMix },
                                set: { store.updateMixOriginalVocalMix($0) }
                            ),
                            range: 0...1,
                            defaultMark: 0.0,
                            snapEpsilon: 0.03,
                            tint: SingeeColor.bgm,
                            isEnabled: !(store.isExporting || store.isAutoAligning),
                            accessibilityId: "ios-slider-original-vocal-mix",
                            accessibilityTitle: L10n.tr("ios.mix.original_vocal_ratio_a11y")
                        )
                    }
                }
            }

            if store.supportsCoreAI {
                Button {
                    store.separateSelectedProjectBgm()
                } label: {
                    Label(L10n.tr("ios.editor.menu.separate_bgm"), systemImage: "waveform.badge.minus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.singeeSecondary)
                .disabled(store.isSeparatingStem || store.isExporting || store.isExportingVinylVideo || store.isRecording)
            }
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.m)
    }
}
#endif
