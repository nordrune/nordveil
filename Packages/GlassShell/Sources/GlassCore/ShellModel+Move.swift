// SPDX-License-Identifier: AGPL-3.0-only
import Dispatch
import Foundation

// Moving everything to a new iPhone, from both sides. Whatever happens in between, at most one of them
// runs the chats without being asked.

extension ShellModel {
    public var canMove: Bool { mover != nil }

    private func startMove(_ work: @escaping (Int) async -> Void) -> Task<Void, Never> {
        moveGeneration += 1
        let generation = moveGeneration
        let task = Task {
            await work(generation)
            if generation == moveGeneration { moveTask = nil }
        }
        moveTask = task
        return task
    }

    private func requireMove(_ generation: Int) throws {
        guard generation == moveGeneration else { throw CancellationError() }
    }

    /// Ends what is going on. The returned task ends when nothing of it runs any more.
    private func stopMove() -> Task<Void, Never>? {
        let running = moveTask
        running?.cancel()
        moveGeneration += 1
        moveTask = nil
        moveArchive = nil
        return running
    }

    /// The app leaves the screen, and iOS ends the connection. Chats that may have arrived already stay
    /// off until the owner has answered, and the next load asks for that.
    func abandonMove() {
        // The chats run on the other iPhone, so there is nothing to go back to and nothing to ask.
        guard moveOut.phase != .erasing, moveOut.phase != .eraseFailed else { return }
        let running = stopMove()
        let holdsCore = moveOut.holdsCore && !moveOut.isSealed
        moveOut = MoveOut()
        moveIn = MoveIn()
        if holdsCore { releaseCore(after: running) }
    }

    /// Before a load may start the core.
    func settleMove() async {
        if moveOut.phase == .erasing { await moveTask?.value }
        _ = await moveRelease?.result
    }

    @discardableResult
    private func releaseCore(after running: Task<Void, Never>?) -> Task<Void, any Error> {
        let release = Task { [backend] in
            await running?.value
            try await backend.cancelMoveExport()
        }
        moveRelease = release
        return release
    }

    private func resumeCore(after running: Task<Void, Never>?) async {
        do {
            try await releaseCore(after: running).value
            guard !isLoaded, gate.showsContent else { return }
            stage = .starting
            await load()
        } catch {
            showFailure(error)
        }
    }

    // MARK: The old iPhone

    /// The backup and its passphrase open every chat, so the owner confirms first, like for an export.
    @discardableResult
    public func beginMoveOut() -> Task<Void, Never>? {
        guard let mover, moveTask == nil, !moveOut.holdsCore, !moveIn.isActive, !isImporting,
            !isWorking, stage == .ready
        else { return nil }
        _ = moveOut.reduce(.begin)
        return startMove { generation in
            do {
                // The core may still be starting after a move that was cancelled.
                _ = await self.moveRelease?.result
                guard await self.authenticate() else { throw NotConfirmed() }
                try self.requireMove(generation)
                // The core takes no messages from here on.
                await self.drainOutgoing()
                try self.requireMove(generation)
                self.discardAttachment()
                self.dropHeldFiles()
                self.stopPlayback()
                let archive = try await self.backend.prepareMoveExport()
                try self.requireMove(generation)
                self.moveArchive = archive
                _ = self.moveOut.reduce(.exported(skippedFiles: archive.skippedFiles))
            } catch {
                // Whoever gave up has cleaned up.
                guard generation == self.moveGeneration else { return }
                self.moveOut = MoveOut()
                if !(error is CancellationError) {
                    self.alert = ShellAlert(
                        title: "Could not prepare the move", message: Self.describe(error))
                }
                return
            }
            await self.offer(with: mover, generation)
        }
    }

    /// Shows a new code for the same backup, because the old one is used up.
    @discardableResult
    public func retryMoveOut() -> Task<Void, Never>? {
        guard let mover, moveTask == nil, case .interrupted = moveOut.phase else { return nil }
        return startMove { await self.offer(with: mover, $0) }
    }

