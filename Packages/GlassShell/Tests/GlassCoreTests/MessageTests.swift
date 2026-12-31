// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private func failure(_ json: Data) -> ChatFailure? {
    #expect(throws: ChatFailure.self) { try WireReply.decode(ItemReply.self, from: json) }
}

private func item(_ json: Data) throws -> ChatEntry {
    try #require(WireReply.decode(ItemReply.self, from: json).entry)
}

private func events(_ lines: [Fixture.Line], _ tag: String, who: String) -> [ChatEvent] {
    lines.filter { $0.command == nil && $0.tag == tag && $0.who == who }.map {
        ChatEvent(json: $0.json)
    }
}

@Suite struct MessageCommandTests {
    /// Every one of these was accepted by the pinned core in this form.
    @Test(arguments: [
        (
            WireCommand.updateMessage(.contact(3), id: 15, text: "a \"b\""),
            #"/_update item @3 15 live=off json {"mentions":{},"msgContent":{"text":"a \"b\"","type":"text"}}"#
        ),
        (
            .react(.group(1), id: 26, emoji: "❤", true),
            #"/_reaction #1 26 on {"emoji":"❤","type":"emoji"}"#
        ),
        (
            .reactionMembers(user: 1, group: 2, id: 35, emoji: "🚀"),
            ##"/_reaction members 1 #2 35 {"emoji":"🚀","type":"emoji"}"##
        ),
        (
            .forward(to: .notes(1), from: .contact(3), ids: [15, 16]),
            "/_forward *1 @3 15,16 ttl=default"
        ),
        (.messageInfo(.notes(1), id: 16), "/_get item info *1 16"),
        (.setUnread(.contact(3), true), "/_unread chat @3 on"),
        (.receiveFile(1, approvesServers: false), "/freceive 1 approved_relays=off encrypt=on"),
        (.cancelFile(1), "/fcancel 1"),
        (
            .send(.notes(1), text: "note", quoting: nil),
            #"/_create *1 json [{"mentions":{},"msgContent":{"text":"note","type":"text"}}]"#
        ),
        (
            .send(.contact(3), text: "", quoting: 9, file: staged("report.pdf")),
            #"/_send @3 live=off ttl=default sign=off json [{"fileSource":{"cryptoArgs":{"fileKey":"k","fileNonce":"n"},"filePath":"report.pdf"},"mentions":{},"msgContent":{"text":"","type":"file"},"quotedItemId":9}]"#
        ),
        (
            .send(.notes(1), text: "cap", quoting: nil, file: staged("IMG.jpg", photo: true)),
            #"/_create *1 json [{"fileSource":{"cryptoArgs":{"fileKey":"k","fileNonce":"n"},"filePath":"IMG.jpg"},"mentions":{},"msgContent":{"image":"data:image/jpg;base64,AAAA","text":"cap","type":"image"}}]"#
        ),
    ])
    func text(command: WireCommand, text: String) { #expect(command.text == text) }
}

@Suite struct MessageReplyTests {
    @Test func editComesBackAsANewVersion() throws {
        let edited = try #require(item(Fixture.message("/_update item @3 15")).message)
        #expect(edited.body == .text("edited text") && edited.isEdited && edited.isEditable)
        let same = try item(Fixture.message("/_update item @3 15", last: true))
        #expect(same.message?.isEdited == true)
        #expect(failure(Fixture.message("/_update item @3 8")) == .notPossibleNow)
        guard
            case .updatedMessages(let received) = events(
                Fixture.messageLines, "chatItemUpdated", who: "B")[0]
        else { return #expect(Bool(false), "not an update") }
        #expect(received[0].message?.isEditable == false)
    }

    @Test func reactionsCountEveryone() throws {
        let mine = try item(Fixture.message("/_reaction @3 8 on"))
        #expect(mine.message?.reactions == [Reaction(emoji: "👍", isMine: true, count: 1)])
        let gone = try item(Fixture.message("/_reaction @3 8 off"))
        #expect(gone.message?.reactions.map(\.emoji) == ["❤", "😂"])
        let seen = events(Fixture.messageLines, "chatItemReaction", who: "A").last
        guard case .updatedMessages(let entries) = seen else {
            return #expect(Bool(false), "not a reaction")
        }
        #expect(entries[0].conversation.ref == .contact(3))
        #expect(entries[0].message?.reactions.allSatisfy { !$0.isMine } == true)
    }

    /// The core takes one character, so the usual heart and any other emoji are refused.
    @Test func onlyTheOfferedReactionsAreAccepted() {
        let refused = Fixture.messageLines.filter {
            $0.command?.hasPrefix("/_reaction @3") == true
                && $0.json.starts(with: Data(#"{"error"#.utf8))
        }
        let commands = refused.compactMap(\.command)
        for emoji in ["❤️", "😮", "🙏"] {
            #expect(commands.contains { $0.contains("\"\(emoji)\"") })
            #expect(!Reaction.choices.contains(emoji))
        }
        #expect(refused.contains { failure($0.json) == .tooManyReactions })
        #expect(Reaction.choices.allSatisfy { $0.unicodeScalars.count == 1 })
        #expect(Reaction.label("❤") == "❤️" && Reaction.label("👍") == "👍")
    }

    @Test func infoListsVersionsNewestFirst() throws {
        let sent = try WireReply.decode(
            ItemInfoReply.self, from: Fixture.message("/_get item info @3 15"))
        #expect(sent.versions.map(\.text) == ["edited text", "first text"])
        #expect(sent.receivedAt == nil && sent.members.isEmpty)
        let received = try WireReply.decode(
            ItemInfoReply.self, from: Fixture.message("/_get item info @3 8"))
        #expect(received.receivedAt != nil)
    }

    @Test func groupInfoNamesItsPeople() async throws {
        let link = ScriptedLink([
            ("/u", Fixture.reply("/_create user", who: "A")),
            ("/_get item info", Fixture.message("/_get item info #1")),
            ("/_reaction members", Fixture.message("/_reaction members")),
            ("/_members", Fixture.reply("/_members", who: "A", last: true)),
        ])
        let client = ChatClient(link: link)
        _ = try await client.start()
        let info = try await client.info(of: 35, in: .group(1))
        #expect(info.recipients.map(\.state) == ["Delivered", "Delivered"])
        #expect(info.recipients.map(\.name) == ["bob", "carol"])
        #expect(info.reactors == [.init(emoji: "🚀", names: ["bob", "carol"])])
    }

    @Test func notesAreAChatWithoutAnotherSide() throws {
        let entries = try WireReply.decode(
            ItemsReply.self, from: Fixture.message("/_create *1")
        ).entries
        let note = try #require(entries.first?.message)
        let chat = try #require(entries.first?.conversation)
        #expect(chat.ref == .notes(1) && chat.id == "*1" && chat.canSend)
        #expect(note.isOutgoing && note.delivery == nil)
        let actions = MessageActions(for: note, in: chat)
        #expect(actions.canEdit && actions.canForward)
        #expect(!actions.canReply && !actions.canDeleteForEveryone && actions.reactions.isEmpty)
        #expect(throws: ChatFailure.self) {
            try WireReply.decode(ItemReply.self, from: Fixture.message("/_reaction *1"))
        }
    }

    @Test func forwardedCopyCannotBeEdited() throws {
        let copy = try #require(
            WireReply.decode(ItemsReply.self, from: Fixture.message("/_forward *1 @3")).entries
                .first)
        #expect(copy.message?.isForwarded == true && copy.message?.isEditable == false)
    }

    @Test func skippedForwardIsAFailure() async throws {
        let nothing = Data(#"{"result":{"newChatItems":{"chatItems":[]}}}"#.utf8)
        let client = ChatClient(link: ScriptedLink([("/_forward", nothing)]))
        await #expect(throws: ChatFailure.notPossibleNow) {
            try await client.forward(
                [1], from: .contact(3), to: .notes(1), asGroup: false)
        }
    }
}

@Suite struct MessageActionTests {
    @Test func reactionsStopAtTheLimit() {
        var written = message(1)
        #expect(MessageActions(for: written, in: conversation(1)).reactions.isEmpty)
        written.isShared = true
        #expect(MessageActions(for: written, in: conversation(1)).reactions == Reaction.choices)
        written.reactions = ["👍", "❤", "😂"].map { Reaction(emoji: $0, isMine: true, count: 1) }
        #expect(
            MessageActions(for: written, in: conversation(1)).reactions == ["👍", "❤", "😂"])
        var chat = conversation(1)
        chat.canReact = false
        #expect(MessageActions(for: written, in: chat).reactions.isEmpty)
    }

