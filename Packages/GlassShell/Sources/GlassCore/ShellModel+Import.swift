// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

extension ShellModel {
    /// Replaces everything on this device with a backup. With a profile here, the owner confirms with
    /// Face ID or the passcode first. A failure leaves the chats as they were.
    @discardableResult
    public func importArchive(from url: URL, passphrase: String) async -> Bool {
        await importArchive(from: url, passphrase: passphrase, isConfirmed: false)
    }

    /// `isConfirmed` says that the owner has just confirmed this.
    func importArchive(from url: URL, passphrase: String, isConfirmed: Bool) async -> Bool {
        guard !isImporting else { return false }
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
            skipped = try await self.backend.importArchive(from: url, passphrase: passphrase)
        }
        guard let skipped else { return false }
        await showRestoredStore()
        if skipped > 0 {
            alert = ShellAlert(
                title: "Not everything was restored",
                message: "\(skipped) attachments could not be copied. The messages are here.")
        }
        return true
    }
}

/// The owner has to confirm what opens or replaces every chat, even with the app lock turned off.
struct NotConfirmed: LocalizedError {
    var errorDescription: String? {
        "Confirm with Face ID or your passcode. This iPhone needs a passcode for that."
    }
}