    private func offer(with mover: any MoveTransport, _ generation: Int) async {
        guard let archive = moveArchive else { return }
        var channel: (any MoveChannel)?
        do {
            let code = try mover.makeCode()
            _ = moveOut.reduce(.offered(code))
            let open = try await mover.accept(code)
            channel = open
            try requireMove(generation)
            try await send(archive, to: open, generation)
            let reply = try await MoveReader(open).next()
            try requireMove(generation)
            await finish(reply, on: open)
        } catch {
            if generation == moveGeneration {
                _ = moveOut.reduce(.linkLost(reason: Self.describe(error)))
            }
        }
        await channel?.close()
    }

    private func send(
        _ archive: ArchiveExport, to channel: any MoveChannel, _ generation: Int
    ) async throws {
        let size = try MoveStream.size(of: archive.file)
        _ = moveOut.reduce(.joined(total: size))
        let manifest = MoveManifest(
            archiveBytes: size, passphrase: archive.passphrase, skippedFiles: archive.skippedFiles)
        try await MoveStream.send(archive.file, manifest, to: channel) { sent in
            guard generation == self.moveGeneration else { return }
            _ = self.moveOut.reduce(.sent(sent))
        }
        try requireMove(generation)
        // On the disk before the other side can know that it has everything.
        try await backend.sealMove()
        try requireMove(generation)
        _ = moveOut.reduce(.sealed)
        moveArchive = nil
        try await channel.send(.eof)
    }

    private func finish(_ reply: MoveFrame, on channel: any MoveChannel) async {
        switch reply {
        case .committed:
            guard moveOut.reduce(.committed) == .eraseStore else { return }
            if await eraseStore() { try? await channel.send(.erased) }
        case .abort:
            guard moveOut.reduce(.refused) == .resumeCore else { return }
            await resumeCore(after: nil)
        default:
            _ = moveOut.reduce(.linkLost(reason: Self.describe(MoveFailure.unreadable)))
        }
    }

    private func eraseStore() async -> Bool {
        _ = pauseDrafts()
        do {
            try await backend.eraseStoreAfterMove()
        } catch {
            _ = moveOut.reduce(.eraseFailed)
            alert = ShellAlert(
                title: "Not everything was erased", message: Self.describe(error))
            return false
        }
        _ = moveOut.reduce(.erased)
        // Without its screen there is nobody to read that, and nobody to close it.
        if sheet == nil { moveOut = MoveOut() }
        showErasedStore()
        return true
    }

    /// Only until everything is sent.
    public func cancelMoveOut() async {
        guard moveOut.reduce(.cancelled) == .resumeCore else { return }
        await resumeCore(after: stopMove())
    }

    /// The new iPhone does not answer, so the owner will.
    public func stopWaitingForMove() {
        guard moveOut.phase == .confirming else { return }
        _ = stopMove()
        _ = moveOut.reduce(.linkLost(reason: ""))
    }

    /// The owner says that the new iPhone does not have the chats.
    public func keepChatsAfterMove() async {
        guard moveOut.reduce(.keepChosen) == .resumeCore else { return }
        await resumeCore(after: stopMove())
    }

    /// The owner says that the new iPhone has the chats, and confirms it, because nothing brings them
    /// back here.
    @discardableResult
    public func eraseAfterMove() -> Task<Void, Never>? {
        guard moveTask == nil, [.unconfirmed, .eraseFailed].contains(moveOut.phase) else {
            return nil
        }
        return startMove { generation in
            let isConfirmed = await self.authenticate()
            guard generation == self.moveGeneration else { return }
            guard isConfirmed else {
                self.alert = ShellAlert(
                    title: "Nothing was erased", message: Self.describe(NotConfirmed()))
                return
            }
            guard self.moveOut.reduce(.eraseChosen) == .eraseStore else { return }
            _ = await self.eraseStore()
        }
    }

    /// Leaves the screen that said how it ended.
    public func closeMove() {
        guard !moveOut.holdsCore, !moveIn.isActive else { return }
        let isErased = moveOut.phase == .erased
        moveOut = MoveOut()
        moveIn = MoveIn()
        if isErased { sheet = nil }
    }

    // MARK: The new iPhone

    /// Takes over the chats of the iPhone that shows this code. With a profile here, the owner
    /// confirms first, because it goes.
    @discardableResult
    public func receiveMove(_ text: String) -> Task<Void, Never>? {
        guard let mover, let code = MoveCode(text), moveTask == nil, !moveOut.holdsCore,
            !isImporting, !isWorking
        else { return nil }
        moveIn.phase = .searching
        return startMove { await self.receive(code, with: mover, $0) }
    }

