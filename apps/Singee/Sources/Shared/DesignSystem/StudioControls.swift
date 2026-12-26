// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple
import SwiftUI

#if os(iOS)
import QuartzCore
import UIKit
#endif

private extension View {
    @ViewBuilder
    func optionalAccessibilityIdentifier(_ id: String?) -> some View {
        if let id, !id.isEmpty {
            self.accessibilityIdentifier(id)
        } else {
            self
        }
    }
}

#if os(iOS)
/// Directional UIKit gesture overlay for horizontal sliders and waveform scrubbers inside iOS
/// vertical `ScrollView`s. Yields vertical swipes (`|dy| >= |dx|`) immediately to the enclosing
/// scroll view while capturing horizontal scrubs and supporting instant single/double taps.
struct IOSHorizontalScrubOverlay: UIViewRepresentable {
    var isEnabled: Bool
    var onScrubBegan: @MainActor (CGFloat, CGFloat) -> Void
    var onScrubChanged: @MainActor (CGFloat, CGFloat) -> Void
    var onScrubEnded: @MainActor (CGFloat, CGFloat) -> Void
    var onTap: @MainActor (CGFloat, CGFloat, Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isMultipleTouchEnabled = false
        view.isAccessibilityElement = false

        let pan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePan(_:))
        )
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = context.coordinator
        pan.isEnabled = isEnabled
        view.addGestureRecognizer(pan)
        context.coordinator.panRecognizer = pan

        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tap.numberOfTapsRequired = 1
        tap.numberOfTouchesRequired = 1
        tap.cancelsTouchesInView = true
        tap.delegate = context.coordinator
        tap.isEnabled = isEnabled
        view.addGestureRecognizer(tap)
        context.coordinator.tapRecognizer = tap

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.panRecognizer?.isEnabled = isEnabled
        context.coordinator.tapRecognizer?.isEnabled = isEnabled
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: IOSHorizontalScrubOverlay
        weak var panRecognizer: UIPanGestureRecognizer?
        weak var tapRecognizer: UITapGestureRecognizer?
        private var lastPanX: CGFloat = 0
        private var lastTapTimestamp: CFTimeInterval = -1_000
        private var lastTapX: CGFloat = -1_000

        init(parent: IOSHorizontalScrubOverlay) {
            self.parent = parent
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.isEnabled, let view = gestureRecognizer.view else {
                return false
            }
            if gestureRecognizer === panRecognizer,
               let pan = gestureRecognizer as? UIPanGestureRecognizer
            {
                let translation = pan.translation(in: view)
                if abs(translation.x) + abs(translation.y) > 0.5 {
                    return abs(translation.x) > abs(translation.y)
                }
                let velocity = pan.velocity(in: view)
                return abs(velocity.x) > abs(velocity.y)
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard parent.isEnabled,
                  gestureRecognizer === panRecognizer,
                  otherGestureRecognizer !== panRecognizer,
                  otherGestureRecognizer is UIPanGestureRecognizer,
                  !(otherGestureRecognizer is UIScreenEdgePanGestureRecognizer),
                  let myView = gestureRecognizer.view,
                  let otherView = otherGestureRecognizer.view
            else {
                return false
            }
            return myView.isDescendant(of: otherView)
        }

        @objc
        func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard parent.isEnabled, let view = recognizer.view else { return }
            let width = max(view.bounds.width, 1)
            let x = recognizer.location(in: view).x
            switch recognizer.state {
            case .began:
                lastPanX = x
                lastTapTimestamp = -1_000
                lastTapX = -1_000
                parent.onScrubBegan(x, width)
            case .changed:
                lastPanX = x
                parent.onScrubChanged(x, width)
            case .ended:
                lastPanX = x
                parent.onScrubEnded(x, width)
            case .cancelled:
                parent.onScrubEnded(lastPanX, width)
            default:
                break
            }
        }

        @objc
        func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard parent.isEnabled, recognizer.state == .ended, let view = recognizer.view else {
                return
            }
            let width = max(view.bounds.width, 1)
            let x = recognizer.location(in: view).x
            let now = CACurrentMediaTime()
            let isDoubleTap = (now - lastTapTimestamp) <= 0.32 && abs(x - lastTapX) <= 22
            if isDoubleTap {
                lastTapTimestamp = -1_000
                lastTapX = -1_000
            } else {
                lastTapTimestamp = now
                lastTapX = x
            }
            parent.onTap(x, width, isDoubleTap)
        }
    }
}
#endif

