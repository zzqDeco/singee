// SPDX-License-Identifier: Apache-2.0

import SwiftUI

/// Labeled parameter row with optional monospaced numeric readout and control slot.
struct SingeeParameterRow<Control: View>: View {
    let label: String
    let value: String?
    private let control: Control

    init(
        _ label: String,
        value: String? = nil,
        @ViewBuilder control: () -> Control
    ) {
        self.label = label
        self.value = value
        self.control = control()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SingeeSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: SingeeSpacing.s) {
                Text(label)
                    .singeeTextStyle(.body)
                    .foregroundStyle(.primary)

                Spacer(minLength: SingeeSpacing.s)

                if let value, !value.isEmpty {
                    Text(value)
                        .singeeTextStyle(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            control
        }
        .padding(.vertical, SingeeSpacing.xs)
        #if os(iOS)
        .frame(minHeight: SingeeSpacing.xxl + SingeeSpacing.m)
        #endif
    }
}
