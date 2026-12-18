// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation
import SingeeCore
import SwiftUI

/// Visual pitch-capsule editor for fine-tuning individual vocal notes or marking entire
/// improvised phrases as `保留原音` (bypassing pitch correction while keeping studio EQ/reverb).
struct NoteTuningSheet: View {
    let store: SingeeSessionStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedNoteIDs: Set<UInt32> = []
    @State private var isMarqueeMode = false
    @State private var marqueeRangeMs: ClosedRange<Double>? = nil
    @State private var draggingNoteID: UInt32? = nil
    @State private var dragSemitoneDelta: Int32 = 0
    @State private var pixelsPerSecond: CGFloat = 110

    private let rowHeight: CGFloat = 18
    private let rulerHeight: CGFloat = 24
    private let keyboardWidth: CGFloat = 62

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

    private var midiRange: ClosedRange<Int32> {
        var lo: Int32 = 55
        var hi: Int32 = 72
        for note in notes {
            let mMin = min(Int32(floor(note.medianMidi)), note.effectiveTargetMidi)
            let mMax = max(Int32(ceil(note.medianMidi)), note.effectiveTargetMidi)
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
        .frame(minWidth: 820, idealWidth: 960, minHeight: 500, idealHeight: 580)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("手动微调音符")
                    .font(.headline)
                Text("上下拖动胶囊改半音 · 双击切换「自动修准 / 拉平稳音 / 保留原音」· 点击标尺试听")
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
                    String(
                        format: "%@ · 音准 %.0f¢ → %.0f¢ · %d 个音符",
                        keyText,
                        res.medianAbsCentsBefore,
                        res.medianAbsCentsAfter,
                        notes.count
                    )
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }

            if store.isPolishingSelectedProject {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                    Text("重渲染中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button("完成") {
                store.showNoteTuningSheet = false
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("btn-close-note-sheet")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var toolbarBar: some View {
        HStack(spacing: 8) {
            Button {
                store.togglePlayback()
            } label: {
                Label(store.isPlaying ? "暂停" : "试听", systemImage: store.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("btn-note-sheet-play")

            Divider()
                .frame(height: 16)

            Toggle(isOn: $isMarqueeMode) {
                Label("框选整句", systemImage: "selection.pin.in.out")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("开启后在画布上横向拖动，可一次选中一整句音符")
            .accessibilityIdentifier("toggle-note-marquee")

            Button("设为保留原音（自由发挥）") {
                store.setNotesMode(noteIds: selectedNoteIDs, mode: .bypass)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(selectedNoteIDs.isEmpty)
            .help("选中的音符不改音高，仅保留 EQ、压缩与混响润色")
            .accessibilityIdentifier("btn-notes-bypass")

            Button("恢复自动修准") {
                store.setNotesMode(noteIds: selectedNoteIDs, mode: .auto)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(selectedNoteIDs.isEmpty)
            .accessibilityIdentifier("btn-notes-auto")

            if !selectedNoteIDs.isEmpty {
                Text("已选 \(selectedNoteIDs.count) 个")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("清除选择") {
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
            .help("撤销")
            .accessibilityIdentifier("btn-notes-undo")

            Button {
                store.redoNoteEdit()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!store.canRedoNoteEdit)
            .help("重做")
            .accessibilityIdentifier("btn-notes-redo")

            Button("重置全部") {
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
    }

    @ViewBuilder
    private var editorBody: some View {
        if notes.isEmpty && store.isPolishingSelectedProject {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在分析音高与音符切片…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if notes.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "waveform.path")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("当前未检测到明显人声旋律音符")
                    .font(.subheadline.weight(.medium))
                Text("请确认该录音包含清晰人声，或先关闭静音后重试。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        }
    }

    private func pitchAxisColumn(range: ClosedRange<Int32>) -> some View {
        VStack(spacing: 0) {
            Text("简谱/音")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: rulerHeight)
                .background(Color.primary.opacity(0.04))

            ForEach(Array(range.reversed()), id: \.self) { midi in
                let isInScale = SingeeSessionStore.scaleDegreeNumber(
                    midi: midi,
                    root: keyRoot,
                    scale: keyScale
                )
                let isBlack = Self.isBlackKey(midi)
                HStack(spacing: 4) {
                    Text(isInScale ?? "·")
                        .font(.system(size: 10, weight: isInScale != nil ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(isInScale != nil ? Color.accentColor : Color.secondary.opacity(0.45))
                        .frame(width: 14, alignment: .center)

                    Text(SingeeSessionStore.formatMidiNoteName(midi))
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(isInScale != nil ? .primary : .secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, 6)
                .frame(height: rowHeight)
                .background(
                    isBlack
                        ? Color.primary.opacity(0.09)
                        : (isInScale != nil ? Color.accentColor.opacity(0.04) : Color.clear)
                )
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.06))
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
            Color.primary.opacity(0.04)
            ForEach(Array(stride(from: 0, through: maxSec, by: stepSec)), id: \.self) { sec in
                let x = CGFloat(sec) * pixelsPerSecond
                HStack(spacing: 2) {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.4))
                        .frame(width: 1, height: 10)
                    Text(SingeeSessionStore.formatDuration(ms: UInt64(sec) * 1_000))
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .offset(x: x)
            }
            Rectangle()
                .fill(Color.red.opacity(0.85))
                .frame(width: 1.5, height: rulerHeight)
                .offset(x: playheadX)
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

    private func pitchCanvas(range: ClosedRange<Int32>, width: CGFloat, height: CGFloat) -> some View {
        let playheadX = CGFloat(store.playbackTime) * pixelsPerSecond

        return ZStack(alignment: .topLeading) {
            // Background scale rows + raw F0 contour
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
                        ctx.fill(Path(rect), with: .color(Color.primary.opacity(0.05)))
                    } else if inScale {
                        ctx.fill(Path(rect), with: .color(Color.accentColor.opacity(0.03)))
                    }
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y + rowHeight))
                    line.addLine(to: CGPoint(x: size.width, y: y + rowHeight))
                    ctx.stroke(line, with: .color(Color.primary.opacity(inScale ? 0.09 : 0.04)), lineWidth: 0.5)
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
                        with: .color(Color.primary.opacity(sec % 5 == 0 ? 0.12 : 0.05)),
                        lineWidth: 0.5
                    )
                }

                // Raw sung F0 pitch contour trace
                var rawPath = Path()
                var drawing = false
                for pt in contour {
                    if pt.voiced && pt.rawMidi > 0 {
                        let x = CGFloat(pt.timeMs / 1_000.0) * pixelsPerSecond
                        let y = yPosition(forMidi: Double(pt.rawMidi), in: range)
                        if !drawing {
                            rawPath.move(to: CGPoint(x: x, y: y))
                            drawing = true
                        } else {
                            rawPath.addLine(to: CGPoint(x: x, y: y))
                        }
                    } else {
                        drawing = false
                    }
                }
                ctx.stroke(rawPath, with: .color(Color.orange.opacity(0.75)), lineWidth: 1.5)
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
                    .fill(Color.accentColor.opacity(0.16))
                    .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 1))
                    .frame(width: w, height: height)
                    .offset(x: x)
                    .allowsHitTesting(false)
            }

            // Note capsules
            ForEach(notes, id: \.noteId) { note in
                noteCapsule(note, range: range)
            }

            // Playhead
            Rectangle()
                .fill(Color.red.opacity(0.85))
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
        let w = max(10, CGFloat((note.endMs - note.startMs) / 1_000.0) * pixelsPerSecond)
        let y = yPosition(forMidi: displayedMidi, in: range) - (rowHeight - 3) / 2
        let fill = capsuleColor(for: note)
        let label = SingeeSessionStore.formatMidiNoteName(note.effectiveTargetMidi + currentDelta)

        return ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(fill.opacity(isSelected ? 0.85 : 0.62))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.white : fill,
                            lineWidth: isSelected ? 1.8 : 1.0
                        )
                )

            if w >= 30 {
                Text(note.mode == .bypass ? "原 \(label)" : label)
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
        .frame(width: w, height: rowHeight - 3)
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
                    draggingNoteID = note.noteId
                    selectedNoteIDs = [note.noteId]
                    let steps = Int32((-value.translation.height / rowHeight).rounded())
                    dragSemitoneDelta = max(-24, min(24, steps))
                }
                .onEnded { _ in
                    guard draggingNoteID == note.noteId else { return }
                    let delta = dragSemitoneDelta
                    draggingNoteID = nil
                    dragSemitoneDelta = 0
                    if delta != 0 {
                        let existingOffset = note.effectiveTargetMidi - note.autoTargetMidi
                        let nextOffset = max(-24, min(24, existingOffset + delta))
                        let nextMode: SingeeCore.NoteEditMode = note.mode == .bypass ? .auto : note.mode
                        store.updateNoteEdit(noteId: note.noteId, semitoneOffset: nextOffset, mode: nextMode)
                    }
                }
        )
    }

    private var footerLegend: some View {
        HStack(spacing: 14) {
            legendItem(color: .accentColor, text: "自动修准")
            legendItem(color: .purple, text: "拉平稳音")
            legendItem(color: .teal, text: "半音即兴保护")
            legendItem(color: .gray, text: "保留原音（仅混响润色）")
            HStack(spacing: 5) {
                Rectangle()
                    .fill(Color.orange)
                    .frame(width: 14, height: 2)
                Text("原始音高曲线")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func legendItem(color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color.opacity(0.75))
                .frame(width: 10, height: 10)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func capsuleColor(for note: SingeeCore.DetectedVocalNote) -> Color {
        switch note.mode {
        case .auto:
            return note.chromaticPreserved ? .teal : .accentColor
        case .flatten:
            return .purple
        case .bypass:
            return .gray
        }
    }

    private func capsuleTooltip(_ note: SingeeCore.DetectedVocalNote) -> String {
        let modeText: String = switch note.mode {
        case .auto: note.chromaticPreserved ? "自动修准（已保护故意半音）" : "自动修准"
        case .flatten: "拉平稳音"
        case .bypass: "保留原音（不改音高）"
        }
        let targetName = SingeeSessionStore.formatMidiNoteName(note.effectiveTargetMidi)
        let diffCents = Int(((Double(note.effectiveTargetMidi) - Double(note.medianMidi)) * 100.0).rounded())
        return "\(targetName) · \(modeText) · 偏移 \(diffCents >= 0 ? "+" : "")\(diffCents)¢"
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
