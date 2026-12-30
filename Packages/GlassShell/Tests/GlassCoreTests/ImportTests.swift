// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let backup = URL(filePath: "/tmp/b.zip")
private let staged = ScriptedLink.staged

private func answer(_ who: String, _ prefix: String) -> Data {
    Fixture.archiveLines.first { $0.who == who && $0.command?.hasPrefix(prefix) == true }!.json
}

private func started() async throws -> (ChatClient, ScriptedLink) {
    let link = ScriptedLink([("/u", Fixture.reply("/_create user", who: "B"))])
    let client = ChatClient(link: link)
    _ = try await client.start()
    return (client, link)
}

extension ScriptedLink {
    fileprivate func steps(after count: Int) -> [String] {
        sent.dropFirst(count).map { $0.split(separator: " ").prefix(3).joined(separator: " ") }
    }
}

@Suite struct ArchiveImportTests {
    @Test func storeIsCheckedBeforeItReplacesAnother() async throws {
        let (client, link) = try await started()
        let before = await link.sent.count
        #expect(try await client.importArchive(from: backup, passphrase: " secret\n") == 0)
        #expect(
            await link.steps(after: before) == [
                "import prepare", "/_app suspend 0", ScriptedLink.close,
                "import open own", "staged /set file", "staged /_db import",
                "import open secret", "staged /sql chat", "staged /sql agent",
                "staged /_db encryption",
                "import open own", "staged /sql chat", "staged /sql agent", "staged /u",
                "import close", "import commit",
            ])
        #expect(
            await link.sent.contains(
                staged + #"/_db encryption {"currentKey":"secret","newKey":"00ff"}"#))
        // The next core knows none of the settings of the old one.
        let after = await link.sent.count
        _ = try await client.start()
        let steps = await link.steps(after: after)
        #expect(steps.prefix(3) == ["/set file paths", "/_files_encrypt on", "/u"])
        #expect(steps.contains("/network") && steps.last == "/_start main=on snd_files=on")
        #expect(!steps.contains { $0.hasPrefix("/_app") })
    }

    /// Every way a backup can be bad, and the last step that may still happen for it.
    @Test(arguments: [
        ("import prepare", ChatFailure.unreadableFile, "import prepare"),
        ("import open secret", .wrongPassphrase, "import open secret"),
        ("import open secret", .newerBackup, "import open secret"),
    ])
    func badBackupLeavesTheOldStore(
        step: String, failure: ChatFailure, last: String
    ) async throws {
        let (client, link) = try await started()
        await link.failImport(step, with: failure)
        await #expect(throws: failure) {
            try await client.importArchive(from: backup, passphrase: "secret")
        }
        let steps = await link.sent
        let end = try #require(steps.lastIndex(of: last))
        #expect(steps.dropFirst(end + 1).prefix(2) == ["import discard", ScriptedLink.reopen])
        #expect(!steps.contains("import commit"))
        _ = try await client.start()
    }

    @Test func cutArchiveIsNamedAsDamaged() async throws {
        let (client, link) = try await started()
        await link.answer(staged + "/_db import", with: answer("C", "/_db import"))
        await #expect(throws: ChatFailure.damagedBackup) {
            try await client.importArchive(from: backup, passphrase: "secret")
        }
        #expect(await link.sent.last == "/_app activate restore=on", "The old core goes on")
    }

    /// The core imports it, opens it, and even changes its passphrase without an error.
    @Test func damagedPageIsFoundBeforeThePassphraseChanges() async throws {
        let (client, link) = try await started()
        await link.answer(staged + "/sql chat", with: answer("F", "/sql chat"))
        await #expect(throws: ChatFailure.damagedBackup) {
            try await client.importArchive(from: backup, passphrase: "secret")
        }
        #expect(await !link.sent.contains { $0.hasPrefix(staged + "/_db encryption") })
        #expect(await !link.sent.contains("import commit"))
    }

    @Test func failedCheckIsNoPass() async throws {
        let (client, link) = try await started()
        await link.answer(staged + "/sql agent", with: Fixture.media("/_send #1"))
        await #expect(throws: ChatFailure.damagedBackup) {
            try await client.importArchive(from: backup, passphrase: "secret")
        }
    }

    @Test func emptyPassphraseTouchesNothing() async throws {
        let (client, link) = try await started()
        let before = await link.sent.count
        await #expect(throws: ChatFailure.wrongPassphrase) {
            try await client.importArchive(from: backup, passphrase: " \n")
        }
        #expect(await link.sent.count == before)
    }

    @Test func coreThatNeverRanIsNotSuspended() async throws {
        let link = ScriptedLink()
        let client = ChatClient(link: link)
        await link.answer("/u", with: Fixture.media("/_send #1"))
        _ = try? await client.start()
        _ = try await client.importArchive(from: backup, passphrase: "secret")
        #expect(await !link.sent.contains { $0.hasPrefix("/_app") })
    }

    /// iOS kills an app that keeps a database open in the background.
    @Test(arguments: [true, false])
    func leavingGivesUpAndOpensNothing(isExpired: Bool) async throws {
        let (client, link) = try await started()
        let hold = await link.hold(staged + "/_db import")
        let work = Task { try await client.importArchive(from: backup, passphrase: "secret") }
        await hold.reached()
        let leave = Task {
            if isExpired { await client.stopNow() } else { _ = await client.suspend() }
        }
        for _ in 0..<100 { await Task.yield() }
        hold.release()
        await leave.value
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(await link.sent.last == "import discard")
        #expect(await !link.sent.contains("import commit"))
        #expect(await !link.sent.contains(ScriptedLink.reopen))
        try await client.resume()
        #expect(await link.sent.suffix(2) == [ScriptedLink.reopen, "/_app activate restore=on"])
    }

    /// The archive is still being copied, so the live core has not been stopped yet.
    @Test func leavingWhileTheArchiveIsCopiedStopsTheCore() async throws {
        let (client, link) = try await started()
        let hold = await link.hold("import prepare")
        let work = Task { try await client.importArchive(from: backup, passphrase: "secret") }
        await hold.reached()
        let leave = Task { await client.suspend() }
        for _ in 0..<100 { await Task.yield() }
        hold.release()
        #expect(await leave.value, "The caller has to wait for the core before it closes the store")
        #expect(await link.sent.last == "/_app suspend 15000000")
        _ = await work.result
    }

    @Test func storeThatDoesNotOpenInPlaceStartsTheOldOne() async throws {
        let (client, link) = try await started()
        await link.failImport("import commit", with: .damagedBackup)
        await #expect(throws: ChatFailure.damagedBackup) {
            try await client.importArchive(from: backup, passphrase: "secret")
        }
        #expect(
            await link.sent.suffix(2) == [
                "/_start main=on snd_files=on", "/_app activate restore=on",
            ])
        let sent = await link.sent
        let commit = try #require(sent.lastIndex(of: "import commit"))
        #expect(sent.dropFirst(commit).contains(ScriptedLink.reopen))
    }
}

