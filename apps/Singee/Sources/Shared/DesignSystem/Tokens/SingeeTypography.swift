// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Semantic typography roles for shell and stage views.
enum SingeeTextRole: CaseIterable, Sendable {
    case screenTitle
    case sectionTitle
    case body
    case bodyEmphasized
    case caption
    case captionEmphasized
    case footnote
    case stageLabel
    case stageValue
    case heroTimer
}

/// Applies `@ScaledMetric`-backed stage typography.
///
/// Must always be wrapped in an outer `.dynamicTypeSize(...DynamicTypeSize.xxLarge)` so its
/// `@ScaledMetric` properties resolve against the capped environment rather than an uncapped
/// accessibility size above it.
private struct SingeeCappedStageTextModifier: ViewModifier {
    let role: SingeeTextRole

    @ScaledMetric(relativeTo: .caption2) private var stageLabelSize: CGFloat = 10
    @ScaledMetric(relativeTo: .caption2) private var stageValueSize: CGFloat = 11
    #if os(iOS)
    @ScaledMetric(relativeTo: .largeTitle) private var heroTimerSize: CGFloat = 54
    #else
    @ScaledMetric(relativeTo: .largeTitle) private var heroTimerSize: CGFloat = 46
    #endif

    func body(content: Content) -> some View {
        switch role {
        case .stageLabel:
            content.font(.system(size: stageLabelSize, weight: .semibold))
        case .stageValue:
            content
                .font(.system(size: stageValueSize, weight: .medium))
                .monospacedDigit()
        case .heroTimer:
            content
                .font(.system(size: heroTimerSize, weight: .semibold, design: .rounded))
                .monospacedDigit()
        default:
            content
        }
    }
}

extension View {
    @ViewBuilder
    func singeeTextStyle(_ role: SingeeTextRole) -> some View {
        switch role {
        case .screenTitle:
            font(.title2.bold())
        case .sectionTitle:
            font(.headline)
        case .body:
            font(.body)
        case .bodyEmphasized:
            font(.body.weight(.semibold))
        case .caption:
            font(.caption)
        case .captionEmphasized:
            font(.caption.weight(.semibold))
        case .footnote:
            font(.footnote)
        case .stageLabel, .stageValue, .heroTimer:
            modifier(SingeeCappedStageTextModifier(role: role))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }
}
