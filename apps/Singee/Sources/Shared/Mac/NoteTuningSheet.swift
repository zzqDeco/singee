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
    private let keyboardWidth: CGFloat = 66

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
        store.selectedProjectPolishResult?.detectedScale ?? store.polishConfig.scale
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
        VStack(spacing: 0) {
            headerBar
            Divider()
            toolbarBar
            Divider()
            editorBody
            Divider()
            footerLegend
        }
        .frame(minWidth: 840, idealWidth: 980, minHeight: 520, idealHeight: 600)
        .background(SingeePalette.canvasBackground(colorScheme))
        .onDisappear {
            draggingNoteID = nil
            dragSemitoneDelta = 0
            lastPreviewedMidi = nil
            NotePreviewTonePlayer.shared.stop()
        }
    }

    // MARK: - Header & Toolbar

    private var headerBar: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(SingeePalette.vocalAccent.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: "pianokeys")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(SingeePalette.vocalAccent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("mac.notes.title"))
                    .font(.headline)
                Text(L10n.tr("mac.notes.subtitle"))
                    .font(.caption)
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
                        "mac.notes.stats_pill",
                        keyText,
                        String(format: "%.0f", res.medianAbsCentsBefore),
                        String(format: "%.0f", res.medianAbsCentsAfter),
                        String(notes.count)
                    )
                )
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(SingeePalette.insetBackground(colorScheme), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
                )
            }

            if store.isPolishingSelectedProject {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.tr("mac.notes.rendering"))
                        .font(.caption)
                        .foregroundStyle(SingeePalette.vocalAccent)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(SingeePalette.vocalAccent.opacity(0.12), in: Capsule())
            }

            Button(L10n.tr("mac.common.done")) {
                store.showNoteTuningSheet = false
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .tint(SingeePalette.vocalAccent)
            .controlSize(.small)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("btn-close-note-sheet")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(SingeePalette.cardBackground(colorScheme))
    }

    private var toolbarBar: some View {
        HStack(spacing: 8) {
            Button {
                store.togglePlayback()
            } label: {
                Label(
                    store.isPlaying ? L10n.tr("mac.common.pause") : L10n.tr("mac.notes.action.audition"),
                    systemImage: store.isPlaying ? "pause.fill" : "play.fill"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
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
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(SingeePalette.vocalAccent)
                Button(L10n.tr("mac.notes.action.clear_selection")) {
                    selectedNoteIDs.removeAll()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            Spacer()

            HStack(spacing: 4) {
                Image(systemName: "minus.magnifyingglass")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Slider(value: $pixelsPerSecond, in: 50...240)
                    .controlSize(.mini)
                    .frame(width: 84)
                Image(systemName: "plus.magnifyingglass")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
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
            .help(L10n.tr("mac.common.undo"))
            .accessibilityIdentifier("btn-notes-undo")

            Button {
                store.redoNoteEdit()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!store.canRedoNoteEdit)
            .help(L10n.tr("mac.common.redo"))
            .accessibilityIdentifier("btn-notes-redo")

            Button(L10n.tr("mac.notes.action.reset_all")) {
                store.resetAllNoteEdits()
                selectedNoteIDs.removeAll()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.polishConfig.noteEdits.isEmpty)
            .accessibilityIdentifier("btn-notes-reset")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(SingeePalette.stageBackground(colorScheme))
    }

    // MARK: - Body & Piano Roll Skeleton

    @ViewBuilder
    private var editorBody: some View {
        if notes.isEmpty && store.isPolishingSelectedProject {
            pianoRollSkeletonLoading
        } else if notes.isEmpty {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(SingeePalette.insetBackground(colorScheme))
                        .frame(width: 52, height: 52)
                    Image(systemName: "waveform.path")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                Text(L10n.tr("mac.notes.empty.title"))
                    .font(.subheadline.weight(.semibold))
                Text(L10n.tr("mac.notes.empty.subtitle"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SingeePalette.stageBackground(colorScheme))
        } else {
            let range = midiRange
            let rowCount = Int(range.upperBound - range.lowerBound + 1)
            let gridHeight = CGFloat(rowCount) * rowHeight
            let canvasWidth = max(CGFloat(totalDurationSec) * pixelsPerSecond, 760)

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
            .background(SingeePalette.stageBackground(colorScheme))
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
                        .fill(SingeePalette.cardBackground(colorScheme))
                        .frame(height: rulerHeight)

                    ForEach(0..<placeholderRows, id: \.self) { idx in
                        let isBlack = Self.isBlackKey(Int32(72 - idx))
                        Rectangle()
                            .fill(
                                isBlack
                                    ? (colorScheme == .dark ? Color.black.opacity(0.45) : Color.black.opacity(0.14))
                                    : (colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.70))
                            )
                            .frame(height: rowHeight)
                            .overlay(alignment: .bottom) {
                                Rectangle()
                                    .fill(SingeePalette.cardBorder(colorScheme).opacity(0.5))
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
                        .fill(SingeePalette.cardBackground(colorScheme))
                        .frame(height: rulerHeight)

                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            ForEach(0..<placeholderRows, id: \.self) { idx in
                                let isBlack = Self.isBlackKey(Int32(72 - idx))
                                Rectangle()
                                    .fill(
                                        isBlack
                                            ? Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04)
                                            : Color.clear
                                    )
                                    .frame(height: rowHeight)
                                    .overlay(alignment: .bottom) {
                                        Rectangle()
                                            .fill(SingeePalette.cardBorder(colorScheme).opacity(0.45))
                                            .frame(height: 0.5)
                                    }
                            }
                            Spacer(minLength: 0)
                        }

                        ForEach(Array(skeletonNotes.enumerated()), id: \.offset) { idx, item in
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(
                                    (idx % 3 == 0 ? SingeePalette.vocalAccent : SingeePalette.bgmAccent)
                                        .opacity(skeletonShimmer ? 0.28 : 0.11)
                                )
                                .frame(width: item.w, height: rowHeight - 4)
                                .offset(x: item.x, y: CGFloat(item.row) * rowHeight + 2)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(SingeePalette.stageBackground(colorScheme))

            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("mac.notes.loading.title"))
                        .font(.subheadline.weight(.semibold))
                    Text(L10n.tr("mac.notes.loading.subtitle"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .studioCard(cornerRadius: 12, padding: 14)
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 14, y: 4)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                skeletonShimmer = true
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
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: rulerHeight)
                .background(SingeePalette.cardBackground(colorScheme))

            ForEach(Array(range.reversed()), id: \.self) { midi in
                let scaleDegree = SingeeSessionStore.scaleDegreeNumber(
                    midi: midi,
                    root: keyRoot,
                    scale: keyScale
                )
                let isInScale = scaleDegree != nil
                let isBlack = Self.isBlackKey(midi)
                let keyFill: Color = if isBlack {
                    colorScheme == .dark
                        ? Color.black.opacity(0.46)
                        : Color.black.opacity(0.14)
                } else if isInScale {
                    colorScheme == .dark
                        ? SingeePalette.vocalAccent.opacity(0.10)
                        : Color.white.opacity(0.88)
                } else {
                    colorScheme == .dark
                        ? Color.white.opacity(0.04)
                        : Color.white.opacity(0.65)
                }

                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(isInScale ? SingeePalette.vocalAccent : Color.clear)
                        .frame(width: 2.5, height: rowHeight - 6)

                    Text(scaleDegree ?? "·")
                        .font(.system(size: 10, weight: isInScale ? .bold : .regular).monospacedDigit())
                        .foregroundStyle(isInScale ? SingeePalette.vocalAccent : Color.secondary.opacity(0.42))
                        .frame(width: 14, alignment: .center)

                    Text(SingeeSessionStore.formatMidiNoteName(midi))
                        .font(.system(size: 9, weight: isBlack ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(isInScale ? .primary : .secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.leading, 3)
                .padding(.trailing, 6)
                .frame(height: rowHeight)
                .background(keyFill)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(SingeePalette.cardBorder(colorScheme).opacity(0.75))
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
            SingeePalette.cardBackground(colorScheme)

            ForEach(Array(stride(from: 0, through: maxSec, by: stepSec)), id: \.self) { sec in
                let x = CGFloat(sec) * pixelsPerSecond
                HStack(spacing: 3) {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.42))
                        .frame(width: 1, height: 10)
                    Text(SingeeSessionStore.formatDuration(ms: UInt64(sec) * 1_000))
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .offset(x: x)
            }

            Rectangle()
                .fill(SingeePalette.dangerRed)
                .frame(width: 1.5, height: rulerHeight)
                .offset(x: playheadX)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(SingeePalette.cardBorder(colorScheme))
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
        let curveHaloColor = SingeePalette.stageBackground(colorScheme).opacity(0.48)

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
                            with: .color(SingeePalette.vocalAccent.opacity(isDark ? 0.055 : 0.035))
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
                            cornerRadius: 4.5,
                            style: .continuous
                        )
                        ctx.fill(
                            ghostPath,
                            with: .color(SingeePalette.bgmAccent.opacity(0.28))
                        )
                        ctx.stroke(
                            ghostPath,
                            with: .color(SingeePalette.bgmAccent.opacity(0.48)),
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
                        with: .color(SingeePalette.bgmAccent.opacity(0.62)),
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
                    .fill(SingeePalette.vocalAccent.opacity(0.16))
                    .overlay(Rectangle().stroke(SingeePalette.vocalAccent, lineWidth: 1))
                    .frame(width: w, height: height)
                    .offset(x: x)
                    .allowsHitTesting(false)
            }

            // Note capsules
            ForEach(notes, id: \.noteId) { note in
                noteCapsule(note, range: range)
            }

            // Layers 2 & 3: Raw sung pitch curve (dashed amber) + post-tuned actual pitch curve (solid rose)
            Canvas { ctx, _ in
                let rawSegments = contourSegments(in: range) { point in
                    guard point.voiced, point.rawMidi.isFinite, point.rawMidi > 0 else { return nil }
                    return Double(point.rawMidi)
                }
                let rawPath = Self.smoothContourPath(segments: rawSegments)
                ctx.stroke(
                    rawPath,
                    with: .color(SingeePalette.warnAmber.opacity(0.88)),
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
                    with: .color(SingeePalette.vocalAccent.opacity(0.92)),
                    style: StrokeStyle(
                        lineWidth: 1.85,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }
            .allowsHitTesting(false)

            // Playhead
            Rectangle()
                .fill(SingeePalette.dangerRed.opacity(0.9))
                .frame(width: 1.5, height: height)
                .offset(x: playheadX)
                .allowsHitTesting(false)
        }
    }

    private func noteCapsule(_ note: SingeeCore.DetectedVocalNote, range: ClosedRange<Int32>) -> some View {
        let isDragging = draggingNoteID == note.noteId
        let isSelected = selectedNoteIDs.contains(note.noteId)
        let currentDelta: Int32 = isDragging ? dragSemitoneDelta : 0
        let displayedMidi = Double(note.effectiveTargetMidi + currentDelta)
        let x = CGFloat(note.startMs / 1_000.0) * pixelsPerSecond
        let w = max(12, CGFloat((note.endMs - note.startMs) / 1_000.0) * pixelsPerSecond)
        let capsuleHeight = rowHeight - 3
        let y = yPosition(forMidi: displayedMidi, in: range) - capsuleHeight / 2
        let fill = capsuleColor(for: note)
        let label = SingeeSessionStore.formatMidiNoteName(note.effectiveTargetMidi + currentDelta)

        return ZStack {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(fill.opacity(isSelected ? 0.90 : 0.72))
                .overlay(
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.white : fill,
                            lineWidth: isSelected ? 1.8 : 1.0
                        )
                )
                .shadow(
                    color: isSelected ? fill.opacity(0.42) : Color.clear,
                    radius: isSelected ? 4 : 0
                )

            if w >= 30 {
                Text(note.mode == .bypass ? L10n.fmt("mac.notes.capsule.bypass_label", label) : label)
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
        .frame(width: w, height: capsuleHeight)
        .offset(x: x, y: y)
        .help(capsuleTooltip(note))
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

    private var footerLegend: some View {
        HStack(spacing: 12) {
            legendItem(color: SingeePalette.vocalAccent, text: L10n.tr("mac.notes.legend.auto"))
            legendItem(color: .purple, text: L10n.tr("mac.notes.legend.flatten"))
            legendItem(color: SingeePalette.bgmAccent, text: L10n.tr("mac.notes.legend.chromatic_preserved"))
            legendItem(color: .gray, text: L10n.tr("mac.notes.legend.bypass"))

            legendLineItem(color: SingeePalette.warnAmber, dash: [4, 2.5], text: L10n.tr("mac.notes.legend.raw_pitch"))
            legendLineItem(color: SingeePalette.vocalAccent.opacity(0.92), dash: [], text: L10n.tr("mac.notes.legend.tuned_curve"))

            if hasReferenceMelody {
                referenceLegendItem
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(SingeePalette.cardBackground(colorScheme))
    }

    private func legendItem(color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(color.opacity(0.80))
                .frame(width: 10, height: 10)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func legendLineItem(color: Color, dash: [CGFloat], text: String) -> some View {
        HStack(spacing: 5) {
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
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var referenceLegendItem: some View {
        HStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(SingeePalette.bgmAccent.opacity(0.28))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .strokeBorder(SingeePalette.bgmAccent.opacity(0.55), lineWidth: 0.8)
                    )
                Canvas { ctx, size in
                    var path = Path()
                    path.move(to: CGPoint(x: 2, y: size.height / 2))
                    path.addLine(to: CGPoint(x: size.width - 2, y: size.height / 2))
                    ctx.stroke(
                        path,
                        with: .color(SingeePalette.bgmAccent.opacity(0.75)),
                        style: StrokeStyle(lineWidth: 1.3, lineCap: .round, dash: [2, 2.5])
                    )
                }
            }
            .frame(width: 18, height: 10)
            Text(L10n.tr("mac.notes.legend.reference"))
                .font(.caption2)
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
            return note.chromaticPreserved ? SingeePalette.bgmAccent : SingeePalette.vocalAccent
        case .flatten:
            return .purple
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
            L10n.tr("mac.notes.legend.flatten")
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
