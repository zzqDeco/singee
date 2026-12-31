// SPDX-License-Identifier: Apache-2.0

import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Semantic color tokens backed by Asset Catalog colorsets and system semantic colors.
enum SingeeColor {
    static let brand: Color = .accentColor
    static let onBrand = Color("OnBrand")
    static let onWarning = Color("OnWarning")

    static let vocal = Color("Vocal")
    static let vocalText = Color("VocalText")
    static let bgm = Color("Bgm")
    static let bgmText = Color("BgmText")

    static let record: Color = .red
    static let danger: Color = .red
    static let dangerText = Color("DangerText")
    static let success: Color = .green
    static let successText = Color("SuccessText")
    static let warning: Color = .orange
    static let warningText = Color("WarningText")

    // Stage-only surfaces (never use in outer app shell).
    static let stageCanvas = Color("StageCanvas")
    static let stageSurface = Color("StageSurface")
    static let stageInset = Color("StageInset")
    static let stageBorder = Color("StageBorder")
    static let stageDivider = Color("StageDivider")

    #if os(iOS)
    // Native iOS 27 grouped surfaces and soft fills (match Settings / Projects system chrome).
    static let iosGroupedCanvas = Color(uiColor: .systemGroupedBackground)
    static let iosGroupedCard = Color(uiColor: .secondarySystemGroupedBackground)
    static let iosGroupedInset = Color(uiColor: .tertiarySystemGroupedBackground)
    static let iosPillFill = Color(uiColor: .tertiarySystemFill)
    static let iosSubtleFill = Color(uiColor: .quaternarySystemFill)
    static let iosSeparator = Color(uiColor: .separator)
    #endif
}
