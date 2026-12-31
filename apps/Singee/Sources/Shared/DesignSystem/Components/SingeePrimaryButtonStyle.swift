// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Primary filled button style matching `.borderedProminent` geometry with WCAG AA contrast
/// across both light (`#FFFFFF` on `#7C3AED`) and dark (`#14161C` on `#A78BFA`) modes.
struct SingeePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini: SingeeSpacing.s
        case .small: SingeeSpacing.m
        default: SingeeSpacing.l
        }
    }

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini: SingeeSpacing.xs
        case .small: SingeeSpacing.xs
        default: SingeeSpacing.s
        }
    }

    private var minHeight: CGFloat? {
        #if os(iOS)
        switch controlSize {
        case .mini, .small:
            return nil
        default:
            return SingeeSpacing.xxl + SingeeSpacing.m // 44pt
        }
        #else
        return nil
        #endif
    }

    func makeBody(configuration: Configuration) -> some View {
        let fillOpacity: Double = !isEnabled
            ? SingeeOpacity.disabled
            : (configuration.isPressed ? 0.85 : 1.0)

        configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(SingeeColor.onBrand.opacity(isEnabled ? 1.0 : SingeeOpacity.strong))
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(minHeight: minHeight)
            .background(
                SingeeColor.brand.opacity(fillOpacity),
                in: RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous))
            .animation(reduceMotion ? .none : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == SingeePrimaryButtonStyle {
    static var singeePrimary: SingeePrimaryButtonStyle {
        SingeePrimaryButtonStyle()
    }
}
