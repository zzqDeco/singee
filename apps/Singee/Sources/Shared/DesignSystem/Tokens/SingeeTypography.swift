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

private struct SingeeTextStyleModifier: ViewModifier {
    let role: SingeeTextRole

    @ScaledMetric(relativeTo: .caption2) private var stageLabelSize: CGFloat = 10
    @ScaledMetric(relativeTo: .caption2) private var stageValueSize: CGFloat = 11
    @ScaledMetric(relativeTo: .largeTitle) private var heroTimerSize: CGFloat = 46

    func body(content: Content) -> some View {
        switch role {
        case .screenTitle:
            content.font(.title2.bold())
        case .sectionTitle:
            content.font(.headline)
        case .body:
            content.font(.body)
        case .bodyEmphasized:
            content.font(.body.weight(.semibold))
        case .caption:
            content.font(.caption)
        case .captionEmphasized:
            content.font(.caption.weight(.semibold))
        case .footnote:
            content.font(.footnote)
        case .stageLabel:
            content
                .font(.system(size: stageLabelSize, weight: .semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        case .stageValue:
            content
                .font(.system(size: stageValueSize, weight: .medium))
                .monospacedDigit()
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        case .heroTimer:
            content
                .font(.system(size: heroTimerSize, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }
}

extension View {
    func singeeTextStyle(_ role: SingeeTextRole) -> some View {
        modifier(SingeeTextStyleModifier(role: role))
    }
}
