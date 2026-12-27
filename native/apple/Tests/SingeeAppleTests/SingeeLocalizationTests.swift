// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeAssets
import XCTest

final class SingeeLocalizationTests: XCTestCase {
    override func tearDown() {
        SingeeL10n.setReadObserver(nil)
        SingeeL10n.setLanguage(.system, persist: false)
        super.tearDown()
    }

    func testAllSevenLocalesPresentWithIdenticalKeySets() {
        let codes = SingeeAppLanguage.supportedLanguageCodes
        XCTAssertEqual(codes, ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de"])

        let englishKeys = SingeeL10n.allKeys(for: "en")
        XCTAssertFalse(englishKeys.isEmpty, "Expected non-empty English Localizable.strings")
        XCTAssertTrue(englishKeys.contains("common.language.system"))

        for code in codes {
            let keys = SingeeL10n.allKeys(for: code)
            XCTAssertEqual(
                keys,
                englishKeys,
                "Key set mismatch between en and \(code)"
            )
            for key in keys {
                let value = SingeeL10n.tr(key, languageCode: code)
                XCTAssertFalse(
                    value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Empty translation for \(key) in \(code)"
                )
            }
        }
    }

    func testSystemLanguageAutonymAcrossAllSevenLanguages() {
        XCTAssertEqual(SingeeL10n.tr("common.language.system", languageCode: "zh-Hans"), "跟随系统")
        XCTAssertEqual(SingeeL10n.tr("common.language.system", languageCode: "zh-Hant"), "跟隨系統")
        XCTAssertEqual(SingeeL10n.tr("common.language.system", languageCode: "en"), "System Default")
        XCTAssertEqual(SingeeL10n.tr("common.language.system", languageCode: "ja"), "システム設定に従う")
        XCTAssertEqual(SingeeL10n.tr("common.language.system", languageCode: "ko"), "시스템 기본값")
        XCTAssertEqual(SingeeL10n.tr("common.language.system", languageCode: "fr"), "Langue du système")
        XCTAssertEqual(SingeeL10n.tr("common.language.system", languageCode: "de"), "Systemsprache")
    }

    func testSinglePassPositionalInterpolation() {
        XCTAssertEqual(
            SingeeL10n.interpolate("Track {1} of {0}", args: ["12", "3"]),
            "Track 3 of 12"
        )
        XCTAssertEqual(
            SingeeL10n.interpolate("{0} -> {1} ({0})", args: ["{1}", "safe"]),
            "{1} -> safe ({1})"
        )
        XCTAssertEqual(
            SingeeL10n.interpolate("No placeholders 100%", args: ["ignored"]),
            "No placeholders 100%"
        )
        XCTAssertEqual(
            SingeeL10n.interpolate("Out of bounds {5} and valid {0}", args: ["ok"]),
            "Out of bounds {5} and valid ok"
        )
    }

    func testRuntimeLanguageSwitchAndReadObserver() {
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
            func bump() {
                lock.lock()
                count += 1
                lock.unlock()
            }
            func value() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return count
            }
        }

        let counter = Counter()
        SingeeL10n.setReadObserver {
            counter.bump()
        }

        SingeeL10n.setLanguage(.ja, persist: false)
        XCTAssertEqual(SingeeL10n.resolvedLanguageCode, "ja")
        XCTAssertEqual(SingeeL10n.tr("common.language.system"), "システム設定に従う")

        SingeeL10n.setLanguage(.fr, persist: false)
        XCTAssertEqual(SingeeL10n.resolvedLanguageCode, "fr")
        XCTAssertEqual(SingeeL10n.tr("common.language.system"), "Langue du système")

        SingeeL10n.setLanguage(.de, persist: false)
        XCTAssertEqual(SingeeL10n.resolvedLanguageCode, "de")
        XCTAssertEqual(SingeeL10n.tr("common.language.system"), "Systemsprache")

        XCTAssertEqual(counter.value(), 3)
    }

    func testSystemLocaleResolution() {
        XCTAssertEqual(SingeeAppLanguage.resolveSystemLanguageCode(preferredLanguages: ["zh-Hant-TW", "en-US"]), "zh-Hant")
        XCTAssertEqual(SingeeAppLanguage.resolveSystemLanguageCode(preferredLanguages: ["zh-HK", "en-US"]), "zh-Hant")
        XCTAssertEqual(SingeeAppLanguage.resolveSystemLanguageCode(preferredLanguages: ["zh-Hans-SG", "en-US"]), "zh-Hans")
        XCTAssertEqual(SingeeAppLanguage.resolveSystemLanguageCode(preferredLanguages: ["ja-JP"]), "ja")
        XCTAssertEqual(SingeeAppLanguage.resolveSystemLanguageCode(preferredLanguages: ["ko-KR"]), "ko")
        XCTAssertEqual(SingeeAppLanguage.resolveSystemLanguageCode(preferredLanguages: ["fr-CA"]), "fr")
        XCTAssertEqual(SingeeAppLanguage.resolveSystemLanguageCode(preferredLanguages: ["de-AT"]), "de")
        XCTAssertEqual(SingeeAppLanguage.resolveSystemLanguageCode(preferredLanguages: ["es-ES", "pt-BR"]), "en")
    }
}
