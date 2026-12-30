// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let user = ("/u", Fixture.reply("/_create user", who: "B"))
private let refusal = Data(
    #"{"error":{"_owsf":true,"error":{"errorType":{"_owsf":true,"chatNotStopped":{}}}}}"#.utf8)

private func started(_ replies: [(String, Data)] = []) async throws -> (ChatClient, ScriptedLink) {
    let link = ScriptedLink(replies + [user])
    let client = ChatClient(link: link)
    _ = try await client.start()
    return (client, link)
}

private func recordedNetwork() throws -> NetworkConfig {
    NetworkConfig(
        raw: try WireReply.decode(NetworkReply.self, from: Fixture.setting("/network", who: "L"))
            .networkConfig)
}

private func reply(network: NetworkConfig) throws -> Data {
    try JSONEncoder().encode(
        JSONValue.object([
            "result": .object(["networkConfig": .object(["networkConfig": network.raw])])
        ]))
}

@Test func savedProxyIsAppliedBeforeAnythingConnects() async throws {
    var network = try recordedNetwork()
    network.proxy = SocksProxy()
    let saved = ScriptedLink.settings(saved: try reply(network: network))
    let (client, link) = try await started([("/_get app settings", saved)])
    let applied = try #require(await link.sent.firstIndex { $0.hasPrefix("/_network {") })
    let start = try #require(await link.sent.firstIndex { $0.hasPrefix("/_start") })
    #expect(applied < start)
    #expect(await link.sent[applied].contains(#""socksProxy":"127.0.0.1:9050""#))
    _ = try await client.start()
    #expect(await link.sent.filter { $0.hasPrefix("/_network {") }.count == 1)
}

/// Without saved settings the core would never route privately, and with a proxy it would turn to
/// onion hosts on its own.
@Test func freshInstallStartsOnTheDefaultsOfUpstreamsApp() async throws {
    var current = try recordedNetwork()
    current.raw["newField"] = .string("kept")
    let (client, link) = try await started([("/network", try reply(network: current))])
    let sent = await link.sent
    let applied = try #require(sent.firstIndex { $0.hasPrefix("/_network {") })
    let start = try #require(sent.firstIndex { $0.hasPrefix("/_start") })
    #expect(applied < start)
    for field in [
        #""smpProxyMode":"always""#, #""smpProxyFallback":"allowProtected""#,
        #""hostMode":"public""#, #""requiredHostMode":true"#, #""newField":"kept""#,
    ] {
        #expect(sent[applied].contains(field))
    }
    #expect(
        !sent.contains { $0.hasPrefix("/_save") }, "Defaults stay defaults until the user saves")
    _ = client
}

@Test func savedChoiceWinsOverTheDefaults() async throws {
    var network = NetworkConfig()
    network.privateRouting = .never
    let (_, link) = try await started([
        ("/_get app settings", ScriptedLink.settings(saved: try reply(network: network)))
    ])
    let applied = try #require(await link.sent.first { $0.hasPrefix("/_network {") })
    #expect(applied.contains(#""smpProxyMode":"never""#))
}

@Test func refusedProxyKeepsTheCoreOffline() async throws {
    var network = try recordedNetwork()
    network.proxy = SocksProxy()
    let link = ScriptedLink([
        user, ("/_get app settings", ScriptedLink.settings(saved: try reply(network: network))),
        ("/_network", refusal),
    ])
    let client = ChatClient(link: link)
    await #expect(throws: ChatFailure.self) { try await client.start() }
    #expect(await !link.sent.contains { $0.hasPrefix("/_start") })
}

@Test func networkSettingsAreAppliedThenSaved() async throws {
    let (client, link) = try await started()
    try await client.set(try recordedNetwork())
    let verbs = await link.sent.suffix(3).map { $0.prefix(9) }
    #expect(verbs == ["/_network", "/_get app", "/_save ap"])
    await link.answer("/_network", with: refusal)
    await #expect(throws: ChatFailure.self) { try await client.set(NetworkConfig()) }
    #expect(await link.sent.last?.hasPrefix("/_network") == true, "Refused settings are not saved")
}

@Test func profileEditSendsTheWholeRecordBack() async throws {
    let (client, link) = try await started([
        ("/users", Fixture.setting("/users", who: "L", last: true)),
        ("/_profile", Fixture.setting("/_profile", who: "L")),
    ])
    try await client.rename(ProfileNames(displayName: "ann", bio: "new"))
    let sent = try #require(await link.sent.last)
    #expect(sent.hasPrefix("/_profile 1 "))
    #expect(sent.contains(#""displayName":"ann""#) && sent.contains(#""shortDescr":"new""#))
    #expect(sent.contains(#""timedMessages":{"allow":"yes","ttl":86400}"#))
}

/// Each edit sends the whole record back, so one that read too early would undo the other.
@Test func editsOfOneRecordWaitForEachOther() async throws {
    let (client, link) = try await started([
        ("/users", Fixture.setting("/users", who: "L", last: true)),
        ("/_profile", Fixture.setting("/_profile", who: "L")),
        ("/_info #1", Fixture.setting("/_info #1", who: "L")),
        ("/_group_profile", Fixture.setting("/_group_profile", who: "L")),
    ])
    let edits:
        [(
            write: String, one: @Sendable () async throws -> Void,
            two: @Sendable () async throws -> Void
        )] = [
            (
                "/_profile", { try await client.rename(ProfileNames(displayName: "ann")) },
                { try await client.set(ProfileImage?.none) }
            ),
            (
                "/_group_profile",
                { _ = try await client.rename(group: 1, ProfileNames(displayName: "crew")) },
                { _ = try await client.set(ProfileImage?.none, group: 1) }
            ),
        ]
    for edit in edits {
        let hold = await link.hold(edit.write)
        async let first: Void = edit.one()
        await hold.reached()
        async let second: Void = edit.two()
        for _ in 0..<100 { await Task.yield() }
        #expect(await link.sent.last?.hasPrefix(edit.write) == true, "The second has read nothing")
        hold.release()
        _ = try await (first, second)
        #expect(await link.sent.filter { $0.hasPrefix(edit.write) }.count == 2)
    }
}

