// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Standard empty state wrapping `ContentUnavailableView`.
struct SingeeEmptyState<Actions: View>: View {
    let title: String
    let systemImage: String
    let description: String?
    private let actions: Actions

    init(
        _ title: String,
        systemImage: String,
        description: String? = nil,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
        self.actions = actions()
    }

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            if let description, !description.isEmpty {
                Text(description)
            }
        } actions: {
            actions
        }
    }
}
