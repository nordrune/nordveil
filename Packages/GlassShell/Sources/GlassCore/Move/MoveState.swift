// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public struct MoveProgress: Equatable, Sendable {
    public var done: Int64
    public let total: Int64

    public init(done: Int64 = 0, total: Int64) {
        self.done = done
        self.total = total
    }

    public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
}

/// The old iPhone's side of a move. Pure state, no I/O.
///
/// Two iPhones that run the same chats break their encryption for good. So the core stops before the
/// backup is made, and until `eof` it can simply start again, because the new iPhone has nothing it
/// could open. After that only the other side knows whether it took over. Without its word the core
/// stays off, and the owner decides.
public struct MoveOut: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case preparing
        /// The code is on the screen.
        case waiting(MoveCode)
        case sending(MoveProgress)
        /// The connection was lost before everything was sent. The same backup can go out again.
        case interrupted(reason: String)
        /// Everything is sent, and the new iPhone is restoring.
        case confirming
        /// The connection was lost, or the app was closed, before the new iPhone gave its word.
        case unconfirmed
        case erasing
        /// The chats are still here and must never run again.
        case eraseFailed
        case erased
        /// The new iPhone could not restore the backup, so the chats go on here.
        case refused
    }

    public enum Event: Sendable {
        case begin
        case exported(skippedFiles: Int)
        case offered(MoveCode)
        case joined(total: Int64)
        case sent(Int64)
        case sealed
        case linkLost(reason: String)
        case committed
        case refused
        case cancelled
        case keepChosen
        case eraseChosen
        case eraseFailed
        case erased
        /// The app starts, and an earlier move has no answer yet.
        case foundUnconfirmed
    }

    public enum Effect: Equatable, Sendable {
        case resumeCore
        case eraseStore
    }

    public private(set) var phase = Phase.idle
    public private(set) var skippedFiles = 0

    public init() {}

    /// The core is off for this move.
    public var holdsCore: Bool {
        switch phase {
        case .idle, .erased, .refused: false
        default: true
        }
    }

    /// The new iPhone may have the chats already.
    public var isSealed: Bool {
        switch phase {
        case .confirming, .unconfirmed, .erasing, .eraseFailed: true
        default: false
        }
    }

    /// Something is going on that leaving the app would end.
    public var isActive: Bool {
        switch phase {
        case .preparing, .waiting, .sending, .confirming, .erasing: true
        default: false
        }
    }

    /// An event that does not fit the phase changes nothing.
    public mutating func reduce(_ event: Event) -> Effect? {
        switch (phase, event) {
        case (.idle, .begin), (.refused, .begin):
            phase = .preparing
            skippedFiles = 0
        case (.preparing, .exported(let count)): skippedFiles = count
        case (.preparing, .offered(let code)), (.interrupted, .offered(let code)):
            phase = .waiting(code)
        case (.waiting, .joined(let total)): phase = .sending(MoveProgress(total: total))
        case (.sending(var progress), .sent(let bytes)):
            progress.done = bytes
            phase = .sending(progress)
        case (.sending, .sealed): phase = .confirming
        case (.preparing, .linkLost(let reason)), (.waiting, .linkLost(let reason)),
            (.sending, .linkLost(let reason)):
            phase = .interrupted(reason: reason)
        case (.confirming, .linkLost), (.idle, .foundUnconfirmed): phase = .unconfirmed
        case (.confirming, .committed), (.unconfirmed, .eraseChosen), (.eraseFailed, .eraseChosen):
            phase = .erasing
            return .eraseStore
        case (.erasing, .eraseFailed): phase = .eraseFailed
        case (.erasing, .erased): phase = .erased
        case (.confirming, .refused):
            phase = .refused
            return .resumeCore
        case (.unconfirmed, .keepChosen):
            phase = .idle
            return .resumeCore
        case (_, .cancelled) where holdsCore && !isSealed:
            phase = .idle
            return .resumeCore
        default: break
        }
        return nil
    }
}

/// The new iPhone's side. Nothing here changes before the whole backup has been checked.
public struct MoveIn: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case searching
        case receiving(MoveProgress)
        case restoring
        case failed(reason: String)
    }

    public internal(set) var phase = Phase.idle

    public init() {}

    public var isActive: Bool {
        switch phase {
        case .searching, .receiving, .restoring: true
        case .idle, .failed: false
        }
    }
}
