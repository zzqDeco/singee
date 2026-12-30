// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple

/// Formats default timestamped take titles (`take-YYYYMMDD-HHMMSS`) into human-friendly localized titles
/// while preserving custom user-entered titles verbatim.
enum SingeeProjectTitleFormatter {
    static func displayTitle(_ rawTitle: String) -> String {
        let bytes = Array(rawTitle.utf8)
        guard bytes.count == 20, rawTitle.count == 20 else {
            return rawTitle
        }

        // Prefix "take-"
        guard bytes[0] == 0x74, // 't'
              bytes[1] == 0x61, // 'a'
              bytes[2] == 0x6B, // 'k'
              bytes[3] == 0x65, // 'e'
              bytes[4] == 0x2D, // '-'
              bytes[13] == 0x2D // '-'
        else {
            return rawTitle
        }

        // Verify YYYYMMDD (indices 5..<13) and HHMMSS (indices 14..<20) are ASCII digits.
        for idx in 5..<13 {
            guard bytes[idx] >= 0x30 && bytes[idx] <= 0x39 else { return rawTitle }
        }
        for idx in 14..<20 {
            guard bytes[idx] >= 0x30 && bytes[idx] <= 0x39 else { return rawTitle }
        }

        let month = Int(bytes[9] - 0x30) * 10 + Int(bytes[10] - 0x30)
        let day = Int(bytes[11] - 0x30) * 10 + Int(bytes[12] - 0x30)
        let hour = Int(bytes[14] - 0x30) * 10 + Int(bytes[15] - 0x30)
        let minute = Int(bytes[16] - 0x30) * 10 + Int(bytes[17] - 0x30)
        let second = Int(bytes[18] - 0x30) * 10 + Int(bytes[19] - 0x30)

        guard (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second)
        else {
            return rawTitle
        }

        let hh = String(decoding: bytes[14..<16], as: UTF8.self)
        let mm = String(decoding: bytes[16..<18], as: UTF8.self)
        let ss = String(decoding: bytes[18..<20], as: UTF8.self)
        let time = "\(hh):\(mm):\(ss)"
        return L10n.fmt("shared.project.default_title", month, day, time)
    }
}
