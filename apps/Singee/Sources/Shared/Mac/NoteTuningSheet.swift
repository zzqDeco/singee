// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation
import SingeeApple
import SingeeCore
import SwiftUI

/// Visual pitch-capsule piano-roll editor for fine-tuning individual vocal notes or marking
/// improvised phrases as `保留原音` (bypassing pitch correction while keeping studio EQ/reverb).
struct NoteTuningSheet: View {
    let store: SingeeSessionStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedNoteIDs: Set<UInt32> = []
    @State private var isMarqueeMode = false
    @State private var marqueeRangeMs: ClosedRange<Double>? = nil
    @State private var draggingNoteID: UInt32? = nil
    @State private var dragSemitoneDelta: Int32 = 0
    @State private var lastPreviewedMidi: Int32? = nil
    @State private var pixelsPerSecond: CGFloat = 110
    @State private var skeletonShimmer = false

    private let rowHeight: CGFloat = 19
    private let rulerHeight: CGFloat = 26
    private let keyboardWidth: CGFloat = 78

    private var notes: [SingeeCore.DetectedVocalNote] {
        store.selectedProjectPolishResult?.notes ?? []
    }

    private var contour: [SingeeCore.PitchContourPoint] {
        store.selectedProjectPolishResult?.contour ?? []
    }

    private var keyRoot: UInt8 {
        store.polishConfig.keyRoot
            ?? store.selectedProjectPolishResult?.detectedKeyRootPitchClass
            ?? 0
    }

    private var keyScale: SingeeCore.MusicalScale {
        if store.polishConfig.keyManual {
            return store.polishConfig.scale
        }
        return store.selectedProjectPolishResult?.detectedScale ?? store.polishConfig.scale
    }

    private var hasReferenceMelody: Bool {
        notes.contains { note in
            guard let refMidi = note.referenceMidi else { return false }
            return refMidi.isFinite && refMidi > 0 && refMidi < 128
        } || contour.contains { point in
            guard let refMidi = point.referenceMidi else { return false }
            return refMidi.isFinite && refMidi > 0 && refMidi < 128
        }
    }

    private var midiRange: ClosedRange<Int32> {
        var lo: Int32 = 55
        var hi: Int32 = 72
        for note in notes {
            var mMin = min(Int32(floor(note.medianMidi)), note.effectiveTargetMidi)
            var mMax = max(Int32(ceil(note.medianMidi)), note.effectiveTargetMidi)
            if let refMidi = note.referenceMidi, refMidi.isFinite, refMidi > 0, refMidi < 128 {
                mMin = min(mMin, Int32(floor(refMidi)))
                mMax = max(mMax, Int32(ceil(refMidi)))
            }
            lo = min(lo, mMin)
            hi = max(hi, mMax)
        }
        return max(36, lo - 3)...min(92, hi + 3)
    }

    private var totalDurationSec: Double {
        let fromStore = store.playbackDuration
        let fromNotes = (notes.map(\.endMs).max() ?? 0) / 1_000.0 + 0.5
        return max(max(fromStore, fromNotes), 4.0)
    }

    var body: some View {
        SingeeSheetScaffold(
            title: "",
            content: {
                VStack(spacing: 0) {
                    headerBar
                    Divider()
                    toolbarBar
                    Divider()
                    editorBody
                    Divider()
                    footerBar
                }
                .frame(minWidth: 840, idealWidth: 980, minHeight: 520, idealHeight: 600)
                .background(SingeeColor.stageCanvas)
            }
        )
        .onExitCommand {
            store.showNoteTuningSheet = false
            dismiss()
        }
        .onChange(of: notes.map(\.noteId)) { _, validIDs in
            selectedNoteIDs.formIntersection(Set(validIDs))
        }
        .singeeToastHost(store.feedback)
        .onDisappear {
            draggingNoteID = nil
            dragSemitoneDelta = 0
            lastPreviewedMidi = nil
            NotePreviewTonePlayer.shared.stop()
        }
    }

    // MARK: - Header & Toolbar

