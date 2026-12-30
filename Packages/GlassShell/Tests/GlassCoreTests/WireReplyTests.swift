// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private func failure(_ json: Data) -> ChatFailure? {
    do {
        _ = try WireReply.decode(DoneReply.self, from: json)
        return nil
    } catch {
        return error as? ChatFailure
    }
}

@Test func profileAndVersionReplies() throws {
    let user = try WireReply.decode(
        ActiveUserReply.self, from: Fixture.reply("/_create user", who: "B"))
    #expect(user.profile.userID == 1 && user.profile.isActive)
    #expect(user.profile.names == ProfileNames(displayName: "bob", fullName: "Bob Test"))
    let version = try WireReply.decode(VersionReply.self, from: Fixture.reply("/version"))
    #expect(version.versionInfo == VersionInfo(core: "7.1.7.0", simplexmq: "7.1.1.1"))
}

@Test func freshProfileShowsOnlyNotes() throws {
    let reply = try WireReply.decode(ChatsReply.self, from: Fixture.reply("/_get chats", who: "B"))
    #expect(reply.chats.elements.count == 2)
    #expect(reply.conversations.map(\.ref) == [.notes(1)])
    #expect(reply.conversations[0].summary == "Only on this device")
}

@Test func listShowsContactAndPendingGroupInvitation() throws {
    let reply = try WireReply.decode(
        ChatsReply.self, from: Fixture.reply("/_get chats", who: "B", last: true))
    let group = try #require(reply.conversations.first { $0.ref == .group(1) })
    #expect(group.name == "team")
    #expect(group.status == .request(.group))
    #expect(group.group?.mustLeaveBeforeDelete == false)
    let contact = try #require(reply.conversations.first { $0.ref == .contact(3) })
    #expect(contact.name == "alice" && contact.detail == "Alice Test")
    #expect(contact.status == .ready)
    #expect(contact.unread == 1)
    #expect(contact.preview?.body == .notice("Received invitation to join group team as member"))
}

@Test func threadKeepsTextTimeAndDeliveryButNotTheBanner() throws {
    let reply = try WireReply.decode(ChatReply.self, from: Fixture.reply("/_get chat @3", who: "A"))
    let messages = reply.chat.items.compactMap(\.message)
    #expect(messages.count == reply.chat.items.count - 1)
    #expect(!messages.contains { $0.summary == "chat banner" })
    let sent = try #require(messages.first { $0.isOutgoing && $0.isBubble })
    #expect(sent.body == .text("hello bob \"quoted\"\nline two 🙂"))
    #expect(sent.delivery == .delivered)
    #expect(sent.canDeleteForEveryone)
    let answer = try #require(messages.last { $0.isBubble && !$0.isOutgoing })
    #expect(answer.quote?.sender == "You")
    #expect(answer.quote?.text == "hello bob \"quoted\"\nline two 🙂")
    #expect(abs(answer.sentAt.timeIntervalSince(sent.sentAt)) < 60)
}

@Test func planNamesTheOwnerAndPassesTheirDataBackUnchanged() throws {
    let json = Fixture.reply("/_connect plan", who: "B")
    let offer = try WireReply.decode(PlanReply.self, from: json).offer.get()
    #expect(offer.title == "alice")
    guard case .prepareContact(let link, let data) = offer.step else {
        Issue.record("expected a prepared contact")
        return
    }
    #expect(link.short?.hasPrefix("https://") == true)
    let root = try JSONSerialization.jsonObject(with: json) as? NSDictionary
    let path =
        "result.connectionPlan.connectionPlan.contactAddress.contactAddressPlan.ok.contactSLinkData_"
    let expected = root?.value(at: path)
    let actual = try JSONSerialization.jsonObject(with: JSONEncoder().encode(data))
    #expect(expected != nil && expected == actual as? NSDictionary)
}

@Test func ownInvitationIsRecognised() throws {
    let offer = try WireReply.decode(
        PlanReply.self, from: Fixture.reply("/_connect plan", who: "A")
    ).offer.get()
    #expect(offer.title == "Your own link")
}

