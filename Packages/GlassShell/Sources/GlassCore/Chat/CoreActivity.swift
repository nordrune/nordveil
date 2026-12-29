// SPDX-License-Identifier: AGPL-3.0-only

/// Tells when the core has stopped. A resume or a newer suspension releases everyone who still
/// waits for an older one.
public actor SuspensionLatch {
    private var generation = 0
    private var isSuspended = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// Also forgets an earlier suspension, whose event may have arrived after the app came back.
    public func willSuspend() -> Int {
        advance()
        return generation
    }

    public func didSuspend() {
        isSuspended = true
        release()
    }

    public func willResume() { advance() }

    public func waitUntilSuspended(generation: Int) async {
        guard generation == self.generation, !isSuspended else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func advance() {
        generation += 1
        isSuspended = false
        release()
    }

    private func release() {
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// Sends suspend and resume in the order the app asked for them.
@MainActor
public final class CoreActivity {
    private let client: ChatClient
    private let latch: SuspensionLatch
    private var lastCommand: Task<Int?, Never>?

    public init(client: ChatClient, latch: SuspensionLatch) {
        self.client = client
        self.latch = latch
    }

    /// The task finishes when the core has stopped, or at once when there is nothing to wait for.
    @discardableResult
    public func suspend(whileHeld isHeld: @escaping @MainActor () -> Bool) -> Task<Void, Never> {
        let command = enqueue { [client, latch] in
            let generation = await latch.willSuspend()
            return await client.suspend() ? generation : nil
        }
        return Task { [latch] in
            guard let generation = await command.value, isHeld() else { return }
            await latch.waitUntilSuspended(generation: generation)
        }
    }

    public func resume() {
        enqueue { [client, latch] in
            await latch.willResume()
            try? await client.resume()
            return nil
        }
    }

    /// Returns when every suspend and resume asked for so far has been answered.
    public func settled() async { _ = await lastCommand?.value }

    @discardableResult
    private func enqueue(_ work: @escaping @Sendable () async -> Int?) -> Task<Int?, Never> {
        let previous = lastCommand
        let next = Task {
            _ = await previous?.value
            return await work()
        }
        lastCommand = next
        return next
    }
}
