// SPDX-License-Identifier: Apache-2.0

import SingeeApple
import SwiftUI

/// Progressive-disclosure drawer for advanced editor parameters.
struct SingeeDisclosureDrawer<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        _ title: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self._isExpanded = isExpanded
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    isExpanded.toggle()
                } else {
                    withAnimation(.snappy(duration: 0.25)) {
                        isExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: SingeeSpacing.s) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)

                    Text(title)
                        .singeeTextStyle(.bodyEmphasized)
                        .foregroundStyle(.primary)

                    Spacer(minLength: SingeeSpacing.s)
                }
                .padding(.vertical, SingeeSpacing.s)
                #if os(iOS)
                .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(L10n.tr(isExpanded ? "action.disclosure.expanded" : "action.disclosure.collapsed"))

            if isExpanded {
                content
                    .padding(.top, SingeeSpacing.s)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}