/// Tactile studio fader slider with optional bipolar center-fill, detent snapping, double-click reset,
/// and a native `Slider` accessibility representation for macOS/iOS accessibility automation.
struct StudioFaderSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var defaultMark: Double?
    var snapEpsilon: Double
    var tint: Color
    var isEnabled: Bool
    var accessibilityId: String?
    var accessibilityTitle: String
    var onEditingEnded: ((Double) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isDragging = false
    @State private var isHovering = false
    #if os(macOS)
    @State private var lastTapDate: Date = .distantPast
    @State private var lastTapLocationX: CGFloat = -1000
    @State private var pendingDoubleTapReset = false
    #endif

    init(
        value: Binding<Double>,
        range: ClosedRange<Double>,
        defaultMark: Double? = 0.0,
        snapEpsilon: Double = 0.0,
        tint: Color = .accentColor,
        isEnabled: Bool = true,
        accessibilityId: String? = nil,
        accessibilityTitle: String = "",
        onEditingEnded: ((Double) -> Void)? = nil
    ) {
        self._value = value
        self.range = range
        self.defaultMark = defaultMark
        self.snapEpsilon = snapEpsilon
        self.tint = tint
        self.isEnabled = isEnabled
        self.accessibilityId = accessibilityId
        self.accessibilityTitle = accessibilityTitle
        self.onEditingEnded = onEditingEnded
    }

    var body: some View {
        let lower = range.lowerBound
        let upper = max(range.upperBound, lower + 1e-6)
        let span = upper - lower
        let safeRange = lower...upper
        let clampedValue = Self.clamp(value, to: safeRange)
        let valueFraction = CGFloat((clampedValue - lower) / span)

        let validMark: Double? = {
            guard let mark = defaultMark, mark.isFinite, mark >= lower, mark <= upper else {
                return nil
            }
            return mark
        }()

        let isBipolar: Bool = {
            guard let mark = validMark else { return false }
            return lower < 0 && mark > lower && mark < upper
        }()

        let trackHeight: CGFloat = 6
        let restingThumb: CGFloat = 15
        let activeThumb: CGFloat = 17
        let thumbSize: CGFloat = isEnabled && (isHovering || isDragging) ? activeThumb : restingThumb
        let inset = activeThumb / 2

        GeometryReader { proxy in
            let width = max(proxy.size.width, activeThumb)
            let usableWidth = max(width - activeThumb, 1)
            let valCenterX = inset + usableWidth * valueFraction

            ZStack(alignment: .leading) {
                // Recessed capsule track
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                Color.black.opacity(colorScheme == .dark ? 0.28 : 0.07),
                                lineWidth: 0.75
                            )
                    )
                    .frame(height: trackHeight)

                // Default mark hairline tick
                if let mark = validMark {
                    let markFraction = CGFloat((mark - lower) / span)
                    let markX = inset + usableWidth * markFraction
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.28 : 0.22))
                        .frame(width: 1.5, height: 11)
                        .offset(x: markX - 0.75)
                }

                // Active filled bar (bipolar center-fill when defaultMark is interior with negative lowerBound)
                if isBipolar, let mark = validMark {
                    let markFraction = CGFloat((mark - lower) / span)
                    let markX = inset + usableWidth * markFraction
                    let fillStart = min(markX, valCenterX)
                    let fillWidth = abs(valCenterX - markX)
                    if fillWidth > 0.5 {
                        Capsule()
                            .fill(tint.opacity(isEnabled ? 0.92 : 0.35))
                            .frame(width: fillWidth, height: trackHeight)
                            .offset(x: fillStart)
                    }
                } else {
                    let fillWidth = max(0, min(valCenterX, width))
                    if fillWidth > 0.5 {
                        Capsule()
                            .fill(tint.opacity(isEnabled ? 0.92 : 0.35))
                            .frame(width: fillWidth, height: trackHeight)
                    }
                }

                // Tactile white thumb
                Circle()
                    .fill(Color.white.opacity(isEnabled ? 1.0 : 0.72))
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isEnabled
                                    ? tint.opacity(isDragging ? 0.95 : (isHovering ? 0.65 : 0.38))
                                    : Color.primary.opacity(0.18),
                                lineWidth: isDragging ? 1.8 : 1.1
                            )
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.22),
                        radius: isDragging ? 3.5 : 1.8,
                        x: 0,
                        y: 1
                    )
                    .offset(x: valCenterX - thumbSize / 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            #if os(macOS)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        let distance = hypot(gesture.translation.width, gesture.translation.height)
                        if !isDragging {
                            isDragging = true
                            let now = Date()
                            if validMark != nil,
                               now.timeIntervalSince(lastTapDate) <= 0.32,
                               abs(gesture.location.x - lastTapLocationX) <= 16
                            {
                                pendingDoubleTapReset = true
                                return
                            }
                            pendingDoubleTapReset = false
                        }

                        if pendingDoubleTapReset {
                            if distance < 4 {
                                return
                            }
                            pendingDoubleTapReset = false
                        }

                        let nextVal = Self.valueForLocationX(
                            gesture.location.x,
                            inset: inset,
                            usableWidth: usableWidth,
                            lower: lower,
                            span: span,
                            safeRange: safeRange,
                            mark: validMark,
                            snapEpsilon: snapEpsilon
                        )
                        value = nextVal
                    }
                    .onEnded { gesture in
                        defer {
                            isDragging = false
                            pendingDoubleTapReset = false
                        }
                        guard isEnabled else { return }
                        let distance = hypot(gesture.translation.width, gesture.translation.height)

                        if pendingDoubleTapReset, let mark = validMark, distance < 4 {
                            value = mark
                            lastTapDate = .distantPast
                            lastTapLocationX = -1000
                            onEditingEnded?(mark)
                            return
                        }

                        let finalVal = Self.valueForLocationX(
                            gesture.location.x,
                            inset: inset,
                            usableWidth: usableWidth,
                            lower: lower,
                            span: span,
                            safeRange: safeRange,
                            mark: validMark,
                            snapEpsilon: snapEpsilon
                        )
                        value = finalVal

                        if distance < 4 {
                            lastTapDate = Date()
                            lastTapLocationX = gesture.location.x
                        } else {
                            lastTapDate = .distantPast
                            lastTapLocationX = -1000
                        }

                        onEditingEnded?(finalVal)
                    }
            )
            #elseif os(iOS)
            .overlay {
                IOSHorizontalScrubOverlay(
                    isEnabled: isEnabled,
                    onScrubBegan: { x, overlayWidth in
                        let effectiveUsableWidth = max(max(overlayWidth, activeThumb) - activeThumb, 1)
                        isDragging = true
                        value = Self.valueForLocationX(
                            x,
                            inset: inset,
                            usableWidth: effectiveUsableWidth,
                            lower: lower,
                            span: span,
                            safeRange: safeRange,
                            mark: validMark,
                            snapEpsilon: snapEpsilon
                        )
                    },
                    onScrubChanged: { x, overlayWidth in
                        let effectiveUsableWidth = max(max(overlayWidth, activeThumb) - activeThumb, 1)
                        isDragging = true
                        value = Self.valueForLocationX(
                            x,
                            inset: inset,
                            usableWidth: effectiveUsableWidth,
                            lower: lower,
                            span: span,
                            safeRange: safeRange,
                            mark: validMark,
                            snapEpsilon: snapEpsilon
                        )
                    },
                    onScrubEnded: { x, overlayWidth in
                        defer { isDragging = false }
                        let effectiveUsableWidth = max(max(overlayWidth, activeThumb) - activeThumb, 1)
                        let finalVal = Self.valueForLocationX(
                            x,
                            inset: inset,
                            usableWidth: effectiveUsableWidth,
                            lower: lower,
                            span: span,
                            safeRange: safeRange,
                            mark: validMark,
                            snapEpsilon: snapEpsilon
                        )
                        value = finalVal
                        onEditingEnded?(finalVal)
                    },
                    onTap: { x, overlayWidth, isDoubleTap in
                        if isDoubleTap, let mark = validMark {
                            value = mark
                            onEditingEnded?(mark)
                            return
                        }
                        let effectiveUsableWidth = max(max(overlayWidth, activeThumb) - activeThumb, 1)
                        let finalVal = Self.valueForLocationX(
                            x,
                            inset: inset,
                            usableWidth: effectiveUsableWidth,
                            lower: lower,
                            span: span,
                            safeRange: safeRange,
                            mark: validMark,
                            snapEpsilon: snapEpsilon
                        )
                        value = finalVal
                        onEditingEnded?(finalVal)
                    }
                )
            }
            #endif
            .onHover { hovering in
                isHovering = hovering
            }
        }
        .frame(height: 24)
        .opacity(isEnabled ? 1.0 : 0.55)
        .animation(.easeOut(duration: 0.1), value: isHovering)
        .animation(.easeOut(duration: 0.1), value: isDragging)
        .accessibilityRepresentation {
            Slider(
                value: Binding(
                    get: { Self.clamp(value, to: safeRange) },
                    set: { newValue in
                        guard isEnabled else { return }
                        let clamped = Self.clamp(newValue, to: safeRange)
                        let snapped = Self.snap(clamped, to: validMark, epsilon: snapEpsilon)
                        value = snapped
                        onEditingEnded?(snapped)
                    }
                ),
                in: safeRange
            )
            .disabled(!isEnabled)
            .accessibilityLabel(accessibilityTitle)
            .optionalAccessibilityIdentifier(accessibilityId)
        }
    }

    private static func clamp(_ raw: Double, to bounds: ClosedRange<Double>) -> Double {
        guard raw.isFinite else { return bounds.lowerBound }
        return min(max(raw, bounds.lowerBound), bounds.upperBound)
    }

    private static func snap(_ raw: Double, to mark: Double?, epsilon: Double) -> Double {
        if let mark, epsilon > 0, abs(raw - mark) <= epsilon {
            return mark
        }
        return raw
    }

    private static func valueForLocationX(
        _ x: CGFloat,
        inset: CGFloat,
        usableWidth: CGFloat,
        lower: Double,
        span: Double,
        safeRange: ClosedRange<Double>,
        mark: Double?,
        snapEpsilon: Double
    ) -> Double {
        let fraction = min(max(Double((x - inset) / max(usableWidth, 1)), 0), 1)
        let raw = lower + fraction * span
        return snap(clamp(raw, to: safeRange), to: mark, epsilon: snapEpsilon)
    }
}

