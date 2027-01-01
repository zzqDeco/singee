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
    var trimStartSec: Double
    var trimEndSec: Double?
    var isTrimEditing: Bool
    var onChangeTrim: ((Double, Double) -> Void)?
    var onCommitTrim: ((Double, Double) -> Void)?
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var vocalEnvelope: [Float] = []
    @State private var bgmEnvelope: [Float] = []
    @State private var isDragging = false
    @State private var dragTime: Double = 0
    @State private var isHovering = false
    @State private var dragTrimStartBase: Double? = nil
    @State private var dragTrimEndBase: Double? = nil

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
        trimStartSec: Double = 0,
        trimEndSec: Double? = nil,
        isTrimEditing: Bool = false,
        onChangeTrim: ((Double, Double) -> Void)? = nil,
        onCommitTrim: ((Double, Double) -> Void)? = nil,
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
        self.trimStartSec = trimStartSec
        self.trimEndSec = trimEndSec
        self.isTrimEditing = isTrimEditing
        self.onChangeTrim = onChangeTrim
        self.onCommitTrim = onCommitTrim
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
        let vocalTint = isComparingDry ? SingeeColor.warning : SingeeColor.vocal
        let safeOffsetMs = alignmentOffsetMs.isFinite ? alignmentOffsetMs : 0
        // Matches SingeeAudio / MacMixPlayer (`vocalPosSec = timeline - offsetSec`):
        // negative offset plays vocal earlier (shifts vocal waveform LEFT),
        // positive offset delays vocal (shifts vocal waveform RIGHT).
        let vocalShiftRatio = CGFloat((safeOffsetMs / 1000.0) / max(safeDuration, 0.1))
        let scheme = colorScheme
        #if os(iOS)
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.iosInset, style: .continuous)
        #else
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.large, style: .continuous)
        #endif

        let vocalTaskKey = "\(Self.fileStamp(for: vocalURL))|\(buckets)"
        let bgmTaskKey = "\(Self.fileStamp(for: bgmURL))|\(buckets)"
        let minTrimSpan = min(0.25, max(safeDuration, 0.01))
        let effectiveTrimStart = active ? min(max(trimStartSec.isFinite ? trimStartSec : 0, 0), max(0, safeDuration - minTrimSpan)) : 0
        let rawTrimEnd = trimEndSec ?? safeDuration
        let effectiveTrimEnd = active ? min(max(rawTrimEnd.isFinite ? rawTrimEnd : safeDuration, min(safeDuration, effectiveTrimStart + minTrimSpan)), safeDuration) : safeDuration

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
            let hasVisualTrim = active && (isTrimEditing || effectiveTrimStart > 0.05 || effectiveTrimEnd < safeDuration - 0.05)
            let trimStartX = active ? CGFloat(effectiveTrimStart / safeDuration) * width : 0
            let trimEndX = active ? CGFloat(effectiveTrimEnd / safeDuration) * width : width

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    guard size.width > 0, size.height > 0 else { return }

                    // 1. Time ruler background & divider
                    let rulerRect = CGRect(x: 0, y: 0, width: size.width, height: rulerH)
                    #if os(iOS)
                    context.fill(
                        Path(rulerRect),
                        with: .color(SingeeColor.iosGroupedCard.opacity(0.45))
                    )
                    context.fill(
                        Path(CGRect(x: 0, y: rulerH - 0.75, width: size.width, height: 0.75)),
                        with: .color(SingeeColor.iosSeparator.opacity(0.28))
                    )
                    #else
                    context.fill(
                        Path(rulerRect),
                        with: .color(SingeeColor.stageInset.opacity(0.75))
                    )
                    context.fill(
                        Path(CGRect(x: 0, y: rulerH - 0.75, width: size.width, height: 0.75)),
                        with: .color(SingeeColor.stageBorder)
                    )
                    #endif

                    // 2. Smart ruler ticks & labels
                    if safeDuration > 0.01 {
                        let stepSec = Self.rulerIntervalSeconds(duration: safeDuration, width: size.width)
                        let tickColor = Color.primary.opacity(scheme == .dark ? 0.22 : 0.18)
                        let gridColor = Color.primary.opacity(scheme == .dark ? 0.045 : 0.04)
                        let labelColor = Color.secondary.opacity(0.85)
                        let labelFont = Font.system(size: 9, weight: .medium, design: .monospaced) // ds-allow: canvas timeline ruler tick label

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
                        #if os(iOS)
                        context.fill(
                            Path(CGRect(x: 0, y: bgmLaneRect.minY - 0.5, width: size.width, height: 0.75)),
                            with: .color(SingeeColor.iosSeparator.opacity(0.28))
                        )
                        #else
                        context.fill(
                            Path(CGRect(x: 0, y: bgmLaneRect.minY - 0.5, width: size.width, height: 1)),
                            with: .color(SingeeColor.stageBorder)
                        )
                        #endif

                        Self.drawLane(
                            in: &context,
                            rect: bgmLaneRect,
                            envelope: bgmEnvelope,
                            tint: SingeeColor.bgm,
                            muted: bgmMuted,
                            shiftX: 0,
                            playheadX: playheadX,
                            active: active,
                            scheme: scheme
                        )
                    }

                    // 5b. Non-destructive trim dimming outside [trimStart, trimEnd] + boundary brackets
                    if hasVisualTrim {
                        let maskColor = Color.black.opacity(scheme == .dark ? 0.52 : 0.30) // ds-allow: canvas dim mask outside non-destructive trim range
                        if trimStartX > 0.5 {
                            context.fill(
                                Path(CGRect(x: 0, y: rulerH, width: trimStartX, height: max(0, size.height - rulerH))),
                                with: .color(maskColor)
                            )
                        }
                        if trimEndX < size.width - 0.5 {
                            context.fill(
                                Path(CGRect(x: trimEndX, y: rulerH, width: max(0, size.width - trimEndX), height: max(0, size.height - rulerH))),
                                with: .color(maskColor)
                            )
                        }
                        let bracketColor = SingeeColor.warning
                        let borderW: CGFloat = isTrimEditing ? 2.5 : 1.5
                        context.fill(
                            Path(CGRect(x: max(0, trimStartX - borderW / 2), y: rulerH, width: borderW, height: max(0, size.height - rulerH))),
                            with: .color(bracketColor)
                        )
                        context.fill(
                            Path(CGRect(x: min(size.width - borderW, trimEndX - borderW / 2), y: rulerH, width: borderW, height: max(0, size.height - rulerH))),
                            with: .color(bracketColor)
                        )
                        if isTrimEditing {
                            let activeSpanW = max(0, trimEndX - trimStartX)
                            context.fill(
                                Path(CGRect(x: trimStartX, y: rulerH, width: activeSpanW, height: 2.0)),
                                with: .color(bracketColor.opacity(0.90))
                            )
                            context.fill(
                                Path(CGRect(x: trimStartX, y: size.height - 2.0, width: activeSpanW, height: 2.0)),
                                with: .color(bracketColor.opacity(0.90))
                            )
                        }
                    }

                    // 6. Playhead vertical bar + DAW downward pointer at ruler edge (keeps 00:00 unobstructed)
                    if active {
                        let clampedX = min(max(playheadX, 1), max(1, size.width - 1))
                        let playheadColor: Color = isDragging
                            ? SingeeColor.vocal
                            : (scheme == .dark ? Color.white : Color.primary)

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
                                : (vocalMuted ? L10n.tr("shared.waveform.vocal_muted") : L10n.tr("track.vocal")),
                            systemImage: isComparingDry ? "waveform.path" : (vocalMuted ? "mic.slash.fill" : "mic.fill"),
                            tint: vocalTint,
                            muted: vocalMuted
                        )
                        Spacer(minLength: SingeeSpacing.xs)
                        if abs(safeOffsetMs) >= 0.5 {
                            Text(Self.formatOffsetMs(safeOffsetMs))
                                .singeeTextStyle(.stageValue)
                                .monospacedDigit()
                                .lineLimit(1)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, SingeeSpacing.s)
                                .padding(.vertical, SingeeSpacing.xxs)
                                #if os(iOS)
                                .background(
                                    SingeeColor.iosGroupedCard.opacity(0.88),
                                    in: Capsule()
                                )
                                #else
                                .background(
                                    SingeeColor.stageSurface.opacity(scheme == .dark ? 0.82 : 0.90),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(SingeeColor.stageBorder, lineWidth: 0.75)
                                )
                                #endif
                        }
                    }
                    .padding(compact ? SingeeSpacing.xs : SingeeSpacing.s)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    if hasBgm {
                        HStack(alignment: .top) {
                            laneBadge(
                                title: bgmMuted ? L10n.tr("shared.waveform.bgm_muted") : L10n.tr("track.bgm"),
                                systemImage: bgmMuted ? "speaker.slash.fill" : "music.note",
                                tint: SingeeColor.bgm,
                                muted: bgmMuted
                            )
                            Spacer(minLength: 0)
                        }
                        .padding(compact ? SingeeSpacing.xs : SingeeSpacing.s)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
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
            .overlay(alignment: .topLeading) {
                if active && isTrimEditing && (onChangeTrim != nil || onCommitTrim != nil) {
                    #if os(iOS)
                    let handleW: CGFloat = 44
                    #else
                    let handleW: CGFloat = compact ? 22 : 18
                    #endif
                    let handleH = max(24, height - rulerH)
                    ZStack(alignment: .topLeading) {
                        // Start trim handle
                        trimHandlePill(isStart: true, height: handleH, currentSec: effectiveTrimStart)
                            .frame(width: handleW, height: handleH)
                            .position(
                                x: min(max(trimStartX + handleW * 0.25, handleW * 0.5), width - handleW * 0.5),
                                y: rulerH + handleH * 0.5
                            )
                            .accessibilityAdjustableAction { direction in
                                let step = direction == .increment ? 0.5 : -0.5
                                let nextStart = min(max(effectiveTrimStart + step, 0), max(0, effectiveTrimEnd - minTrimSpan))
                                onCommitTrim?(nextStart, effectiveTrimEnd)
                            }
                            .gesture(
                                DragGesture(minimumDistance: 0, coordinateSpace: .named("trim-track"))
                                    .onChanged { value in
                                        let base = dragTrimStartBase ?? effectiveTrimStart
                                        if dragTrimStartBase == nil { dragTrimStartBase = base }
                                        let deltaSec = Double(value.translation.width / max(width, 1)) * safeDuration
                                        let nextStart = min(max(base + deltaSec, 0), max(0, effectiveTrimEnd - minTrimSpan))
                                        onChangeTrim?(nextStart, effectiveTrimEnd)
                                    }
                                    .onEnded { value in
                                        let base = dragTrimStartBase ?? effectiveTrimStart
                                        dragTrimStartBase = nil
                                        let deltaSec = Double(value.translation.width / max(width, 1)) * safeDuration
                                        let nextStart = min(max(base + deltaSec, 0), max(0, effectiveTrimEnd - minTrimSpan))
                                        onCommitTrim?(nextStart, effectiveTrimEnd)
                                    }
                            )

                        // End trim handle
                        trimHandlePill(isStart: false, height: handleH, currentSec: effectiveTrimEnd)
                            .frame(width: handleW, height: handleH)
                            .position(
                                x: min(max(trimEndX - handleW * 0.25, handleW * 0.5), width - handleW * 0.5),
                                y: rulerH + handleH * 0.5
                            )
                            .accessibilityAdjustableAction { direction in
                                let step = direction == .increment ? 0.5 : -0.5
                                let nextEnd = min(max(effectiveTrimEnd + step, min(safeDuration, effectiveTrimStart + minTrimSpan)), safeDuration)
                                onCommitTrim?(effectiveTrimStart, nextEnd)
                            }
                            .gesture(
                                DragGesture(minimumDistance: 0, coordinateSpace: .named("trim-track"))
                                    .onChanged { value in
                                        let base = dragTrimEndBase ?? effectiveTrimEnd
                                        if dragTrimEndBase == nil { dragTrimEndBase = base }
                                        let deltaSec = Double(value.translation.width / max(width, 1)) * safeDuration
                                        let nextEnd = min(max(base + deltaSec, min(safeDuration, effectiveTrimStart + minTrimSpan)), safeDuration)
                                        onChangeTrim?(effectiveTrimStart, nextEnd)
                                    }
                                    .onEnded { value in
                                        let base = dragTrimEndBase ?? effectiveTrimEnd
                                        dragTrimEndBase = nil
                                        let deltaSec = Double(value.translation.width / max(width, 1)) * safeDuration
                                        let nextEnd = min(max(base + deltaSec, min(safeDuration, effectiveTrimStart + minTrimSpan)), safeDuration)
                                        onCommitTrim?(effectiveTrimStart, nextEnd)
                                    }
                            )
                    }
                    .coordinateSpace(name: "trim-track")
                }
            }
        }
        .frame(height: totalHeight)
        #if os(iOS)
        .background(SingeeColor.iosSubtleFill, in: shape)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isDragging ? SingeeColor.brand.opacity(SingeeOpacity.strong) : Color.clear,
                lineWidth: isDragging ? 1.5 : 0
            )
        )
        #else
        .background(SingeeColor.stageCanvas, in: shape)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isDragging
                    ? SingeeColor.brand.opacity(SingeeOpacity.strong)
                    : SingeeColor.stageBorder,
                lineWidth: 1
            )
        )
        #endif
        .opacity(isEnabled ? 1.0 : SingeeOpacity.strong)
        .accessibilityRepresentation {
            VStack {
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
                .accessibilityValue("\(Self.formatClock(displayedTime)) / \(Self.formatClock(safeDuration))")

                if active && isTrimEditing && (onChangeTrim != nil || onCommitTrim != nil) {
                    Slider(
                        value: Binding(
                            get: { effectiveTrimStart },
                            set: { newStart in
                                let clamped = min(max(newStart.isFinite ? newStart : 0, 0), max(0, effectiveTrimEnd - minTrimSpan))
                                onCommitTrim?(clamped, effectiveTrimEnd)
                            }
                        ),
                        in: 0...sliderMax
                    )
                    .accessibilityLabel(L10n.tr("shared.trim.start_label"))
                    .accessibilityValue(Self.formatClock(effectiveTrimStart))

                    Slider(
                        value: Binding(
                            get: { effectiveTrimEnd },
                            set: { newEnd in
                                let clamped = min(max(newEnd.isFinite ? newEnd : safeDuration, min(safeDuration, effectiveTrimStart + minTrimSpan)), safeDuration)
                                onCommitTrim?(effectiveTrimStart, clamped)
                            }
                        ),
                        in: 0...sliderMax
                    )
                    .accessibilityLabel(L10n.tr("shared.trim.end_label"))
                    .accessibilityValue(Self.formatClock(effectiveTrimEnd))
                }
            }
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

    private func trimHandlePill(isStart: Bool, height: CGFloat, currentSec: Double) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: SingeeRadius.small, style: .continuous)
                .fill(SingeeColor.warning)
                .frame(width: compact ? 14 : 12, height: min(height - 6, 46))
                .shadow(color: colorScheme == .dark ? .clear : SingeeColor.stageBorder, radius: 2, y: 1)
            VStack(spacing: SingeeSpacing.xxs) {
                Capsule().fill(SingeeColor.onWarning).frame(width: 2.2, height: 10)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr(isStart ? "shared.trim.start_label" : "shared.trim.end_label"))
        .accessibilityValue(Self.formatClock(currentSec))
    }

    private func laneBadge(title: String, systemImage: String, tint: Color, muted: Bool) -> some View {
        HStack(spacing: SingeeSpacing.xs) {
            Image(systemName: systemImage)
                .singeeTextStyle(.stageLabel)
                .foregroundStyle(tint.opacity(muted ? SingeeOpacity.disabled : 0.92))
                .accessibilityHidden(true)
            Text(title)
                .singeeTextStyle(.stageLabel)
                .foregroundStyle(muted ? HierarchicalShapeStyle.tertiary : HierarchicalShapeStyle.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, SingeeSpacing.s)
        .padding(.vertical, SingeeSpacing.xxs)
        #if os(iOS)
        .background(
            SingeeColor.iosGroupedCard.opacity(0.88),
            in: Capsule()
        )
        #else
        .background(
            SingeeColor.stageSurface.opacity(colorScheme == .dark ? 0.80 : 0.88),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(SingeeColor.stageBorder, lineWidth: 0.75)
        )
        #endif
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .combine)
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

    private static func fileStamp(for url: URL?) -> String {
        guard let url else { return "" }
        let path = url.path(percentEncoded: false)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return path
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtimeNs: Int64 = if let date = attrs[.modificationDate] as? Date {
            Int64((date.timeIntervalSince1970 * 1_000_000_000.0).rounded())
        } else {
            0
        }
        return "\(path)|\(size)|\(mtimeNs)"
    }

    private static func formatOffsetMs(_ offsetMs: Double) -> String {
        let rounded = Int(offsetMs.rounded())
        let signed = rounded > 0 ? "+\(rounded)" : "\(rounded)"
        return L10n.fmt("shared.waveform.offset_ms", signed)
    }
}
