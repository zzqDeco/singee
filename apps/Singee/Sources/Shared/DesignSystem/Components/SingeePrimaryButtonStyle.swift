// SPDX-License-Identifier: Apache-2.0

import SwiftUI

private enum SingeeButtonGeometry {
    static func horizontalPadding(for controlSize: ControlSize) -> CGFloat {
        switch controlSize {
        case .mini: SingeeSpacing.s
        case .small: SingeeSpacing.m
        default: SingeeSpacing.l
        }
    }

    static func verticalPadding(for controlSize: ControlSize) -> CGFloat {
        #if os(macOS)
        switch controlSize {
        case .mini: SingeeSpacing.xxs
        case .small, .regular: SingeeSpacing.xs
        default: SingeeSpacing.s
        }
        #else
        switch controlSize {
        case .mini: SingeeSpacing.xxs
        case .small, .regular: SingeeSpacing.xs
        default: SingeeSpacing.xs
        }
        #endif
    }

    static func minHeight(for controlSize: ControlSize) -> CGFloat? {
        #if os(macOS)
        switch controlSize {
        case .mini: 22
        case .small: 28
        case .regular: 32
        default: 36
        }
        #else
        switch controlSize {
        case .mini:
            return 32
        case .small:
            return 38
        default:
            return SingeeSpacing.xxl + SingeeSpacing.m // 44pt
        }
        #endif
    }

    static func labelFont(for controlSize: ControlSize, weight: Font.Weight) -> Font {
        #if os(macOS)
        switch controlSize {
        case .mini, .small: .caption.weight(weight)
        case .regular: .callout.weight(weight)
        default: .body.weight(weight)
        }
        #else
        switch controlSize {
        case .mini: .caption2.weight(weight)
        case .small: .caption.weight(weight)
        default: .subheadline.weight(weight)
        }
        #endif
    }
}

/// Primary filled button style matching `.singeeSecondary` geometry with WCAG AA contrast
/// across both light (`#FFFFFF` on `#7C3AED`) and dark (`#14161C` on `#A78BFA`) modes.
struct SingeePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let fillOpacity: Double = !isEnabled
            ? SingeeOpacity.disabled
            : (configuration.isPressed ? 0.85 : 1.0)
        #if os(macOS)
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
        let lineLimit = 1
        #else
        let shape = Capsule()
        let lineLimit = dynamicTypeSize.isAccessibilitySize ? 2 : 1
        #endif

        configuration.label
            .lineLimit(lineLimit)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.85)
            .font(SingeeButtonGeometry.labelFont(for: controlSize, weight: .semibold))
            .foregroundStyle(SingeeColor.onBrand.opacity(isEnabled ? 1.0 : SingeeOpacity.strong))
            .padding(.horizontal, SingeeButtonGeometry.horizontalPadding(for: controlSize))
            .padding(.vertical, SingeeButtonGeometry.verticalPadding(for: controlSize))
            .frame(minHeight: SingeeButtonGeometry.minHeight(for: controlSize))
            .background(SingeeColor.brand.opacity(fillOpacity), in: shape)
            #if os(iOS)
            .overlay(
                shape.strokeBorder(
                    Color.white.opacity(isEnabled ? 0.22 : 0.08),
                    lineWidth: 0.75
                )
            )
            #endif
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
            .contentShape(shape)
            .animation(reduceMotion ? .none : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct SingeeSecondaryButtonBody<Label: View>: View {
    let label: Label
    let isPressed: Bool
    let isActive: Bool
    let isDestructive: Bool
    let tint: Color
    let activeForeground: Color?

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let resolvedActiveFg = activeForeground ?? tint
        let fgColor: Color = if isActive {
            resolvedActiveFg.opacity(isEnabled ? 1.0 : SingeeOpacity.disabled)
        } else if isDestructive {
            SingeeColor.dangerText.opacity(isEnabled ? 1.0 : SingeeOpacity.disabled)
        } else {
            Color.primary.opacity(isEnabled ? 1.0 : SingeeOpacity.disabled)
        }

        #if os(macOS)
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
        let fillColor: Color = if isActive {
            tint.opacity(isPressed ? SingeeOpacity.medium : SingeeOpacity.muted)
        } else if isPressed {
            Color.primary.opacity(SingeeOpacity.muted)
        } else if isHovered && isEnabled {
            Color.primary.opacity(SingeeOpacity.subtle)
        } else {
            SingeeColor.stageInset
        }
        let strokeColor: Color = if isActive {
            tint.opacity(isEnabled ? SingeeOpacity.medium : SingeeOpacity.muted)
        } else {
            SingeeColor.stageBorder
        }
        let lineLimit = 1
        #else
        let shape = Capsule()
        let fillColor: Color = if isActive {
            tint.opacity(isPressed ? SingeeOpacity.medium : SingeeOpacity.muted)
        } else if isDestructive {
            SingeeColor.danger.opacity(isPressed ? SingeeOpacity.muted : SingeeOpacity.subtle)
        } else if isPressed {
            Color.primary.opacity(SingeeOpacity.muted)
        } else {
            SingeeColor.iosPillFill
        }
        let lineLimit = dynamicTypeSize.isAccessibilitySize ? 2 : 1
        #endif

        label
            .lineLimit(lineLimit)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.85)
            .font(SingeeButtonGeometry.labelFont(for: controlSize, weight: isActive ? .semibold : .medium))
            .foregroundStyle(fgColor)
            .padding(.horizontal, SingeeButtonGeometry.horizontalPadding(for: controlSize))
            .padding(.vertical, SingeeButtonGeometry.verticalPadding(for: controlSize))
            .frame(minHeight: SingeeButtonGeometry.minHeight(for: controlSize))
            .background(fillColor, in: shape)
            #if os(macOS)
            .overlay(shape.strokeBorder(strokeColor, lineWidth: 1))
            #endif
            .scaleEffect(isPressed && !reduceMotion ? 0.98 : 1.0)
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(reduceMotion ? .none : .easeOut(duration: 0.12), value: isPressed)
    }
}

/// Secondary studio button style sharing identical heights and corner radii with
/// `SingeePrimaryButtonStyle` across all `ControlSize` values, with optional active toggle state.
struct SingeeSecondaryButtonStyle: ButtonStyle {
    var isActive: Bool = false
    var isDestructive: Bool = false
    var tint: Color = SingeeColor.brand
    var activeForeground: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        SingeeSecondaryButtonBody(
            label: configuration.label,
            isPressed: configuration.isPressed,
            isActive: isActive,
            isDestructive: isDestructive,
            tint: tint,
            activeForeground: activeForeground
        )
    }
}

extension ButtonStyle where Self == SingeePrimaryButtonStyle {
    static var singeePrimary: SingeePrimaryButtonStyle {
        SingeePrimaryButtonStyle()
    }
}

extension ButtonStyle where Self == SingeeSecondaryButtonStyle {
    static var singeeSecondary: SingeeSecondaryButtonStyle {
        SingeeSecondaryButtonStyle()
    }

    static func singeeSecondary(
        isActive: Bool = false,
        tint: Color = SingeeColor.brand,
        activeForeground: Color? = nil,
        isDestructive: Bool = false
    ) -> SingeeSecondaryButtonStyle {
        SingeeSecondaryButtonStyle(
            isActive: isActive,
            isDestructive: isDestructive,
            tint: tint,
            activeForeground: activeForeground
        )
    }
}
