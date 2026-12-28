// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple
import SwiftUI

/// User-selectable color appearance for Singee (Clean Light, Studio Dark, or System).
enum SingeeAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    static let storageKey = "singee.ui.appearanceMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: L10n.tr("common.appearance.system")
        case .light: L10n.tr("common.appearance.light")
        case .dark: L10n.tr("common.appearance.dark")
        }
    }

    var iconName: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.stars.fill"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Shared UserDefaults keys for global studio preferences stored in Settings.
enum SingeePreferenceKeys {
    static let defaultPolishPreset = "singee.defaults.polishPreset"
    static let iosDefaultExportFormat = "singee.defaults.iosExportFormat"
    static let macDefaultExportFormat = "singee.defaults.macExportFormat"
    static let echoUseAIResidualCleanup = "singee.defaults.echoUseAIResidualCleanup"
}

/// Public privacy policy and technical support pages hosted on GitHub Pages (`docs/site/`).
enum SingeeSupportLinks {
    static let privacyPolicy = URL(string: "https://zzqdeco.github.io/singee/privacy.html")!
    static let support = URL(string: "https://zzqdeco.github.io/singee/support.html")!
}

/// Off-main-thread disk-usage helpers for Settings storage breakdowns (never call from RT threads).
enum SingeeDiskUsage {
    static func directoryAllocatedBytes(at root: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return 0 }
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey,
        ]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if fileURL.lastPathComponent == ".DS_Store" { continue }
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true
            else {
                continue
            }
            if let allocated = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize {
                total += Int64(max(allocated, 0))
            }
        }
        return total
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(bytes, 0), countStyle: .file)
    }
}

/// User-selectable default auto-tune & vocal polish preset used by one-tap optimization.
enum SingeeDefaultPolishPreset: String, CaseIterable, Identifiable, Sendable {
    case natural = "natural"
    case popKtv = "pop_ktv"
    case studio = "studio"
    case warmFolk = "warm_folk"
    case lightElectro = "light_electro"

    static let storageKey = SingeePreferenceKeys.defaultPolishPreset

    var id: String { rawValue }

    var title: String {
        switch self {
        case .natural: L10n.tr("common.preset.natural")
        case .popKtv: L10n.tr("common.preset.pop_ktv")
        case .studio: L10n.tr("common.preset.studio")
        case .warmFolk: L10n.tr("common.preset.warm_folk")
        case .lightElectro: L10n.tr("common.preset.light_electro")
        }
    }
}

/// Unified color tokens shared across macOS and iOS studio views.
enum SingeePalette {
    static let vocalAccent = Color(red: 0.957, green: 0.247, blue: 0.369) // #F43F5E
    static let bgmAccent   = Color(red: 0.157, green: 0.675, blue: 0.945) // #28ACF1
    static let okGreen     = Color(red: 0.063, green: 0.725, blue: 0.506) // #10B981
    static let warnAmber   = Color(red: 0.961, green: 0.620, blue: 0.043) // #F59E0B
    static let dangerRed   = Color(red: 0.937, green: 0.267, blue: 0.267) // #EF4444

    static func canvasBackground(_ scheme: ColorScheme) -> Color {
        switch scheme {
        case .dark:
            Color(red: 14.0 / 255.0, green: 15.0 / 255.0, blue: 19.0 / 255.0) // #0E0F13
        default:
            Color(red: 244.0 / 255.0, green: 245.0 / 255.0, blue: 248.0 / 255.0) // #F4F5F8
        }
    }

    static func stageBackground(_ scheme: ColorScheme) -> Color {
        switch scheme {
        case .dark:
            Color(red: 20.0 / 255.0, green: 22.0 / 255.0, blue: 28.0 / 255.0) // #14161C
        default:
            Color(red: 236.0 / 255.0, green: 238.0 / 255.0, blue: 243.0 / 255.0) // #ECEEF3
        }
    }

    static func cardBackground(_ scheme: ColorScheme) -> Color {
        switch scheme {
        case .dark:
            Color(red: 27.0 / 255.0, green: 30.0 / 255.0, blue: 38.0 / 255.0) // #1B1E26
        default:
            Color(red: 1.0, green: 1.0, blue: 1.0) // #FFFFFF
        }
    }

    static func insetBackground(_ scheme: ColorScheme) -> Color {
        switch scheme {
        case .dark:
            Color(red: 18.0 / 255.0, green: 20.0 / 255.0, blue: 26.0 / 255.0) // #12141A
        default:
            Color(red: 242.0 / 255.0, green: 244.0 / 255.0, blue: 248.0 / 255.0) // #F2F4F8
        }
    }

    static func cardBorder(_ scheme: ColorScheme) -> Color {
        switch scheme {
        case .dark:
            Color.white.opacity(0.08)
        default:
            Color.black.opacity(0.07)
        }
    }
}

private struct StudioCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat
    let padding: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background(SingeePalette.cardBackground(colorScheme), in: shape)
            .overlay(
                shape.strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
            )
            .shadow(
                color: colorScheme == .light ? Color.black.opacity(0.04) : Color.clear,
                radius: colorScheme == .light ? 6 : 0,
                x: 0,
                y: colorScheme == .light ? 2 : 0
            )
    }
}

private struct StudioInsetModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat
    let padding: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background(SingeePalette.insetBackground(colorScheme), in: shape)
            .overlay(
                shape.strokeBorder(SingeePalette.cardBorder(colorScheme), lineWidth: 1)
            )
    }
}

extension View {
    func studioCard(cornerRadius: CGFloat = 14, padding: CGFloat = 14) -> some View {
        modifier(StudioCardModifier(cornerRadius: cornerRadius, padding: padding))
    }

    func studioInset(cornerRadius: CGFloat = 10, padding: CGFloat = 10) -> some View {
        modifier(StudioInsetModifier(cornerRadius: cornerRadius, padding: padding))
    }
}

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
