// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private actor ScriptedLink: CoreLink {
    nonisolated let events = AsyncStream<ChatEvent> { $0.finish() }
    private(set) var sent: [String] = []
    private let replies: [(String, Data)]

    init(_ replies: [(String, Data)] = []) {
        self.replies = replies
    }

    func open() async throws -> CorePaths {
        CorePaths(files: "/f", temporary: "/t", assets: "/w")
    }

    func exchange(_ command: String) async throws -> Data {
        sent.append(command)
        return replies.first { command.hasPrefix($0.0) }?.1
            ?? Data(#"{"result":{"_owsf":true,"cmdOk":{}}}"#.utf8)
    }
}

private let user = ("/u", Fixture.reply("/_create user", who: "B"))
private let noUser = (
    "/u",
    Data(
        #"{"error":{"_owsf":true,"error":{"errorType":{"_owsf":true,"noActiveUser":{}}}}}"#.utf8)
)

private func started(_ replies: [(String, Data)]) async throws -> (ChatClient, ScriptedLink) {
    let link = ScriptedLink([user] + replies)
    let client = ChatClient(link: link)
    _ = try await client.start()
    return (client, link)
}

@Test func foldersAreSetBeforeTheCoreStartsAndOnlyOnce() async throws {
    let (client, link) = try await started([])
    _ = try await client.start()
    let verbs = await link.sent.map { $0.split(separator: " ").prefix(2).joined(separator: " ") }
    #expect(
        verbs == [
            "/set file", "/_files_encrypt on", "/u", "/_start main=on", "/u", "/_start main=on",
        ])
}

@Test func withoutAProfileNothingStarts() async throws {
    let link = ScriptedLink([noUser, ("/_create user", user.1)])
    let client = ChatClient(link: link)
    #expect(try await client.start() == nil)
    try await client.resume()
    #expect(await !link.sent.contains { $0.hasPrefix("/_start") || $0.hasPrefix("/_app") })
    await #expect(throws: ChatFailure.noActiveUser) { try await client.conversations() }
    #expect(try await client.createProfile(displayName: "bob", fullName: "").userID == 1)
    #expect(await link.sent.last == "/_start main=on snd_files=on")
}

@Test func linkIsPreparedThenConnected() async throws {
    let (client, link) = try await started([
        ("/_connect plan", Fixture.reply("/_connect plan", who: "B")),
        ("/_prepare contact", Fixture.reply("/_prepare contact", who: "B")),
        ("/_connect contact", Fixture.reply("/_connect contact", who: "B")),
    ])
    let offer = try await client.offer(for: ConnectLink("https://smp11.simplex.im/a#x")!)
    let chat = try await client.connect(offer)
    #expect(chat.ref == .contact(3) && chat.status == .connecting)
    #expect(await link.sent.last == "/_connect contact @3 incognito=off")
}

@Test func leavingComesBeforeDeletingAGroupWeAreIn() async throws {
    let (client, link) = try await started([
        ("/_leave", Fixture.reply("/_leave", who: "B")),
        ("/_delete", Fixture.reply("/_delete #1", who: "B", last: true)),
    ])
    let access = GroupAccess(canInvite: false, mustLeaveBeforeDelete: true, memberCount: 2)
    try await client.remove(Conversation(ref: .group(1), name: "team", group: access))
    #expect(await link.sent.suffix(2) == ["/_leave #1", "/_delete #1 full notify=on"])
}

@Test func removingARequestRejectsIt() async throws {
    let (client, link) = try await started([("/_reject", Fixture.reply("/_reject", who: "A"))])
    try await client.remove(
        Conversation(ref: .contact(4), name: "carol", status: .request(.contact(2))))
    #expect(await link.sent.last == "/_reject 2")
}

@Test func missingAddressIsNotAnError() async throws {
    let (client, _) = try await started([
        ("/_show_address", Fixture.reply("/_show_address", who: "A"))
    ])
    #expect(try await client.address() == nil)
}

@Test func pageCursorIncludesHiddenItems() async throws {
    let (client, _) = try await started([("/_get chat ", Fixture.reply("/_get chat @3", who: "B"))])
    let page = try await client.page(of: .contact(3), before: nil)
    #expect(page.cursor == 1)
    #expect(page.messages.first?.id != 1)
    #expect(!page.hasOlder)
}
