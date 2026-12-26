// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import SingeeApple
import SwiftUI

/// Native click-and-drag playback scrubber backed by `DragGesture(minimumDistance: 0)`
/// so clicking anywhere on the track immediately jumps to that position without snapping back.
struct PlaybackScrubberBar: View {
    let currentTime: Double
    let duration: Double
    let isEnabled: Bool
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void

    @State private var isDragging = false
    @State private var isHovering = false
    @State private var dragTime: Double = 0

    var body: some View {
        let safeDuration = max(duration.isFinite ? duration : 0, 0)
        let sliderMax = max(safeDuration, 0.001)
        let active = isEnabled && safeDuration > 0.01
        let displayed = min(max(isDragging ? dragTime : (currentTime.isFinite ? currentTime : 0), 0), sliderMax)

        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let fraction: CGFloat = active ? CGFloat(min(max(displayed / safeDuration, 0), 1)) : 0
            let thumbSize: CGFloat = active && (isHovering || isDragging) ? 15 : 13
            let trackHeight: CGFloat = 5
            let usableWidth = max(width - thumbSize, 0)
            let thumbOffset = usableWidth * fraction
            let fillWidth = active ? max(trackHeight, thumbOffset + thumbSize / 2) : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(active ? 0.14 : 0.07))
                    .frame(height: trackHeight)

                if active {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: min(fillWidth, width), height: trackHeight)

                    Circle()
                        .fill(Color.white)
                        .frame(width: thumbSize, height: thumbSize)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    Color.accentColor.opacity(isDragging ? 0.85 : 0.35),
                                    lineWidth: isDragging ? 1.5 : 1
                                )
                        )
                        .shadow(color: Color.black.opacity(0.22), radius: isDragging ? 3 : 1.5, y: 1)
                        .offset(x: thumbOffset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        guard active else { return }
                        let target = Self.time(forX: value.location.x, width: width, duration: safeDuration)
                        isDragging = true
                        dragTime = target
                        onScrub(target)
                    }
                    .onEnded { value in
                        guard active else { return }
                        let target = Self.time(forX: value.location.x, width: width, duration: safeDuration)
                        dragTime = target
                        onCommit(target)
                        isDragging = false
                    }
            )
            .onHover { hovering in
                isHovering = hovering
            }
        }
        .frame(height: 22)
        .animation(.easeOut(duration: 0.1), value: isHovering)
        .animation(.easeOut(duration: 0.1), value: isDragging)
        .accessibilityRepresentation {
            Slider(
                value: Binding(
                    get: { displayed },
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
            .accessibilityIdentifier("slider-seek")
            .accessibilityLabel(L10n.tr("mac.playback.scrubber_label"))
        }
    }

    private static func time(forX x: CGFloat, width: CGFloat, duration: Double) -> Double {
        let ratio = min(max(Double(x / max(width, 1)), 0), 1)
        return ratio * duration
    }
}
#endif
