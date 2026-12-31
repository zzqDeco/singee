// SPDX-License-Identifier: Apache-2.0

import SwiftUI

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
}
