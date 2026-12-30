// SPDX-License-Identifier: AGPL-3.0-only
import BackgroundTasks
import GlassCore
import GlassShell
import OSLog

/// Asks iOS for a background round now and then, and runs it.
@MainActor
final class RefreshTask {
    /// Upstream's app asks for the same time. iOS often waits longer.
    private nonisolated static let interval: TimeInterval = 1_200
    /// The scheduler must not be asked on the main thread, and the last answer has to win.
    private static let queue = DispatchQueue(label: "refresh.schedule")

    private let identifier: String
    private let refresh: BackgroundRefresh
    private let lifecycle: CoreLifecycle
    private let options: @MainActor () -> AlertOptions

    /// Nil when the app was built without the identifier. Has to be made before the app has launched.
    init?(
        refresh: BackgroundRefresh, lifecycle: CoreLifecycle,
        options: @escaping @MainActor () -> AlertOptions
    ) {
        let key = "BGTaskSchedulerPermittedIdentifiers"
        guard
            let identifier = (Bundle.main.object(forInfoDictionaryKey: key) as? [String])?.first
        else { return nil }
        self.identifier = identifier
        self.refresh = refresh
        self.lifecycle = lifecycle
        self.options = options
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) {
            [weak self] task in
            MainActor.assumeIsolated { self?.handle(task) }
        }
    }

    /// Replaces the request that is waiting, or takes it back.
    func schedule() {
        let isOn = options().mode != .off
        Self.queue.async { [identifier] in
            guard isOn else {
                return BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            }
            let request = BGAppRefreshTaskRequest(identifier: identifier)
            request.earliestBeginDate = .now.addingTimeInterval(Self.interval)
            BGTaskScheduler.shared.submitTaskRequest(request) { problem in
                // The Simulator has no scheduler, and the user can turn background refresh off.
                guard problem != nil else { return }
                Logger(subsystem: "com.berserkresults.nordveil", category: "refresh")
                    .notice("iOS did not accept a background round")
            }
        }
    }

    /// For chats that are gone. Nothing may wake the app for them.
    static func cancelAll() {
        queue.async { BGTaskScheduler.shared.cancelAllTaskRequests() }
    }

    private func handle(_ task: BGTask) {
        schedule()
        guard lifecycle.beginRefresh() else { return task.setTaskCompleted(success: true) }
        let completion = Completion(task: task)
        // iOS does not say on which thread this runs, and may suspend the app once it returns.
        task.expirationHandler = { [refresh] in
            let expire = { @MainActor in
                refresh.expire()
                completion.call(success: false)
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated(expire)
            } else {
                DispatchQueue.main.sync { MainActor.assumeIsolated(expire) }
            }
        }
        Task {
            // The time can be over before this starts, and then nobody would close the database.
            guard !completion.isFinished else { return }
            completion.call(success: await refresh.run(options()))
        }
    }

    /// iOS takes one answer for each task.
    @MainActor
    private final class Completion {
        private var task: BGTask?

        init(task: BGTask) { self.task = task }

        var isFinished: Bool { task == nil }

        func call(success: Bool) {
            task?.setTaskCompleted(success: success)
            task = nil
        }
    }
}