@Suite struct StagedStoreTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private var live: URL { root.appending(path: "Nordveil") }

    private func write(_ text: String, to folder: URL, _ name: String = "chat.db") throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appending(path: name))
    }

    private func read(_ folder: URL) -> String? {
        (try? Data(contentsOf: folder.appending(path: "chat.db")))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func swapCanBeUndone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = StagedStore(beside: live)
        try write("old", to: live)
        try staging.prepare(protection: nil, storeProtection: nil)
        try write("new", to: staging.store)
        try write("copy", to: staging.store, "chat.db.bak")
        try staging.removeLeftovers()
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: staging.store.path()).count == 1)
        try staging.swap()
        #expect(read(live) == "new" && read(staging.store) == "old")
        try staging.swap()
        #expect(read(live) == "old")
        try staging.remove()
        #expect(read(live) == "old")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path()) == ["Nordveil"])
    }
}

@MainActor
@Suite struct ImportModelTests {
    private func opened(_ backend: FakeBackend, isOwner: Bool = true) async -> ShellModel {
        await backend.set(conversations: [conversation(1)])
        let model = ShellModel(backend: backend, authenticate: { isOwner })
        await model.send(.phase(.active, at: .now))?.value
        return model
    }

    @Test func onlyTheOwnerReplacesChats() async {
        let backend = FakeBackend()
        let model = await opened(backend, isOwner: false)
        #expect(await !model.importArchive(from: backup, passphrase: "p"))
        #expect(await !backend.calls.contains(.change("import p")))
        #expect(model.stage == .ready && model.alert != nil)
    }

    @Test func freshInstallNeedsNoConfirmation() async {
        let backend = FakeBackend(profile: nil)
        let model = await opened(backend, isOwner: false)
        #expect(model.stage == .needsProfile)
        #expect(await model.importArchive(from: backup, passphrase: "p"))
    }

    @Test func nothingOfTheOldChatsStays() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        model.select("@1")
        model.drafts["@1"] = "unsent"
        model.sheet = .settings
        await backend.set(conversations: [conversation(9)])
        #expect(await model.importArchive(from: backup, passphrase: "p"))
        #expect(model.conversations.map(\.id) == ["@9"])
        #expect(model.selection == nil && model.drafts.isEmpty && model.sheet == nil)
        #expect(!model.isImporting)
    }

    @Test func failureKeepsTheChatsAndTheSheet() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        model.select("@1")
        model.sheet = .settings
        await backend.fail(.change("import p"), with: .wrongPassphrase)
        #expect(await !model.importArchive(from: backup, passphrase: "p"))
        #expect(model.selection == "@1" && model.sheet == .settings && !model.isImporting)
        #expect(model.alert?.message.contains("passphrase") == true)
    }
}
