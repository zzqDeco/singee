// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple
import SwiftUI

/// User-selectable color appearance for Singee (Clean Light, Studio Dark, or System).
enum SingeeAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    static let storageKey = "singee.ui.appearanceMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: L10n.tr("common.appearance.system")
        case .light: L10n.tr("common.appearance.light")
        case .dark: L10n.tr("common.appearance.dark")
        }
    }

    var iconName: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.stars.fill"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Deprecated compatibility wrapper forwarding to `SingeeColor`.
@available(*, deprecated, message: "Use SingeeColor / singeeStageSurface")
enum SingeePalette {
    static let vocalAccent: Color = SingeeColor.vocal
    static let bgmAccent: Color = SingeeColor.bgm
    static let okGreen: Color = SingeeColor.success
    static let warnAmber: Color = SingeeColor.warning
    static let dangerRed: Color = SingeeColor.danger

    static func canvasBackground(_ scheme: ColorScheme) -> Color {
        _ = scheme
        return SingeeColor.stageCanvas
    }

    static func stageBackground(_ scheme: ColorScheme) -> Color {
        _ = scheme
        return SingeeColor.stageCanvas
    }

    static func cardBackground(_ scheme: ColorScheme) -> Color {
        _ = scheme
        return SingeeColor.stageSurface
    }

    static func insetBackground(_ scheme: ColorScheme) -> Color {
        _ = scheme
        return SingeeColor.stageInset
    }

    static func cardBorder(_ scheme: ColorScheme) -> Color {
        _ = scheme
        return SingeeColor.stageBorder
    }
}

extension View {
    @available(*, deprecated, message: "Use SingeeColor / singeeStageSurface")
    func studioCard(cornerRadius: CGFloat = 14, padding: CGFloat = 14) -> some View {
        _ = cornerRadius
        return singeeStageSurface(.card, padding: padding)
    }

    @available(*, deprecated, message: "Use SingeeColor / singeeStageSurface")
    func studioInset(cornerRadius: CGFloat = 10, padding: CGFloat = 10) -> some View {
        _ = cornerRadius
        return singeeStageSurface(.inset, padding: padding)
    }
}
