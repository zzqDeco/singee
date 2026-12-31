// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SingeeCore
import SwiftUI

struct MacVocalSection: View {
    let store: SingeeSessionStore
    let project: SingeeCore.ProjectSummary
    @Binding var showPolishDetails: Bool
    @Binding var showVocalDetails: Bool
    @Binding var wideAlignmentRange: Bool

    @State private var hoveredPresetID: String?

    private var vocalDbBinding: Binding<Double> {
        Binding(
            get: { min(max(store.mixVocalGainDb, -60.0), 18.0) },
            set: { store.updateMixVocalGainDb($0) }
        )
    }

    private var useCleanVocalBinding: Binding<Bool> {
        Binding(
            get: { store.mixUseCleanVocal },
            set: { store.updateMixUseCleanVocal($0) }
        )
    }

    var body: some View {
        let isEcho = store.isCancellingEcho(projectID: project.instanceKey)
        let isExportingThis = store.exportingProjectID == project.instanceKey
        let isDisabled = isEcho || isExportingThis
        let isPolishing = store.isPolishing(projectID: project.instanceKey)
        let cfg = store.polishConfig

        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            SingeeSectionHeader(SingeeEditorSection.vocal.title) {
                headerTrailing(cfg: cfg, isPolishing: isPolishing, isDisabled: isDisabled)
            }

            presetGrid(cfg: cfg, isDisabled: isDisabled)

            HStack(spacing: SingeeSpacing.m) {
                Button {
                    store.openNoteTuningSheet()
                } label: {
                    Label(
                        cfg.noteEdits.isEmpty
                            ? L10n.tr("editor.note_editing.action")
                            : L10n.fmt("mac.polish.edit_notes_count", String(cfg.noteEdits.count)),
                        systemImage: "music.note.list"
                    )
                    .singeeTextStyle(.captionEmphasized)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDisabled)
                .accessibilityIdentifier("btn-open-note-editor")

                Spacer(minLength: SingeeSpacing.s)

                Button {
                    store.autoBalanceSelectedProjectLoudness()
                } label: {
                    Label(L10n.tr("mac.polish.auto_balance"), systemImage: "slider.horizontal.3")
                        .singeeTextStyle(.captionEmphasized)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDisabled || isPolishing)
                .accessibilityIdentifier("btn-auto-balance")
                .help(L10n.tr("mac.polish.auto_balance_help"))
            }

            SingeeDisclosureDrawer(
                L10n.tr("editor.polish.fine_tune"),
                isExpanded: $showPolishDetails,
                accessibilityIdentifier: "btn-expand-polish"
            ) {
                fineTuneSliders(cfg: cfg, isDisabled: isDisabled)
            }

            Divider()
                .overlay(SingeeColor.stageDivider)

            vocalTrackRow(isEcho: isEcho)

            if isEcho {
                echoProgressBar
            }

            if project.hasBgm || project.hasCleanVocal || store.supportsCoreAI {
                SingeeDisclosureDrawer(
                    L10n.tr("editor.vocal.advanced_parameters"),
                    isExpanded: $showVocalDetails,
                    accessibilityIdentifier: "btn-expand-vocal"
                ) {
                    vocalDetailsContent(isEcho: isEcho)
                }
            }
        }
        .singeeStageSurface(.card, padding: SingeeSpacing.m)
    }

    @ViewBuilder
    private func headerTrailing(
        cfg: SingeeCore.VocalPolishConfig,
        isPolishing: Bool,
        isDisabled: Bool
    ) -> some View {
        let detectedRoot = cfg.keyRoot ?? store.selectedProjectPolishResult?.detectedKeyRootPitchClass
        let detectedScale = cfg.keyManual
            ? cfg.scale
            : (store.selectedProjectPolishResult?.detectedScale ?? cfg.scale)
        let keyLabel = SingeeSessionStore.formatKeyLabel(root: detectedRoot, scale: detectedScale)
        let isAutoPending = (detectedScale != .chromatic && detectedRoot == nil)
        let keyMenuTitle: String = if cfg.keyManual {
            keyLabel
        } else if isAutoPending {
            L10n.tr("editor.key.auto_label")
        } else {
            L10n.fmt("editor.key.auto_chip", keyLabel)
        }

        HStack(spacing: SingeeSpacing.s) {
            if project.hasBgm && abs(store.mixAlignmentOffsetMs) >= 0.5 {
                SingeeStatusBadge(
                    SingeeSessionStore.formatSignedMs(store.mixAlignmentOffsetMs),
                    kind: .neutral,
                    systemImage: "arrow.left.and.right"
                )
            }

            if store.soloTrack == .vocal {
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

            if cfg.enabled && cfg.preset == .custom {
                SingeeStatusBadge(L10n.tr("mac.polish.custom_badge"), kind: .brand)
            }

            if isPolishing {
                ProgressView()
                    .controlSize(.mini)
            }

            if let res = store.selectedProjectPolishResult, cfg.enabled {
                SingeeStatusBadge(
                    L10n.fmt(
                        "mac.polish.pitch_stats",
                        String(format: "%.0f", res.medianAbsCentsBefore),
                        String(format: "%.0f", res.medianAbsCentsAfter)
                    ),
                    kind: .success
                )
            }

            HStack(spacing: SingeeSpacing.xs) {
                Menu {
                    Button(L10n.tr("editor.key.auto_detect")) {
                        store.updatePolishKey(root: nil, scale: .major, manual: false)
                    }
                    Button(L10n.tr("editor.key.chromatic_any")) {
                        store.updatePolishKey(root: 0, scale: .chromatic, manual: true)
                    }
                    Divider()
                    Menu(L10n.tr("editor.scale.major")) {
                        ForEach(0..<12, id: \.self) { pc in
                            Button(L10n.fmt("editor.key.major_item", SingeeSessionStore.pitchClassNames[pc])) {
                                store.updatePolishKey(root: UInt8(pc), scale: .major, manual: true)
                            }
                        }
                    }
                    Menu(L10n.tr("editor.scale.minor")) {
                        ForEach(0..<12, id: \.self) { pc in
                            Button(L10n.fmt("editor.key.minor_item", SingeeSessionStore.pitchClassNames[pc])) {
                                store.updatePolishKey(root: UInt8(pc), scale: .minor, manual: true)
                            }
                        }
                    }
                } label: {
                    Text(keyMenuTitle)
                        .singeeTextStyle(.captionEmphasized)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(isDisabled)
                .accessibilityIdentifier("menu-polish-key")
                .help(L10n.tr("mac.polish.key.help"))

                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tertiary)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SingeeSpacing.s)
            .padding(.vertical, SingeeSpacing.xs)
            .background(SingeeColor.stageInset, in: Capsule())
        }
    }

    private func presetGrid(
        cfg: SingeeCore.VocalPolishConfig,
        isDisabled: Bool
    ) -> some View {
        let presets: [(title: String, id: String, preset: SingeeCore.VocalPolishPreset?)] = [
            (L10n.tr("preset.original"), "btn-preset-off", nil),
            (L10n.tr("preset.natural"), "btn-preset-natural", .natural),
            (L10n.tr("preset.pop_ktv"), "btn-preset-pop-ktv", .popKtv),
            (L10n.tr("preset.studio"), "btn-preset-studio", .studio),
            (L10n.tr("preset.warm_folk"), "btn-preset-warm-folk", .warmFolk),
            (L10n.tr("preset.light_electro"), "btn-preset-light-electro", .lightElectro),
        ]

        return HStack(spacing: SingeeSpacing.s) {
            ForEach(presets, id: \.id) { item in
                let active: Bool = if let preset = item.preset {
                    cfg.enabled && cfg.preset == preset
                } else {
                    !cfg.enabled
                }
                let isHovered = hoveredPresetID == item.id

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
                        .minimumScaleFactor(0.82)
                        .padding(.horizontal, SingeeSpacing.xs)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, SingeeSpacing.s)
                        .foregroundStyle(active ? SingeeColor.onBrand : Color.primary)
                        .background(
                            active
                                ? SingeeColor.brand
                                : (isHovered
                                    ? Color.primary.opacity(SingeeOpacity.subtle)
                                    : SingeeColor.stageInset),
                            in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .onHover { hovering in
                    if hovering {
                        hoveredPresetID = item.id
                    } else if hoveredPresetID == item.id {
                        hoveredPresetID = nil
                    }
                }
                .accessibilityIdentifier(item.id)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    private func fineTuneSliders(
        cfg: SingeeCore.VocalPolishConfig,
        isDisabled: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            HStack(spacing: SingeeSpacing.l) {
                MacPolishSliderCell(
                    title: L10n.tr("mac.polish.slider.pitch_amount"),
                    value: Double(cfg.pitchAmount),
                    identifier: "slider-polish-amount",
                    disabled: isDisabled || !cfg.enabled
                ) { store.updatePolishSliders(pitchAmount: Float($0)) }

                MacPolishSliderCell(
                    title: L10n.tr("mac.polish.slider.pitch_speed"),
                    value: Double(cfg.pitchSpeed),
                    identifier: "slider-polish-speed",
                    disabled: isDisabled || !cfg.enabled
                ) { store.updatePolishSliders(pitchSpeed: Float($0)) }
            }

            HStack(spacing: SingeeSpacing.l) {
                MacPolishSliderCell(
                    title: L10n.tr("editor.polish.high_note_support"),
                    value: Double(cfg.highNoteSupport),
                    identifier: "slider-polish-high-note",
                    tooltip: L10n.tr("mac.polish.slider.high_note_support_help"),
                    disabled: isDisabled || !cfg.enabled
                ) { store.updatePolishSliders(highNoteSupport: Float($0)) }

                MacPolishSliderCell(
                    title: L10n.tr("mac.polish.slider.room_clarity"),
                    value: Double(cfg.roomClarity),
                    identifier: "slider-polish-room-clarity",
                    tooltip: L10n.tr("mac.polish.slider.room_clarity_help"),
                    disabled: isDisabled || !cfg.enabled
                ) { store.updatePolishSliders(roomClarity: Float($0)) }
            }

            HStack(spacing: SingeeSpacing.l) {
                MacPolishSliderCell(
                    title: L10n.tr("mac.polish.slider.clarity"),
                    value: Double(cfg.clarity),
                    identifier: "slider-polish-clarity",
                    disabled: isDisabled || !cfg.enabled
                ) { store.updatePolishSliders(clarity: Float($0)) }

                MacPolishSliderCell(
                    title: L10n.tr("mac.polish.slider.reverb"),
                    value: Double(cfg.reverb),
                    identifier: "slider-polish-reverb",
                    disabled: isDisabled || !cfg.enabled
                ) { store.updatePolishSliders(reverb: Float($0)) }
            }

            MacPolishSliderCell(
                title: L10n.tr("mac.polish.slider.mix_glue"),
                value: Double(cfg.mixGlue),
                identifier: "slider-polish-mix-glue",
                tooltip: L10n.tr("mac.polish.slider.mix_glue_help"),
                disabled: isDisabled || !cfg.enabled
            ) { store.updatePolishSliders(mixGlue: Float($0)) }
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.m)
    }

    private func vocalTrackRow(isEcho: Bool) -> some View {
        let isSolo = store.soloTrack == .vocal
        let isMuted = store.mixVocalMuted
        let isAudible = (store.soloTrack == .none) ? !isMuted : isSolo
        let vocalMs = Int64(clamping: project.vocalDurationMs)
        let bgmMs = Int64(clamping: project.bgmDurationMs)
        let durationDeltaMs = project.hasBgm ? abs(vocalMs - bgmMs) : 0

        return VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            HStack(spacing: SingeeSpacing.s) {
                HStack(spacing: SingeeSpacing.xs) {
                    SingeeTrackLabel(.vocal)

                    if project.hasCleanVocal && store.mixUseCleanVocal {
                        SingeeStatusBadge(L10n.tr("mac.tracks.clean_vocal_badge"), kind: .vocal)
                    }
                }
                .frame(width: 196, alignment: .leading)

                MacTrackMuteButton(
                    isMuted: isMuted,
                    identifier: "btn-mute-vocal",
                    label: isMuted ? L10n.tr("mac.tracks.unmute_vocal") : L10n.tr("mac.tracks.mute_vocal")
                ) {
                    store.toggleVocalMute()
                }

                if project.hasBgm {
                    MacTrackSoloButton(
                        isSolo: isSolo,
                        identifier: "btn-solo-vocal",
                        label: isSolo ? L10n.tr("mac.tracks.unsolo_vocal") : L10n.tr("mac.tracks.solo_vocal")
                    ) {
                        store.toggleSolo(.vocal)
                    }
                }

                StudioFaderSlider(
                    value: vocalDbBinding,
                    range: -60.0...18.0,
                    defaultMark: 0.0,
                    snapEpsilon: 0.4,
                    tint: SingeeColor.vocal,
                    isEnabled: true,
                    accessibilityId: nil,
                    accessibilityTitle: L10n.tr("mac.tracks.vocal_volume")
                )
                .frame(minWidth: 120)
                .opacity(isAudible ? 1.0 : SingeeOpacity.disabled)

                Text(SingeeSessionStore.formatSignedDb(store.mixVocalGainDb))
                    .singeeTextStyle(.stageValue)
                    .foregroundStyle(isAudible ? .primary : .secondary)
                    .frame(width: 52, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        store.updateMixVocalGainDb(0)
                    }
                    .help(L10n.tr("mac.tracks.double_click_reset_db"))
            }

            if durationDeltaMs > 1_500 {
                let estimatedOffset = Double(bgmMs - vocalMs) - 180.0
                MacEditorNoticeRow(
                    icon: "exclamationmark.triangle.fill",
                    color: SingeeColor.warning,
                    text: L10n.fmt(
                        "mac.tracks.duration_mismatch",
                        String(format: "%.1f", Double(durationDeltaMs) / 1_000.0)
                    ),
                    buttonTitle: L10n.tr("mac.tracks.estimate_alignment")
                ) {
                    setAlignmentImmediate(estimatedOffset)
                }
            } else if let echo = store.selectedProjectEchoResult,
                      echo.detectedBleed,
                      abs(store.mixAlignmentOffsetMs - (-echo.estimatedDelayMs)) > 5
            {
                MacEditorNoticeRow(
                    icon: "checkmark.circle.fill",
                    color: SingeeColor.brand,
                    text: L10n.fmt(
                        "mac.tracks.echo_delay_notice",
                        String(format: "%+.0f", echo.estimatedDelayMs),
                        String(format: "%.1f", echo.erleDb)
                    ),
                    buttonTitle: L10n.tr("mac.tracks.apply_alignment")
                ) {
                    if abs(-echo.estimatedDelayMs) > 1_000 {
                        wideAlignmentRange = true
                    }
                    store.applyEstimatedEchoDelayAsAlignment()
                }
            }
        }
    }

    private var echoProgressBar: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
            HStack(spacing: SingeeSpacing.s) {
                Text(
                    store.echoStatusText.isEmpty
                        ? L10n.tr("stage.ai.extracting_clean_vocal")
                        : store.echoStatusText
                )
                .singeeTextStyle(.stageValue)
                .foregroundStyle(.secondary)

                Spacer(minLength: SingeeSpacing.s)

                Button(L10n.tr("action.cancel")) {
                    store.cancelEchoCancellation()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            ProgressView(value: store.echoProgress, total: 1.0)
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.s)
    }

    private func vocalDetailsContent(isEcho: Bool) -> some View {
        let alignmentRange: ClosedRange<Double> = wideAlignmentRange
            ? SingeeSessionStore.minAlignmentOffsetMs...SingeeSessionStore.maxAlignmentOffsetMs
            : -1_000.0...1_000.0
        let clampedAlignmentBinding = Binding<Double>(
            get: { min(max(store.mixAlignmentOffsetMs, alignmentRange.lowerBound), alignmentRange.upperBound) },
            set: { store.updateMixAlignmentOffsetMs($0) }
        )
        let isProcessingThis = store.isProcessing(projectID: project.instanceKey)
        let isExportingThis = store.exportingProjectID == project.instanceKey

        return VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            if project.hasCleanVocal {
                HStack(spacing: SingeeSpacing.s) {
                    Text(L10n.tr("editor.vocal.source"))
                        .singeeTextStyle(.stageLabel)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: SingeeSpacing.xs)
                    SlidingCapsuleSwitch(
                        options: [
                            (title: L10n.tr("track.dry_vocal"), value: false),
                            (title: L10n.tr("mac.tracks.source_clean"), value: true),
                        ],
                        selection: useCleanVocalBinding,
                        accent: SingeeColor.brand,
                        isEnabled: !(isEcho || isExportingThis),
                        accessibilityId: "picker-vocal-source"
                    )
                    .frame(width: 196)
                }

                Divider()
                    .overlay(SingeeColor.stageDivider)
            }

            if project.hasBgm {
                HStack(spacing: SingeeSpacing.xs) {
                    Text(L10n.tr("mac.tracks.alignment"))
                        .singeeTextStyle(.stageLabel)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: SingeeSpacing.xs)

                    Button("-100") { nudgeAlignment(by: -100) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Button("-10") { nudgeAlignment(by: -10) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .accessibilityIdentifier("btn-align-minus-10")
                    Button("-1") { nudgeAlignment(by: -1) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                    Text(SingeeSessionStore.formatSignedMs(store.mixAlignmentOffsetMs))
                        .singeeTextStyle(.stageValue)
                        .frame(minWidth: 60, alignment: .center)
                        .accessibilityIdentifier("label-alignment-ms")

                    Button("+1") { nudgeAlignment(by: 1) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Button("+10") { nudgeAlignment(by: 10) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .accessibilityIdentifier("btn-align-plus-10")
                    Button("+100") { nudgeAlignment(by: 100) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                    Button(L10n.tr("action.reset")) {
                        setAlignmentImmediate(project.alignmentOffsetMs)
                    }
                    .buttonStyle(.borderless)
                    .singeeTextStyle(.caption)
                    .padding(.leading, SingeeSpacing.xs)
                    .disabled(abs(store.mixAlignmentOffsetMs - project.alignmentOffsetMs) < 0.05)
                }

                HStack(spacing: SingeeSpacing.s) {
                    StudioFaderSlider(
                        value: clampedAlignmentBinding,
                        range: alignmentRange,
                        defaultMark: 0.0,
                        snapEpsilon: wideAlignmentRange ? 15.0 : 4.0,
                        tint: SingeeColor.brand,
                        isEnabled: true,
                        accessibilityId: "slider-alignment",
                        accessibilityTitle: L10n.tr("mac.tracks.alignment_offset"),
                        onEditingEnded: { finalValue in
                            store.updateMixAlignmentOffsetMs(finalValue, immediate: true)
                        }
                    )
                    .frame(minWidth: 120)

                    Toggle(L10n.tr("mac.tracks.wide_alignment_range"), isOn: $wideAlignmentRange)
                        .toggleStyle(.button)
                        .controlSize(.mini)
                }

                Divider()
                    .overlay(SingeeColor.stageDivider)
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                HStack(spacing: SingeeSpacing.s) {
                    Text(L10n.tr("mac.tracks.speaker_cleanup"))
                        .singeeTextStyle(.stageLabel)
                        .foregroundStyle(.secondary)

                    if store.activeAcousticProfile != nil {
                        SingeeStatusBadge(L10n.tr("mac.tracks.acoustic_profile_badge"), kind: .success)
                    }

                    Spacer(minLength: SingeeSpacing.xs)

                    Button(
                        project.hasCleanVocal
                            ? L10n.tr("mac.tracks.reextract_vocal")
                            : L10n.tr("mac.tracks.extract_vocal_only")
                    ) {
                        store.extractCleanVocalForSelectedProject()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isCancellingEcho || isExportingThis)
                    .accessibilityIdentifier("btn-extract-vocal")
                    .help(
                        store.isCancellingEcho
                            ? L10n.tr("mac.tracks.extract_busy_help")
                            : L10n.tr("mac.tracks.extract_help")
                    )

                    if project.hasCleanVocal {
                        Button(L10n.tr("mac.common.clear")) {
                            store.clearSelectedProjectCleanVocalCache()
                        }
                        .buttonStyle(.borderless)
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                        .disabled(isProcessingThis)
                    }
                }

                if let echo = store.selectedProjectEchoResult {
                    echoSummaryText(echo)
                }
            }
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.m)
    }

    @ViewBuilder
    private func echoSummaryText(_ echo: EchoCancellationResult) -> some View {
        if echo.detectedBleed {
            let erleText = String(format: "%.1f", echo.erleDb)
            let delayText = String(format: "%+.1f", echo.estimatedDelayMs)
            let summaryText: String = if store.selectedProjectEchoUsedAI && store.selectedProjectEchoUsedDFNet3 {
                L10n.fmt("mac.tracks.echo_result_triple_ai", erleText, delayText)
            } else if store.selectedProjectEchoUsedDFNet3 {
                L10n.fmt("mac.tracks.echo_result_dfnet3", erleText, delayText)
            } else if store.selectedProjectEchoUsedAI {
                L10n.fmt("mac.tracks.echo_result_ai", erleText, delayText)
            } else {
                L10n.fmt("mac.tracks.echo_result_dsp", erleText, delayText)
            }
            Text(summaryText)
                .singeeTextStyle(.stageValue)
                .foregroundStyle(.secondary)
        } else if store.selectedProjectEchoUsedDFNet3 {
            Text(L10n.tr("mac.tracks.echo_no_bleed_dfnet3"))
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text(L10n.tr("mac.tracks.echo_no_bleed"))
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func nudgeAlignment(by deltaMs: Double) {
        setAlignmentImmediate(store.mixAlignmentOffsetMs + deltaMs)
    }

    private func setAlignmentImmediate(_ offsetMs: Double) {
        let clamped = min(
            max(offsetMs.rounded(), SingeeSessionStore.minAlignmentOffsetMs),
            SingeeSessionStore.maxAlignmentOffsetMs
        )
        if abs(clamped) > 1_000 {
            wideAlignmentRange = true
        }
        store.updateMixAlignmentOffsetMs(clamped, immediate: true)
    }
}
#endif