/// 36-segment perceptual (-54..0 dB) broadcast peak + RMS meter with peak-hold and CLIP badge.
struct SegmentedPeakMeter: View {
    let level: Float
    let peakHold: Float
    var rms: Float
    var clipped: Bool
    var accent: Color
    var showScaleLabels: Bool

    @Environment(\.colorScheme) private var colorScheme

    private static let segmentCount = 36
    private static let floorDb: Double = -54.0

    init(
        level: Float,
        peakHold: Float,
        rms: Float = 0,
        clipped: Bool = false,
        accent: Color = SingeePalette.vocalAccent,
        showScaleLabels: Bool = false
    ) {
        self.level = level
        self.peakHold = peakHold
        self.rms = rms
        self.clipped = clipped
        self.accent = accent
        self.showScaleLabels = showScaleLabels
    }

    var body: some View {
        let scheme = colorScheme
        let peakNorm = Self.normalized(level)
        let rmsNorm = Self.normalized(rms)
        let holdNorm = Self.normalized(peakHold)
        let hasRms = rms.isFinite && rms > 0.0001

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Canvas { context, size in
                    let count = Self.segmentCount
                    guard count > 0, size.width > 0, size.height > 0 else { return }

                    let gap: CGFloat = size.width >= 160 ? 2.0 : 1.25
                    let segWidth = max(1.0, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
                    let cornerRadius = min(2.0, segWidth * 0.45)

                    let peakSegs = peakNorm > 0.002
                        ? min(count, max(1, Int((peakNorm * Double(count)).rounded())))
                        : 0
                    let rmsSegs = rmsNorm > 0.002
                        ? min(peakSegs, max(1, Int((rmsNorm * Double(count)).rounded())))
                        : 0
                    let holdSeg = holdNorm > 0.015
                        ? min(count - 1, max(0, Int((holdNorm * Double(count)).rounded(.down))))
                        : -1

                    let inactiveColor = Color.primary.opacity(scheme == .dark ? 0.09 : 0.07)

                    for i in 0..<count {
                        let x = CGFloat(i) * (segWidth + gap)
                        let rect = CGRect(x: x, y: 0, width: segWidth, height: size.height)
                        let path = Path(roundedRect: rect, cornerRadius: cornerRadius)

                        let segDb = Self.floorDb + ((Double(i) + 0.5) / Double(count)) * (-Self.floorDb)
                        let bandColor = Self.bandColor(forDb: segDb)

                        if i < peakSegs {
                            let isTransientTail = hasRms && i >= rmsSegs
                            let opacity = isTransientTail ? 0.55 : 0.96
                            context.fill(path, with: .color(bandColor.opacity(opacity)))
                        } else if i == holdSeg {
                            let holdColor = (clipped || segDb >= -3.0) ? SingeePalette.dangerRed : bandColor
                            context.fill(path, with: .color(holdColor.opacity(0.95)))
                        } else {
                            context.fill(path, with: .color(inactiveColor))
                        }
                    }
                }
                .frame(height: 11)

                Text("CLIP")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(clipped ? Color.white : Color.secondary.opacity(0.75))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        clipped
                            ? SingeePalette.dangerRed
                            : Color.primary.opacity(scheme == .dark ? 0.08 : 0.06),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                clipped ? Color.clear : SingeePalette.cardBorder(scheme),
                                lineWidth: 0.75
                            )
                    )
                    .help(clipped ? L10n.tr("shared.meter.clip_help") : L10n.tr("shared.meter.normal_help"))
            }

            if showScaleLabels {
                HStack(spacing: 8) {
                    GeometryReader { proxy in
                        let width = proxy.size.width
                        let x36 = width * CGFloat((-36.0 - Self.floorDb) / -Self.floorDb)
                        let x18 = width * CGFloat((-18.0 - Self.floorDb) / -Self.floorDb)
                        let rawX6 = width * CGFloat((-6.0 - Self.floorDb) / -Self.floorDb)
                        let x6 = min(rawX6, max(x18 + 20, width - 34))

                        ZStack(alignment: .leading) {
                            Text("-36")
                                .position(x: x36, y: 5.5)
                            Text("-18")
                                .position(x: x18, y: 5.5)
                            Text("-6")
                                .position(x: x6, y: 5.5)
                            HStack {
                                Spacer(minLength: 0)
                                Text("0 dB")
                            }
                        }
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                    .frame(height: 11)

                    // Match trailing CLIP badge width cleanly so scale ticks align with meter segments.
                    Text("CLIP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("shared.meter.accessibility_label"))
        .accessibilityValue(clipped ? L10n.tr("shared.meter.clipped") : Self.accessibilityDbText(level))
    }

    private static func bandColor(forDb db: Double) -> Color {
        if db < -12.0 {
            return SingeePalette.okGreen
        } else if db < -3.0 {
            return SingeePalette.warnAmber
        } else {
            return SingeePalette.dangerRed
        }
    }

    private static func normalized(_ linear: Float) -> Double {
        guard linear.isFinite, linear > 0.0001 else { return 0 }
        let clamped = min(Double(linear), 1.0)
        let db = 20.0 * log10(clamped)
        let norm = (db - floorDb) / -floorDb
        return min(max(norm, 0), 1)
    }

    private static func accessibilityDbText(_ linear: Float) -> String {
        guard linear.isFinite, linear > 0.0001 else { return L10n.tr("shared.meter.silent") }
        let db = 20.0 * log10(min(Double(linear), 1.0))
        return L10n.fmt("shared.meter.db_value", String(format: "%.0f", db))
    }
}

/// Compact recessed segmented capsule switch with animated active pill.
struct SlidingCapsuleSwitch<Option: Hashable & Sendable>: View {
    let options: [(title: String, value: Option)]
    @Binding var selection: Option
    var accent: Color
    var isEnabled: Bool
    var accessibilityId: String?

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var pillNamespace

    init(
        options: [(title: String, value: Option)],
        selection: Binding<Option>,
        accent: Color = .accentColor,
        isEnabled: Bool = true,
        accessibilityId: String? = nil
    ) {
        self.options = options
        self._selection = selection
        self.accent = accent
        self.isEnabled = isEnabled
        self.accessibilityId = accessibilityId
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = selection == option.value
                Button {
                    guard isEnabled, selection != option.value else { return }
                    withAnimation(.snappy(duration: 0.16)) {
                        selection = option.value
                    }
                } label: {
                    Text(option.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .foregroundStyle(isSelected ? accent : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(SingeePalette.cardBackground(colorScheme))
                                    .overlay(
                                        Capsule()
                                            .fill(accent.opacity(colorScheme == .dark ? 0.11 : 0.06))
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                accent.opacity(colorScheme == .dark ? 0.34 : 0.22),
                                                lineWidth: 1
                                            )
                                    )
                                    .shadow(
                                        color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.07),
                                        radius: 2.5,
                                        x: 0,
                                        y: 1
                                    )
                                    .matchedGeometryEffect(id: "sliding-capsule-active", in: pillNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(SingeePalette.insetBackground(colorScheme), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
        )
        .opacity(isEnabled ? 1.0 : 0.55)
        .animation(.snappy(duration: 0.16), value: selection)
        .optionalAccessibilityIdentifier(accessibilityId)
    }
}

/// 3-stage AI processing progress bar (remove vocals -> vocal denoise -> tune & balance) with cancel button.
struct AIStageStepperBar: View {
    let activeStageIndex: Int
    let progress: Double?
    let statusText: String
    var cancelAccessibilityId: String?
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    private static var steps: [(number: Int, title: String)] {
        [
            (1, L10n.tr("shared.ai_stage.remove_vocals")),
            (2, L10n.tr("shared.ai_stage.denoise_vocal")),
            (3, L10n.tr("shared.ai_stage.tune_and_balance")),
        ]
    }

    init(
        activeStageIndex: Int,
        progress: Double?,
        statusText: String,
        cancelAccessibilityId: String? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.activeStageIndex = activeStageIndex
        self.progress = progress
        self.statusText = statusText
        self.cancelAccessibilityId = cancelAccessibilityId
        self.onCancel = onCancel
    }

    var body: some View {
        let clampedProgress: Double? = {
            guard let p = progress, p.isFinite else { return nil }
            return min(max(p, 0), 1)
        }()

        let currentSteps = Self.steps

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(Array(currentSteps.enumerated()), id: \.offset) { idx, step in
                    stepPill(index: idx, number: step.number, title: step.title)
                    if idx < currentSteps.count - 1 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(
                                idx < activeStageIndex
                                    ? SingeePalette.okGreen.opacity(0.8)
                                    : Color.secondary.opacity(0.45)
                            )
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(statusText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let p = clampedProgress {
                            Spacer(minLength: 4)
                            Text("\(Int((p * 100).rounded()))%")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let p = clampedProgress {
                        GeometryReader { proxy in
                            let fillWidth = max(p > 0 ? 4 : 0, proxy.size.width * CGFloat(p))
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [SingeePalette.bgmAccent, Color.accentColor],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: min(fillWidth, proxy.size.width))
                                    .animation(.easeOut(duration: 0.2), value: p)
                            }
                        }
                        .frame(height: 5)
                    } else {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L10n.tr("shared.ai_stage.preparing"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(L10n.tr("common.cancel")) {
                    onCancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .optionalAccessibilityIdentifier(cancelAccessibilityId)
            }
        }
        .studioInset(cornerRadius: 12, padding: 12)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
    }

    @ViewBuilder
    private func stepPill(index: Int, number: Int, title: String) -> some View {
        let isCompleted = index < activeStageIndex
        let isActive = index == activeStageIndex

        HStack(spacing: 5) {
            if isCompleted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SingeePalette.okGreen)
            } else if isActive {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                    .scaleEffect(isPulsing && !reduceMotion ? 1.25 : 0.85)
                    .opacity(isPulsing && !reduceMotion ? 1.0 : 0.55)
            } else {
                Text("\(number)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07),
                        in: Circle()
                    )
            }

            Text(isCompleted || isActive ? "\(number) \(title)" : title)
                .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                .foregroundStyle(
                    isCompleted
                        ? SingeePalette.okGreen
                        : (isActive ? Color.primary : Color.secondary)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            pillBackground(isCompleted: isCompleted, isActive: isActive),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    pillBorder(isCompleted: isCompleted, isActive: isActive),
                    lineWidth: 1
                )
        )
    }

    private func pillBackground(isCompleted: Bool, isActive: Bool) -> Color {
        if isCompleted {
            return SingeePalette.okGreen.opacity(colorScheme == .dark ? 0.16 : 0.11)
        } else if isActive {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)
        } else {
            return SingeePalette.cardBackground(colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.75)
        }
    }

    private func pillBorder(isCompleted: Bool, isActive: Bool) -> Color {
        if isCompleted {
            return SingeePalette.okGreen.opacity(0.32)
        } else if isActive {
            return Color.accentColor.opacity(0.45)
        } else {
            return SingeePalette.cardBorder(colorScheme)
        }
    }
}
