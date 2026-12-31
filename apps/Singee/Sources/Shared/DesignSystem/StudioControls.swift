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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

        #if os(iOS)
        let trackHeight: CGFloat = 10
        let restingThumbW: CGFloat = 26
        let restingThumbH: CGFloat = 18
        let activeThumbW: CGFloat = 28
        let activeThumbH: CGFloat = 20
        let thumbWidth: CGFloat = isEnabled && isDragging ? activeThumbW : restingThumbW
        let thumbHeight: CGFloat = isEnabled && isDragging ? activeThumbH : restingThumbH
        let inset = activeThumbW / 2
        #else
        let trackHeight: CGFloat = 6
        let restingThumb: CGFloat = 15
        let activeThumb: CGFloat = 17
        let thumbSize: CGFloat = isEnabled && (isHovering || isDragging) ? activeThumb : restingThumb
        let inset = activeThumb / 2
        #endif

        GeometryReader { proxy in
            #if os(iOS)
            let width = max(proxy.size.width, activeThumbW)
            let usableWidth = max(width - activeThumbW, 1)
            #else
            let width = max(proxy.size.width, activeThumb)
            let usableWidth = max(width - activeThumb, 1)
            #endif
            let valCenterX = inset + usableWidth * valueFraction

            ZStack(alignment: .leading) {
                #if os(iOS)
                // iOS 27 fluid borderless capsule track
                Capsule()
                    .fill(SingeeColor.iosPillFill)
                    .frame(height: trackHeight)

                // Default mark hairline tick
                if let mark = validMark {
                    let markFraction = CGFloat((mark - lower) / span)
                    let markX = inset + usableWidth * markFraction
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? SingeeOpacity.medium : SingeeOpacity.muted))
                        .frame(width: 2, height: trackHeight)
                        .offset(x: markX - 1)
                }
                #else
                // Recessed capsule track
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? SingeeOpacity.muted : SingeeOpacity.subtle))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                SingeeColor.stageBorder,
                                lineWidth: 0.75
                            )
                    )
                    .frame(height: trackHeight)

                // Default mark hairline tick
                if let mark = validMark {
                    let markFraction = CGFloat((mark - lower) / span)
                    let markX = inset + usableWidth * markFraction
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? SingeeOpacity.medium : SingeeOpacity.muted))
                        .frame(width: 1.5, height: 11)
                        .offset(x: markX - 0.75)
                }
                #endif

                // Active filled bar (bipolar center-fill when defaultMark is interior with negative lowerBound)
                if isBipolar, let mark = validMark {
                    let markFraction = CGFloat((mark - lower) / span)
                    let markX = inset + usableWidth * markFraction
                    let fillStart = min(markX, valCenterX)
                    let fillWidth = abs(valCenterX - markX)
                    if fillWidth > 0.5 {
                        Capsule()
                            .fill(tint.opacity(isEnabled ? 0.92 : SingeeOpacity.disabled))
                            .frame(width: fillWidth, height: trackHeight)
                            .offset(x: fillStart)
                    }
                } else {
                    let fillWidth = max(0, min(valCenterX, width))
                    if fillWidth > 0.5 {
                        Capsule()
                            .fill(tint.opacity(isEnabled ? 0.92 : SingeeOpacity.disabled))
                            .frame(width: fillWidth, height: trackHeight)
                    }
                }

                #if os(iOS)
                // iOS 27 fluid white pill thumb
                Capsule()
                    .fill(Color.white)
                    .opacity(isEnabled ? 1.0 : SingeeOpacity.strong)
                    .frame(width: thumbWidth, height: thumbHeight)
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                Color.primary.opacity(colorScheme == .dark ? 0.0 : SingeeOpacity.subtle),
                                lineWidth: 0.5
                            )
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? SingeeOpacity.strong : SingeeOpacity.muted), // ds-allow: iOS 27 fluid pill thumb elevation shadow
                        radius: isDragging ? 4.5 : 2.5,
                        x: 0,
                        y: 1
                    )
                    .offset(x: valCenterX - thumbWidth / 2)
                #else
                // Tactile white thumb
                Circle()
                    .fill(Color.white)
                    .opacity(isEnabled ? 1.0 : SingeeOpacity.strong)
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isEnabled
                                    ? tint.opacity(isDragging ? 0.95 : (isHovering ? SingeeOpacity.strong : SingeeOpacity.disabled))
                                    : Color.primary.opacity(SingeeOpacity.muted),
                                lineWidth: isDragging ? 1.8 : 1.1
                            )
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? SingeeOpacity.strong : SingeeOpacity.muted), // ds-allow: tactile fader knob elevation shadow
                        radius: isDragging ? 3.5 : 1.8,
                        x: 0,
                        y: 1
                    )
                    .offset(x: valCenterX - thumbSize / 2)
                #endif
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
                        let effectiveUsableWidth = max(max(overlayWidth, activeThumbW) - activeThumbW, 1)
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
                        let effectiveUsableWidth = max(max(overlayWidth, activeThumbW) - activeThumbW, 1)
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
                        let effectiveUsableWidth = max(max(overlayWidth, activeThumbW) - activeThumbW, 1)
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
                        let effectiveUsableWidth = max(max(overlayWidth, activeThumbW) - activeThumbW, 1)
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
        #if os(iOS)
        .frame(height: 44)
        #else
        .frame(height: 24)
        #endif
        .opacity(isEnabled ? 1.0 : SingeeOpacity.strong)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: isHovering)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: isDragging)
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
            .accessibilityValue(Self.formattedAccessibilityValue(clampedValue, span: span))
            .accessibilityAdjustableAction { direction in
                guard isEnabled else { return }
                let step = span / 20.0
                let delta: Double
                switch direction {
                case .increment:
                    delta = step
                case .decrement:
                    delta = -step
                @unknown default:
                    return
                }
                let next = Self.snap(
                    Self.clamp(value + delta, to: safeRange),
                    to: validMark,
                    epsilon: snapEpsilon
                )
                value = next
                onEditingEnded?(next)
            }
            .optionalAccessibilityIdentifier(accessibilityId)
        }
    }

    private static func formattedAccessibilityValue(_ raw: Double, span: Double) -> String {
        if span >= 20 {
            return String(format: "%.0f", raw)
        } else if span >= 2 {
            return String(format: "%.1f", raw)
        } else {
            return String(format: "%.2f", raw)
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

/// Compact recessed segmented capsule switch with animated active pill.
struct SlidingCapsuleSwitch<Option: Hashable & Sendable>: View {
    let options: [(title: String, value: Option)]
    @Binding var selection: Option
    var accent: Color
    var isEnabled: Bool
    var accessibilityId: String?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        HStack(spacing: SingeeSpacing.xxs) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = selection == option.value
                Button {
                    guard isEnabled, selection != option.value else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.16)) {
                        selection = option.value
                    }
                } label: {
                    Text(option.title)
                        .singeeTextStyle(isSelected ? .captionEmphasized : .caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .foregroundStyle(isSelected ? accent : Color.secondary)
                        .frame(maxWidth: .infinity)
                        #if os(iOS)
                        .frame(minHeight: 44)
                        #endif
                        .padding(.horizontal, SingeeSpacing.m)
                        .padding(.vertical, SingeeSpacing.xs)
                        .background {
                            if isSelected {
                                #if os(macOS)
                                Capsule()
                                    .fill(SingeeColor.stageSurface)
                                    .overlay(
                                        Capsule()
                                            .fill(accent.opacity(colorScheme == .dark ? SingeeOpacity.muted : SingeeOpacity.subtle))
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                accent.opacity(colorScheme == .dark ? SingeeOpacity.medium : SingeeOpacity.muted),
                                                lineWidth: 1
                                            )
                                    )
                                    .shadow(
                                        color: colorScheme == .dark ? .clear : SingeeColor.stageBorder,
                                        radius: colorScheme == .dark ? 0 : 2.5,
                                        x: 0,
                                        y: colorScheme == .dark ? 0 : 1
                                    )
                                    .matchedGeometryEffect(id: "sliding-capsule-active", in: pillNamespace)
                                #else
                                Capsule()
                                    .fill(SingeeColor.iosGroupedCard)
                                    .shadow(
                                        color: Color.black.opacity(colorScheme == .dark ? SingeeOpacity.muted : SingeeOpacity.subtle), // ds-allow: iOS 27 segmented pill elevation shadow
                                        radius: 3,
                                        x: 0,
                                        y: 1
                                    )
                                    .matchedGeometryEffect(id: "sliding-capsule-active", in: pillNamespace)
                                #endif
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        #if os(macOS)
        .padding(SingeeSpacing.xxs)
        .background(SingeeColor.stageInset, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SingeeColor.stageBorder, lineWidth: 1)
        )
        #else
        .padding(SingeeSpacing.xs)
        .background(SingeeColor.iosPillFill, in: Capsule())
        #endif
        .opacity(isEnabled ? 1.0 : SingeeOpacity.strong)
        .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: selection)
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
            (1, L10n.tr("editor.accompaniment.remove_vocals")),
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

        VStack(alignment: .leading, spacing: SingeeSpacing.m) {
            HStack(spacing: SingeeSpacing.s) {
                ForEach(Array(currentSteps.enumerated()), id: \.offset) { idx, step in
                    stepPill(index: idx, number: step.number, title: step.title)
                    if idx < currentSteps.count - 1 {
                        Image(systemName: "chevron.right")
                            .singeeTextStyle(.stageLabel)
                            .foregroundStyle(
                                idx < activeStageIndex
                                    ? SingeeColor.success.opacity(0.8)
                                    : Color.secondary.opacity(SingeeOpacity.strong)
                            )
                            .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: SingeeSpacing.m) {
                VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
                    HStack(spacing: SingeeSpacing.s) {
                        Text(statusText)
                            .singeeTextStyle(.captionEmphasized)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let p = clampedProgress {
                            Spacer(minLength: SingeeSpacing.xs)
                            Text("\(Int((p * 100).rounded()))%")
                                .singeeTextStyle(.stageValue)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let p = clampedProgress {
                        GeometryReader { proxy in
                            let fillWidth = max(p > 0 ? 4 : 0, proxy.size.width * CGFloat(p))
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(SingeeOpacity.subtle))
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [SingeeColor.brand.opacity(SingeeOpacity.strong), SingeeColor.brand],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: min(fillWidth, proxy.size.width))
                                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: p)
                            }
                        }
                        .frame(height: 5)
                    } else {
                        HStack(spacing: SingeeSpacing.s) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L10n.tr("shared.ai_stage.preparing"))
                                .singeeTextStyle(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(L10n.tr("action.cancel")) {
                    onCancel()
                }
                .buttonStyle(.singeeSecondary)
                .controlSize(.small)
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                #endif
                .optionalAccessibilityIdentifier(cancelAccessibilityId)
            }
        }
        .singeeStageSurface(.inset, padding: SingeeSpacing.m)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
        .onChange(of: reduceMotion) { _, newValue in
            if newValue {
                isPulsing = false
            } else {
                withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
        }
    }

    @ViewBuilder
    private func stepPill(index: Int, number: Int, title: String) -> some View {
        let isCompleted = index < activeStageIndex
        let isActive = index == activeStageIndex

        HStack(spacing: SingeeSpacing.xs) {
            if isCompleted {
                Image(systemName: "checkmark.circle.fill")
                    .singeeTextStyle(.stageLabel)
                    .foregroundStyle(SingeeColor.successText)
                    .accessibilityHidden(true)
            } else if isActive {
                Circle()
                    .fill(SingeeColor.brand)
                    .frame(width: 7, height: 7)
                    .scaleEffect(isPulsing && !reduceMotion ? 1.25 : 0.85)
                    .opacity(isPulsing && !reduceMotion ? 1.0 : SingeeOpacity.strong)
                    .accessibilityHidden(true)
            } else {
                Text("\(number)")
                    .singeeTextStyle(.stageLabel)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
                    .background(
                        Color.primary.opacity(SingeeOpacity.subtle),
                        in: Circle()
                    )
            }

            Text(isCompleted || isActive ? "\(number) \(title)" : title)
                .singeeTextStyle(.stageLabel)
                .monospacedDigit()
                .foregroundStyle(
                    isCompleted
                        ? SingeeColor.successText
                        : (isActive ? Color.primary : Color.secondary)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, SingeeSpacing.s)
        .padding(.vertical, SingeeSpacing.xs)
        .background(
            pillBackground(isCompleted: isCompleted, isActive: isActive),
            in: Capsule()
        )
        #if os(macOS)
        .overlay(
            Capsule()
                .strokeBorder(
                    pillBorder(isCompleted: isCompleted, isActive: isActive),
                    lineWidth: 1
                )
        )
        #endif
        .accessibilityElement(children: .combine)
    }

    private func pillBackground(isCompleted: Bool, isActive: Bool) -> Color {
        if isCompleted {
            return SingeeColor.success.opacity(colorScheme == .dark ? SingeeOpacity.muted : SingeeOpacity.subtle)
        } else if isActive {
            return SingeeColor.brand.opacity(colorScheme == .dark ? SingeeOpacity.muted : SingeeOpacity.subtle)
        } else {
            #if os(macOS)
            return SingeeColor.stageSurface.opacity(colorScheme == .dark ? SingeeOpacity.strong : 0.75)
            #else
            return SingeeColor.iosGroupedCard
            #endif
        }
    }

    private func pillBorder(isCompleted: Bool, isActive: Bool) -> Color {
        if isCompleted {
            return SingeeColor.success.opacity(SingeeOpacity.medium)
        } else if isActive {
            return SingeeColor.brand.opacity(SingeeOpacity.strong)
        } else {
            return SingeeColor.stageBorder
        }
    }
}
