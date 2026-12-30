// SPDX-License-Identifier: Apache-2.0

import SingeeApple
import SwiftUI

private struct SingeeToastHostModifier: ViewModifier {
    let center: SingeeFeedbackCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast = center.toast {
                    SingeeToastPill(toast: toast)
                        .padding(.horizontal, SingeeSpacing.l)
                        .padding(.bottom, SingeeSpacing.l)
                        .allowsHitTesting(false)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .move(edge: .bottom).combined(with: .opacity)
                        )
                }
            }
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.28),
                value: center.toast
            )
    }
}

private struct SingeeToastPill: View {
    let toast: SingeeToast

    private var iconName: String {
        switch toast.kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        }
    }

    private var iconColor: Color {
        switch toast.kind {
        case .info: SingeeColor.brand
        case .success: SingeeColor.success
        }
    }

    var body: some View {
        HStack(spacing: SingeeSpacing.s) {
            Image(systemName: iconName)
                .font(.body.weight(.semibold))
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)

            Text(toast.message)
                .singeeTextStyle(.captionEmphasized)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, SingeeSpacing.m)
        .padding(.vertical, SingeeSpacing.s)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(SingeeOpacity.subtle), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

private struct SingeeFatalAlertHostModifier: ViewModifier {
    @Bindable var center: SingeeFeedbackCenter

    func body(content: Content) -> some View {
        content
            .alert(item: $center.fatal) { alert in
                Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    dismissButton: .default(Text(L10n.tr("feedback.alert.ok")))
                )
            }
    }
}

extension View {
    func singeeToastHost(_ center: SingeeFeedbackCenter) -> some View {
        modifier(SingeeToastHostModifier(center: center))
    }

    func singeeFatalAlertHost(_ center: SingeeFeedbackCenter) -> some View {
        modifier(SingeeFatalAlertHostModifier(center: center))
    }
}
