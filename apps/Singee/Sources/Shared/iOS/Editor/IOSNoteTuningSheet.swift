// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Touch-friendly iOS 27 note tuning sheet with mini piano-roll pitch offset visualization,
/// scrollable note capsules (icon + shape + color state cues), semitone nudges, mode cycling,
/// audition, undo/redo, and reset.
struct IOSNoteTuningSheet: View {
    let store: IOSSessionStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(SingeeAppearanceMode.storageKey)
    private var appearanceRaw: String = SingeeAppearanceMode.system.rawValue

    @State private var selectedNoteID: UInt32?

    private var currentAppearance: SingeeAppearanceMode {
        SingeeAppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    private var notes: [SingeeCore.DetectedVocalNote] {
        store.selectedProjectPolishResult?.notes ?? []
    }

    private var selectedNote: SingeeCore.DetectedVocalNote? {
        guard let id = selectedNoteID else { return notes.first }
        return notes.first { $0.noteId == id } ?? notes.first
    }

    var body: some View {
        SingeeSheetScaffold(
            title: L10n.tr("stage.notes.title"),
            content: {
                VStack(spacing: 0) {
                    if let issue = store.feedback.issues.first(where: { $0.id == "general_error" || $0.id == "model_pack_missing" }) {
                        SingeeInlineIssue(
                            issue,
                            onAction: { store.handleRecoveryAction($0) },
                            onDismiss: { store.feedback.resolve(issueID: issue.id) }
                        )
                        .padding(.horizontal, SingeeSpacing.m)
                        .padding(.top, SingeeSpacing.s)
                    }
                    summaryHeader
                    Divider()
                    noteCapsulesArea
                    Divider()
                    bottomControlBar
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        HStack(spacing: SingeeSpacing.s) {
                            Button {
                                store.undoNoteEdit()
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                            }
                            .disabled(!store.canUndoNoteEdit)
                            .accessibilityLabel(L10n.tr("action.undo"))

                            Button {
                                store.redoNoteEdit()
                            } label: {
                                Image(systemName: "arrow.uturn.forward")
                            }
                            .disabled(!store.canRedoNoteEdit)
                            .accessibilityLabel(L10n.tr("action.redo"))
                        }
                    }
                }
            },
            primary: SingeeSheetAction(L10n.tr("action.done")) {
                store.showNoteTuningSheet = false
                dismiss()
            }
        )
        .singeeToastHost(store.feedback)
        .preferredColorScheme(currentAppearance.preferredColorScheme)
        .onAppear {
            if selectedNoteID == nil {
                selectedNoteID = notes.first?.noteId
            }
        }
        .onDisappear {
            NotePreviewTonePlayer.shared.stop()
        }
        .onChange(of: notes.first?.noteId) { _, firstID in
            if selectedNoteID == nil {
                selectedNoteID = firstID
            }
        }
    }

