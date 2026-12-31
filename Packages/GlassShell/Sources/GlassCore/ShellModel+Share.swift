// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// What the share extension has left for this app. The extension knows no chats, so the user picks one
// here, behind the lock.

/// A share while its sheet asks for a chat.
public struct IncomingShare: Equatable, Sendable {
    let id: UUID
    public let share: PendingShare
}

/// A shared file that is a capture of this app now.
struct SharedFile: Sendable {
    let kind: PendingShare.Kind
    let url: URL
}

extension ShellModel {
    // MARK: Arriving

    /// Shows at once, or after the lock and the load. Anything but a share is ignored.
    public func open(_ url: URL) {
        if let id = ShareHandoff.id(in: url) { expectShare(id) }
    }

    /// Finds a share when iOS did not let the extension open this app, and deletes old ones.
    @discardableResult
    func lookForShare() -> Task<Void, Never>? {
        guard let shares else { return nil }
        if awaitedShare != nil {
            presentShare()
            return nil
        }
        let generation = contentGeneration
        return Task {
            let found = await Task.detached {
                shares.sweep(at: .now)
                return shares.newest(at: .now)
            }.value
            guard generation == contentGeneration, let found else { return }
            expectShare(found)
        }
    }

    /// Each one once, because it can be found and opened by its address as well.
    private func expectShare(_ id: UUID) {
        guard shares != nil, knownShares.insert(id).inserted else { return }
        forgetAwaitedShare()
        awaitedShare = id
        presentShare()
    }

    /// Does nothing until the chats can be seen.
    func presentShare() {
        guard let shares, let id = awaitedShare, gate.showsContent, isLoaded, stage == .ready
        else { return }
        awaitedShare = nil
        Task {
            await perform("Could not open what you shared") {
                do {
                    let share = try await self.current {
                        try await Task.detached { try shares.read(id) }.value
                    }
                    // Also takes the place of an earlier share.
                    self.sheet = nil
                    self.sheet = .incomingShare
                    self.content.share = IncomingShare(id: id, share: share)
                } catch {
                    self.removeShare(id)
                    throw error is CancellationError ? error : ChatFailure.shareGone
                }
            }
        }
    }

    // MARK: Leaving

    /// Only the one that is known. A task that iOS holds back while the app is away would otherwise
    /// delete the next share.
    func forgetAwaitedShare() {
        if let id = awaitedShare { removeShare(id) }
        awaitedShare = nil
    }

    func removeShare(_ id: UUID) {
        guard let shares else { return }
        Task.detached { shares.remove(id) }
    }

    // MARK: Picking a chat

    /// Chats that can take all of it, notes first.
    public var shareTargets: [Conversation] {
        guard let share = content.share?.share else { return [] }
        return forwardTargets.filter { !share.needsFiles || $0.canSendFiles }
    }

    /// Opens the chat and puts everything into its composer. Nothing is sent before the user does.
    /// `read` says what a file is, and `convert` is the one of `attachPaste`.
    public func deliverShare(
        to target: Conversation,
        read: @escaping @Sendable (URL, PendingShare.Kind) async throws -> PastedContent,
        convert: @escaping @Sendable (URL, URL) async throws -> VideoClip
    ) async {
        guard let shares, let incoming = content.share,
            let chat = shareTargets.first(where: { $0.id == target.id })
        else { return }
        await work("Could not attach what you shared") { generation in
            var files: [SharedFile] = []
            do {
                for item in incoming.share.items {
                    let place = try await self.current {
                        try await self.backend.reserveCapture(name: item.name)
                    }
                    files.append(SharedFile(kind: item.kind, url: place))
                    try await self.currentSheet {
                        try await Task.detached {
                            try shares.move(item, of: incoming.id, to: place)
                        }.value
                    }
                }
                try self.requireSheet(generation)
            } catch {
                for file in files { await self.backend.removeCapture(file.url) }
                // Some of it is gone, so there is nothing to try again with.
                if generation == self.sheetGeneration { self.sheet = nil }
                throw error
            }
            // Also deletes the folder of the share.
            self.sheet = nil
            self.endSearch()
            self.select(chat.id)
            self.editTarget = nil
            if let text = incoming.share.text {
                self.addToDraft(self.privacy.outgoing(text), chat.id)
            }
            if !files.isEmpty { self.attachShared(files, read: read, convert: convert) }
        }
    }

    private func addToDraft(_ text: String, _ id: Conversation.ID) {
        let draft = drafts[id] ?? ""
        drafts[id] = draft.allSatisfy(\.isWhitespace) ? text : "\(draft)\n\(text)"
        draftResets += 1
    }
}
