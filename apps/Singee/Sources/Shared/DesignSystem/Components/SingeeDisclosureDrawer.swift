// SPDX-License-Identifier: Apache-2.0

import SingeeApple
import SwiftUI

/// Progressive-disclosure drawer for advanced editor parameters.
struct SingeeDisclosureDrawer<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    let accessibilityIdentifier: String?
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @State private var isHovered = false
    #endif

    init(
        _ title: String,
        isExpanded: Binding<Bool>,
        accessibilityIdentifier: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self._isExpanded = isExpanded
        self.accessibilityIdentifier = accessibilityIdentifier
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggleButton

            if isExpanded {
                content
                    .padding(.top, SingeeSpacing.s)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private var toggleButton: some View {
        let button = Button {
            if reduceMotion {
                isExpanded.toggle()
            } else {
                withAnimation(.snappy(duration: 0.25)) {
                    isExpanded.toggle()
                }
            }
        } label: {
            #if os(macOS)
            HStack(spacing: SingeeSpacing.xs) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(isExpanded || isHovered ? .primary : .secondary)
                    .frame(width: 10, alignment: .leading)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)

                Text(title)
                    .singeeTextStyle(.captionEmphasized)
                    .foregroundStyle(isExpanded || isHovered ? .primary : .secondary)

                Spacer(minLength: SingeeSpacing.s)
            }
            .padding(.vertical, SingeeSpacing.xs)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
            }
            #else
            HStack(spacing: SingeeSpacing.s) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(isExpanded ? .primary : .secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)

                Text(title)
                    .singeeTextStyle(.captionEmphasized)
                    .foregroundStyle(isExpanded ? .primary : .secondary)

                Spacer(minLength: SingeeSpacing.s)
            }
            .padding(.vertical, SingeeSpacing.xs)
            .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
            .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityValue(L10n.tr(isExpanded ? "action.disclosure.expanded" : "action.disclosure.collapsed"))

        if let accessibilityIdentifier {
            button.accessibilityIdentifier(accessibilityIdentifier)
        } else {
            button
        }
    }
}
