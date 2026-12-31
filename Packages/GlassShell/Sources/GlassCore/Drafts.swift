// SPDX-License-Identifier: AGPL-3.0-only
import Dispatch
import Foundation

/// Where drafts outlive the app. The app passes in the Keychain of this device.
public protocol DraftStore: Sendable {
    /// Nil when there is nothing.
    func read() throws -> Data?
    func write(_ data: Data) throws
    func remove() throws
}

/// What a draft has besides its text, while its chat is not open.
struct HeldDraft: Codable, Equatable, Sendable {
    /// Only the ID. The core still has the message, so nothing else of it is kept.
    var reply: Message.ID?
    /// Its file stays encrypted in the core's folder.
    var attachment: StagedFile?
    /// The parts of a long recording before `attachment`.
    var parts: [StagedFile]?
    /// More photos, videos, and files after `attachment`.
    var others: [StagedFile]?

    var files: [StagedFile] {
        (parts ?? []) + (attachment.map { [$0] } ?? []) + (others ?? [])
    }
    /// For the chat list.
    var label: String? {
        guard let label = attachment?.attachment.label else { return nil }
        guard let others, !others.isEmpty else { return label }
        return "\(label) and \(others.count) more"
    }
    var isEmpty: Bool { reply == nil && files.isEmpty }
}

/// The drafts of one profile.
struct SavedDrafts: Codable, Equatable, Sendable {
    /// Another profile can have chats with the same IDs.
    let owner: Int64
    let texts: [Conversation.ID: String]
    let held: [Conversation.ID: HeldDraft]
    /// Whom the texts name. Drafts of an older version have none.
    var mentions: [Conversation.ID: Mentions.Names]?
}

/// Runs the store off the main actor, in the order it was asked. Failures stay quiet, because every
/// write holds everything and the next one makes up for them.
final class DraftKeeper: Sendable {
    private let store: any DraftStore
    private let queue = DispatchQueue(label: "drafts", qos: .userInitiated)

    init(_ store: any DraftStore) { self.store = store }

    /// Nil removes everything. `waits` returns once it is done, for an app that is about to stop.
    func write(_ drafts: SavedDrafts?, waits: Bool) {
        queue.async { [store] in
            if let data = drafts.flatMap({ try? JSONEncoder().encode($0) }) {
                try? store.write(data)
            } else {
                try? store.remove()
            }
        }
        if waits { queue.sync {} }
    }

    func read() async -> SavedDrafts? {
        await withCheckedContinuation { done in
            queue.async { [store] in
                let data = try? store.read()
                done.resume(
                    returning: data.flatMap {
                        try? JSONDecoder().decode(SavedDrafts.self, from: $0)
                    }
                )
            }
        }
    }
}
