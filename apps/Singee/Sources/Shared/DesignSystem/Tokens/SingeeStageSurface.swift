// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Surface treatments reserved for the audio stage (waveform, meters, faders, piano roll).
enum SingeeStageSurfaceStyle: Sendable {
    case card
    case inset
}

private struct SingeeStageSurfaceModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let style: SingeeStageSurfaceStyle
    let paddingOverride: CGFloat?

    private var cornerRadius: CGFloat {
        #if os(macOS)
        switch style {
        case .card: SingeeRadius.large
        case .inset: SingeeRadius.medium
        }
        #else
        switch style {
        case .card: SingeeRadius.iosCard
        case .inset: SingeeRadius.iosInset
        }
        #endif
    }

    private var resolvedPadding: CGFloat {
        if let paddingOverride {
            return paddingOverride
        }
        #if os(macOS)
        switch style {
        case .card: return SingeeSpacing.m
        case .inset: return SingeeSpacing.s
        }
        #else
        switch style {
        case .card: return SingeeSpacing.l
        case .inset: return SingeeSpacing.m
        }
        #endif
    }

    private var fillColor: Color {
        #if os(macOS)
        switch style {
        case .card: SingeeColor.stageSurface
        case .inset: SingeeColor.stageInset
        }
        #else
        switch style {
        case .card: SingeeColor.iosGroupedCard
        case .inset: SingeeColor.iosSubtleFill
        }
        #endif
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if os(macOS)
        content
            .padding(resolvedPadding)
            .background(fillColor, in: shape)
            .overlay(
                shape.strokeBorder(SingeeColor.stageBorder, lineWidth: 1)
            )
            .shadow(
                color: style == .card && colorScheme == .light
                    ? SingeeColor.stageBorder
                    : Color.clear,
                radius: style == .card && colorScheme == .light ? 6 : 0,
                x: 0,
                y: style == .card && colorScheme == .light ? 2 : 0
            )
        #else
        content
            .padding(resolvedPadding)
            .background(fillColor, in: shape)
        #endif
    }
}

extension View {
    func singeeStageSurface(
        _ style: SingeeStageSurfaceStyle = .card,
        padding: CGFloat? = nil
    ) -> some View {
        modifier(SingeeStageSurfaceModifier(style: style, paddingOverride: padding))
    }
}