    public func cancelMoveIn() {
        guard moveIn.phase != .restoring else { return }
        if moveIn.isActive { _ = stopMove() }
        moveIn = MoveIn()
    }

    private func receive(
        _ code: MoveCode, with mover: any MoveTransport, _ generation: Int
    ) async {
        var channel: (any MoveChannel)?
        var file: URL?
        do {
            if profile != nil {
                guard await authenticate() else { throw NotConfirmed() }
                try requireMove(generation)
            }
            let open = try await mover.connect(code)
            channel = open
            try requireMove(generation)
            let reader = MoveReader(open)
            guard case .manifest(let manifest) = try await reader.next() else {
                throw MoveFailure.unreadable
            }
            if let free = mover.freeBytes(), free < manifest.neededBytes {
                throw MoveFailure.notEnoughSpace
            }
            // Protected, and deleted with everything else that is temporary if the app ends.
            let copy = try await backend.reserveCapture(name: "move.zip")
            file = copy
            try requireMove(generation)
            moveIn.phase = .receiving(MoveProgress(total: manifest.archiveBytes))
            try await MoveStream.receive(manifest, from: reader, into: copy) { received in
                guard generation == self.moveGeneration else { return }
                self.moveIn.phase = .receiving(
                    MoveProgress(done: received, total: manifest.archiveBytes))
            }
            try requireMove(generation)
            await restore(manifest, from: copy, reader, open, generation)
        } catch {
            try? await channel?.send(.abort)
            if generation == moveGeneration {
                moveIn.phase = .failed(reason: Self.describe(error))
            }
        }
        if let file { await backend.removeCapture(file) }
        await channel?.close()
    }

    /// The word goes out only once all chats are checked, in their place, and open. When they are in
    /// their place but not complete, the old iPhone hears nothing: it must neither erase its copy nor
    /// start it again, so its owner decides.
    private func restore(
        _ manifest: MoveManifest, from file: URL, _ reader: MoveReader,
        _ channel: any MoveChannel, _ generation: Int
    ) async {
        moveIn.phase = .restoring
        guard
            let restored = await replaceChats(
                from: file, passphrase: manifest.passphrase, isConfirmed: true)
        else {
            try? await channel.send(.abort)
            if generation == moveGeneration {
                moveIn.phase = .failed(reason: "The chats were not restored.")
            }
            return
        }
        var isErased = false
        if restored.isComplete { isErased = await askToErase(reader, channel) }
        if generation == moveGeneration { moveIn = MoveIn() }
        // Also after the app was left, because nothing else here says what is left to do.
        if let result = Self.moveAlert(
            restored, missing: restored.skipped + manifest.skippedFiles, isErased: isErased)
        {
            alert = result
        }
    }

    private static func moveAlert(
        _ restored: RestoredStore, missing: Int, isErased: Bool
    ) -> ShellAlert? {
        let loss = missing > 0 ? "\(missing) attachments are missing here. " : ""
        if isErased {
            return missing > 0
                ? ShellAlert(
                    title: "Not everything was moved",
                    message: loss + "They could not be read on the old iPhone.") : nil
        }
        let warning = "Two iPhones with the same chats break their encryption."
        guard restored.isComplete else {
            return ShellAlert(
                title: "The old iPhone was not erased",
                message: loss + (restored.isOpen ? "" : "Your chats have not opened here yet. ")
                    + "The old iPhone keeps its chats turned off until you answer there. Choose "
                    + "“Erase this iPhone” on it once you have everything you need here. " + warning
            )
        }
        return ShellAlert(
            title: "Your chats are here",
            message: loss + "The old iPhone did not confirm that it is empty. Open Nordveil there "
                + "and choose “Erase this iPhone”. " + warning)
    }

    /// Whether the old iPhone answered in time that it is empty.
    private func askToErase(_ reader: MoveReader, _ channel: any MoveChannel) async -> Bool {
        guard (try? await channel.send(.committed)) != nil else { return false }
        let answer = Task { try? await reader.next() }
        DispatchQueue.global().asyncAfter(deadline: .now() + moveAnswerLimit) { answer.cancel() }
        return await withTaskCancellationHandler {
            await answer.value == .erased
        } onCancel: {
            answer.cancel()
        }
    }
}
