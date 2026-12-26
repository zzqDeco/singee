// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import SingeeApple

/// Reactive main-actor locale controller for SwiftUI (`SingeeMac` & `SingeeIOS`).
///
/// Installs a read observer on `SingeeL10n` so that any SwiftUI view reading `L10n.tr(...)`
/// or `L10n.fmt(...)` automatically depends on `revision` and updates immediately on language
/// changes without restarting the app.
@MainActor
@Observable
final class SingeeLocaleController {
    static let shared: SingeeLocaleController = {
        let controller = SingeeLocaleController()
        controller.activateObservation()
        return controller
    }()

    private(set) var language: SingeeAppLanguage
    private(set) var revision: UInt64 = 0

    @ObservationIgnored
    private var localeChangeToken: (any NSObjectProtocol)?

    var activeLanguageCode: String {
        _ = revision
        return SingeeL10n.resolvedLanguageCode
    }

    var activeLocale: Locale {
        _ = revision
        return SingeeL10n.activeLocale
    }

    private init() {
        self.language = SingeeL10n.currentLanguage
    }

    private func activateObservation() {
        SingeeL10n.setReadObserver { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    _ = self?.revision
                }
            }
        }

        localeChangeToken = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshFromSystem()
            }
        }
    }

    func setLanguage(_ newLanguage: SingeeAppLanguage) {
        guard language != newLanguage || SingeeL10n.currentLanguage != newLanguage else { return }
        SingeeL10n.setLanguage(newLanguage, persist: true)
        language = newLanguage
        revision &+= 1
    }

    func refreshFromSystem() {
        if language == .system {
            revision &+= 1
        }
    }
}
