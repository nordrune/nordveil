// SPDX-License-Identifier: AGPL-3.0-only
import Synchronization

/// Hands every event to the shell, or to a background round while one is running. The shell reads the
/// chats again afterwards, so nothing decrypted waits in a queue for it.
public final class EventRouter: Sendable {
    public let events: AsyncStream<CoreEvent>
    private let output: AsyncStream<CoreEvent>.Continuation
    private let detour = Mutex<(@Sendable (CoreEvent) -> Void)?>(nil)

    public init() { (events, output) = AsyncStream.makeStream() }

    public func send(_ event: CoreEvent) {
        if let detour = detour.withLock({ $0 }) { detour(event) } else { output.yield(event) }
    }

    func divert(to receiver: (@Sendable (CoreEvent) -> Void)?) { detour.withLock { $0 = receiver } }
}

/// How long a background round listens, in ticks of a second.
struct RefreshWindow {
    /// Upstream's app gives up after the same silence. iOS ends a round after about 30 seconds.
    static let silence = 6
    static let limit = 15
    private(set) var ticks = 0
    private var lastArrival = 0

    var isOver: Bool { ticks >= Self.limit || ticks - lastArrival >= Self.silence }

    mutating func tick(hasNews: Bool) {
        ticks += 1
        if hasNews { lastArrival = ticks }
    }
}

/// One look for new messages while the app is closed. It ends with a closed database, because iOS
/// kills an app that it suspends with a locked file in a shared container.
@MainActor
public final class BackgroundRefresh {
    private let client: ChatClient
    private let activity: CoreActivity
    private let router: EventRouter
    private let tick: @Sendable () async -> Void
    private let post: @MainActor ([MessageAlert]) -> Void
    private var round: Round?

    private final class Round {
        let arrivals = Arrivals()
        var digest = AlertDigest()
        /// Hidden until the privacy options are known.
        var preview = PreviewMode.hidden
        /// The alerts are out and the database is being closed.
        var isClosing = false
    }

    private final class Arrivals: Sendable {
        private let waiting = Mutex<[CoreEvent]>([])

        func add(_ event: CoreEvent) { waiting.withLock { $0.append(event) } }

        func take() -> [CoreEvent] {
            waiting.withLock { waiting in
                defer { waiting = [] }
                return waiting
            }
        }
    }

    public init(
        client: ChatClient, activity: CoreActivity, router: EventRouter,
        tick: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(1)) },
        post: @escaping @MainActor ([MessageAlert]) -> Void
    ) {
        self.client = client
        self.activity = activity
        self.router = router
        self.tick = tick
        self.post = post
    }

    var isActive: Bool { round != nil }

    /// Returns when the database is closed again, or when the app is back on the screen. False when
    /// the core did not start.
    public func run(_ options: AlertOptions) async -> Bool {
        guard round == nil, options.mode != .off else { return true }
        let round = Round()
        self.round = round
        router.divert { [arrivals = round.arrivals] in arrivals.add($0) }
        let hasStarted = await activity.wake()
        if hasStarted, self.round === round {
            if let privacy = try? await client.privacy() {
                round.preview = options.preview(under: privacy)
            }
            var window = RefreshWindow()
            while !window.isOver {
                await tick()
                guard self.round === round else { return true }
                window.tick(hasNews: collect(round))
            }
        }
        guard self.round === round else { return true }
        finish(round)
        await activity.stopNow().value
        if self.round === round { self.round = nil }
        return hasStarted
    }

    /// iOS wants the time back. Blocks until the database is closed.
    public func expire() {
        guard let round else { return }
        if !round.isClosing {
            _ = collect(round)
            finish(round)
        }
        activity.stopAndWait()
        self.round = nil
    }

    /// The app is on the screen again. It keeps the core, and reads what has arrived by itself.
    public func yield() {
        guard round != nil else { return }
        round = nil
        router.divert(to: nil)
    }

    /// The round stays until the database is closed, so that `expire` still waits for that.
    private func finish(_ round: Round) {
        round.isClosing = true
        router.divert(to: nil)
        let alerts = round.digest.alerts(round.preview)
        if !alerts.isEmpty { post(alerts) }
    }

    /// True when there was something to report.
    private func collect(_ round: Round) -> Bool {
        let events = round.arrivals.take()
        events.forEach { round.digest.add($0) }
        return events.contains { $0.event != .other && $0.event != .suspended }
    }
}