    @Test func closedChatOnlyForwards() {
        var chat = conversation(1)
        chat.status = .readOnly
        var mine = message(1, outgoing: true)
        mine.isEditable = true
        let actions = MessageActions(for: mine, in: chat)
        #expect(!actions.canReply && !actions.canEdit && actions.canForward)
        mine.isDeleted = true
        #expect(!MessageActions(for: mine, in: conversation(1)).canForward)
    }

    @Test(arguments: [ConversationRef.contact(1), .group(1)], [true, false])
    func onlyWhatSomeoneWroteIsAnswered(ref: ConversationRef, outgoing: Bool) {
        let chat = Conversation(ref: ref, name: "Ann")
        var written = message(1, outgoing: outgoing)
        #expect(MessageActions(for: written, in: chat).canReply)
        #expect(MessageActions(for: attachment(2, outgoing: outgoing), in: chat).canReply)
        written.isDeleted = true
        #expect(!MessageActions(for: written, in: chat).canReply)
        for body in [Message.Body.notice("Bob joined"), .setting("Calls: on")] {
            let line = Message(id: 3, body: body, isOutgoing: outgoing)
            #expect(!MessageActions(for: line, in: chat).canReply)
        }
    }

    @Test func attachmentIsForwardedOnlyWithItsFile() {
        #expect(
            !MessageActions(for: attachment(1, .photo, .offered), in: conversation(1)).canForward)
        #expect(MessageActions(for: attachment(1), in: conversation(1)).canForward)
    }
}

