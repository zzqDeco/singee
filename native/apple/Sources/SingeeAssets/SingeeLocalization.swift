// SPDX-License-Identifier: Apache-2.0

import Foundation

/// User-selectable display language for Singee across macOS and iOS.
///
/// Raw values align with Apple `.lproj` identifiers (`zh-Hans`, `zh-Hant`, `en`, `ja`, `ko`, `fr`, `de`)
/// plus `system` to follow the OS locale.
public enum SingeeAppLanguage: String, CaseIterable, Identifiable, Sendable, Codable {
    case system = "system"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en = "en"
    case ja = "ja"
    case ko = "ko"
    case fr = "fr"
    case de = "de"

    public static let storageKey = "singee.ui.appLanguage"
    public static let supportedLanguageCodes: [String] = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de"]

    public var id: String { rawValue }

    /// Native autonym for concrete languages, or localized "System Default" for `.system`.
    public var autonym: String {
        switch self {
        case .system:
            return SingeeL10n.tr("common.language.system")
        case .zhHans:
            return "简体中文"
        case .zhHant:
            return "繁體中文"
        case .en:
            return "English"
        case .ja:
            return "日本語"
        case .ko:
            return "한국어"
        case .fr:
            return "Français"
        case .de:
            return "Deutsch"
        }
    }

    public var displayName: String { autonym }

    /// Concrete `.lproj` folder code, or `nil` when following system preferences.
    public var lprojCode: String? {
        self == .system ? nil : rawValue
    }

    /// Concrete `Locale` identifier, or `nil` when following system preferences.
    public var localeIdentifier: String? {
        lprojCode
    }

    public static func fromStoredValue(_ raw: String?) -> SingeeAppLanguage {
        guard let raw, !raw.isEmpty else { return .system }
        if let exact = SingeeAppLanguage(rawValue: raw) {
            return exact
        }
        let normalized = raw.replacingOccurrences(of: "_", with: "-").lowercased()
        if normalized == "system" { return .system }
        if normalized.contains("hant")
            || normalized.hasPrefix("zh-tw")
            || normalized.hasPrefix("zh-hk")
            || normalized.hasPrefix("zh-mo")
        {
            return .zhHant
        }
        if normalized.hasPrefix("zh") { return .zhHans }
        if normalized.hasPrefix("en") { return .en }
        if normalized.hasPrefix("ja") { return .ja }
        if normalized.hasPrefix("ko") { return .ko }
        if normalized.hasPrefix("fr") { return .fr }
        if normalized.hasPrefix("de") { return .de }
        return .system
    }

    /// Resolves the best supported Singee language code for the given OS preferred language list.
    public static func resolveSystemLanguageCode(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        for candidate in preferredLanguages {
            let normalized = candidate.replacingOccurrences(of: "_", with: "-").lowercased()
            if normalized.contains("hant")
                || normalized.hasPrefix("zh-tw")
                || normalized.hasPrefix("zh-hk")
                || normalized.hasPrefix("zh-mo")
            {
                return SingeeAppLanguage.zhHant.rawValue
            }
            if normalized.hasPrefix("zh") { return SingeeAppLanguage.zhHans.rawValue }
            if normalized.hasPrefix("en") { return SingeeAppLanguage.en.rawValue }
            if normalized.hasPrefix("ja") { return SingeeAppLanguage.ja.rawValue }
            if normalized.hasPrefix("ko") { return SingeeAppLanguage.ko.rawValue }
            if normalized.hasPrefix("fr") { return SingeeAppLanguage.fr.rawValue }
            if normalized.hasPrefix("de") { return SingeeAppLanguage.de.rawValue }
        }
        return SingeeAppLanguage.en.rawValue
    }
}

/// Decoupled, thread-safe localization service shared by `SingeeAssets`, `SingeeAudioMac`,
/// `SingeeAudioIOS`, and the SwiftUI apps (`SingeeMac` / `SingeeIOS`).
///
/// - Uses `.lproj/Localizable.strings` bundled into both `Bundle.main` (app) and `Bundle.module`
///   (SwiftPM / unit tests), enabling zero-restart language switching in-app alongside OS-level
///   Per-App Language settings.
/// - Formats templates using positional `{0}`, `{1}`, ... placeholders in a single pass so
///   translators can freely reorder arguments without `CVarArg` / `printf` format-specifier risk.
/// - Never call from real-time audio callbacks (`SingeeRT` / IOProc / render taps).
public enum SingeeL10n {
    public typealias ReadObserver = @Sendable () -> Void

    private static let missingSentinel = "\u{0007}__SINGEE_L10N_MISSING__\u{0007}"
    private static let tableName = "Localizable"

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var selectedLanguage: SingeeAppLanguage
        var readObserver: ReadObserver?
        var bundleCache: [String: Bundle] = [:]

