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
        calls?.willStopSound = { [weak self] in self?.callWillStop() }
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
        guard !beginAssertion("Call") else { return }
        if calls?.isAudible != true {
            isHeldByCall = false
            calls?.giveUp()
            activity.stopAndWait()
        }
        endAssertion()
    }

    /// The assertion from the start of the call is long over, and the other side still has to be
    /// told while the database is open.
    private func callWillStop() {
        guard isHeldByCall, assertion == .invalid else { return }
        hold()
    }

    private func callsDidEnd() {
        guard isHeldByCall else { return }
        isHeldByCall = false
        suspend()
    }

    private func suspend() {
        guard beginAssertion("Finish sending") else {
            activity.stopAndWait()
            return endAssertion()
        }
        end(assertion, after: activity.suspend())
    }

    /// Takes the new one before it lets go of the old one. False when iOS gives no more time, and
    /// then the old one stays until the database is closed.
    private func beginAssertion(_ name: String) -> Bool {
        generation += 1
        let next = UIApplication.shared.beginBackgroundTask(withName: name) {
            [weak self, generation] in
            MainActor.assumeIsolated { self?.expire(generation: generation) }
        }
        guard next != .invalid else { return false }
        endAssertion()
        assertion = next
        return true
    }

    /// The assertion lasts until the database is closed, because iOS kills an app that it suspends
    /// with a locked file in a shared container.
    private func expire(generation: Int) {
        guard !isInForeground, assertion != .invalid, generation == self.generation else { return }
        if isHeldByCall {
            guard calls?.isAudible != true else { return endAssertion() }
            // Nobody can answer any more.
            isHeldByCall = false
            calls?.giveUp()
        }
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
