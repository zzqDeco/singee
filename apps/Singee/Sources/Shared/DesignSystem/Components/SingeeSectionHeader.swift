// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Section title header with optional subtitle and trailing action slot.
struct SingeeSectionHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    private let trailing: Trailing

    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SingeeSpacing.s) {
            VStack(alignment: .leading, spacing: SingeeSpacing.xxs) {
                Text(title)
                    .singeeTextStyle(.sectionTitle)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .singeeTextStyle(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: SingeeSpacing.s)

            trailing
        }
    }
}
