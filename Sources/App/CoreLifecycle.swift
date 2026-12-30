// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore
import SwiftUI
import UIKit

/// Lets what the user has sent reach the core and leave this device, closes the database when the app
/// leaves the screen, and wakes the core on return. `CoreActivity` has the order of the steps.
@MainActor
final class CoreLifecycle {
    private let activity: CoreActivity
    private let refresh: BackgroundRefresh
    private var isInForeground = true
    private var isOnScreen = false
    private var assertion = UIBackgroundTaskIdentifier.invalid
    private var generation = 0

    init(activity: CoreActivity, refresh: BackgroundRefresh) {
        self.activity = activity
        self.refresh = refresh
        // Without a queue the block runs inside the notification, before iOS ends the process.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated { _ = activity.stopAndWait() }
        }
    }

    /// False while the app is on the screen, where it receives anyway. iOS can also launch the app
    /// only for this, and then the first look at it has to wake the core like any return does.
    func beginRefresh() -> Bool {
        guard !isOnScreen else { return false }
        isInForeground = false
        return true
    }

    func enter(_ phase: ScenePhase) {
        isOnScreen = phase != .background
        switch phase {
        case .background where isInForeground:
            isInForeground = false
            suspend()
        case .active where !isInForeground:
            isInForeground = true
            refresh.yield()
            generation += 1
            activity.resume()
            endAssertion()
        default:
            break
        }
    }

    private func suspend() {
        endAssertion()
        generation += 1
        let generation = self.generation
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Finish sending") {
            [weak self] in
            MainActor.assumeIsolated { self?.expire(generation: generation) }
        }
        guard assertion != .invalid else {
            activity.stopAndWait()
            return
        }
        end(assertion, after: activity.suspend())
    }

    /// The assertion lasts until the database is closed, because iOS kills an app that it suspends
    /// with a locked file in a shared container.
    private func expire(generation: Int) {
        guard !isInForeground, assertion != .invalid, generation == self.generation else { return }
        end(assertion, after: activity.stopNow())
    }

    private func end(_ held: UIBackgroundTaskIdentifier, after stopped: Task<Void, Never>) {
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