@Suite struct ChatFilterTests {
    private var chats: [Conversation] {
        var marked = conversation(2)
        marked.isMarkedUnread = true
        return [
            conversation(1, unread: 1), marked, conversation(3),
            Conversation(ref: .group(4), name: "Crew"), Conversation(ref: .notes(1), name: "Notes"),
            Conversation(ref: .pending(5), name: "Invite link"),
        ]
    }

    @Test(arguments: [
        (ChatList.Filter.all, ["@1", "@2", "@3", "#4", "*1", ":5"]), (.unread, ["@1", "@2"]),
        (.direct, ["@1", "@2", "@3", ":5"]), (.groups, ["#4"]),
    ])
    func shows(filter: ChatList.Filter, ids: [String]) {
        #expect(ChatList.sections(chats, matching: "", filter: filter).chats.map(\.id) == ids)
    }

    @Test func requestsFollowTheirKindAndCountAsUnread() {
        var request = Conversation(ref: .group(9), name: "Join us")
        request.status = .request(.group)
        for (filter, count) in [(ChatList.Filter.unread, 1), (.groups, 1), (.direct, 0)] {
            let sections = ChatList.sections([request], matching: "", filter: filter)
            #expect(sections.requests.count == count)
        }
    }

    @Test func emptyListSaysWhy() {
        let notes = [Conversation(ref: .notes(1), name: "Notes")]
        func gap(
            _ all: [Conversation], _ query: String = "", _ filter: ChatList.Filter = .all
        ) -> ChatList.Gap? {
            let shown = ChatList.sections(all, matching: query, filter: filter)
            return ChatList.gap(in: all, showing: shown, query: query, filter: filter)
        }
        #expect(gap(notes) == .noChats && gap([]) == .noChats && gap(notes, " ") == .noChats)
        #expect(gap(notes, "nobody") == .noMatch && gap(notes, "note") == nil)
        #expect(gap(notes, "", .groups) == .nothing(.groups), "The last group was deleted")
        #expect(gap(chats) == nil && gap(chats, "nobody", .groups) == .noMatch)
    }

    @Test func searchWorksInsideAFilter() {
        #expect(ChatList.sections(chats, matching: "crew", filter: .direct).chats.isEmpty)
        #expect(ChatList.sections(chats, matching: "crew", filter: .groups).chats.count == 1)
    }
}
