// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore
import SwiftUI
import UIKit

/// Lets the core finish its sends when the app leaves the screen, and wakes it on return.
@MainActor
final class CoreLifecycle {
    private let activity: CoreActivity
    private var isInForeground = true
    private var assertion = UIBackgroundTaskIdentifier.invalid

    init(activity: CoreActivity) {
        self.activity = activity
    }

    func enter(_ phase: ScenePhase) {
        switch phase {
        case .background where isInForeground:
            isInForeground = false
            suspend()
        case .active where !isInForeground:
            isInForeground = true
            activity.resume()
            endAssertion()
        default:
            break
        }
    }

    private func suspend() {
        endAssertion()
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Finish sending") {
            [weak self] in
            MainActor.assumeIsolated { self?.endAssertion() }
        }
        let held = assertion
        let stopped = activity.suspend { [weak self] in
            held != .invalid && self?.assertion == held
        }
        Task {
            await stopped.value
            if assertion == held { endAssertion() }
        }
    }

    private func endAssertion() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }
}