    private var summaryHeader: some View {
        HStack(spacing: SingeeSpacing.s) {
            if let res = store.selectedProjectPolishResult {
                let keyText = IOSSessionStore.formatKeyLabel(
                    root: res.detectedKeyRootPitchClass,
                    scale: res.detectedScale
                )
                let beforeCents = String(format: "%.0f", res.medianAbsCentsBefore)
                let afterCents = String(format: "%.0f", res.medianAbsCentsAfter)
                Text(L10n.fmt("stage.notes.summary_stats", keyText, beforeCents, afterCents, notes.count))
                    .singeeTextStyle(.captionEmphasized)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Text(L10n.tr("ios.notes.summary_hint"))
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: SingeeSpacing.xs)
            if store.isPolishingSelectedProject {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, SingeeSpacing.l)
        .padding(.vertical, SingeeSpacing.s)
    }

    @ViewBuilder
    private var noteCapsulesArea: some View {
        if notes.isEmpty && store.isPolishingSelectedProject {
            VStack(spacing: SingeeSpacing.m) {
                ProgressView()
                Text(L10n.tr("stage.notes.analyzing"))
                    .singeeTextStyle(.body)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SingeeColor.stageCanvas)
        } else if notes.isEmpty {
            SingeeEmptyState(
                L10n.tr("ios.notes.empty_title"),
                systemImage: "waveform.path",
                description: L10n.tr("ios.notes.empty_description")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SingeeColor.stageCanvas)
        } else {
            let targetValues = notes.map { Double(liveEffectiveTargetMidi(for: $0)) }
            let referenceValues = notes.compactMap { validReferenceMidi(for: $0).map(Double.init) }
            let allPitchValues = targetValues + referenceValues
            let minMidi = allPitchValues.min() ?? 60.0
            let maxMidi = allPitchValues.max() ?? 72.0
            let midMidi = 0.5 * (minMidi + maxMidi)
            let effectiveSpan = max(maxMidi - minMidi, 4.0)

            GeometryReader { geo in
                let maxTravel = max(0, min(geo.size.height - 164, 130))

                ZStack {
                    VStack(spacing: 0) {
                        ForEach(0..<5, id: \.self) { index in
                            if index > 0 {
                                Rectangle()
                                    .fill(SingeeColor.stageDivider)
                                    .frame(height: 1)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.vertical, SingeeSpacing.xl)

                    ScrollView(.horizontal, showsIndicators: true) {
                        LazyHStack(spacing: SingeeSpacing.m) {
                            ForEach(notes, id: \.noteId) { note in
                                let targetMidi = Double(liveEffectiveTargetMidi(for: note))
                                let yOffset = CGFloat((midMidi - targetMidi) / effectiveSpan) * maxTravel
                                let cardWidth = noteCardWidth(for: note)
                                let refYOffset: CGFloat? = validReferenceMidi(for: note).map { refMidi in
                                    CGFloat((midMidi - Double(refMidi)) / effectiveSpan) * maxTravel
                                }

                                ZStack {
                                    if let refYOffset {
                                        Capsule()
                                            .fill(SingeeColor.bgm.opacity(SingeeOpacity.medium))
                                            .frame(width: cardWidth, height: 2.5) // ds-allow: piano-roll reference pitch line thickness
                                            .offset(y: refYOffset)
                                            .allowsHitTesting(false)
                                    }

                                    noteCapsuleCard(note)
                                        .offset(y: yOffset)

                                    if let refYOffset {
                                        HStack(spacing: 0) {
                                            Capsule()
                                                .fill(SingeeColor.bgm)
                                                .frame(width: 7, height: 3) // ds-allow: piano-roll reference marker cap
                                            Spacer(minLength: 0)
                                            Capsule()
                                                .fill(SingeeColor.bgm)
                                                .frame(width: 7, height: 3) // ds-allow: piano-roll reference marker cap
                                        }
                                        .frame(width: cardWidth + SingeeSpacing.xs)
                                        .offset(y: refYOffset)
                                        .allowsHitTesting(false)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, SingeeSpacing.l)
                        .frame(minHeight: geo.size.height)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .background(SingeeColor.stageCanvas)
        }
    }

    private func noteCapsuleCard(_ note: SingeeCore.DetectedVocalNote) -> some View {
        let isSelected = selectedNote?.noteId == note.noteId
        let effectiveMode = liveMode(for: note)
        let effectiveTargetMidi = liveEffectiveTargetMidi(for: note)
        let style = capsuleStyle(for: note, mode: effectiveMode)
        let targetName = IOSSessionStore.formatMidiNoteName(effectiveTargetMidi)
        let diffCents = Int(((Double(effectiveTargetMidi) - Double(note.medianMidi)) * 100.0).rounded())
        let centText = "\(diffCents >= 0 ? "+" : "")\(diffCents)¢"
        let cardWidth = noteCardWidth(for: note)
        let refNoteName = referenceNoteName(for: note)
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.large, style: .continuous)

        return Button {
            selectedNoteID = note.noteId
        } label: {
            VStack(spacing: SingeeSpacing.xs) {
                HStack(spacing: SingeeSpacing.xxs) {
                    Image(systemName: style.systemImage)
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(modeShortLabel(effectiveMode))
                        .singeeTextStyle(.stageLabel)
                        .lineLimit(1)
                }
                .foregroundStyle(style.textColor)
                .padding(.horizontal, SingeeSpacing.s)
                .padding(.vertical, SingeeSpacing.xxs)
                .background(style.accent.opacity(SingeeOpacity.subtle), in: Capsule())

                Text(targetName)
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(.primary)

                if let refNoteName {
                    HStack(spacing: SingeeSpacing.xxs) {
                        Image(systemName: "music.note")
                            .font(.caption2)
                            .accessibilityHidden(true)
                        Text(L10n.fmt("ios.notes.reference_note", refNoteName))
                            .singeeTextStyle(.stageValue)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(SingeeColor.bgmText)
                    .padding(.horizontal, SingeeSpacing.xs)
                    .padding(.vertical, SingeeSpacing.xxs)
                    .background(SingeeColor.bgm.opacity(SingeeOpacity.subtle), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(SingeeColor.bgm.opacity(SingeeOpacity.medium), lineWidth: 1)
                    )
                }

                Text(centText)
                    .singeeTextStyle(.stageValue)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Text(IOSSessionStore.formatDuration(ms: UInt64(max(0, note.startMs))))
                    .singeeTextStyle(.stageLabel)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .padding(.vertical, SingeeSpacing.xs)
            .frame(minWidth: cardWidth, maxWidth: cardWidth, minHeight: 124)
            .background(SingeeColor.stageSurface, in: shape)
            .background(style.accent.opacity(isSelected ? SingeeOpacity.muted : SingeeOpacity.subtle), in: shape)
            .overlay(
                shape.stroke(
                    isSelected ? SingeeColor.brand : style.accent,
                    style: StrokeStyle(
                        lineWidth: isSelected ? 2.5 : 1.25,
                        dash: style.dashPattern
                    )
                )
            )
            .scaleEffect(isSelected && !reduceMotion ? 1.04 : 1.0)
            .animation(reduceMotion ? .none : .snappy(duration: 0.16), value: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel("\(targetName), \(modeLongLabel(effectiveMode))")
        .accessibilityValue("\(targetName), \(centText)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                adjustNotePitch(note: note, delta: 1)
            case .decrement:
                adjustNotePitch(note: note, delta: -1)
            @unknown default:
                break
            }
        }
    }

    private func adjustNotePitch(note: SingeeCore.DetectedVocalNote, delta: Int32) {
        selectedNoteID = note.noteId
        let currentOffset = liveSemitoneOffset(for: note)
        let currentMode = liveMode(for: note)
        let nextOffset = max(-24, min(24, currentOffset + delta))
        guard nextOffset != currentOffset else { return }
        let nextMode: SingeeCore.NoteEditMode = currentMode == .bypass ? .auto : currentMode
        let newTargetMidi = max(24, min(108, note.autoTargetMidi + nextOffset))
        if !store.isRecording {
            NotePreviewTonePlayer.shared.play(midi: newTargetMidi)
        }
        store.updateNoteEdit(noteId: note.noteId, semitoneOffset: nextOffset, mode: nextMode)
    }

    private var bottomControlBar: some View {
        VStack(spacing: SingeeSpacing.s) {
            if let note = selectedNote {
                let currentMode = liveMode(for: note)
                let effectiveTargetMidi = liveEffectiveTargetMidi(for: note)
                let diffCents = Int(((Double(effectiveTargetMidi) - Double(note.medianMidi)) * 100.0).rounded())
                let modeStyle = capsuleStyle(for: note, mode: currentMode)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: SingeeSpacing.s) {
                        Text(L10n.tr("ios.notes.target_pitch"))
                            .singeeTextStyle(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)

                        Text(IOSSessionStore.formatMidiNoteName(effectiveTargetMidi))
                            .singeeTextStyle(.bodyEmphasized)
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: true, vertical: false)

                        if let refNoteName = referenceNoteName(for: note) {
                            SingeeStatusBadge(
                                L10n.fmt("ios.notes.reference_note", refNoteName),
                                kind: .bgm,
                                systemImage: "music.note"
                            )
                        }

                        Spacer(minLength: SingeeSpacing.xs)

                        Text("\(diffCents >= 0 ? "+" : "")\(diffCents)¢")
                            .singeeTextStyle(.stageValue)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                        HStack(spacing: SingeeSpacing.s) {
                            Text(L10n.tr("ios.notes.target_pitch"))
                                .singeeTextStyle(.caption)
                                .foregroundStyle(.secondary)

                            Text(IOSSessionStore.formatMidiNoteName(effectiveTargetMidi))
                                .singeeTextStyle(.bodyEmphasized)
                                .monospacedDigit()
                                .foregroundStyle(.primary)

                            Spacer(minLength: SingeeSpacing.xs)

                            Text("\(diffCents >= 0 ? "+" : "")\(diffCents)¢")
                                .singeeTextStyle(.stageValue)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        if let refNoteName = referenceNoteName(for: note) {
                            SingeeStatusBadge(
                                L10n.fmt("ios.notes.reference_note", refNoteName),
                                kind: .bgm,
                                systemImage: "music.note"
                            )
                        }
                    }
                }

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: SingeeSpacing.s) {
                        Button {
                            store.cycleNoteMode(noteId: note.noteId)
                        } label: {
                            Label(modeLongLabel(currentMode), systemImage: modeStyle.systemImage)
                                .singeeTextStyle(.captionEmphasized)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.singeePrimary)

                        HStack(spacing: SingeeSpacing.s) {
                            Button {
                                adjustNotePitch(note: note, delta: -1)
                            } label: {
                                Label(L10n.tr("ios.notes.semitone_down"), systemImage: "minus")
                                    .singeeTextStyle(.captionEmphasized)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)

                            Button {
                                adjustNotePitch(note: note, delta: 1)
                            } label: {
                                Label(L10n.tr("ios.notes.semitone_up"), systemImage: "plus")
                                    .singeeTextStyle(.captionEmphasized)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                } else {
                    HStack(spacing: SingeeSpacing.s) {
                        Button {
                            adjustNotePitch(note: note, delta: -1)
                        } label: {
                            Label(L10n.tr("ios.notes.semitone_down"), systemImage: "minus")
                                .singeeTextStyle(.captionEmphasized)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            store.cycleNoteMode(noteId: note.noteId)
                        } label: {
                            Label(modeLongLabel(currentMode), systemImage: modeStyle.systemImage)
                                .singeeTextStyle(.captionEmphasized)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.singeePrimary)

                        Button {
                            adjustNotePitch(note: note, delta: 1)
                        } label: {
                            Label(L10n.tr("ios.notes.semitone_up"), systemImage: "plus")
                                .singeeTextStyle(.captionEmphasized)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: SingeeSpacing.s) {
                        Button {
                            NotePreviewTonePlayer.shared.stop()
                            if store.isPlaying {
                                store.togglePlayback()
                            } else {
                                store.seekAndAudition(at: max(0, (note.startMs - 150) / 1_000.0))
                            }
                        } label: {
                            Label(
                                store.isPlaying ? L10n.tr("action.pause") : L10n.tr("ios.notes.audition_from_here"),
                                systemImage: store.isPlaying ? "pause.fill" : "play.fill"
                            )
                            .singeeTextStyle(.footnote)
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)

                        Button(role: .destructive) {
                            store.resetAllNoteEdits()
                        } label: {
                            Text(L10n.tr("action.reset_all"))
                                .singeeTextStyle(.footnote)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.polishConfig.noteEdits.isEmpty)
                    }
                } else {
                    HStack(spacing: SingeeSpacing.s) {
                        Button {
                            NotePreviewTonePlayer.shared.stop()
                            if store.isPlaying {
                                store.togglePlayback()
                            } else {
                                store.seekAndAudition(at: max(0, (note.startMs - 150) / 1_000.0))
                            }
                        } label: {
                            Label(
                                store.isPlaying ? L10n.tr("action.pause") : L10n.tr("ios.notes.audition_from_here"),
                                systemImage: store.isPlaying ? "pause.fill" : "play.fill"
                            )
                            .singeeTextStyle(.footnote)
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)

                        Button(role: .destructive) {
                            store.resetAllNoteEdits()
                        } label: {
                            Text(L10n.tr("action.reset_all"))
                                .singeeTextStyle(.footnote)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.polishConfig.noteEdits.isEmpty)
                    }
                }
            } else {
                Text(L10n.tr("ios.notes.none_editable"))
                    .singeeTextStyle(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .singeeStageSurface(.card)
        .padding(.horizontal, SingeeSpacing.m)
        .padding(.vertical, SingeeSpacing.s)
    }

    private struct NoteCapsuleStyle {
        let accent: Color
        let textColor: Color
        let systemImage: String
        let dashPattern: [CGFloat]
    }

    private func capsuleStyle(
        for note: SingeeCore.DetectedVocalNote,
        mode: SingeeCore.NoteEditMode
    ) -> NoteCapsuleStyle {
        switch mode {
        case .auto:
            if note.chromaticPreserved {
                return NoteCapsuleStyle(
                    accent: SingeeColor.bgm,
                    textColor: SingeeColor.bgmText,
                    systemImage: "tuningfork",
                    dashPattern: []
                )
            }
            return NoteCapsuleStyle(
                accent: SingeeColor.vocal,
                textColor: SingeeColor.vocalText,
                systemImage: "wand.and.stars",
                dashPattern: []
            )
        case .flatten:
            return NoteCapsuleStyle(
                accent: SingeeColor.brand,
                textColor: SingeeColor.brand,
                systemImage: "equal",
                dashPattern: [6, 3]
            )
        case .bypass:
            return NoteCapsuleStyle(
                accent: .secondary,
                textColor: .secondary,
                systemImage: "nosign",
                dashPattern: [3, 3]
            )
        }
    }

    private func liveSemitoneOffset(for note: SingeeCore.DetectedVocalNote) -> Int32 {
        if let edit = store.polishConfig.noteEdits.last(where: { $0.noteId == note.noteId }) {
            return max(-24, min(24, edit.semitoneOffset))
        }
        return 0
    }

    private func liveEffectiveTargetMidi(for note: SingeeCore.DetectedVocalNote) -> Int32 {
        max(24, min(108, note.autoTargetMidi + liveSemitoneOffset(for: note)))
    }

    private func liveMode(for note: SingeeCore.DetectedVocalNote) -> SingeeCore.NoteEditMode {
        if let edit = store.polishConfig.noteEdits.last(where: { $0.noteId == note.noteId }) {
            return edit.mode
        }
        return .auto
    }

    private func validReferenceMidi(for note: SingeeCore.DetectedVocalNote) -> Float? {
        guard let ref = note.referenceMidi, ref.isFinite else { return nil }
        return ref
    }

    private func referenceNoteName(for note: SingeeCore.DetectedVocalNote) -> String? {
        guard let ref = validReferenceMidi(for: note) else { return nil }
        let roundedMidi = Int32(min(max(ref.rounded(), 0), 127))
        return IOSSessionStore.formatMidiNoteName(roundedMidi)
    }

    private func noteCardWidth(for note: SingeeCore.DetectedVocalNote) -> CGFloat {
        let durationMs = max(0, note.endMs - note.startMs)
        return min(max(CGFloat(durationMs / 12.0), 82), 146)
    }

    private func modeShortLabel(_ mode: SingeeCore.NoteEditMode) -> String {
        switch mode {
        case .auto: L10n.tr("stage.notes.mode_auto")
        case .flatten: L10n.tr("stage.notes.mode_flatten")
        case .bypass: L10n.tr("ios.notes.mode.bypass_short")
        }
    }

    private func modeLongLabel(_ mode: SingeeCore.NoteEditMode) -> String {
        switch mode {
        case .auto: L10n.tr("ios.notes.mode.auto_long")
        case .flatten: L10n.tr("ios.notes.mode.flatten_long")
        case .bypass: L10n.tr("ios.notes.mode.bypass_long")
        }
    }
}
#endif
