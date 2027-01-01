// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Capsule status indicator pairing semantic color with an icon so meaning is never color-only.
struct SingeeStatusBadge: View {
    enum Kind: String, CaseIterable, Sendable {
        case neutral
        case brand
        case success
        case warning
        case danger
        case vocal
        case bgm

        var defaultSystemImage: String {
            switch self {
            case .neutral: "circle.fill"
            case .brand: "sparkles"
            case .success: "checkmark.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .danger: "xmark.octagon.fill"
            case .vocal: "mic.fill"
            case .bgm: "music.note"
            }
        }

        var iconColor: Color {
            switch self {
            case .neutral: .secondary
            case .brand: SingeeColor.brand
            case .success: SingeeColor.successText
            case .warning: SingeeColor.warningText
            case .danger: SingeeColor.dangerText
            case .vocal: SingeeColor.vocal
            case .bgm: SingeeColor.bgm
            }
        }

        var textColor: Color {
            switch self {
            case .neutral: .secondary
            case .brand: SingeeColor.brand
            case .success: SingeeColor.successText
            case .warning: SingeeColor.warningText
            case .danger: SingeeColor.dangerText
            case .vocal: SingeeColor.vocalText
            case .bgm: SingeeColor.bgmText
            }
        }

        var fillColor: Color {
            switch self {
            case .neutral: Color.primary.opacity(SingeeOpacity.subtle)
            case .brand: SingeeColor.brand.opacity(SingeeOpacity.subtle)
            case .success: SingeeColor.success.opacity(SingeeOpacity.subtle)
            case .warning: SingeeColor.warning.opacity(SingeeOpacity.subtle)
            case .danger: SingeeColor.danger.opacity(SingeeOpacity.subtle)
            case .vocal: SingeeColor.vocal.opacity(SingeeOpacity.subtle)
            case .bgm: SingeeColor.bgm.opacity(SingeeOpacity.subtle)
            }
        }
    }

    let text: String
    let kind: Kind
    let systemImage: String?

    init(_ text: String, kind: Kind, systemImage: String? = nil) {
        self.text = text
        self.kind = kind
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: SingeeSpacing.xs) {
            Image(systemName: systemImage ?? kind.defaultSystemImage)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(kind.iconColor)
                .accessibilityHidden(true)

            Text(text)
                .singeeTextStyle(.captionEmphasized)
                .monospacedDigit()
                .foregroundStyle(kind.textColor)
                .lineLimit(1)
        }
        .padding(.horizontal, SingeeSpacing.s)
        .padding(.vertical, SingeeSpacing.xs)
        #if os(macOS)
        .frame(minHeight: 24)
        .background(kind.fillColor, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(kind.iconColor.opacity(SingeeOpacity.muted), lineWidth: 1)
        )
        #else
        .background(kind.fillColor, in: Capsule())
        #endif
        .accessibilityElement(children: .combine)
    }
}
