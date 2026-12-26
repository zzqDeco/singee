// SPDX-License-Identifier: Apache-2.0

import AVFoundation
import Foundation
import SingeeApple
import SwiftUI

private extension View {
    @ViewBuilder
    func optionalTimelineAccessibilityIdentifier(_ id: String) -> some View {
        if !id.isEmpty {
            self.accessibilityIdentifier(id)
        } else {
            self
        }
    }
}

private enum WaveformEnvelopeExtractor {
    static func extract(url: URL, bucketCount: Int) -> [Float] {
        guard bucketCount > 0, let file = try? AVAudioFile(forReading: url) else {
            return []
        }

        let totalFrames = file.length
        guard totalFrames > 0 else { return [] }

        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard channelCount > 0 else { return [] }

        let chunkSize: AVAudioFrameCount = 32_768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkSize) else {
            return []
        }

        var buckets = [Float](repeating: 0, count: bucketCount)
        let safeTotalFrames = max(totalFrames, 1)
        var frameOffset: Int64 = 0

        while frameOffset < totalFrames {
            let remaining = totalFrames - frameOffset
            let framesToRead = AVAudioFrameCount(min(Int64(chunkSize), remaining))
            buffer.frameLength = 0
            do {
                try file.read(into: buffer, frameCount: framesToRead)
            } catch {
                break
            }

            let readFrames = Int(buffer.frameLength)
            if readFrames <= 0 {
                break
            }

            guard let channelData = buffer.floatChannelData else {
                break
            }

            for i in 0..<readFrames {
                var framePeak: Float = 0
                for ch in 0..<channelCount {
                    let sample = channelData[ch][i]
                    if sample.isFinite {
                        let magnitude = abs(sample)
                        if magnitude > framePeak {
                            framePeak = magnitude
                        }
                    }
                }
                let globalFrame = frameOffset + Int64(i)
                let rawBucket = Int((globalFrame * Int64(bucketCount)) / safeTotalFrames)
                let bucketIdx = min(bucketCount - 1, max(0, rawBucket))
                if framePeak > buckets[bucketIdx] {
                    buckets[bucketIdx] = framePeak
                }
            }

            frameOffset += Int64(readFrames)
        }

        guard frameOffset > 0 else { return [] }

        var maxPeak: Float = 0
        for idx in 0..<buckets.count {
            let value = buckets[idx]
            if !value.isFinite || value < 0 {
                buckets[idx] = 0
            } else if value > maxPeak {
                maxPeak = value
            }
        }

        if maxPeak > 1e-4 {
            let inv = 1.0 / max(maxPeak, 1e-4)
            for idx in 0..<buckets.count {
                buckets[idx] = min(max(buckets[idx] * inv, 0), 1)
            }
        }

        return buckets
    }
}

