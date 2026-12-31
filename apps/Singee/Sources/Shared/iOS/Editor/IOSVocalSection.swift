// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import SingeeApple
import SingeeCore
import SwiftUI

/// Vocal section: pitch correction style, key/scale menu, manual note tuning trigger,
/// vocal track mute/solo/gain fader, and progressive-disclosure advanced vocal drawer.
struct IOSVocalSection: View {
    let store: IOSSessionStore
    let project: SingeeCore.ProjectSummary

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var showFineTunePolish: Bool

    var body: some View {
        let cfg = store.polishConfig
        let detectedRoot = cfg.keyRoot ?? store.selectedProjectPolishResult?.detectedKeyRootPitchClass
        let detectedScale = cfg.keyManual
            ? cfg.scale
            : (store.selectedProjectPolishResult?.detectedScale ?? cfg.scale)
        let currentKeyLabel = IOSSessionStore.formatKeyLabel(
            root: detectedRoot,
            scale: detectedScale
        )
        let isAutoPending = (detectedScale != .chromatic && detectedRoot == nil)
        let keyMenuTitle: String = if cfg.keyManual {
            currentKeyLabel
        } else if isAutoPending {
            L10n.tr("editor.key.auto_label")
        } else {
            L10n.fmt("editor.key.auto_chip", currentKeyLabel)
        }

        VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            SingeeSectionHeader(SingeeEditorSection.vocal.title) {
                if store.isPolishingSelectedProject {
                    ProgressView()
                        .controlSize(.mini)
                }
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.m) {
                styleHeader(cfg: cfg, keyMenuTitle: keyMenuTitle)
                presetGrid(cfg: cfg)
                vocalTrackControlRow
                editNotesButton(cfg: cfg)

                Divider()

                SingeeDisclosureDrawer(
                    L10n.tr("editor.ios.vocal_advanced"),
                    isExpanded: $showFineTunePolish
                ) {
                    advancedVocalControls(cfg: cfg)
                }
            }
            .singeeStageSurface(.card)
        }
    }

    private func styleHeader(cfg: SingeeCore.VocalPolishConfig, keyMenuTitle: String) -> some View {
        let keyMenu = Menu {
            Button(L10n.tr("editor.key.auto_detect")) {
                store.updatePolishKey(root: nil, scale: .major, manual: false)
            }
            Button(L10n.tr("editor.key.chromatic_any")) {
                store.updatePolishKey(root: nil, scale: .chromatic, manual: true)
            }
            Divider()
            Menu(L10n.tr("editor.scale.major")) {
                ForEach(0..<12, id: \.self) { root in
                    Button(L10n.fmt("editor.key.major_item", IOSSessionStore.pitchClassNames[root])) {
                        store.updatePolishKey(root: UInt8(root), scale: .major, manual: true)
                    }
                }
            }
            Menu(L10n.tr("editor.scale.minor")) {
                ForEach(0..<12, id: \.self) { root in
                    Button(L10n.fmt("editor.key.minor_item", IOSSessionStore.pitchClassNames[root])) {
                        store.updatePolishKey(root: UInt8(root), scale: .minor, manual: true)
                    }
                }
            }
        } label: {
            HStack(spacing: SingeeSpacing.xs) {
                Text(keyMenuTitle)
                    .singeeTextStyle(.captionEmphasized)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(SingeeColor.brand)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SingeeSpacing.s)
            .padding(.vertical, SingeeSpacing.xs)
            .background(SingeeColor.stageInset, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(SingeeColor.stageBorder, lineWidth: 1)
            )
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: SingeeSpacing.s) {
                Text(L10n.tr("editor.pitch_correction.title"))
                    .singeeTextStyle(.bodyEmphasized)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: SingeeSpacing.xs)

                keyMenu
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                Text(L10n.tr("editor.pitch_correction.title"))
                    .singeeTextStyle(.bodyEmphasized)
                keyMenu
            }
        }
    }

    private func presetGrid(cfg: SingeeCore.VocalPolishConfig) -> some View {
        let presets: [(id: String, title: String, preset: SingeeCore.VocalPolishPreset?)] = [
            ("original", L10n.tr("preset.original"), nil),
            ("natural", L10n.tr("preset.natural"), .natural),
            ("pop_ktv", L10n.tr("preset.pop_ktv"), .popKtv),
            ("studio", L10n.tr("preset.studio"), .studio),
            ("warm_folk", L10n.tr("preset.warm_folk"), .warmFolk),
            ("light_electro", L10n.tr("preset.light_electro"), .lightElectro),
        ]

        let columnCount = dynamicTypeSize.isAccessibilitySize ? 2 : 3
        let columns = Array(repeating: GridItem(.flexible(), spacing: SingeeSpacing.s), count: columnCount)

        return LazyVGrid(
            columns: columns,
            spacing: SingeeSpacing.s
        ) {
            ForEach(presets, id: \.id) { item in
                let isSelected: Bool = if let preset = item.preset {
                    cfg.enabled && cfg.preset == preset
                } else {
                    !cfg.enabled
                }
                Button {
                    if let preset = item.preset {
                        store.applyPolishPreset(preset)
                    } else {
                        store.setPolishDisabled()
                    }
                } label: {
                    Text(item.title)
                        .singeeTextStyle(.captionEmphasized)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(isSelected ? SingeeColor.onBrand : Color.primary)
                        .background(
                            isSelected ? SingeeColor.brand : SingeeColor.stageInset,
                            in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(store.isExporting || store.isAutoAligning)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var vocalTrackControlRow: some View {
        let isSolo = store.soloTrack == .vocal
        let vocalName = L10n.tr("track.vocal")

        return VStack(spacing: SingeeSpacing.xs) {
            HStack(spacing: SingeeSpacing.xs) {
                SingeeTrackLabel(.vocal)

                Spacer(minLength: SingeeSpacing.xs)

                Text(store.mixVocalMuted ? L10n.tr("ios.mix.muted") : IOSSessionStore.formatSignedDb(store.mixVocalGainDb))
                    .singeeTextStyle(.stageValue)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Button {
                    store.toggleVocalMute()
                } label: {
                    Image(systemName: store.mixVocalMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(store.mixVocalMuted ? SingeeColor.dangerText : Color.primary)
                        .frame(width: 28, height: 28)
                        .background(
                            store.mixVocalMuted
                                ? SingeeColor.danger.opacity(SingeeOpacity.muted)
                                : SingeeColor.stageSurface,
                            in: RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                                .strokeBorder(
                                    store.mixVocalMuted ? SingeeColor.dangerText : SingeeColor.stageBorder,
                                    lineWidth: 1
                                )
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.isExporting || store.isAutoAligning)
                .accessibilityLabel(store.mixVocalMuted ? L10n.tr("ios.mix.unmute_vocal_a11y") : L10n.tr("ios.mix.mute_vocal_a11y"))
                .accessibilityAddTraits(store.mixVocalMuted ? .isSelected : [])

                Button {
                    store.toggleSolo(.vocal)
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
                        ? L10n.fmt("editor.ios.unsolo_track_a11y", vocalName)
                        : L10n.fmt("editor.ios.solo_track_a11y", vocalName)
                )
                .accessibilityAddTraits(isSolo ? .isSelected : [])
            }

            StudioFaderSlider(
                value: Binding(
                    get: { min(max(store.mixVocalGainDb, IOSSessionStore.minMixGainDb), IOSSessionStore.maxMixGainDb) },
                    set: { store.updateMixVocalGainDb($0) }
                ),
                range: IOSSessionStore.minMixGainDb...IOSSessionStore.maxMixGainDb,
                defaultMark: 0.0,
                snapEpsilon: 0.5,
                tint: SingeeColor.vocal,
                isEnabled: !store.mixVocalMuted && !store.isExporting && !store.isAutoAligning,
                accessibilityId: "ios-slider-vocal-gain",
                accessibilityTitle: L10n.tr("ios.mix.vocal_gain_a11y")
            )
        }
        .singeeStageSurface(.inset)
    }

    private func editNotesButton(cfg: SingeeCore.VocalPolishConfig) -> some View {
        Button {
            store.openNoteTuningSheet()
        } label: {
            Label(
                cfg.noteEdits.isEmpty
                    ? L10n.tr("editor.note_editing.action")
                    : L10n.fmt("ios.polish.tune_notes_count", cfg.noteEdits.count),
                systemImage: "music.note.list"
            )
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(store.isExporting)
    }

    private func advancedVocalControls(cfg: SingeeCore.VocalPolishConfig) -> some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            if cfg.enabled {
                compactPolishSlider(
                    title: L10n.tr("ios.polish.slider.pitch_amount"),
                    accessibilityId: "ios-slider-pitch-amount",
                    value: Binding(
                        get: { Double(cfg.pitchAmount) },
                        set: { store.updatePolishSliders(pitchAmount: Float($0)) }
                    )
                )
                compactPolishSlider(
                    title: L10n.tr("ios.polish.slider.pitch_speed"),
                    accessibilityId: "ios-slider-pitch-speed",
                    value: Binding(
                        get: { Double(cfg.pitchSpeed) },
                        set: { store.updatePolishSliders(pitchSpeed: Float($0)) }
                    )
                )
                compactPolishSlider(
                    title: L10n.tr("editor.polish.high_note_support"),
                    accessibilityId: "ios-slider-high-note-support",
                    value: Binding(
                        get: { Double(store.polishConfig.highNoteSupport) },
                        set: { store.updatePolishSliders(highNoteSupport: Float($0)) }
                    )
                )
                compactPolishSlider(
                    title: L10n.tr("ios.polish.slider.room_clarity"),
                    accessibilityId: "ios-slider-room-clarity",
                    value: Binding(
                        get: { Double(store.polishConfig.roomClarity) },
                        set: { store.updatePolishSliders(roomClarity: Float($0)) }
                    )
                )
                compactPolishSlider(
                    title: L10n.tr("ios.polish.slider.clarity"),
                    accessibilityId: "ios-slider-clarity",
                    value: Binding(
                        get: { Double(cfg.clarity) },
                        set: { store.updatePolishSliders(clarity: Float($0)) }
                    )
                )
                compactPolishSlider(
                    title: L10n.tr("ios.polish.slider.reverb"),
                    accessibilityId: "ios-slider-polish-reverb",
                    value: Binding(
                        get: { Double(cfg.reverb) },
                        set: { store.updatePolishSliders(reverb: Float($0)) }
                    )
                )
                compactPolishSlider(
                    title: L10n.tr("ios.polish.slider.mix_glue"),
                    accessibilityId: "ios-slider-mix-glue",
                    value: Binding(
                        get: { Double(store.polishConfig.mixGlue) },
                        set: { store.updatePolishSliders(mixGlue: Float($0)) }
                    )
                )
            }

            if project.hasCleanVocal {
                SingeeParameterRow(L10n.tr("editor.vocal.source")) {
                    Picker(
                        L10n.tr("editor.vocal.source"),
                        selection: Binding(
                            get: { store.mixUseCleanVocal },
                            set: { store.updateMixUseCleanVocal($0) }
                        )
                    ) {
                        Text(L10n.tr("editor.ios.vocal_source_raw")).tag(false)
                        Text(L10n.tr("editor.ios.vocal_source_cleaned")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(store.isExporting)
                }
            }

            if project.hasBgm || store.supportsCoreAI {
                Button {
                    store.extractCleanVocalForSelectedProject()
                } label: {
                    Label(L10n.tr("ios.editor.menu.extract_clean_vocal"), systemImage: "sparkles")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(store.isCancellingEcho || store.isExporting || store.isExportingVinylVideo || store.isRecording)
            }
        }
    }

    private func compactPolishSlider(
        title: String,
        accessibilityId: String,
        value: Binding<Double>
    ) -> some View {
        SingeeParameterRow(
            title,
            value: "\(Int((value.wrappedValue * 100).rounded()))%"
        ) {
            StudioFaderSlider(
                value: value,
                range: 0...1,
                defaultMark: nil,
                snapEpsilon: 0,
                tint: SingeeColor.brand,
                isEnabled: !store.isExporting,
                accessibilityId: accessibilityId,
                accessibilityTitle: title
            )
        }
    }
}
#endif
