// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Circular hardware-style record button style.
///
/// This is the sole button style permitted to use `SingeeColor.record`.
/// The inner fill morphs between a circle (idle) and a rounded square (recording)
/// so recording state is never communicated by color alone.
struct SingeeRecordButtonStyle: ButtonStyle {
    let isRecording: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(macOS)
    private static let outerDiameter: CGFloat = SingeeSpacing.xxl + SingeeSpacing.xl // 56pt (>= 44pt)
    private static let idleInnerDiameter: CGFloat = SingeeSpacing.xxl + SingeeSpacing.m // 44pt
    private static let activeInnerSide: CGFloat = SingeeSpacing.xl // 24pt
    private static let ringLineWidth: CGFloat = SingeeSpacing.xxs
    #else
    private static let outerDiameter: CGFloat = 68 // iOS 27 hardware shutter
    private static let idleInnerDiameter: CGFloat = 54
    private static let activeInnerSide: CGFloat = 26
    private static let ringLineWidth: CGFloat = 3.5
    #endif
    private static let pressScale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        let innerSize = isRecording ? Self.activeInnerSide : Self.idleInnerDiameter
        let innerCornerRadius = isRecording ? SingeeRadius.small : Self.idleInnerDiameter / 2
        let shape = RoundedRectangle(cornerRadius: innerCornerRadius, style: .continuous)

        ZStack {
            configuration.label
                .frame(width: 0, height: 0)
                .opacity(0)

            #if os(macOS)
            Circle()
                .strokeBorder(
                    SingeeColor.record.opacity(isEnabled ? SingeeOpacity.strong : SingeeOpacity.disabled),
                    lineWidth: Self.ringLineWidth
                )
            #else
            Circle()
                .strokeBorder(
                    SingeeColor.record.opacity(isEnabled ? SingeeOpacity.medium : SingeeOpacity.disabled),
                    lineWidth: Self.ringLineWidth
                )
            #endif

            shape
                .fill(SingeeColor.record.opacity(isEnabled ? 1.0 : SingeeOpacity.disabled))
                .frame(width: innerSize, height: innerSize)
        }
        .frame(width: Self.outerDiameter, height: Self.outerDiameter)
        .scaleEffect(configuration.isPressed && !reduceMotion ? Self.pressScale : 1.0)
        .opacity(configuration.isPressed && reduceMotion ? SingeeOpacity.strong : 1.0)
        .contentShape(Circle())
        .animation(reduceMotion ? .none : .snappy(duration: 0.22), value: isRecording)
        .animation(reduceMotion ? .none : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == SingeeRecordButtonStyle {
    static func singeeRecord(isRecording: Bool) -> SingeeRecordButtonStyle {
        SingeeRecordButtonStyle(isRecording: isRecording)
    }
}
