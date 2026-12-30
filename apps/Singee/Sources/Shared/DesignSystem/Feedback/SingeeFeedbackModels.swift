// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple

/// Ephemeral info or success notification displayed by `singeeToastHost(_:)`.
struct SingeeToast: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case info
        case success
    }

    let id: UUID
    let message: String
    let kind: Kind

    init(id: UUID = UUID(), message: String, kind: Kind = .info) {
        self.id = id
        self.message = message
        self.kind = kind
    }
}

/// System privacy settings pane targeted by `SingeeRecoveryAction.openSystemPrivacy(_:)`.
enum SingeePrivacyPane: Equatable, Sendable {
    case microphone
    case screenCapture
    case audioCapture
}

/// Recoverable action offered alongside a persistent `SingeeIssue`.
enum SingeeRecoveryAction: Equatable, Sendable {
    case openSettings
    case openSystemPrivacy(SingeePrivacyPane)
    case downloadModelPack(id: String)
    case retry(token: String)
    case reconnectAudioDevice

    var title: String {
        switch self {
        case .openSettings:
            L10n.tr("feedback.recovery.open_settings")
        case .openSystemPrivacy(.microphone):
            L10n.tr("feedback.recovery.open_privacy_microphone")
        case .openSystemPrivacy(.screenCapture):
            L10n.tr("feedback.recovery.open_privacy_screen_capture")
        case .openSystemPrivacy(.audioCapture):
            L10n.tr("feedback.recovery.open_privacy_audio_capture")
        case .downloadModelPack:
            L10n.tr("feedback.recovery.download_model_pack")
        case .retry:
            L10n.tr("feedback.recovery.retry")
        case .reconnectAudioDevice:
            L10n.tr("feedback.recovery.reconnect_audio_device")
        }
    }
}

/// Persistent, deduplicated recoverable issue surfaced inline near the affected control.
struct SingeeIssue: Identifiable, Equatable, Sendable {
    enum Severity: Equatable, Sendable {
        case warning
        case error
    }

    let id: String
    let severity: Severity
    let title: String
    let message: String?
    let recovery: SingeeRecoveryAction?

    init(
        id: String,
        severity: Severity,
        title: String,
        message: String? = nil,
        recovery: SingeeRecoveryAction? = nil
    ) {
        self.id = id
        self.severity = severity
        self.title = title
        self.message = message
        self.recovery = recovery
    }
}

/// Blocking alert payload reserved for unexpected fatal interruptions (e.g. lost recording).
struct SingeeFatalAlert: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let message: String

    init(id: String, title: String, message: String) {
        self.id = id
        self.title = title
        self.message = message
    }
}
