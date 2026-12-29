// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore
import SwiftUI
import UIKit

/// Lets the core finish its sends when the app leaves the screen, and wakes it on return.
@MainActor
final class CoreLifecycle {
    private let host: CoreHost
    private let client: ChatClient
    private var isInForeground = true
    private var lastCommand: Task<Void, Never>?
    private var assertion = UIBackgroundTaskIdentifier.invalid

    init(host: CoreHost, client: ChatClient) {
        self.host = host
        self.client = client
    }

    func enter(_ phase: ScenePhase) {
        switch phase {
        case .background where isInForeground:
            isInForeground = false
            suspend()
        case .active where !isInForeground:
            isInForeground = true
            resume()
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
        let command = enqueue { [host, client] in
            await host.willSuspend()
            try? await client.suspend()
        }
        Task {
            await command.value
            await host.waitUntilSuspended()
            if assertion == held { endAssertion() }
        }
    }

    private func resume() {
        enqueue { [host, client] in
            await host.willResume()
            try? await client.resume()
        }
        endAssertion()
    }

    /// Keeps suspend and resume in the order the phases came in.
    @discardableResult
    private func enqueue(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let previous = lastCommand
        let next = Task {
            await previous?.value
            await work()
        }
        lastCommand = next
        return next
    }

    private func endAssertion() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }
}
