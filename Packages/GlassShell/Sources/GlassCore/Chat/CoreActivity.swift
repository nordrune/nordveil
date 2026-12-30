// SPDX-License-Identifier: AGPL-3.0-only
import Dispatch
import Synchronization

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

/// Counts the stops that do not wait for earlier commands, and lets those that overlap share one.
private final class Stops: Sendable {
    private struct State {
        var count = 0
        var running: Task<Void, Never>?
    }
    private let state = Mutex(State())

    var count: Int { state.withLock { $0.count } }

    /// The task forgets itself before it ends, so whoever waits for it can open the store again
    /// without a later stop taking this one for its own.
    func begin(_ stop: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        state.withLock { state in
            state.count += 1
            if let running = state.running { return running }
            let task = Task.detached(priority: .userInitiated) {
                await stop()
                self.state.withLock { $0.running = nil }
            }
            state.running = task
            return task
        }
    }
}

/// Messages that the user has sent and that have to reach the core before it stops.
@MainActor
public protocol OutgoingQueue: AnyObject {
    var hasPendingSends: Bool { get }
    /// Returns when the core has taken or refused all of them, or when its task is cancelled.
    func drainOutgoing() async
    /// The core stops without waiting. What is left goes on with the next load.
    func pauseOutgoing()
}

/// Stops the core and closes its database for the background, and undoes both on return, in the
/// order the app asked for them.
@MainActor
public final class CoreActivity {
    private let client: ChatClient
    private let latch: SuspensionLatch
    private var lastCommand: Task<Int?, Never>?
    private var resumeCount = 0
    private let stops = Stops()
    private var draining: Task<Void, Never>?
    /// Set once, by whoever makes both.
    public weak var outgoing: (any OutgoingQueue)?

    public init(client: ChatClient, latch: SuspensionLatch) {
        self.client = client
        self.latch = latch
    }

    /// Lets sends reach the core and leave this device. The task ends when the database is closed, or
    /// when the app is back.
    @discardableResult
    public func suspend() -> Task<Void, Never> {
        guard let outgoing, outgoing.hasPendingSends else { return suspendCore() }
        let (resumes, stopCount) = (resumeCount, stops.count)
        // Not in the queue of commands, because a resume must not wait for it.
        let drain = Task { await outgoing.drainOutgoing() }
        draining = drain
        return Task {
            await drain.value
            guard resumes == resumeCount else { return }
            guard stopCount == stops.count else { return await settled() }
            await suspendCore().value
        }
    }

    private func suspendCore() -> Task<Void, Never> {
        let resumes = resumeCount
        let command = enqueue { [client, latch] in
            let generation = await latch.willSuspend()
            return await client.suspend() ? generation : nil
        }
        return Task { [client, latch] in
            if let generation = await command.value {
                await latch.waitUntilSuspended(generation: generation)
            }
            guard resumes == resumeCount else { return }
            let close = enqueue {
                await client.closeStore()
                return nil
            }
            _ = await close.value
        }
    }

    /// Stops the core and closes the database without waiting for sends or earlier commands.
    /// Resumes that were asked for before are dropped, and a later one still waits for this. A stop
    /// that is already under way is shared.
    @discardableResult
    public func stopNow() -> Task<Void, Never> {
        outgoing?.pauseOutgoing()
        let stop = stops.begin { [client] in await client.stopNow() }
        enqueue {
            await stop.value
            return nil
        }
        // After the stop has its place, so the task of `suspend` never ends before the database is
        // closed.
        draining?.cancel()
        return stop
    }

    /// For moments when iOS gives no time after this call returns. Blocks the main thread, which is
    /// safe because `ChatClient` and everything below it run elsewhere. False when time ran out.
    @discardableResult
    public func stopAndWait(atMost limit: DispatchTimeInterval = .seconds(3)) -> Bool {
        let stop = stopNow()
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await stop.value
            done.signal()
        }
        return done.wait(timeout: .now() + limit) == .success
    }

    public func resume() {
        resumeCount += 1
        draining?.cancel()
        enqueue { [client, latch, stops, count = stops.count] in
            await latch.willResume()
            try? await client.resume { stops.count == count }
            return nil
        }
    }

    /// Opens the database and starts the core without anyone looking. False when there is nothing to
    /// receive for, or it failed.
    func wake() async -> Bool {
        resumeCount += 1
        draining?.cancel()
        let isRunning = Mutex(false)
        _ = await enqueue { [client, latch, stops, count = stops.count] in
            await latch.willResume()
            guard (try? await client.resume { stops.count == count }) != nil,
                stops.count == count, (try? await client.start()) != nil
            else { return nil }
            isRunning.withLock { $0 = true }
            return nil
        }.value
        return isRunning.withLock { $0 }
    }

    /// Returns when every stop and resume asked for so far has finished.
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
