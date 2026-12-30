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