    private var headerBar: some View {
        HStack(spacing: SingeeSpacing.m) {
            ZStack {
                RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
                    .fill(SingeeColor.vocal.opacity(SingeeOpacity.muted))
                    .frame(width: 30, height: 30)
                Image(systemName: "pianokeys")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(SingeeColor.vocal)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                Text(L10n.tr("stage.notes.title"))
                    .singeeTextStyle(.sectionTitle)
                Text(L10n.tr("mac.notes.subtitle"))
                    .singeeTextStyle(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let res = store.selectedProjectPolishResult {
                let keyText = SingeeSessionStore.formatKeyLabel(
                    root: res.detectedKeyRootPitchClass,
                    scale: res.detectedScale
                )
                Text(
                    L10n.fmt(
                        "stage.notes.summary_stats",
                        keyText,
                        String(format: "%.0f", res.medianAbsCentsBefore),
                        String(format: "%.0f", res.medianAbsCentsAfter),
                        String(notes.count)
                    )
                )
                .singeeTextStyle(.captionEmphasized)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, SingeeSpacing.m)
                .padding(.vertical, SingeeSpacing.xs)
                .background(SingeeColor.stageInset, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(SingeeColor.stageBorder, lineWidth: 1)
                )
            }

            if store.isPolishingSelectedProject {
                HStack(spacing: SingeeSpacing.xs) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.tr("mac.notes.rendering"))
                        .singeeTextStyle(.caption)
                        .foregroundStyle(SingeeColor.vocalText)
                }
                .padding(.horizontal, SingeeSpacing.s)
                .padding(.vertical, SingeeSpacing.xs)
                .background(SingeeColor.vocal.opacity(SingeeOpacity.subtle), in: Capsule())
            }
        }
        .padding(.horizontal, SingeeSpacing.l)
        .padding(.vertical, SingeeSpacing.m)
        .background(SingeeColor.stageSurface)
    }

    private var toolbarBar: some View {
        HStack(spacing: SingeeSpacing.s) {
            Button {
                store.togglePlayback()
            } label: {
                Label(
                    store.isPlaying ? L10n.tr("action.pause") : L10n.tr("mac.notes.action.audition"),
                    systemImage: store.isPlaying ? "pause.fill" : "play.fill"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityIdentifier("btn-note-sheet-play")

            Divider()
                .frame(height: 16)

            Toggle(isOn: $isMarqueeMode) {
                Label(L10n.tr("mac.notes.action.marquee"), systemImage: "selection.pin.in.out")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help(L10n.tr("mac.notes.action.marquee_help"))
            .accessibilityIdentifier("toggle-note-marquee")

            Button(L10n.tr("mac.notes.action.set_bypass")) {
                store.setNotesMode(noteIds: selectedNoteIDs, mode: .bypass)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(selectedNoteIDs.isEmpty)
            .help(L10n.tr("mac.notes.action.set_bypass_help"))
            .accessibilityIdentifier("btn-notes-bypass")

            Button(L10n.tr("mac.notes.action.set_auto")) {
                store.setNotesMode(noteIds: selectedNoteIDs, mode: .auto)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(selectedNoteIDs.isEmpty)
            .accessibilityIdentifier("btn-notes-auto")

            if !selectedNoteIDs.isEmpty {
                Text(L10n.fmt("mac.notes.selected_count", String(selectedNoteIDs.count)))
                    .singeeTextStyle(.caption)
                    .monospacedDigit()
                    .foregroundStyle(SingeeColor.vocalText)
                Button(L10n.tr("mac.notes.action.clear_selection")) {
                    selectedNoteIDs.removeAll()
                }
                .buttonStyle(.borderless)
                .singeeTextStyle(.caption)
            }

            Spacer()

            HStack(spacing: SingeeSpacing.xs) {
                Image(systemName: "minus.magnifyingglass")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: $pixelsPerSecond, in: 50...240)
                    .controlSize(.mini)
                    .frame(width: 84)
                Image(systemName: "plus.magnifyingglass")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

            Divider()
                .frame(height: 16)

            Button {
                store.undoNoteEdit()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!store.canUndoNoteEdit)
            .keyboardShortcut("z", modifiers: .command)
            .help(L10n.tr("action.undo"))
            .accessibilityIdentifier("btn-notes-undo")

            Button {
                store.redoNoteEdit()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!store.canRedoNoteEdit)
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .help(L10n.tr("action.redo"))
            .accessibilityIdentifier("btn-notes-redo")

            Button(L10n.tr("action.reset_all")) {
                store.resetAllNoteEdits()
                selectedNoteIDs.removeAll()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.polishConfig.noteEdits.isEmpty)
            .accessibilityIdentifier("btn-notes-reset")
        }
        .padding(.horizontal, SingeeSpacing.l)
        .padding(.vertical, SingeeSpacing.s)
        .background(SingeeColor.stageCanvas)
    }

    // MARK: - Body & Piano Roll Skeleton

    @ViewBuilder
    private var editorBody: some View {
        if notes.isEmpty && store.isPolishingSelectedProject {
            pianoRollSkeletonLoading
        } else if notes.isEmpty {
            SingeeEmptyState(
                L10n.tr("mac.notes.empty.title"),
                systemImage: "waveform.path",
                description: L10n.tr("mac.notes.empty.subtitle")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SingeeColor.stageCanvas)
        } else {
            let range = midiRange
            let rowCount = Int(range.upperBound - range.lowerBound + 1)
            let gridHeight = CGFloat(rowCount) * rowHeight

            GeometryReader { geo in
                let viewportWidth = max(760, geo.size.width - keyboardWidth - 1)
                let canvasWidth = max(CGFloat(totalDurationSec) * pixelsPerSecond, viewportWidth)

                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        pitchAxisColumn(range: range)
                            .frame(width: keyboardWidth, height: rulerHeight + gridHeight)

                        Divider()

                        ScrollView(.horizontal) {
                            VStack(alignment: .leading, spacing: 0) {
                                timeRuler(width: canvasWidth)
                                    .frame(width: canvasWidth, height: rulerHeight)

                                pitchCanvas(range: range, width: canvasWidth, height: gridHeight)
                                    .frame(width: canvasWidth, height: gridHeight)
                            }
                        }
                    }
                }
            }
            .background(SingeeColor.stageCanvas)
        }
    }

    private var pianoRollSkeletonLoading: some View {
        let placeholderRows = 16
        let skeletonNotes: [(row: Int, x: CGFloat, w: CGFloat)] = [
            (7, 36, 92), (5, 140, 74), (6, 224, 118), (4, 356, 86),
            (6, 456, 134), (8, 604, 96), (5, 712, 82),
        ]

        return ZStack {
            HStack(spacing: 0) {
                // Left piano-key skeleton column
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(SingeeColor.stageSurface)
                        .frame(height: rulerHeight)

                    ForEach(0..<placeholderRows, id: \.self) { idx in
                        let isBlack = Self.isBlackKey(Int32(72 - idx))
                        Rectangle()
                            .fill(
                                isBlack
                                    ? Color.black.opacity(colorScheme == .dark ? 0.45 : 0.14) // ds-allow: piano-roll keyboard black key shading
                                    : Color.white.opacity(colorScheme == .dark ? 0.05 : 0.70) // ds-allow: piano-roll keyboard white key shading
                            )
                            .frame(height: rowHeight)
                            .overlay(alignment: .bottom) {
                                Rectangle()
                                    .fill(SingeeColor.stageBorder.opacity(SingeeOpacity.strong))
                                    .frame(height: 0.5)
                            }
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: keyboardWidth)

                Divider()

                // Right shimmer piano-roll grid
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(SingeeColor.stageSurface)
                        .frame(height: rulerHeight)

                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            ForEach(0..<placeholderRows, id: \.self) { idx in
                                let isBlack = Self.isBlackKey(Int32(72 - idx))
                                Rectangle()
                                    .fill(
                                        isBlack
                                            ? Color.primary.opacity(colorScheme == .dark ? SingeeOpacity.subtle : 0.04)
                                            : Color.clear
                                    )
                                    .frame(height: rowHeight)
                                    .overlay(alignment: .bottom) {
                                        Rectangle()
                                            .fill(SingeeColor.stageBorder.opacity(SingeeOpacity.strong))
                                            .frame(height: 0.5)
                                    }
                            }
                            Spacer(minLength: 0)
                        }

                        ForEach(Array(skeletonNotes.enumerated()), id: \.offset) { idx, item in
                            RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                                .fill(
                                    (idx % 3 == 0 ? SingeeColor.vocal : SingeeColor.bgm)
                                        .opacity(skeletonShimmer && !reduceMotion ? SingeeOpacity.medium : SingeeOpacity.subtle)
                                )
                                .frame(width: item.w, height: rowHeight - 4)
                                .offset(x: item.x, y: CGFloat(item.row) * rowHeight + 2)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(SingeeColor.stageCanvas)

            HStack(spacing: SingeeSpacing.m) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                    Text(L10n.tr("stage.notes.analyzing"))
                        .singeeTextStyle(.bodyEmphasized)
                    Text(L10n.tr("mac.notes.loading.subtitle"))
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .singeeStageSurface(.card, padding: SingeeSpacing.m)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                skeletonShimmer = true
            }
        }
        .onChange(of: reduceMotion) { _, newValue in
            if newValue {
                skeletonShimmer = false
            } else {
                withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                    skeletonShimmer = true
                }
            }
        }
        .onDisappear {
            skeletonShimmer = false
        }
    }

    // MARK: - Piano Key Axis & Time Ruler

    private func pitchAxisColumn(range: ClosedRange<Int32>) -> some View {
        VStack(spacing: 0) {
            Text(L10n.tr("mac.notes.axis.header"))
                .singeeTextStyle(.stageLabel)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: rulerHeight)
                .background(SingeeColor.stageSurface)

            ForEach(Array(range.reversed()), id: \.self) { midi in
                let scaleDegree = SingeeSessionStore.scaleDegreeNumber(
                    midi: midi,
                    root: keyRoot,
                    scale: keyScale
                )
                let isInScale = scaleDegree != nil
                let isBlack = Self.isBlackKey(midi)
                let keyFill: Color = if isBlack {
                    Color.black.opacity(colorScheme == .dark ? 0.46 : 0.14) // ds-allow: piano-roll keyboard black key shading
                } else if isInScale {
                    colorScheme == .dark
                        ? SingeeColor.vocal.opacity(SingeeOpacity.subtle)
                        : Color.white.opacity(0.88) // ds-allow: piano-roll keyboard white key highlight
                } else {
                    Color.white.opacity(colorScheme == .dark ? 0.04 : 0.65) // ds-allow: piano-roll keyboard white key shading
                }

                HStack(spacing: SingeeSpacing.xs) {
                    Capsule()
                        .fill(isInScale ? SingeeColor.vocal : Color.clear)
                        .frame(width: 2.5, height: rowHeight - 6)

                    Text(scaleDegree ?? "·")
                        .singeeTextStyle(.stageLabel)
                        .monospacedDigit()
                        .foregroundStyle(isInScale ? SingeeColor.vocalText : Color.secondary.opacity(SingeeOpacity.disabled))
                        .frame(width: 14, alignment: .center)

                    Text(SingeeSessionStore.formatMidiNoteName(midi))
                        .singeeTextStyle(.stageLabel)
                        .monospacedDigit()
                        .foregroundStyle(isInScale ? .primary : .secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.leading, SingeeSpacing.xs)
                .padding(.trailing, SingeeSpacing.s)
                .frame(height: rowHeight)
                .background(keyFill)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(SingeeColor.stageBorder.opacity(0.75))
                        .frame(height: 0.5)
                }
            }
        }
    }

    private func timeRuler(width: CGFloat) -> some View {
        let stepSec = pixelsPerSecond >= 150 ? 1 : (pixelsPerSecond >= 80 ? 2 : 5)
        let maxSec = Int(ceil(totalDurationSec))
        let playheadX = CGFloat(store.playbackTime) * pixelsPerSecond

        return ZStack(alignment: .leading) {
            SingeeColor.stageSurface

            ForEach(Array(stride(from: 0, through: maxSec, by: stepSec)), id: \.self) { sec in
                let x = CGFloat(sec) * pixelsPerSecond
                HStack(spacing: SingeeSpacing.xxs) {
                    Rectangle()
                        .fill(Color.secondary.opacity(SingeeOpacity.disabled))
                        .frame(width: 1, height: 10)
                    Text(SingeeSessionStore.formatDuration(ms: UInt64(sec) * 1_000))
                        .singeeTextStyle(.stageLabel)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .offset(x: x)
            }

            Rectangle()
                .fill(SingeeColor.danger)
                .frame(width: 1.5, height: rulerHeight)
                .offset(x: playheadX)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(SingeeColor.stageBorder)
                .frame(height: 1)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let sec = max(0, Double(value.location.x / pixelsPerSecond))
                    store.seekPlayback(to: sec)
                }
                .onEnded { value in
                    let sec = max(0, Double(value.location.x / pixelsPerSecond))
                    store.seekAndAudition(at: sec)
                }
        )
    }

    // MARK: - Pitch Canvas & Note Capsules

    private func pitchCanvas(range: ClosedRange<Int32>, width: CGFloat, height: CGFloat) -> some View {
        let playheadX = CGFloat(store.playbackTime) * pixelsPerSecond
        let isDark = colorScheme == .dark
        let curveHaloColor = SingeeColor.stageCanvas.opacity(0.48)

        return ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                for midi in range {
                    let y = yPosition(forMidi: Double(midi), in: range) - rowHeight / 2
                    let rect = CGRect(x: 0, y: y, width: size.width, height: rowHeight)
                    let inScale = SingeeSessionStore.scaleDegreeNumber(
                        midi: midi,
                        root: keyRoot,
                        scale: keyScale
                    ) != nil
                    if Self.isBlackKey(midi) {
                        ctx.fill(
                            Path(rect),
                            with: .color(Color.primary.opacity(isDark ? 0.075 : 0.045))
                        )
                    } else if inScale {
                        ctx.fill(
                            Path(rect),
                            with: .color(SingeeColor.vocal.opacity(isDark ? 0.055 : 0.035))
                        )
                    }
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y + rowHeight))
                    line.addLine(to: CGPoint(x: size.width, y: y + rowHeight))
                    ctx.stroke(
                        line,
                        with: .color(Color.primary.opacity(inScale ? 0.10 : 0.045)),
                        lineWidth: 0.5
                    )
                }

                // Vertical 1-second gridlines
                let maxSec = Int(ceil(totalDurationSec))
                for sec in 0...maxSec {
                    let x = CGFloat(sec) * pixelsPerSecond
                    var vline = Path()
                    vline.move(to: CGPoint(x: x, y: 0))
                    vline.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(
                        vline,
                        with: .color(Color.primary.opacity(sec % 5 == 0 ? 0.13 : 0.05)),
                        lineWidth: 0.5
                    )
                }

                // Layer 1: Original-singer reference melody ghost bars & dotted trace (when available)
                if hasReferenceMelody {
                    let ghostHeight = rowHeight - 4
                    for note in notes {
                        guard let refMidi = note.referenceMidi,
                              refMidi.isFinite,
                              refMidi > 0,
                              refMidi < 128
                        else {
                            continue
                        }
                        let x = CGFloat(note.startMs / 1_000.0) * pixelsPerSecond
                        let w = max(12, CGFloat((note.endMs - note.startMs) / 1_000.0) * pixelsPerSecond)
                        let y = yPosition(forMidi: Double(refMidi), in: range) - ghostHeight / 2
                        let ghostPath = Path(
                            roundedRect: CGRect(x: x, y: y, width: w, height: ghostHeight),
                            cornerRadius: SingeeRadius.small,
                            style: .continuous
                        )
                        ctx.fill(
                            ghostPath,
                            with: .color(SingeeColor.bgm.opacity(0.28))
                        )
                        ctx.stroke(
                            ghostPath,
                            with: .color(SingeeColor.bgm.opacity(0.48)),
                            style: StrokeStyle(lineWidth: 0.9, dash: [3, 2])
                        )
                    }

                    let refSegments = contourSegments(in: range) { point in
                        guard let refMidi = point.referenceMidi,
                              refMidi.isFinite,
                              refMidi > 0,
                              refMidi < 128
                        else {
                            return nil
                        }
                        return Double(refMidi)
                    }
                    let refPath = Self.smoothContourPath(segments: refSegments)
                    ctx.stroke(
                        refPath,
                        with: .color(SingeeColor.bgm.opacity(0.62)),
                        style: StrokeStyle(
                            lineWidth: 1.4,
                            lineCap: .round,
                            lineJoin: .round,
                            dash: [2, 3]
                        )
                    )
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let startMs = max(0, Double(value.startLocation.x / pixelsPerSecond) * 1_000.0)
                        let currMs = max(0, Double(value.location.x / pixelsPerSecond) * 1_000.0)
                        if isMarqueeMode || abs(value.translation.width) > 8 {
                            let lo = min(startMs, currMs)
                            let hi = max(startMs, currMs)
                            marqueeRangeMs = lo...hi
                            selectedNoteIDs = Set(
                                notes
                                    .filter { $0.endMs >= lo && $0.startMs <= hi }
                                    .map(\.noteId)
                            )
                        }
                    }
                    .onEnded { value in
                        if marqueeRangeMs == nil && abs(value.translation.width) <= 4 {
                            selectedNoteIDs.removeAll()
                            let sec = max(0, Double(value.location.x / pixelsPerSecond))
                            store.seekAndAudition(at: sec)
                        }
                        marqueeRangeMs = nil
                    }
            )

            // Active marquee overlay
            if let sel = marqueeRangeMs {
                let x = CGFloat(sel.lowerBound / 1_000.0) * pixelsPerSecond
                let w = max(2, CGFloat((sel.upperBound - sel.lowerBound) / 1_000.0) * pixelsPerSecond)
                Rectangle()
                    .fill(SingeeColor.vocal.opacity(SingeeOpacity.muted))
                    .overlay(Rectangle().stroke(SingeeColor.vocal, lineWidth: 1))
                    .frame(width: w, height: height)
                    .offset(x: x)
                    .allowsHitTesting(false)
            }

            // Layers 2 & 3: Raw sung pitch curve (dashed amber) + post-tuned actual pitch curve (solid rose)
            // Rendered underneath note capsules so pitch lines never strike through capsule labels.
            Canvas { ctx, _ in
                let rawSegments = contourSegments(in: range) { point in
                    guard point.voiced, point.rawMidi.isFinite, point.rawMidi > 0 else { return nil }
                    return Double(point.rawMidi)
                }
                let rawPath = Self.smoothContourPath(segments: rawSegments)
                ctx.stroke(
                    rawPath,
                    with: .color(SingeeColor.warning.opacity(0.88)),
                    style: StrokeStyle(
                        lineWidth: 1.5,
                        lineCap: .round,
                        lineJoin: .round,
                        dash: [4, 3]
                    )
                )

                let tunedSegments = contourSegments(in: range) { point in
                    guard point.voiced, point.targetMidi.isFinite, point.targetMidi > 0 else { return nil }
                    return Double(point.targetMidi)
                }
                let tunedPath = Self.smoothContourPath(segments: tunedSegments)
                ctx.stroke(
                    tunedPath,
                    with: .color(curveHaloColor),
                    style: StrokeStyle(
                        lineWidth: 3.1,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
                ctx.stroke(
                    tunedPath,
                    with: .color(SingeeColor.vocal.opacity(0.92)),
                    style: StrokeStyle(
                        lineWidth: 1.85,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }
            .allowsHitTesting(false)

            // Note capsules rendered cleanly above contour curves
            ForEach(notes, id: \.noteId) { note in
                noteCapsule(note, range: range)
            }

            // Playhead
            Rectangle()
                .fill(SingeeColor.danger.opacity(0.9))
                .frame(width: 1.5, height: height)
                .offset(x: playheadX)
                .allowsHitTesting(false)
        }
    }

    private func noteCapsule(_ note: SingeeCore.DetectedVocalNote, range: ClosedRange<Int32>) -> some View {
        let isDragging = draggingNoteID == note.noteId
        let isSelected = selectedNoteIDs.contains(note.noteId)
        let currentDelta: Int32 = isDragging ? dragSemitoneDelta : 0
        let displayedMidi = note.effectiveTargetMidi + currentDelta
        let x = CGFloat(note.startMs / 1_000.0) * pixelsPerSecond
        let w = max(12, CGFloat((note.endMs - note.startMs) / 1_000.0) * pixelsPerSecond)
        let capsuleHeight = rowHeight - 3
        let y = yPosition(forMidi: Double(displayedMidi), in: range) - capsuleHeight / 2
        let fill = capsuleColor(for: note)
        let label = SingeeSessionStore.formatMidiNoteName(displayedMidi)

        return ZStack {
            RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                .fill(SingeeColor.stageSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                        .fill(fill.opacity(isSelected ? (colorScheme == .dark ? 0.34 : 0.24) : (colorScheme == .dark ? 0.24 : 0.16)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                        .strokeBorder(
                            isSelected ? SingeeColor.brand : fill.opacity(0.85),
                            style: StrokeStyle(
                                lineWidth: isSelected ? 2.0 : 1.1,
                                dash: note.mode == .bypass ? [3, 2] : []
                            )
                        )
                )
                .shadow(
                    color: isSelected ? SingeeColor.brand.opacity(SingeeOpacity.muted) : Color.clear,
                    radius: isSelected ? 3 : 0
                )

            if w >= 30 {
                Text(note.mode == .bypass ? L10n.fmt("mac.notes.capsule.bypass_label", label) : label)
                    .singeeTextStyle(.stageLabel)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
        .frame(width: w, height: capsuleHeight)
        .offset(x: x, y: y)
        .help(capsuleTooltip(note))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.fmt("mac.notes.a11y.note_label", String(note.noteId + 1), label))
        .accessibilityValue(capsuleTooltip(note))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAdjustableAction { direction in
            let delta: Int32
            switch direction {
            case .increment: delta = 1
            case .decrement: delta = -1
            @unknown default: return
            }
            let existingOffset = note.effectiveTargetMidi - note.autoTargetMidi
            let nextOffset = max(-24, min(24, existingOffset + delta))
            let nextMode: SingeeCore.NoteEditMode = note.mode == .bypass ? .auto : note.mode
            let previewMidi = note.autoTargetMidi + nextOffset
            NotePreviewTonePlayer.shared.play(midi: previewMidi)
            selectedNoteIDs = [note.noteId]
            store.updateNoteEdit(noteId: note.noteId, semitoneOffset: nextOffset, mode: nextMode)
        }
        .accessibilityAction(named: Text(L10n.tr("mac.notes.a11y.cycle_mode"))) {
            selectedNoteIDs = [note.noteId]
            store.cycleNoteMode(noteId: note.noteId)
        }
        .onTapGesture(count: 2) {
            selectedNoteIDs = [note.noteId]
            store.cycleNoteMode(noteId: note.noteId)
        }
        .onTapGesture(count: 1) {
            selectedNoteIDs = [note.noteId]
        }
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    guard !isMarqueeMode else { return }
                    if draggingNoteID != note.noteId {
                        draggingNoteID = note.noteId
                        lastPreviewedMidi = nil
                    }
                    selectedNoteIDs = [note.noteId]
                    let steps = Int32((-value.translation.height / rowHeight).rounded())
                    let clampedDelta = max(-24, min(24, steps))
                    dragSemitoneDelta = clampedDelta
                    let previewMidi = note.effectiveTargetMidi + clampedDelta
                    if previewMidi != lastPreviewedMidi {
                        lastPreviewedMidi = previewMidi
                        NotePreviewTonePlayer.shared.play(midi: previewMidi)
                    }
                }
                .onEnded { _ in
                    guard draggingNoteID == note.noteId else { return }
                    let delta = dragSemitoneDelta
                    draggingNoteID = nil
                    dragSemitoneDelta = 0
                    lastPreviewedMidi = nil
                    if delta != 0 {
                        let existingOffset = note.effectiveTargetMidi - note.autoTargetMidi
                        let nextOffset = max(-24, min(24, existingOffset + delta))
                        let nextMode: SingeeCore.NoteEditMode = note.mode == .bypass ? .auto : note.mode
                        store.updateNoteEdit(noteId: note.noteId, semitoneOffset: nextOffset, mode: nextMode)
                    }
                }
        )
    }

    // MARK: - Footer Legend

    private var footerBar: some View {
        HStack(spacing: SingeeSpacing.m) {
            HStack(spacing: SingeeSpacing.m) {
                legendItem(color: SingeeColor.vocal, text: L10n.tr("mac.notes.legend.auto"))
                legendItem(color: SingeeColor.brand, text: L10n.tr("stage.notes.mode_flatten"))
                legendItem(color: SingeeColor.bgm, text: L10n.tr("mac.notes.legend.chromatic_preserved"))
                legendItem(color: .gray, text: L10n.tr("mac.notes.legend.bypass"), dashed: true)

                legendLineItem(color: SingeeColor.warning, dash: [4, 2.5], text: L10n.tr("mac.notes.legend.raw_pitch"))
                legendLineItem(color: SingeeColor.vocal.opacity(0.92), dash: [], text: L10n.tr("mac.notes.legend.tuned_curve"))

                if hasReferenceMelody {
                    referenceLegendItem
                }
            }

            Spacer(minLength: SingeeSpacing.s)

            Button(L10n.tr("action.done")) {
                store.showNoteTuningSheet = false
                dismiss()
            }
            .buttonStyle(.singeePrimary)
            .controlSize(.regular)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("btn-close-note-sheet")
        }
        .padding(.horizontal, SingeeSpacing.l)
        .padding(.vertical, SingeeSpacing.s)
        .background(SingeeColor.stageSurface)
    }

    private func legendItem(color: Color, text: String, dashed: Bool = false) -> some View {
        HStack(spacing: SingeeSpacing.xs) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous) // ds-allow: legend swatch mini rounded rectangle
                .fill(color.opacity(0.80))
                .overlay {
                    if dashed {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous) // ds-allow: legend swatch mini rounded rectangle
                            .strokeBorder(color, style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
                    }
                }
                .frame(width: 10, height: 10)
            Text(text)
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func legendLineItem(color: Color, dash: [CGFloat], text: String) -> some View {
        HStack(spacing: SingeeSpacing.xs) {
            Canvas { ctx, size in
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height / 2))
                path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                ctx.stroke(
                    path,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: dash)
                )
            }
            .frame(width: 18, height: 8)
            Text(text)
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var referenceLegendItem: some View {
        HStack(spacing: SingeeSpacing.xs) {
            ZStack {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous) // ds-allow: legend swatch mini rounded rectangle
                    .fill(SingeeColor.bgm.opacity(0.28))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous) // ds-allow: legend swatch mini rounded rectangle
                            .strokeBorder(SingeeColor.bgm.opacity(0.55), lineWidth: 0.8)
                    )
                Canvas { ctx, size in
                    var path = Path()
                    path.move(to: CGPoint(x: 2, y: size.height / 2))
                    path.addLine(to: CGPoint(x: size.width - 2, y: size.height / 2))
                    ctx.stroke(
                        path,
                        with: .color(SingeeColor.bgm.opacity(0.75)),
                        style: StrokeStyle(lineWidth: 1.3, lineCap: .round, dash: [2, 2.5])
                    )
                }
            }
            .frame(width: 18, height: 10)
            Text(L10n.tr("mac.notes.legend.reference"))
                .singeeTextStyle(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func contourSegments(
        in range: ClosedRange<Int32>,
        midiValue: (SingeeCore.PitchContourPoint) -> Double?
    ) -> [[CGPoint]] {
        let maxGapMs = 150.0
        var segments: [[CGPoint]] = []
        var current: [CGPoint] = []
        var previousTimeMs: Double?

        for pt in contour {
            guard let midi = midiValue(pt) else {
                if current.count >= 2 {
                    segments.append(current)
                }
                current.removeAll(keepingCapacity: true)
                previousTimeMs = nil
                continue
            }

            if let prev = previousTimeMs, pt.timeMs < prev || (pt.timeMs - prev) > maxGapMs {
                if current.count >= 2 {
                    segments.append(current)
                }
                current.removeAll(keepingCapacity: true)
            }

            let x = CGFloat(pt.timeMs / 1_000.0) * pixelsPerSecond
            let y = yPosition(forMidi: midi, in: range)
            current.append(CGPoint(x: x, y: y))
            previousTimeMs = pt.timeMs
        }

        if current.count >= 2 {
            segments.append(current)
        }
        return segments
    }

    private static func smoothContourPath(segments: [[CGPoint]]) -> Path {
        var path = Path()
        for segment in segments {
            guard segment.count >= 2 else { continue }
            path.move(to: segment[0])
            if segment.count == 2 {
                path.addLine(to: segment[1])
                continue
            }
            for idx in 1..<(segment.count - 1) {
                let curr = segment[idx]
                let next = segment[idx + 1]
                let mid = CGPoint(
                    x: (curr.x + next.x) * 0.5,
                    y: (curr.y + next.y) * 0.5
                )
                path.addQuadCurve(to: mid, control: curr)
            }
            if let last = segment.last {
                path.addLine(to: last)
            }
        }
        return path
    }

    private func capsuleColor(for note: SingeeCore.DetectedVocalNote) -> Color {
        switch note.mode {
        case .auto:
            return note.chromaticPreserved ? SingeeColor.bgm : SingeeColor.vocal
        case .flatten:
            return SingeeColor.brand
        case .bypass:
            return .gray
        }
    }

    private func capsuleTooltip(_ note: SingeeCore.DetectedVocalNote) -> String {
        let modeText: String = switch note.mode {
        case .auto:
            note.chromaticPreserved
                ? L10n.tr("mac.notes.mode.auto_chromatic")
                : L10n.tr("mac.notes.legend.auto")
        case .flatten:
            L10n.tr("stage.notes.mode_flatten")
        case .bypass:
            L10n.tr("mac.notes.mode.bypass_tooltip")
        }
        let targetName = SingeeSessionStore.formatMidiNoteName(note.effectiveTargetMidi)
        let diffCents = Int(((Double(note.effectiveTargetMidi) - Double(note.medianMidi)) * 100.0).rounded())
        let signedCents = "\(diffCents >= 0 ? "+" : "")\(diffCents)"
        if let refMidi = note.referenceMidi, refMidi.isFinite, refMidi > 0, refMidi < 128 {
            let refName = SingeeSessionStore.formatMidiNoteName(Int32(refMidi.rounded()))
            return L10n.fmt("mac.notes.tooltip.with_ref", targetName, modeText, signedCents, refName)
        }
        return L10n.fmt("mac.notes.tooltip.base", targetName, modeText, signedCents)
    }

    private func yPosition(forMidi midi: Double, in range: ClosedRange<Int32>) -> CGFloat {
        let offsetFromTop = Double(range.upperBound) - midi
        return CGFloat(offsetFromTop) * rowHeight + rowHeight / 2
    }

    private static func isBlackKey(_ midi: Int32) -> Bool {
        let pc = ((midi % 12) + 12) % 12
        return pc == 1 || pc == 3 || pc == 6 || pc == 8 || pc == 10
    }
}
#endif