@Test func invitationCarriesItsLink() throws {
    let reply = try WireReply.decode(
        InvitationReply.self, from: Fixture.reply("/_connect 1 incognito=off", who: "A"))
    guard case .invite(let link) = reply.connection.conversation.status else {
        Issue.record("expected an unused invite link")
        return
    }
    #expect(link.shareable.hasPrefix("https://"))
}

@Test func membersReplySeparatesInvitedFromCurrent() throws {
    let json = Fixture.reply("/_members", who: "A", last: true)
    let members = try WireReply.decode(MembersReply.self, from: json).group.members.map(\.member)
    let bob = try #require(members.first { $0.name == "bob" })
    #expect(bob.isCurrent && !bob.isInvited && bob.contactID == 3)
    let carol = try #require(members.first { $0.name == "carol" })
    #expect(!carol.isCurrent && carol.role == .member)
}

@Test func coreErrorsBecomeReasons() {
    #expect(failure(Fixture.reply("/_show_address", who: "A")) == .noAddress)
    #expect(
        failure(
            Fixture.reply(#"/_create user {"profile": {"displayName": "alice", "fullName": """#))
            == .nameTaken)
    #expect(
        failure(Fixture.reply(##"/_create user {"profile": {"displayName": "#bad""##))
            == .invalidName(suggestion: "bad"))
    #expect(failure(Fixture.reply("/_connect plan 1 garbage")) == .invalidLink)
    #expect(failure(Fixture.reply("/_get chat @999")) == .notFound)
    #expect(failure(Fixture.reply("/_bogus")) == .other("commandError"))
    #expect(failure(Fixture.reply("/_delete #1", who: "B")) == .roleTooLow)
}

/// Shapes from `AgentErrorType`, `ProtocolErrorType`, and `ConnectionErrorType` in the pinned
/// source. They need a broken network or a dead link, so they are not in the recording.
@Test(arguments: [
    (#"{"SMP":{"serverAddress":"s","smpErr":{"_owsf":true,"AUTH":{}}}}"#, ChatFailure.linkGone),
    (
        #"{"BROKER":{"brokerAddress":"s","brokerErr":{"_owsf":true,"TIMEOUT":{}}}}"#,
        .network
    ),
    (
        #"{"CONN":{"connErr":{"_owsf":true,"DUPLICATE":{}},"errContext":""}}"#,
        .alreadyConnected
    ),
    (#"{"INACTIVE":{}}"#, .other("INACTIVE")),
])
func agentErrorsBecomeReasons(agentError: String, expected: ChatFailure) {
    let json =
        #"{"error":{"_owsf":true,"errorAgent":{"agentError":\#(agentError),"agentConnId":""}}}"#
    #expect(failure(Data(json.utf8)) == expected)
}

@Test func errorsNeverCarryNames() {
    let refused = failure(Fixture.reply("/_delete #1", who: "B"))
    #expect(refused?.message.contains("team") == false)
}

@Test func unexpectedAndBrokenRepliesAreNotConfused() {
    #expect(failure(Fixture.reply("/version")) == .unexpectedReply("versionInfo"))
    #expect(failure(Data("{}".utf8)) == .unreadableReply)
    #expect(failure(Data()) == .unreadableReply)
}

@Test func everyRecordedChatAndItemIsReadable() throws {
    for line in Fixture.lines where ["apiChats", "apiChat"].contains(line.tag) {
        let root = try #require(
            JSONSerialization.jsonObject(with: line.json) as? NSDictionary)
        if line.tag == "apiChats" {
            let raw = root.value(at: "result.apiChats.chats") as? [Any]
            let reply = try WireReply.decode(ChatsReply.self, from: line.json)
            #expect(reply.chats.elements.count == raw?.count)
        } else {
            let raw = root.value(at: "result.apiChat.chat.chatItems") as? [Any]
            let reply = try WireReply.decode(ChatReply.self, from: line.json)
            #expect(reply.chat.items.count == raw?.count)
        }
    }
}

@Test func oneUnknownItemDoesNotHideTheOthers() throws {
    struct Number: Decodable {
        let n: Int
    }
    let json = Data(#"[{"n":1},{"other":true},{"n":3}]"#.utf8)
    #expect(try JSONDecoder().decode(Lossy<Number>.self, from: json).elements.map(\.n) == [1, 3])
}

@Test(arguments: [
    ("2026-12-29T14:47:12Z", 0.0), ("2026-12-29T14:47:12.804186Z", 0.804186),
    ("2026-12-29T14:47:10.70998Z", 0.70998 - 2),
])
func coreTimestampsParse(text: String, offset: Double) throws {
    let base = try Date("2026-12-29T14:47:12Z", strategy: .iso8601)
    let date = try #require(WireDate.parse(text))
    #expect(abs(date.timeIntervalSince(base) - offset) < 0.001)
}

@Test func garbageTimestampIsNotADate() {
    #expect(WireDate.parse("yesterday") == nil)
    #expect(WireDate.parse("2026-12-29T14:47:12.Z") == nil)
}

@Test func requestAndConnectionEvents() {
    guard case .conversation(let request, nil) = Fixture.event("receivedContactRequest") else {
        Issue.record("expected a request")
        return
    }
    #expect(request.ref == .contact(3) && request.status == .request(.contact(1)))

    guard case .conversation(let chat, let replaced) = Fixture.event("contactConnected", who: "A")
    else {
        Issue.record("expected a contact")
        return
    }
    #expect(chat.status == .ready)
    #expect(replaced == .pending(2))
}

@Test func groupEvents() {
    guard case .conversation(let invited, _) = Fixture.event("receivedGroupInvitation"),
        case .conversation(let joined, _) = Fixture.event("userJoinedGroup")
    else {
        Issue.record("expected groups")
        return
    }
    #expect(invited.status == .request(.group))
    #expect(joined.status == .ready)
    #expect(joined.group?.mustLeaveBeforeDelete == true)
    #expect(joined.group?.canInvite == false)
}

@Test func deletionByTheOtherSideLeavesAMark() {
    guard case .removedMessages(let removals) = Fixture.event("chatItemsDeleted"),
        case .marked(let entry)? = removals.first
    else {
        Issue.record("expected a marked message")
        return
    }
    #expect(entry.message?.isDeleted == true)
    #expect(entry.message?.summary == "Deleted message")
    #expect(entry.message?.copyText == nil)
}

@Test func contactWhoLeftIsClosed() {
    guard case .conversation(let chat, _) = Fixture.event("contactDeletedByContact") else {
        Issue.record("expected a contact")
        return
    }
    #expect(chat.status == .closed("Contact deleted"))
}

@Test func unusedAndFailedEventsAreIgnored() {
    #expect(Fixture.event("hostConnected") == .other)
    #expect(Fixture.event("errorAgent") == .other)
    #expect(Fixture.event("chatSuspended") == .suspended)
    #expect(ChatEvent(json: Data("not json".utf8)) == .other)
}

@Test(arguments: [
    (#"{"type":"image","text":"","image":"data:"}"#, "Photo"),
    (#"{"type":"video","text":"Look","image":"","duration":3}"#, "Look"),
    (#"{"type":"voice","text":"","duration":72}"#, "Voice message, 1:12"),
    (#"{"type":"file","text":""}"#, "notes.txt"),
    (#"{"type":"hologram","text":"fallback"}"#, "fallback"),
])
func mediaMessagesHaveALabel(json: String, label: String) throws {
    let content = try JSONDecoder().decode(WireMessageContent.self, from: Data(json.utf8))
    let shown = Message(id: 1, body: content.body(fileName: "notes.txt"), isOutgoing: true)
    #expect(shown.summary == label)
}

extension NSDictionary {
    fileprivate func value(at path: String) -> NSObject? {
        path.split(separator: ".").reduce(self as NSObject?) { node, key in
            (node as? NSDictionary)?[String(key)] as? NSObject
        }
    }
}
