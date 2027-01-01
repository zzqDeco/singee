// SPDX-License-Identifier: Apache-2.0

import CoreGraphics

/// Corner radius tokens (use `Capsule()` directly for pill shapes).
enum SingeeRadius {
    static let small: CGFloat = 4
    static let medium: CGFloat = 8
    static let large: CGFloat = 12

    /// iOS 27 Liquid Glass continuous rounded surface radii.
    static let iosInset: CGFloat = 18
    static let iosNote: CGFloat = 20
    static let iosCard: CGFloat = 24

    /// Concentric inner corner radius when nesting inside a container with `outer` radius and `padding`.
    static func concentric(outer: CGFloat, padding: CGFloat) -> CGFloat {
        max(outer - padding, 0)
    }
}
