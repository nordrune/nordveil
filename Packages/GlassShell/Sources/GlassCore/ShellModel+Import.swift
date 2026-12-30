// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

extension ShellModel {
    /// Replaces everything on this device with a backup. With a profile here, the owner confirms with
    /// Face ID or the passcode first. A failure leaves the chats as they were.
    @discardableResult
    public func importArchive(from url: URL, passphrase: String) async -> Bool {
        guard let restored = await replaceChats(from: url, passphrase: passphrase) else {
            return false
        }
        if restored.skipped > 0 {
            alert = ShellAlert(
                title: "Not everything was restored",
                message: "\(restored.skipped) attachments could not be copied. "
                    + "The messages are here.")
        }
        return true
    }

    /// Nil when nothing was replaced. `isConfirmed` says that the owner has just confirmed this.
    func replaceChats(
        from url: URL, passphrase: String, isConfirmed: Bool = false
    ) async -> RestoredStore? {
        guard !isImporting else { return nil }
        var skipped: Int?
        await work("Could not restore the backup") { _ in
            if self.profile != nil, !isConfirmed {
                let isConfirmed = try await self.current { await self.authenticate() }
                guard isConfirmed else { throw NotConfirmed() }
            }
            try await self.current { await self.drainOutgoing() }
            self.discardAttachment()
            self.stopPlayback()
            self.isImporting = true
            defer { self.isImporting = false }
            let owner = self.pauseDrafts()
            do {
                skipped = try await self.backend.importArchive(from: url, passphrase: passphrase)
            } catch {
                self.resumeDrafts(of: owner)
                throw error
            }
        }
        guard let skipped else { return nil }
        await showRestoredStore()
        return RestoredStore(skipped: skipped, isOpen: stage == .ready)
    }
}

/// A backup that has taken the place of the chats.
struct RestoredStore: Equatable, Sendable {
    /// Attachments that could not be copied.
    let skipped: Int
    let isOpen: Bool

    var isComplete: Bool { skipped == 0 && isOpen }
}

/// The owner has to confirm what opens or replaces every chat, even with the app lock turned off.
struct NotConfirmed: LocalizedError {
    var errorDescription: String? {
        "Confirm with Face ID or your passcode. This iPhone needs a passcode for that."
    }
}