        init() {
            let stored = UserDefaults.standard.string(forKey: SingeeAppLanguage.storageKey)
            self.selectedLanguage = SingeeAppLanguage.fromStoredValue(stored)
        }
    }

    private static let state = State()

    public static var currentLanguage: SingeeAppLanguage {
        get {
            state.lock.lock()
            let language = state.selectedLanguage
            state.lock.unlock()
            return language
        }
        set {
            setLanguage(newValue, persist: true)
        }
    }

    public static func setLanguage(_ language: SingeeAppLanguage, persist: Bool = true) {
        state.lock.lock()
        state.selectedLanguage = language
        state.lock.unlock()
        if persist {
            UserDefaults.standard.set(language.rawValue, forKey: SingeeAppLanguage.storageKey)
        }
    }

    /// Registers an optional read hook (used by `SingeeLocaleController` to make SwiftUI views
    /// calling `L10n.tr`/`L10n.fmt` automatically re-render on live language switches).
    public static func setReadObserver(_ observer: ReadObserver?) {
        state.lock.lock()
        state.readObserver = observer
        state.lock.unlock()
    }

    /// The concrete language code currently active (`zh-Hans`, `zh-Hant`, `en`, `ja`, `ko`, `fr`, or `de`).
    public static var resolvedLanguageCode: String {
        let selected = currentLanguage
        return selected.lprojCode ?? SingeeAppLanguage.resolveSystemLanguageCode()
    }

    /// `Locale` suitable for SwiftUI `.environment(\.locale, ...)` and formatters.
    public static var activeLocale: Locale {
        if let identifier = currentLanguage.localeIdentifier {
            return Locale(identifier: identifier)
        }
        return .autoupdatingCurrent
    }

    /// Looks up a localized string by stable key.
    public static func tr(_ key: String, languageCode: String? = nil) -> String {
        if languageCode == nil {
            state.lock.lock()
            let observer = state.readObserver
            state.lock.unlock()
            observer?()
        }

        let targetCode = languageCode ?? resolvedLanguageCode
        if let hit = lookup(key: key, languageCode: targetCode) {
            return hit
        }
        if targetCode == SingeeAppLanguage.zhHant.rawValue,
           let fallbackZh = lookup(key: key, languageCode: SingeeAppLanguage.zhHans.rawValue)
        {
            return fallbackZh
        }
        if targetCode != SingeeAppLanguage.en.rawValue,
           let fallbackEn = lookup(key: key, languageCode: SingeeAppLanguage.en.rawValue)
        {
            return fallbackEn
        }
        if targetCode != SingeeAppLanguage.zhHans.rawValue,
           let fallbackZh = lookup(key: key, languageCode: SingeeAppLanguage.zhHans.rawValue)
        {
            return fallbackZh
        }
        return key
    }

    /// Looks up a localized template and substitutes `{0}`, `{1}`, ... in a single pass.
    public static func fmt(_ key: String, _ args: any CustomStringConvertible...) -> String {
        let template = tr(key)
        return interpolate(template, args: args.map { String(describing: $0) })
    }

    /// Looks up a localized template in an explicit language code and substitutes `{0}`, `{1}`, ...
    public static func fmt(
        _ key: String,
        languageCode: String,
        _ args: any CustomStringConvertible...
    ) -> String {
        let template = tr(key, languageCode: languageCode)
        return interpolate(template, args: args.map { String(describing: $0) })
    }

    /// Single-pass positional placeholder substitution for `{0}`, `{1}`, ...
    public static func interpolate(_ template: String, args: [String]) -> String {
        guard !args.isEmpty, template.contains("{") else { return template }
        var result = String()
        result.reserveCapacity(template.count + args.reduce(0) { $0 + $1.count })

        var index = template.startIndex
        while index < template.endIndex {
            let ch = template[index]
            if ch == "{" {
                var scan = template.index(after: index)
                var digitCount = 0
                var value = 0
                var overflow = false
                while scan < template.endIndex {
                    let digitChar = template[scan]
                    if let ascii = digitChar.asciiValue, ascii >= 0x30, ascii <= 0x39 {
                        digitCount += 1
                        let (mul, ov1) = value.multipliedReportingOverflow(by: 10)
                        let (add, ov2) = mul.addingReportingOverflow(Int(ascii - 0x30))
                        if ov1 || ov2 {
                            overflow = true
                        } else {
                            value = add
                        }
                        scan = template.index(after: scan)
                    } else {
                        break
                    }
                }
                if digitCount > 0, !overflow, scan < template.endIndex, template[scan] == "}",
                   value >= 0, value < args.count
                {
                    result.append(args[value])
                    index = template.index(after: scan)
                    continue
                }
            }
            result.append(ch)
            index = template.index(after: index)
        }
        return result
    }

    /// Returns all keys defined in the `.lproj/Localizable.strings` table for a given language code.
    public static func allKeys(for languageCode: String) -> Set<String> {
        for rootBundle in candidateRootBundles() {
            if let path = rootBundle.path(
                forResource: tableName,
                ofType: "strings",
                inDirectory: "\(languageCode).lproj"
            ), let dict = NSDictionary(contentsOfFile: path) as? [String: String] {
                return Set(dict.keys)
            }
        }
        return []
    }

    private static func candidateRootBundles() -> [Bundle] {
        if Bundle.main.bundleURL == Bundle.module.bundleURL {
            return [Bundle.module]
        }
        return [Bundle.main, Bundle.module]
    }

    private static func lookup(key: String, languageCode: String) -> String? {
        for rootBundle in candidateRootBundles() {
            guard let lprojBundle = localizedBundle(in: rootBundle, languageCode: languageCode) else {
                continue
            }
            let value = lprojBundle.localizedString(
                forKey: key,
                value: missingSentinel,
                table: tableName
            )
            if value != missingSentinel {
                return value
            }
        }
        return nil
    }

    private static func localizedBundle(in rootBundle: Bundle, languageCode: String) -> Bundle? {
        let cacheKey = "\(rootBundle.bundlePath)::\(languageCode)"
        state.lock.lock()
        if let cached = state.bundleCache[cacheKey] {
            state.lock.unlock()
            return cached
        }
        state.lock.unlock()

        guard let path = rootBundle.path(forResource: languageCode, ofType: "lproj"),
              let lprojBundle = Bundle(path: path)
        else {
            return nil
        }

        state.lock.lock()
        state.bundleCache[cacheKey] = lprojBundle
        state.lock.unlock()
        return lprojBundle
    }
}

/// Concise shorthand for localized lookups across Apple targets.
public typealias L10n = SingeeL10n
