// SPDX-License-Identifier: Apache-2.0

import SingeeApple
import SwiftUI

/// Persistent inline banner for a recoverable warning or error with an optional recovery action.
struct SingeeInlineIssue: View {
    let issue: SingeeIssue
    let onAction: (SingeeRecoveryAction) -> Void
    let onDismiss: (() -> Void)?
    let actionAccessibilityIdentifier: String?

    init(
        _ issue: SingeeIssue,
        actionAccessibilityIdentifier: String? = nil,
        onAction: @escaping (SingeeRecoveryAction) -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        self.issue = issue
        self.actionAccessibilityIdentifier = actionAccessibilityIdentifier
        self.onAction = onAction
        self.onDismiss = onDismiss
    }

    private var accentColor: Color {
        switch issue.severity {
        case .warning: SingeeColor.warningText
        case .error: SingeeColor.dangerText
        }
    }

    private var systemImage: String {
        switch issue.severity {
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SingeeRadius.medium, style: .continuous)

        VStack(alignment: .leading, spacing: SingeeSpacing.s) {
            HStack(alignment: .top, spacing: SingeeSpacing.s) {
                Image(systemName: systemImage)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(accentColor)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                    Text(issue.title)
                        .singeeTextStyle(.bodyEmphasized)
                        .foregroundStyle(.primary)

                    if let message = issue.message, !message.isEmpty {
                        Text(message)
                            .singeeTextStyle(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: SingeeSpacing.xs)

                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            #if os(iOS)
                            .frame(
                                minWidth: SingeeSpacing.xxl + SingeeSpacing.m,
                                minHeight: SingeeSpacing.xxl + SingeeSpacing.m
                            )
                            #else
                            .frame(minWidth: SingeeSpacing.xl, minHeight: SingeeSpacing.xl)
                            #endif
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("action.dismiss"))
                }
            }

            if let recovery = issue.recovery {
                #if os(iOS)
                let recoveryButton = Button {
                    onAction(recovery)
                } label: {
                    Text(recovery.title)
                        .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
                }
                .buttonStyle(.bordered)
                #else
                let recoveryButton = Button(recovery.title) {
                    onAction(recovery)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                #endif

                if let actionAccessibilityIdentifier {
                    recoveryButton.accessibilityIdentifier(actionAccessibilityIdentifier)
                } else {
                    recoveryButton
                }
            }
        }
        .padding(SingeeSpacing.m)
        .background(accentColor.opacity(SingeeOpacity.subtle), in: shape)
        .overlay(
            shape.strokeBorder(accentColor.opacity(SingeeOpacity.medium), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
    }
}