/// Off-main-actor cache of normalized peak waveform envelopes keyed by path, file size, mtime, and resolution.
actor WaveformEnvelopeCache {
    static let shared = WaveformEnvelopeCache()

    private let maxEntries = 48
    private var cache: [String: [Float]] = [:]
    private var insertionOrder: [String] = []
    private var inFlight: [String: Task<[Float], Never>] = [:]

    func envelope(for url: URL, bucketCount: Int = 320) async -> [Float] {
        let clampedBuckets = max(1, bucketCount)
        guard url.isFileURL else { return [] }

        let path = url.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return []
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modTime = (attrs[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        guard size > 0 else { return [] }

        let key = "\(path)|\(size)|\(modTime)|\(clampedBuckets)"
        if let cached = cache[key] {
            return cached
        }
        if let running = inFlight[key] {
            return await running.value
        }

        let task = Task.detached(priority: .userInitiated) {
            WaveformEnvelopeExtractor.extract(url: url, bucketCount: clampedBuckets)
        }
        inFlight[key] = task

        let result = await task.value
        inFlight[key] = nil

        if !result.isEmpty {
            cache[key] = result
            insertionOrder.append(key)
            while cache.count > maxEntries, !insertionOrder.isEmpty {
                let oldest = insertionOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
        }

        return result
    }
}

/// Live dual-lane (or vocal-only) stage waveform for active monitoring and recording.
struct LiveStageWaveformView: View {
    let vocalSamples: [Float]
    let bgmSamples: [Float]
    let isActive: Bool
    let isRecording: Bool
    let vocalLabel: String
    let bgmLabel: String
    var showBgmLane: Bool

    @Environment(\.colorScheme) private var colorScheme

    init(
        vocalSamples: [Float],
        bgmSamples: [Float],
        isActive: Bool,
        isRecording: Bool,
        vocalLabel: String,
        bgmLabel: String,
        showBgmLane: Bool = true
    ) {
        self.vocalSamples = vocalSamples
        self.bgmSamples = bgmSamples
        self.isActive = isActive
        self.isRecording = isRecording
        self.vocalLabel = vocalLabel
        self.bgmLabel = bgmLabel
        self.showBgmLane = showBgmLane
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        VStack(spacing: 0) {
            lane(
                title: vocalLabel,
                samples: vocalSamples,
                tint: SingeePalette.vocalAccent
            )

            if showBgmLane {
                Rectangle()
                    .fill(SingeePalette.cardBorder(colorScheme))
                    .frame(height: 1)

                lane(
                    title: bgmLabel,
                    samples: bgmSamples,
                    tint: SingeePalette.bgmAccent
                )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity)
        .background(SingeePalette.stageBackground(colorScheme), in: shape)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isRecording
                    ? SingeePalette.vocalAccent.opacity(0.45)
                    : SingeePalette.cardBorder(colorScheme),
                lineWidth: isRecording ? 1.25 : 1
            )
        )
        .shadow(
            color: isRecording ? SingeePalette.vocalAccent.opacity(0.16) : Color.clear,
            radius: isRecording ? 8 : 0,
            x: 0,
            y: 0
        )
    }

    private func lane(title: String, samples: [Float], tint: Color) -> some View {
        let scheme = colorScheme
        let active = isActive
        let recording = isRecording

        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }

                // Subtle vertical time gridlines
                let gridCount = 8
                let gridColor = Color.primary.opacity(scheme == .dark ? 0.045 : 0.04)
                for stepIdx in 1..<gridCount {
                    let gx = size.width * CGFloat(stepIdx) / CGFloat(gridCount)
                    let line = CGRect(x: gx - 0.5, y: 0, width: 1, height: size.height)
                    context.fill(Path(line), with: .color(gridColor))
                }

                // Faint horizontal center axis
                let midY = size.height / 2
                let axis = CGRect(x: 0, y: midY - 0.5, width: size.width, height: 1)
                context.fill(
                    Path(axis),
                    with: .color(Color.primary.opacity(scheme == .dark ? 0.09 : 0.07))
                )

                let count = samples.count
                if count > 0 {
                    let step = size.width / CGFloat(count)
                    let barWidth = max(1.6, min(4.0, step * 0.62))
                    let maxHalfHeight = max(2, (size.height - 18) / 2)

                    for idx in 0..<count {
                        let sample = samples[idx]
                        let raw = sample.isFinite ? Double(min(max(sample, 0), 1)) : 0
                        let shaped = sqrt(raw)
                        let halfHeight = max(1.2, CGFloat(shaped) * maxHalfHeight)
                        let x = CGFloat(idx) * step + (step - barWidth) / 2
                        let rect = CGRect(
                            x: x,
                            y: midY - halfHeight,
                            width: barWidth,
                            height: halfHeight * 2
                        )
                        let alpha: Double = raw < 0.005
                            ? (scheme == .dark ? 0.16 : 0.13)
                            : (active ? 0.88 : 0.36)
                        context.fill(
                            Path(roundedRect: rect, cornerRadius: barWidth / 2),
                            with: .color(tint.opacity(alpha))
                        )
                    }
                }

                // Subtle live right-edge cursor line when active
                if active {
                    let cursorRect = CGRect(
                        x: max(0, size.width - 2),
                        y: 4,
                        width: 1.5,
                        height: max(0, size.height - 8)
                    )
                    context.fill(
                        Path(roundedRect: cursorRect, cornerRadius: 0.75),
                        with: .color(tint.opacity(recording ? 0.85 : 0.55))
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 5) {
                Circle()
                    .fill(tint.opacity(active ? 0.95 : 0.45))
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                SingeePalette.cardBackground(scheme).opacity(scheme == .dark ? 0.82 : 0.88),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(SingeePalette.cardBorder(scheme), lineWidth: 0.75)
            )
            .padding(8)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Interactive multi-track DAW waveform scrubber with time ruler, visual vocal alignment shift,
/// played/unplayed opacity split, and a native `Slider` accessibility representation.
struct MultiTrackWaveformTimeline: View {
    let vocalURL: URL?
    let bgmURL: URL?
    let currentTime: Double
    let duration: Double
    var alignmentOffsetMs: Double
    var vocalMuted: Bool
    var bgmMuted: Bool
    var isComparingDry: Bool
    var isEnabled: Bool
    var compact: Bool
    var seekAccessibilityId: String
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var vocalEnvelope: [Float] = []
    @State private var bgmEnvelope: [Float] = []
    @State private var isDragging = false
    @State private var dragTime: Double = 0
    @State private var isHovering = false

    private static let rulerHeight: CGFloat = 18

    init(
        vocalURL: URL?,
        bgmURL: URL?,
        currentTime: Double,
        duration: Double,
        alignmentOffsetMs: Double = 0,
        vocalMuted: Bool = false,
        bgmMuted: Bool = false,
        isComparingDry: Bool = false,
        isEnabled: Bool = true,
        compact: Bool = false,
        seekAccessibilityId: String = "slider-seek",
        onScrub: @escaping (Double) -> Void,
        onCommit: @escaping (Double) -> Void
    ) {
        self.vocalURL = vocalURL
        self.bgmURL = bgmURL
        self.currentTime = currentTime
        self.duration = duration
        self.alignmentOffsetMs = alignmentOffsetMs
        self.vocalMuted = vocalMuted
        self.bgmMuted = bgmMuted
        self.isComparingDry = isComparingDry
        self.isEnabled = isEnabled
        self.compact = compact
        self.seekAccessibilityId = seekAccessibilityId
        self.onScrub = onScrub
        self.onCommit = onCommit
    }

    var body: some View {
        let safeDuration = max(duration.isFinite ? duration : 0, 0)
        let sliderMax = max(safeDuration, 0.001)
        let active = isEnabled && safeDuration > 0.01
        let rawCurrent = currentTime.isFinite ? currentTime : 0
        let displayedTime = min(max(isDragging ? dragTime : rawCurrent, 0), sliderMax)
        let progressFraction: CGFloat = active ? CGFloat(min(max(displayedTime / safeDuration, 0), 1)) : 0
        let totalHeight: CGFloat = compact ? 94 : 134
        let hasBgm = bgmURL != nil
        let buckets = compact ? 180 : 320
        let vocalTint = isComparingDry ? SingeePalette.warnAmber : SingeePalette.vocalAccent
        let safeOffsetMs = alignmentOffsetMs.isFinite ? alignmentOffsetMs : 0
        // Matches SingeeAudio / MacMixPlayer (`vocalPosSec = timeline - offsetSec`):
        // negative offset plays vocal earlier (shifts vocal waveform LEFT),
        // positive offset delays vocal (shifts vocal waveform RIGHT).
        let vocalShiftRatio = CGFloat((safeOffsetMs / 1000.0) / max(safeDuration, 0.1))
        let scheme = colorScheme
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        let vocalTaskKey = "\(vocalURL?.path ?? "")|\(buckets)|\(Int((safeDuration * 10).rounded()))"
        let bgmTaskKey = "\(bgmURL?.path ?? "")|\(buckets)|\(Int((safeDuration * 10).rounded()))"

        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = proxy.size.height
            let rulerH = Self.rulerHeight
            let lanesHeight = max(1, height - rulerH)
            let vocalLaneRect = CGRect(
                x: 0,
                y: rulerH,
                width: width,
                height: hasBgm ? lanesHeight / 2 : lanesHeight
            )
            let bgmLaneRect = CGRect(
                x: 0,
                y: rulerH + lanesHeight / 2,
                width: width,
                height: lanesHeight / 2
            )
            let playheadX = progressFraction * width

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    guard size.width > 0, size.height > 0 else { return }

                    // 1. Time ruler background & divider
                    let rulerRect = CGRect(x: 0, y: 0, width: size.width, height: rulerH)
                    context.fill(
                        Path(rulerRect),
                        with: .color(SingeePalette.insetBackground(scheme).opacity(0.75))
                    )
                    context.fill(
                        Path(CGRect(x: 0, y: rulerH - 0.75, width: size.width, height: 0.75)),
                        with: .color(SingeePalette.cardBorder(scheme))
                    )

                    // 2. Smart ruler ticks & labels
                    if safeDuration > 0.01 {
                        let stepSec = Self.rulerIntervalSeconds(duration: safeDuration, width: size.width)
                        let tickColor = Color.primary.opacity(scheme == .dark ? 0.22 : 0.18)
                        let gridColor = Color.primary.opacity(scheme == .dark ? 0.045 : 0.04)
                        let labelColor = Color.secondary.opacity(0.85)
                        let labelFont = Font.system(size: 9, weight: .medium, design: .monospaced)

                        var t = 0.0
                        while t <= safeDuration + 0.0001 {
                            let x = CGFloat(t / safeDuration) * size.width
                            if x > 1 && x < size.width - 1 {
                                context.fill(
                                    Path(CGRect(x: x - 0.5, y: rulerH - 5, width: 1, height: 5)),
                                    with: .color(tickColor)
                                )
                                context.fill(
                                    Path(CGRect(x: x - 0.5, y: rulerH, width: 1, height: max(0, size.height - rulerH))),
                                    with: .color(gridColor)
                                )
                            }
                            let labelX = t == 0 ? 10 : x + 4
                            if labelX < size.width - 34 {
                                let label = Text(Self.formatClock(t))
                                    .font(labelFont)
                                    .foregroundStyle(labelColor)
                                context.draw(
                                    label,
                                    at: CGPoint(x: labelX, y: (rulerH - 2) / 2),
                                    anchor: .leading
                                )
                            }
                            t += stepSec
                        }
                    }

                    // 3. Subtle played wash behind waveforms
                    if active && playheadX > 0.5 {
                        let playedRect = CGRect(
                            x: 0,
                            y: rulerH,
                            width: min(playheadX, size.width),
                            height: max(0, size.height - rulerH)
                        )
                        context.fill(
                            Path(playedRect),
                            with: .color(Color.primary.opacity(scheme == .dark ? 0.035 : 0.025))
                        )
                    }

                    // 4. Vocal lane waveform (with visual alignment shift clipped to lane bounds)
                    Self.drawLane(
                        in: &context,
                        rect: vocalLaneRect,
                        envelope: vocalEnvelope,
                        tint: vocalTint,
                        muted: vocalMuted,
                        shiftX: vocalShiftRatio * size.width,
                        playheadX: playheadX,
                        active: active,
                        scheme: scheme
                    )

                    // 5. Lane separator & BGM lane waveform
                    if hasBgm {
                        context.fill(
                            Path(CGRect(x: 0, y: bgmLaneRect.minY - 0.5, width: size.width, height: 1)),
                            with: .color(SingeePalette.cardBorder(scheme))
                        )

                        Self.drawLane(
                            in: &context,
                            rect: bgmLaneRect,
                            envelope: bgmEnvelope,
                            tint: SingeePalette.bgmAccent,
                            muted: bgmMuted,
                            shiftX: 0,
                            playheadX: playheadX,
                            active: active,
                            scheme: scheme
                        )
                    }

                    // 6. Playhead vertical bar + DAW downward pointer at ruler edge (keeps 00:00 unobstructed)
                    if active {
                        let clampedX = min(max(playheadX, 1), max(1, size.width - 1))
                        let playheadColor: Color = isDragging
                            ? SingeePalette.vocalAccent
                            : (scheme == .dark ? Color.white.opacity(0.95) : Color.primary.opacity(0.88))

                        let stemRect = CGRect(
                            x: clampedX - 0.9,
                            y: rulerH,
                            width: 1.8,
                            height: max(0, size.height - rulerH)
                        )
                        context.fill(Path(stemRect), with: .color(playheadColor))

                        let capHalfW: CGFloat = isDragging || isHovering ? 5.0 : 4.2
                        let capCenterX = min(max(clampedX, capHalfW + 0.5), max(capHalfW + 0.5, size.width - capHalfW - 0.5))
                        var pointer = Path()
                        pointer.move(to: CGPoint(x: capCenterX - capHalfW, y: rulerH - 5.5))
                        pointer.addLine(to: CGPoint(x: capCenterX + capHalfW, y: rulerH - 5.5))
                        pointer.addLine(to: CGPoint(x: capCenterX + capHalfW, y: rulerH - 2.0))
                        pointer.addLine(to: CGPoint(x: capCenterX, y: rulerH + 3.0))
                        pointer.addLine(to: CGPoint(x: capCenterX - capHalfW, y: rulerH - 2.0))
                        pointer.closeSubpath()
                        context.fill(pointer, with: .color(playheadColor))
                    }
                }
                .allowsHitTesting(false)

                // Floating non-interactive lane labels & alignment badge
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: rulerH)

                    HStack(alignment: .top) {
                        laneBadge(
                            title: isComparingDry
                                ? L10n.tr("shared.waveform.dry_compare")
                                : (vocalMuted ? L10n.tr("shared.waveform.vocal_muted") : L10n.tr("shared.waveform.vocal")),
                            tint: vocalTint,
                            muted: vocalMuted
                        )
                        Spacer(minLength: 4)
                        if abs(safeOffsetMs) >= 0.5 {
                            Text(Self.formatOffsetMs(safeOffsetMs))
                                .font(.system(size: compact ? 9 : 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    SingeePalette.cardBackground(scheme).opacity(scheme == .dark ? 0.82 : 0.90),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(SingeePalette.cardBorder(scheme), lineWidth: 0.75)
                                )
                        }
                    }
                    .padding(compact ? 4 : 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    if hasBgm {
                        HStack(alignment: .top) {
                            laneBadge(
                                title: bgmMuted ? L10n.tr("shared.waveform.bgm_muted") : L10n.tr("shared.waveform.bgm"),
                                tint: SingeePalette.bgmAccent,
                                muted: bgmMuted
                            )
                            Spacer(minLength: 0)
                        }
                        .padding(compact ? 4 : 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            #if os(macOS)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { gesture in
                        guard active else { return }
                        let target = Self.time(forX: gesture.location.x, width: width, duration: safeDuration)
                        isDragging = true
                        dragTime = target
                        onScrub(target)
                    }
                    .onEnded { gesture in
                        guard active else { return }
                        let target = Self.time(forX: gesture.location.x, width: width, duration: safeDuration)
                        dragTime = target
                        onCommit(target)
                        isDragging = false
                    }
            )
            #elseif os(iOS)
            .overlay {
                IOSHorizontalScrubOverlay(
                    isEnabled: active,
                    onScrubBegan: { x, overlayWidth in
                        let target = Self.time(forX: x, width: overlayWidth, duration: safeDuration)
                        isDragging = true
                        dragTime = target
                        onScrub(target)
                    },
                    onScrubChanged: { x, overlayWidth in
                        let target = Self.time(forX: x, width: overlayWidth, duration: safeDuration)
                        isDragging = true
                        dragTime = target
                        onScrub(target)
                    },
                    onScrubEnded: { x, overlayWidth in
                        defer { isDragging = false }
                        let target = Self.time(forX: x, width: overlayWidth, duration: safeDuration)
                        dragTime = target
                        onCommit(target)
                    },
                    onTap: { x, overlayWidth, _ in
                        let target = Self.time(forX: x, width: overlayWidth, duration: safeDuration)
                        dragTime = target
                        onScrub(target)
                        onCommit(target)
                    }
                )
            }
            #endif
            .onHover { hovering in
                isHovering = hovering
            }
        }
        .frame(height: totalHeight)
        .background(SingeePalette.stageBackground(scheme), in: shape)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isDragging
                    ? Color.accentColor.opacity(0.45)
                    : SingeePalette.cardBorder(scheme),
                lineWidth: 1
            )
        )
        .opacity(isEnabled ? 1.0 : 0.6)
        .accessibilityRepresentation {
            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { newValue in
                        guard active else { return }
                        let clamped = min(max(newValue.isFinite ? newValue : 0, 0), safeDuration)
                        dragTime = clamped
                        onCommit(clamped)
                    }
                ),
                in: 0...sliderMax
            )
            .disabled(!active)
            .optionalTimelineAccessibilityIdentifier(seekAccessibilityId)
            .accessibilityLabel(L10n.tr("shared.waveform.playback_progress"))
        }
        .task(id: vocalTaskKey) {
            guard let url = vocalURL else {
                vocalEnvelope = []
                return
            }
            let loaded = await WaveformEnvelopeCache.shared.envelope(for: url, bucketCount: buckets)
            if !Task.isCancelled {
                vocalEnvelope = loaded
            }
        }
        .task(id: bgmTaskKey) {
            guard let url = bgmURL else {
                bgmEnvelope = []
                return
            }
            let loaded = await WaveformEnvelopeCache.shared.envelope(for: url, bucketCount: buckets)
            if !Task.isCancelled {
                bgmEnvelope = loaded
            }
        }
    }

    private func laneBadge(title: String, tint: Color, muted: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tint.opacity(muted ? 0.35 : 0.92))
                .frame(width: 5.5, height: 5.5)
            Text(title)
                .font(.system(size: compact ? 9.5 : 10.5, weight: .medium))
                .foregroundStyle(muted ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            SingeePalette.cardBackground(colorScheme).opacity(colorScheme == .dark ? 0.80 : 0.88),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 0.75)
        )
    }

    private static func drawLane(
        in context: inout GraphicsContext,
        rect: CGRect,
        envelope: [Float],
        tint: Color,
        muted: Bool,
        shiftX: CGFloat,
        playheadX: CGFloat,
        active: Bool,
        scheme: ColorScheme
    ) {
        guard rect.width > 0, rect.height > 0 else { return }

        context.drawLayer { layer in
            layer.clip(to: Path(rect))

            let midY = rect.midY
            let axisRect = CGRect(x: rect.minX, y: midY - 0.5, width: rect.width, height: 1)
            layer.fill(
                Path(axisRect),
                with: .color(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
            )

            let count = envelope.count
            guard count > 0 else { return }

            let step = rect.width / CGFloat(count)
            let barWidth = max(1.2, min(3.2, step * 0.68))
            let maxHalfHeight = max(2, (rect.height - 10) / 2)

            let playedAlpha: Double = muted ? 0.28 : 0.90
            let unplayedAlpha: Double = muted ? 0.14 : 0.32

            for idx in 0..<count {
                let barX = rect.minX + CGFloat(idx) * step + (step - barWidth) / 2 + shiftX
                if barX + barWidth < rect.minX || barX > rect.maxX {
                    continue
                }

                let rawSample = envelope[idx]
                let peak = rawSample.isFinite ? Double(min(max(rawSample, 0), 1)) : 0
                let shaped = sqrt(peak)
                let halfHeight = max(1.0, CGFloat(shaped) * maxHalfHeight)
                let barRect = CGRect(
                    x: barX,
                    y: midY - halfHeight,
                    width: barWidth,
                    height: halfHeight * 2
                )

                let barCenterX = barX + barWidth / 2
                let isPlayed = active && barCenterX <= playheadX
                let alpha = isPlayed ? playedAlpha : unplayedAlpha

                layer.fill(
                    Path(roundedRect: barRect, cornerRadius: barWidth / 2),
                    with: .color(tint.opacity(alpha))
                )
            }
        }
    }

    private static func time(forX x: CGFloat, width: CGFloat, duration: Double) -> Double {
        let ratio = min(max(Double(x / max(width, 1)), 0), 1)
        return ratio * duration
    }

    private static func rulerIntervalSeconds(duration: Double, width: CGFloat) -> Double {
        let candidates: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        for step in candidates {
            let spacing = (step / max(duration, 0.1)) * Double(width)
            if spacing >= 58 {
                return step
            }
        }
        return 600
    }

    private static func formatClock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private static func formatOffsetMs(_ offsetMs: Double) -> String {
        let rounded = Int(offsetMs.rounded())
        let signed = rounded > 0 ? "+\(rounded)" : "\(rounded)"
        return L10n.fmt("shared.waveform.offset_ms", signed)
    }
}
