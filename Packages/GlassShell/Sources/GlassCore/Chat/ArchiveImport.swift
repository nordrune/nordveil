// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Where the core finds the archive and puts the staged store.
public struct ImportPlace: Equatable, Sendable {
    public let archive: String
    public let unpacked: String
    public let paths: CorePaths

    public init(archive: String, unpacked: String, paths: CorePaths) {
        self.archive = archive
        self.unpacked = unpacked
        self.paths = paths
    }
}

/// A second store beside the live one, with a core of its own.
public protocol ImportLink: Sendable {
    /// Copies the archive into an empty place. Throws when it cannot be read, before anything else
    /// happens.
    func prepareImport(from url: URL) async throws -> ImportPlace
    /// Opens the staged store, and closes it first if it is open. Nil is the passphrase of this
    /// device.
    func openImport(passphrase: String?) async throws
    func exchangeImport(_ command: String) async throws -> Data
    func closeImport() async
    /// Exchanges the staged store with the live one in one step, opens it there, and deletes the old
    /// one. If it does not open, the old one is back in its place, closed.
    func commitImport() async throws
    /// Deletes everything that `prepareImport` and the core made.
    func discardImport() async
}

/// Turns a backup into a store that this device can open. The core overwrites a database before it
/// knows whether the archive is good, and it reports success for damaged ones, so all of this happens
/// in the staged store, and every page is checked before the store may replace another.
struct ArchiveImport {
    let link: any CoreLink
    let passphrase: String

    /// Returns how many attachments the core could not copy.
    func run(in place: ImportPlace) async throws -> Int {
        // The core imports only into a store that is open, so it starts with an empty one.
        try await link.openImport(passphrase: nil)
        try await ask(.setFilePaths(place.paths), DoneReply.self)
        let skipped: Int
        do {
            let command = WireCommand.importArchive(
                path: place.archive, temporary: place.unpacked)
            skipped = try await ask(command, ArchiveReply.self).archiveErrors.count
        } catch is ChatFailure {
            throw ChatFailure.damagedBackup
        }

        try await link.openImport(passphrase: passphrase)
        try await check(.pages)
        try await ask(
            .encryptDatabase(from: passphrase, to: link.databasePassphrase()), DoneReply.self)

        try await link.openImport(passphrase: nil)
        try await check(.structure)
        do {
            try await ask(.showActiveUser, ActiveUserReply.self)
        } catch ChatFailure.noActiveUser {
            throw ChatFailure.emptyBackup
        }
        await link.closeImport()
        return skipped
    }

    private func check(_ check: DatabaseCheck) async throws {
        for database in Database.allCases {
            let rows = try? await ask(.checkDatabase(database, check), RowsReply.self)
            try Task.checkCancellation()
            guard rows?.passes(check) == true else { throw ChatFailure.damagedBackup }
        }
    }

    @discardableResult
    private func ask<Body: WireBody>(
        _ command: WireCommand, _ body: Body.Type
    ) async throws -> Body {
        try Task.checkCancellation()
        return try WireReply.decode(body, from: await link.exchangeImport(command.text))
    }
}
