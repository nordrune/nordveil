// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let start = "/_start main=on snd_files=on"

private func started(_ link: ScriptedLink) async throws -> ChatClient {
    let client = ChatClient(link: link)
    _ = try await client.start()
    return client
}

private func link() -> ScriptedLink {
    ScriptedLink([
        ("/u", Fixture.reply("/_create user", who: "B")),
        ("/_create user", Fixture.reply("/_create user", who: "B")),
        ("/_db export", Fixture.setting("/_db export", who: "L")),
    ])
}

extension ScriptedLink {
    fileprivate var starts: Int { sent.count { $0.hasPrefix("/_start") } }
}

@Suite struct MoveClientTests {
    @Test func coreStaysOffWhileTheChatsAreOnTheirWay() async throws {
        let link = link()
        let client = try await started(link)
        let archive = try await client.prepareMoveExport()
        #expect(archive.passphrase == "00ff")
        #expect(await link.sent.last == #"/_db export {"archivePath":"/tmp/backup.zip"}"#)
        // Leaving and coming back, a background round, and everything else that could start it.
        #expect(await !client.suspend())
        await client.closeStore()
        try await client.resume()
        await #expect(throws: ChatFailure.moveUnconfirmed) { try await client.start() }
        await #expect(throws: ChatFailure.moveUnconfirmed) {
            try await client.createProfile(displayName: "x", fullName: "")
        }
        await #expect(throws: ChatFailure.notPossibleNow) { try await client.exportArchive() }
        await #expect(throws: ChatFailure.notPossibleNow) { try await client.prepareMoveExport() }
        await #expect(throws: ChatFailure.notPossibleNow) {
            try await client.importArchive(from: URL(filePath: "/tmp/b"), passphrase: "p")
        }
        #expect(await link.starts == 1)
        #expect(await !link.sent.contains { $0.hasPrefix("/_app") })
    }

    @Test func givingUpStartsTheCoreAndDeletesTheBackup() async throws {
        let link = link()
        let client = try await started(link)
        _ = try await client.prepareMoveExport()
        try await client.cancelMoveExport()
        #expect(await link.sent.suffix(3) == ["archive remove", "move mark false", start])
        #expect(await client.suspend(), "The core runs again")
        let count = await link.sent.count
        try await client.cancelMoveExport()
        #expect(await link.sent.count == count)
    }

    @Test func givingUpOnTheWayOutLeavesTheStartToTheReturn() async throws {
        let link = link()
        let client = try await started(link)
        _ = try await client.prepareMoveExport()
        _ = await client.suspend()
        await client.closeStore()
        try await client.cancelMoveExport()
        #expect(await link.starts == 1)
        try await client.resume()
        _ = try await client.start()
        #expect(await link.starts == 2)
    }

    @Test func failedBackupStartsTheCoreAgain() async throws {
        let link = link()
        let client = try await started(link)
        await link.answer("/_db export", with: Fixture.media("/_send #1"))
        await #expect(throws: (any Error).self) { try await client.prepareMoveExport() }
        #expect(await link.sent.suffix(2) == [start, "archive remove"])
        #expect(await client.suspend())
    }

    /// The app can end at any moment, and only the note on the disk is left then.
    @Test func sealedMoveOutlivesTheApp() async throws {
        let link = link()
        let client = try await started(link)
        _ = try await client.prepareMoveExport()
        try await client.sealMove()
        #expect(await link.sent.suffix(2) == ["move mark true", "archive remove"])
        let next = ChatClient(link: link)
        await #expect(throws: ChatFailure.moveUnconfirmed) { try await next.start() }
        #expect(await link.starts == 1)
        try await next.cancelMoveExport()
        _ = try await next.start()
        #expect(await link.starts == 2)
    }

    @Test @MainActor func backgroundRoundDoesNotWakeAMovedStore() async throws {
        let link = link()
        try await link.setMoveUnconfirmed(true)
        let client = ChatClient(link: link)
        let activity = CoreActivity(client: client, latch: SuspensionLatch())
        #expect(await !activity.wake())
        #expect(await link.starts == 0)
    }

    @Test func erasedStoreIsReplacedByAnEmptyOne() async throws {
        let link = link()
        let client = try await started(link)
        await #expect(throws: ChatFailure.notPossibleNow) { try await client.eraseStoreAfterMove() }
        _ = try await client.prepareMoveExport()
        try await client.sealMove()
        await link.failErasures(1)
        await #expect(throws: ScriptedLink.StoreError.self) {
            try await client.eraseStoreAfterMove()
        }
        await #expect(throws: ChatFailure.moveUnconfirmed) { try await client.start() }
        try await client.eraseStoreAfterMove()
        #expect(await link.sent.last == "store erase")
        let count = await link.sent.count
        _ = try await client.createProfile(displayName: "new", fullName: "")
        let sent = await link.sent.dropFirst(count)
        #expect(sent.first?.hasPrefix("/set file paths") == true, "The new store knows nothing")
        #expect(sent.last == start)
    }
}
