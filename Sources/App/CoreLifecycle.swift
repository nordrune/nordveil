// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore
import SwiftUI
import UIKit

/// Lets what the user has sent reach the core and leave this device, closes the database when the app
/// leaves the screen, and wakes the core on return. `CoreActivity` has the order of the steps. While a
/// call goes on, the core stays awake in the background and stops when the call is over.
@MainActor
final class CoreLifecycle {
    private let activity: CoreActivity
    private let refresh: BackgroundRefresh
    private let calls: CallCenter?
    private var isInForeground = true
    /// The app has left the screen, and a call keeps the core awake.
    private var isHeldByCall = false
    private var isOnScreen = false
    private var assertion = UIBackgroundTaskIdentifier.invalid
    private var generation = 0

    init(activity: CoreActivity, refresh: BackgroundRefresh, calls: CallCenter?) {
        self.activity = activity
        self.refresh = refresh
        self.calls = calls
        // Without a queue the block runs inside the notification, before iOS ends the process.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated { _ = activity.stopAndWait() }
        }
        calls?.didBecomeIdle = { [weak self] in self?.callsDidEnd() }
    }

    /// False while the app is on the screen, where it receives anyway. iOS can also launch the app
    /// only for this, and then the first look at it has to wake the core like any return does.
    func beginRefresh() -> Bool {
        guard !isOnScreen, !isHeldByCall else { return false }
        isInForeground = false
        return true
    }

    func enter(_ phase: ScenePhase) {
        isOnScreen = phase != .background
        switch phase {
        case .background where isInForeground:
            isInForeground = false
            if calls?.needsCore == true { hold() } else { suspend() }
        case .active where isHeldByCall:
            // The core never stopped. Waking it again would make it forget the call.
            isInForeground = true
            isHeldByCall = false
            generation += 1
            endAssertion()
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

    /// iOS lets the app run as long as there is sound. Until then only the assertion does.
    private func hold() {
        isHeldByCall = true
        endAssertion()
        generation += 1
        let generation = self.generation
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Call") { [weak self] in
            MainActor.assumeIsolated { self?.expireHold(generation: generation) }
        }
    }

    private func expireHold(generation: Int) {
        guard isHeldByCall, generation == self.generation else { return }
        guard calls?.isAudible != true else { return endAssertion() }
        // Nobody can answer any more, and iOS would end the app with an open database.
        isHeldByCall = false
        calls?.giveUp()
        end(assertion, after: activity.stopNow())
    }

    private func callsDidEnd() {
        guard isHeldByCall else { return }
        isHeldByCall = false
        suspend()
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