@Test func commandsUseTheProfileThatIsActiveNow() async throws {
    let second = String(decoding: user.1, as: UTF8.self)
        .replacingOccurrences(of: #""userId":1"#, with: #""userId":2"#)
    let (client, link) = try await started([
        ("/_user 2", Data(second.utf8)), ("/_get chats", Fixture.reply("/_get chats", who: "B")),
    ])
    #expect(try await client.switchProfile(to: 2).userID == 2)
    _ = try await client.conversations()
    #expect(await link.sent.last == "/_get chats 2 pcc=on")
}

@Test func deletingTheLastProfileStopsTheCoreAndNeverSuspendsIt() async throws {
    let (client, link) = try await started([("/_stop", Fixture.setting("/_stop", who: "L"))])
    try await client.deleteProfile(1)
    #expect(await link.sent.suffix(2) == ["/_delete user 1 del_smp=on", "/_stop"])
    #expect(await !client.suspend())
    await client.stopNow()
    try await client.resume()
    #expect(await !link.sent.contains { $0.hasPrefix("/_app") })
    await #expect(throws: ChatFailure.noActiveUser) { try await client.conversations() }
}

@Test func exportRunsWhileTheCoreIsStopped() async throws {
    let (client, link) = try await started([
        ("/_stop", Fixture.setting("/_stop", who: "L")),
        ("/_db export", Fixture.setting("/_db export", who: "L")),
    ])
    let archive = try await client.exportArchive()
    #expect(archive.passphrase == "00ff" && archive.skippedFiles == 0)
    #expect(
        await link.sent.suffix(4) == [
            "archive prepare", "/_stop", #"/_db export {"archivePath":"/tmp/backup.zip"}"#,
            "/_start main=on snd_files=on",
        ])
    #expect(await client.suspend(), "The core runs again, so it can be suspended")
}

@Test func failedExportStartsTheCoreAgainAndLeavesNoFile() async throws {
    let (client, link) = try await started([("/_db export", refusal)])
    await #expect(throws: ChatFailure.other("chatNotStopped")) { try await client.exportArchive() }
    #expect(await link.sent.suffix(2) == ["/_start main=on snd_files=on", "archive remove"])
}

@Test func leavingDuringAnExportWaitsForTheRestart() async throws {
    let (client, link) = try await started([
        ("/_db export", Fixture.setting("/_db export", who: "L"))
    ])
    let hold = await link.hold("/_db export")
    let export = Task { try await client.exportArchive() }
    await hold.reached()
    let suspended = Task { await client.suspend() }
    for _ in 0..<100 { await Task.yield() }
    #expect(await !link.sent.contains { $0.hasPrefix("/_app suspend") })
    hold.release()
    _ = try await export.value
    #expect(await suspended.value)
    #expect(await link.sent.last?.hasPrefix("/_app suspend") == true)
}

/// A suspended core that is stopped never starts again, so expiry may only close the database.
@Test func expiryDuringAnExportDoesNotSuspendTheStoppedCore() async throws {
    let (client, link) = try await started([
        ("/_db export", Fixture.setting("/_db export", who: "L"))
    ])
    let hold = await link.hold("/_db export")
    let export = Task { try await client.exportArchive() }
    await hold.reached()
    await client.stopNow()
    hold.release()
    await #expect(throws: ScriptedLink.StoreError.self) { try await export.value }
    #expect(await !link.sent.contains { $0.hasPrefix("/_app") })
    try await client.resume()
    _ = try await client.start()
    #expect(await link.sent.last == "/_start main=on snd_files=on")
}

@Test func memberChatIsCreatedThenAnnounced() async throws {
    let (client, link) = try await started([
        ("/_create member contact", Fixture.setting("/_create member contact", who: "B")),
        ("/_invite member contact", Fixture.setting("/_invite member contact", who: "B")),
    ])
    #expect(try await client.message(member: 3, group: 1).status == .connecting)
    #expect(await link.sent.last == "/_invite member contact @4")
    await link.answer("/_invite member contact", with: refusal)
    let unsent = try await client.message(member: 3, group: 1)
    #expect(unsent.status == .unsentInvite, "The chat stays, so the invitation can be sent again")
}

@Test func serversThatCannotWorkAreNotSaved() async throws {
    let refused = try #require(
        Fixture.settingsLines.last {
            $0.command?.hasPrefix("/_validate_servers") == true
        })
    let (client, link) = try await started([
        ("/_servers 1", Fixture.setting("/_servers", who: "L")),
        ("/_validate_servers", refused.json),
    ])
    let servers = try await client.servers()
    await #expect(throws: ChatFailure.invalidServers("No message servers are on.")) {
        try await client.set(servers)
    }
    let operators = servers.groups.compactMap(\.operator)
    await #expect(throws: ChatFailure.self) { try await client.set(operators) }
    #expect(await !link.sent.contains { $0.hasPrefix("/_servers 1 [") })
    #expect(await !link.sent.contains { $0.hasPrefix("/_operators [") })
}

@Test func aliasStaysOnOneLine() async throws {
    let (client, link) = try await started([("/_set alias", Fixture.setting("/_set alias @3 B"))])
    _ = try await client.setAlias(" Bobby\nB ", contact: 3)
    #expect(await link.sent.last == "/_set alias @3 Bobby B")
}
