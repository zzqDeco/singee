// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple

/// Shared UserDefaults keys for global studio preferences stored in Settings.
enum SingeePreferenceKeys {
    static let defaultPolishPreset = "singee.defaults.polishPreset"
    static let iosDefaultExportFormat = "singee.defaults.iosExportFormat"
    static let macDefaultExportFormat = "singee.defaults.macExportFormat"
    static let echoUseAIResidualCleanup = "singee.defaults.echoUseAIResidualCleanup"
}

/// User-selectable default auto-tune & vocal polish preset used by one-tap optimization.
enum SingeeDefaultPolishPreset: String, CaseIterable, Identifiable, Sendable {
    case natural = "natural"
    case popKtv = "pop_ktv"
    case studio = "studio"
    case warmFolk = "warm_folk"
    case lightElectro = "light_electro"

    static let storageKey = SingeePreferenceKeys.defaultPolishPreset

    var id: String { rawValue }

    var title: String {
        switch self {
        case .natural: L10n.tr("common.preset.natural")
        case .popKtv: L10n.tr("common.preset.pop_ktv")
        case .studio: L10n.tr("common.preset.studio")
        case .warmFolk: L10n.tr("common.preset.warm_folk")
        case .lightElectro: L10n.tr("common.preset.light_electro")
        }
    }
}
