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

    private static let minTouchTarget: CGFloat = SingeeSpacing.xxl + SingeeSpacing.m // 44pt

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

        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            sectionHeader(cfg: cfg, keyMenuTitle: keyMenuTitle)
            presetGrid(cfg: cfg)
            actionButtonsRow(cfg: cfg)

            Divider()
                .overlay(SingeeColor.stageDivider)

            vocalTrackControlRow

            SingeeDisclosureDrawer(
                L10n.tr("editor.ios.vocal_advanced"),
                isExpanded: $showFineTunePolish
            ) {
                advancedVocalControls(cfg: cfg)
            }
        }
        .singeeStageSurface(.card, padding: SingeeSpacing.m)
    }

    private func sectionHeader(cfg: SingeeCore.VocalPolishConfig, keyMenuTitle: String) -> some View {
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
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SingeeSpacing.m)
            .padding(.vertical, SingeeSpacing.xs)
            .frame(minHeight: SingeeSpacing.xxl)
            .background(SingeeColor.stageInset, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(SingeeColor.stageBorder, lineWidth: 1)
            )
            .frame(minHeight: Self.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        let showCleanBadge = project.hasCleanVocal && store.mixUseCleanVocal
        let polishResult = cfg.enabled ? store.selectedProjectPolishResult : nil

        return ViewThatFits(in: .horizontal) {
            SingeeSectionHeader(SingeeEditorSection.vocal.title) {
                HStack(alignment: .center, spacing: SingeeSpacing.xs) {
                    if showCleanBadge {
                        SingeeStatusBadge(L10n.tr("editor.badge.cleaned"), kind: .vocal)
                            .fixedSize()
                    }
                    if let res = polishResult {
                        let beforeCents = String(format: "%.0f", res.medianAbsCentsBefore)
                        let afterCents = String(format: "%.0f", res.medianAbsCentsAfter)
                        SingeeStatusBadge("\(beforeCents)¢ → \(afterCents)¢", kind: .success)
                            .fixedSize()
                    }
                    if store.isPolishingSelectedProject {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    keyMenu
                        .fixedSize()
                }
            }

            SingeeSectionHeader(SingeeEditorSection.vocal.title) {
                HStack(alignment: .center, spacing: SingeeSpacing.xs) {
                    if showCleanBadge {
                        SingeeStatusBadge(L10n.tr("editor.badge.cleaned"), kind: .vocal)
                            .fixedSize()
                    }
                    if store.isPolishingSelectedProject {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    keyMenu
                        .fixedSize()
                }
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                SingeeSectionHeader(SingeeEditorSection.vocal.title) {
                    if store.isPolishingSelectedProject {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                        if showCleanBadge {
                            SingeeStatusBadge(L10n.tr("editor.badge.cleaned"), kind: .vocal)
                        }
                        keyMenu
                    }
                } else {
                    HStack(spacing: SingeeSpacing.s) {
                        if showCleanBadge {
                            SingeeStatusBadge(L10n.tr("editor.badge.cleaned"), kind: .vocal)
                        }
                        keyMenu
                    }
                }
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
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)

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
                        .padding(.horizontal, SingeeSpacing.xs)
                        .frame(maxWidth: .infinity, minHeight: Self.minTouchTarget)
                        .foregroundStyle(isSelected ? SingeeColor.onBrand : Color.primary)
                        .background(
                            isSelected ? SingeeColor.brand : SingeeColor.stageInset,
                            in: shape
                        )
                        .overlay(
                            shape.strokeBorder(
                                isSelected ? Color.clear : SingeeColor.stageBorder,
                                lineWidth: 1
                            )
                        )
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .disabled(store.isExporting || store.isAutoAligning)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func actionButtonsRow(cfg: SingeeCore.VocalPolishConfig) -> some View {
        let editNotesBtn = Button {
            store.openNoteTuningSheet()
        } label: {
            Label(
                cfg.noteEdits.isEmpty
                    ? L10n.tr("editor.note_editing.action")
                    : L10n.fmt("ios.polish.tune_notes_count", cfg.noteEdits.count),
                systemImage: "music.note.list"
            )
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.singeeSecondary(isActive: !cfg.noteEdits.isEmpty))
        .disabled(store.isExporting)

        let autoBalanceBtn = Button {
            store.autoBalanceSelectedProjectLoudness()
        } label: {
            Label(L10n.tr("ios.mix.auto_balance"), systemImage: "slider.horizontal.3")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.singeeSecondary)
        .disabled(store.isPolishingSelectedProject || store.isExporting)

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: SingeeSpacing.s) {
                    editNotesBtn
                    autoBalanceBtn
                }
            } else {
                HStack(spacing: SingeeSpacing.s) {
                    editNotesBtn
                    autoBalanceBtn
                }
            }
        }
    }

    private var vocalTrackControlRow: some View {
        let isSolo = store.soloTrack == .vocal
        let isMuted = store.mixVocalMuted
        let isAudible = (store.soloTrack == .none) ? !isMuted : isSolo
        let vocalName = L10n.tr("track.vocal")
        let pillShape = RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)

        let dbReadout = Text(isMuted ? L10n.tr("ios.mix.muted") : IOSSessionStore.formatSignedDb(store.mixVocalGainDb))
            .singeeTextStyle(.stageValue)
            .monospacedDigit()
            .foregroundStyle(isAudible ? .primary : .secondary)
            .onTapGesture(count: 2) {
                store.updateMixVocalGainDb(0)
            }

        let muteButton = Button {
            store.toggleVocalMute()
        } label: {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isMuted ? SingeeColor.dangerText : Color.primary)
                .frame(width: SingeeSpacing.xxl + SingeeSpacing.xs, height: SingeeSpacing.xxl)
                .background(
                    isMuted
                        ? SingeeColor.danger.opacity(SingeeOpacity.muted)
                        : SingeeColor.stageInset,
                    in: pillShape
                )
                .overlay(
                    pillShape.strokeBorder(
                        isMuted ? SingeeColor.danger.opacity(SingeeOpacity.medium) : SingeeColor.stageBorder,
                        lineWidth: 1
                    )
                )
                .frame(minWidth: Self.minTouchTarget, minHeight: Self.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.isExporting || store.isAutoAligning)
        .accessibilityLabel(isMuted ? L10n.tr("ios.mix.unmute_vocal_a11y") : L10n.tr("ios.mix.mute_vocal_a11y"))
        .accessibilityAddTraits(isMuted ? .isSelected : [])

        let soloButton = Button {
            store.toggleSolo(.vocal)
        } label: {
            Text(L10n.tr("action.solo"))
                .singeeTextStyle(.captionEmphasized)
                .lineLimit(1)
                .foregroundStyle(isSolo ? SingeeColor.warningText : Color.secondary)
                .padding(.horizontal, SingeeSpacing.s)
                .frame(minWidth: Self.minTouchTarget, minHeight: SingeeSpacing.xxl)
                .background(
                    isSolo
                        ? SingeeColor.warning.opacity(SingeeOpacity.muted)
                        : SingeeColor.stageInset,
                    in: pillShape
                )
                .overlay(
                    pillShape.strokeBorder(
                        isSolo ? SingeeColor.warning.opacity(SingeeOpacity.medium) : SingeeColor.stageBorder,
                        lineWidth: 1
                    )
                )
                .frame(minHeight: Self.minTouchTarget)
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

        return VStack(spacing: SingeeSpacing.xs) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    HStack(spacing: SingeeSpacing.xs) {
                        SingeeTrackLabel(.vocal)
                        Spacer(minLength: SingeeSpacing.xs)
                        dbReadout
                    }
                    HStack(spacing: SingeeSpacing.s) {
                        muteButton
                        if project.hasBgm {
                            soloButton
                        }
                        Spacer(minLength: 0)
                    }
                }
            } else {
                HStack(spacing: SingeeSpacing.xs) {
                    SingeeTrackLabel(.vocal)
                    Spacer(minLength: SingeeSpacing.xs)
                    dbReadout
                    muteButton
                    if project.hasBgm {
                        soloButton
                    }
                }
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
                isEnabled: !isMuted && !store.isExporting && !store.isAutoAligning,
                accessibilityId: "ios-slider-vocal-gain",
                accessibilityTitle: L10n.tr("ios.mix.vocal_gain_a11y")
            )
            .opacity(isAudible ? 1.0 : SingeeOpacity.disabled)
        }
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
                    SlidingCapsuleSwitch(
                        options: [
                            (title: L10n.tr("editor.ios.vocal_source_raw"), value: false),
                            (title: L10n.tr("editor.ios.vocal_source_cleaned"), value: true),
                        ],
                        selection: Binding(
                            get: { store.mixUseCleanVocal },
                            set: { store.updateMixUseCleanVocal($0) }
                        ),
                        accent: SingeeColor.brand,
                        isEnabled: !store.isExporting
                    )
                }
            }

            if project.hasBgm || store.supportsCoreAI {
                Button {
                    store.extractCleanVocalForSelectedProject()
                } label: {
                    Label(L10n.tr("ios.editor.menu.extract_clean_vocal"), systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.singeeSecondary)
                .disabled(store.isCancellingEcho || store.isExporting || store.isExportingVinylVideo || store.isRecording)
            }
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.m)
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
