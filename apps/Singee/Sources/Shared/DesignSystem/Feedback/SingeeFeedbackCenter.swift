// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import SwiftUI

/// Shared observable feedback state coordinating toasts, inline issues, and fatal alerts (D9).
@MainActor
@Observable
final class SingeeFeedbackCenter {
    private(set) var toast: SingeeToast?
    private(set) var issues: [SingeeIssue] = []
    var fatal: SingeeFatalAlert?

    @ObservationIgnored
    private var fatalQueue: [SingeeFatalAlert] = []

    @ObservationIgnored
    private var toastDismissTask: Task<Void, Never>?

    init() {}

    /// Presents a transient toast that auto-dismisses after 2.5 seconds (cancellable on replacement).
    func show(_ toast: SingeeToast) {
        toastDismissTask?.cancel()
        self.toast = toast
        AccessibilityNotification.Announcement(toast.message).post()

        let toastID = toast.id
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled else { return }
            if self?.toast?.id == toastID {
                self?.toast = nil
            }
        }
    }

    /// Dismisses the currently visible toast immediately (e.g. when tapped by the user).
    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toast = nil
    }

    /// Raises a persistent issue; if an issue with the same `id` exists, it is replaced in place.
    func raise(_ issue: SingeeIssue) {
        if let existingIndex = issues.firstIndex(where: { $0.id == issue.id }) {
            issues[existingIndex] = issue
        } else {
            issues.append(issue)
        }
    }

    /// Removes the persistent issue matching `issueID`, if present.
    func resolve(issueID: String) {
        issues.removeAll { $0.id == issueID }
    }

    /// Presents a blocking alert for an unexpected fatal event, queueing sequentially if one is active.
    func presentFatal(_ alert: SingeeFatalAlert) {
        if fatal == nil {
            fatal = alert
            return
        }
        if fatal?.id == alert.id || fatalQueue.contains(where: { $0.id == alert.id }) {
            return
        }
        fatalQueue.append(alert)
    }

    /// Dismisses the active fatal alert and presents the next queued alert, if any.
    func dismissFatal() {
        if fatalQueue.isEmpty {
            fatal = nil
        } else {
            fatal = fatalQueue.removeFirst()
        }
    }
}
