// SPDX-License-Identifier: Apache-2.0

import SingeeApple
import SwiftUI

/// Primary confirmation or destructive action presented inside `SingeeSheetScaffold`.
struct SingeeSheetAction {
    let title: String
    let role: ButtonRole?
    let isEnabled: Bool
    let accessibilityIdentifier: String?
    let action: () -> Void

    init(
        _ title: String,
        role: ButtonRole? = nil,
        isEnabled: Bool = true,
        accessibilityIdentifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.role = role
        self.isEnabled = isEnabled
        self.accessibilityIdentifier = accessibilityIdentifier
        self.action = action
    }
}

/// Platform-native sheet chrome using `NavigationStack` with toolbar buttons on iOS
/// and a bottom action bar on macOS.
struct SingeeSheetScaffold<Content: View>: View {
    let title: String
    private let content: Content
    let primary: SingeeSheetAction?
    let onCancel: (() -> Void)?
    let cancelAccessibilityIdentifier: String?

    init(
        title: String,
        @ViewBuilder content: () -> Content,
        primary: SingeeSheetAction? = nil,
        onCancel: (() -> Void)? = nil,
        cancelAccessibilityIdentifier: String? = nil
    ) {
        self.title = title
        self.content = content()
        self.primary = primary
        self.onCancel = onCancel
        self.cancelAccessibilityIdentifier = cancelAccessibilityIdentifier
    }

    var body: some View {
        NavigationStack {
            #if os(iOS)
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if let onCancel {
                        ToolbarItem(placement: .cancellationAction) {
                            cancelButton(onCancel)
                        }
                    }

                    if let primary {
                        ToolbarItem(placement: .confirmationAction) {
                            primaryButton(primary)
                        }
                    }
                }
            #else
            VStack(spacing: 0) {
                if !title.isEmpty {
                    HStack {
                        Text(title)
                            .singeeTextStyle(.sectionTitle)
                            .foregroundStyle(.primary)
                        Spacer(minLength: SingeeSpacing.s)
                    }
                    .padding(.horizontal, SingeeSpacing.l)
                    .padding(.vertical, SingeeSpacing.m)

                    Divider()
                }

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if onCancel != nil || primary != nil {
                    Divider()

                    HStack(spacing: SingeeSpacing.s) {
                        Spacer(minLength: SingeeSpacing.s)

                        if let onCancel {
                            cancelButton(onCancel)
                                .buttonStyle(.bordered)
                                .keyboardShortcut(.cancelAction)
                        }

                        if let primary {
                            if primary.role == .destructive {
                                primaryButton(primary)
                            } else {
                                primaryButton(primary)
                                    .keyboardShortcut(.defaultAction)
                            }
                        }
                    }
                    .padding(.horizontal, SingeeSpacing.l)
                    .padding(.vertical, SingeeSpacing.m)
                }
            }
            .navigationTitle(title)
            #endif
        }
    }

    @ViewBuilder
    private func cancelButton(_ action: @escaping () -> Void) -> some View {
        if let cancelAccessibilityIdentifier {
            Button(L10n.tr("action.cancel"), action: action)
                .accessibilityIdentifier(cancelAccessibilityIdentifier)
        } else {
            Button(L10n.tr("action.cancel"), action: action)
        }
    }

    @ViewBuilder
    private func primaryButton(_ sheetAction: SingeeSheetAction) -> some View {
        if sheetAction.role == .destructive {
            #if os(macOS)
            let button = Button(sheetAction.title, role: .destructive, action: sheetAction.action)
                .buttonStyle(.borderedProminent)
                .tint(SingeeColor.danger)
                .disabled(!sheetAction.isEnabled)
            #else
            let button = Button(sheetAction.title, role: .destructive, action: sheetAction.action)
                .disabled(!sheetAction.isEnabled)
            #endif
            if let id = sheetAction.accessibilityIdentifier {
                button.accessibilityIdentifier(id)
            } else {
                button
            }
        } else {
            #if os(iOS)
            let button = Button(sheetAction.title, action: sheetAction.action)
                .fontWeight(.semibold)
                .tint(SingeeColor.brand)
                .disabled(!sheetAction.isEnabled)
            #else
            let button = Button(sheetAction.title, action: sheetAction.action)
                .buttonStyle(.singeePrimary)
                .disabled(!sheetAction.isEnabled)
            #endif
            if let id = sheetAction.accessibilityIdentifier {
                button.accessibilityIdentifier(id)
            } else {
                button
            }
        }
    }
}
