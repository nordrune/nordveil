// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let now = ContinuousClock.now

private func member(
    _ id: Int64, _ name: String, displayName: String? = nil, role: GroupRole = .member,
    isCurrent: Bool = true
) -> GroupMember {
    GroupMember(
        id: id, name: name, role: role, contactID: nil, isCurrent: isCurrent, isInvited: false,
        memberID: "m\(id)", displayName: displayName)
}

private let crew = [
    member(1, "Mary Ann"), member(2, "bob"), member(3, "Zoë"), member(4, "Rob"),
    member(5, "me"), member(6, "relay", role: .relay), member(7, "gone", isCurrent: false),
]

private func query(_ before: String, chosen: Mentions.Names = [:]) -> (String, NSRange)? {
    let (text, selection) = marked(before)
    return Mentions.query(
        in: text, selection: selection, chosen: chosen, names: crew.map(\.name)
    ).map { ($0.text, $0.range) }
}

@Suite struct MentionQueryTests {
    @Test(arguments: [
        ("@|", "", 0, 1), ("hi @bo|", "bo", 3, 3), ("hi @bo| there", "bo", 3, 3),
        ("hi\n@b|", "b", 3, 2), ("👍🏽 @b|", "b", 5, 2),
        // The rest of the name goes with it, but not what follows.
        ("hi @bo|b, you", "bo", 3, 4), ("hi @|there", "", 3, 1),
        ("@'mary a|", "mary a", 0, 8), ("@'mary| ann' hi", "mary", 0, 11),
        ("hi @mary a|", "mary a", 3, 7), ("hi @mary a|nn, you", "mary a", 3, 9),
    ])
    func followsTheCaret(before: String, text: String, start: Int, length: Int) {
        let found = query(before)
        #expect(found?.0 == text)
        #expect(found?.1 == NSRange(location: start, length: length))
    }

    @Test(arguments: [
        "|@bob", "hi| @bob", "mail a@b|", "(@b|", "hi @bob |", "@bob and|", "@bob\n|",
        "@'mary ann'|", "no|", "[@bob]",
    ])
    func staysAway(before: String) { #expect(query(before) == nil) }

    @Test func chosenNameIsLeftAlone() {
        #expect(query("hi @bob| there", chosen: ["bob": 2]) == nil)
        #expect(query("hi @'Mary Ann|' there", chosen: ["Mary Ann": 1]) == nil)
        #expect(query("hi @bobb|", chosen: ["bob": 2])?.0 == "bobb")
        #expect(query("hi @mary a|", chosen: ["mary": 9])?.0 == "mary a")
    }

    @Test func membersAreRankedWithoutOurselves() {
        func names(_ query: String) -> [String] {
            Mentions.members(crew, matching: query, except: "m5").map(\.name)
        }
        #expect(names("") == ["bob", "Mary Ann", "Rob", "Zoë"])
        #expect(names("OB") == ["bob", "Rob"] && names("ro") == ["Rob"])
        #expect(names("zoe") == ["Zoë"] && names("nobody").isEmpty)
        let friend = member(8, "Boss", displayName: "carol")
        #expect(Mentions.members([friend], matching: "bos", except: nil) == [friend])
        #expect(Mentions.members([friend], matching: "car", except: nil) == [friend])
    }
}

@Suite struct MentionInsertTests {
    private func insert(
        _ member: GroupMember, _ before: String, chosen: Mentions.Names = [:]
    ) throws -> (text: String?, chosen: Mentions.Names) {
        let (text, selection) = marked(before)
        let query = try #require(
            Mentions.query(in: text, selection: selection, chosen: chosen, names: []))
        let (edit, chosen) = Mentions.insert(member, for: query, in: text, chosen: chosen)
        return (result(edit, in: text), chosen)
    }

    @Test(arguments: [
        ("hi @b|", "hi @bob |"), ("hi @b| there", "hi @bob |there"),
        ("hi @b|, you", "hi @bob|, you"), ("@|there", "@bob |there"), ("@b|\nmore", "@bob|\nmore"),
    ])
    func replacesTheQuery(before: String, after: String) throws {
        let inserted = try insert(crew[1], before)
        #expect(inserted.text == after, "The caret passes a space that is already there")
        #expect(inserted.chosen == ["bob": 2])
    }

    @Test(arguments: [
        ("Mary Ann", "@'Mary Ann' |", "Mary Ann"), ("J.R", "@'J.R' |", "J.R"),
        ("wow!", "@'wow!' |", "wow!"), ("Ann O'Neil", "@'Ann O’Neil' |", "Ann O’Neil"),
        ("#ann", "@ann |", "ann"),
    ])
    func coreReadsTheNameBack(name: String, after: String, key: String) throws {
        let inserted = try insert(member(9, name), "@|")
        #expect(inserted.text == after && inserted.chosen == [key: 9])
        #expect(MarkdownScanner.mentions(in: after) == [key])
    }

    /// Our own word for a contact is nobody else's business.
    @Test func aliasNeverLeaves() throws {
        let inserted = try insert(member(8, "Boss", displayName: "carol"), "@bo|")
        #expect(inserted.text == "@carol |" && inserted.chosen == ["carol": 8])
    }

    @Test func sameNamesAreToldApart() throws {
        let other = member(20, "bob")
        let second = try insert(other, "@bob @b|", chosen: ["bob": 2])
        #expect(second.text == "@bob @bob_1 |" && second.chosen == ["bob": 2, "bob_1": 20])
        let again = try insert(other, "@bob_1 @b|", chosen: ["bob": 2, "bob_1": 20])
        #expect(again.text == "@bob_1 @bob_1 |" && again.chosen == ["bob_1": 20])
    }

    @Test func onlyWhatTheTextStillNamesIsSent() {
        let chosen: Mentions.Names = ["bob": 2, "Mary Ann": 1, "Zoë": 3, "Rob": 4]
        #expect(Mentions.used(chosen, in: "hi @bob") == ["bob": 2])
        #expect(Mentions.used(chosen, in: "hi @'Mary Ann', @Zoë") == ["Mary Ann": 1, "Zoë": 3])
        #expect(Mentions.used(chosen, in: "hi @bobby and `@bob`").isEmpty)
        #expect(
            Mentions.used(chosen, in: "@Rob @bob @Zoë @'Mary Ann'") == [
                "Rob": 4, "bob": 2, "Zoë": 3,
            ], "The core takes three")
        #expect(Mentions.used(["a": 1, "b": 1], in: "@a @b") == ["a": 1])
    }

    @Test func commandsCarryTheNames() {
        let names: Mentions.Names = ["Mary Ann": 1, "bob": 2]
        #expect(
            WireCommand.send(.group(7), text: "@bob @'Mary Ann'", quoting: nil, mentions: names)
                .text
                == #"/_send #7 live=off ttl=default sign=off json "#
                + #"[{"mentions":{"Mary Ann":1,"bob":2},"#
                + #""msgContent":{"text":"@bob @'Mary Ann'","type":"text"}}]"#)
        #expect(
            WireCommand.updateMessage(.group(7), id: 5, text: "@bob", mentions: ["bob": 2]).text
                == #"/_update item #7 5 live=off json "#
                + #"{"mentions":{"bob":2},"msgContent":{"text":"@bob","type":"text"}}"#)
    }
}

@MainActor
@Suite struct MentionModelTests {
    let backend = FakeBackend()
    private let group = Conversation(
        ref: .group(5), name: "Crew",
        group: GroupAccess(
            role: .member, mustLeaveBeforeDelete: true, memberCount: 5, memberID: "m5"))

    private func opened(_ messages: [Message] = []) async -> ShellModel {
        await backend.set(conversations: [group, conversation(1)])
        await backend.set(members: crew)
        await backend.set(
            page: MessagePage(
                conversation: group, messages: messages, cursor: nil, hasOlder: false))
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: now))?.value
        model.select(group.id)
        _ = await model.settle { !model.threadMembers.isEmpty }
        return model
    }

    /// Types `before`, picks the first member, and leaves the result in the draft.
    private func pick(_ model: ShellModel, _ before: String) throws -> String {
        let (text, selection) = marked(before)
        if model.editTarget == nil { model.drafts[group.id] = text }
        let query = try #require(model.mentionQuery(in: text, selection: selection))
        let member = try #require(model.members(for: query).first)
        let next = try #require(model.mention(member, for: query, in: text)?.applied(to: text))
        if model.editTarget == nil { model.drafts[group.id] = next }
        return next
    }

    @Test func membersAreThereWithoutTheInfoSheet() async throws {
        let model = await opened()
        #expect(model.sheet == nil && model.threadMembers.count == crew.count)
        let all = try #require(
            model.mentionQuery(in: "@", selection: NSRange(location: 1, length: 0)))
        #expect(!model.members(for: all).contains { $0.name == "me" })
        model.select("@1")
        #expect(model.threadMembers.isEmpty)
        #expect(model.mentionQuery(in: "@", selection: NSRange(location: 1, length: 0)) == nil)
    }

    @Test func chosenMembersGoWithTheMessage() async throws {
        let model = await opened()
        let first = try pick(model, "hi @bo|")
        let both = try pick(model, first + "and @mar|")
        #expect(both == "hi @bob and @'Mary Ann' ")
        #expect(model.mentioned(in: both) == [1, 2])
        #expect(await model.send("hi and @'Mary Ann' "))
        #expect(await backend.sentMentions == [["Mary Ann": 1]], "The other one was deleted")
        #expect(await model.send("@'Mary Ann' again"))
        #expect(await backend.sentMentions.last == [:], "The next message starts without")
    }

    @Test func draftKeepsThemWhileAnotherChatIsOpen() async throws {
        let model = await opened()
        let text = try pick(model, "@bo|")
        model.select("@1")
        model.select(group.id)
        #expect(model.mentioned(in: text) == [2])
        model.drafts[group.id] = nil
        #expect(model.draftMentions.isEmpty)
    }

    @Test func fourthMemberIsRefused() async throws {
        let model = await opened()
        var text = ""
        for name in ["bo", "mar", "ro"] { text = try pick(model, text + "@\(name)|") }
        let (typed, selection) = marked(text + "@z|")
        let query = try #require(model.mentionQuery(in: typed, selection: selection))
        #expect(model.mention(crew[2], for: query, in: typed) == nil)
        #expect(model.mention(crew[1], for: query, in: typed) != nil, "Named already")
    }

    @Test func editKeepsAndAddsMembers() async throws {
        var mine = message(5, "hi @bob", outgoing: true)
        mine.isEditable = true
        mine.mentions = ["bob": 2]
        let model = await opened([mine])
        model.drafts[group.id] = "waiting"
        model.beginEditing(mine)
        let next = try pick(model, "hi @bob and @zo|")
        #expect(await model.send(next))
        #expect(await backend.sentMentions == [["bob": 2, "Zoë": 3]])
        model.beginEditing(mine)
        model.editTarget = nil
        #expect(model.editMentions.isEmpty && model.drafts[group.id] == "waiting")
    }

    @Test func editCanOnlyAddAMember() async throws {
        var mine = message(5, "hi @bob", outgoing: true)
        mine.isEditable = true
        let model = await opened([mine])
        model.beginEditing(mine)
        #expect(await model.send("hi @bob"))
        #expect(await backend.sentMentions.isEmpty, "Nothing was changed")
        model.beginEditing(mine)
        model.editMentions = ["bob": 2]
        #expect(await model.send("hi @bob"))
        #expect(await backend.sentMentions == [["bob": 2]])
    }

    @Test func purgeDoesNotLeaveReadingMembersStuck() async {
        let stale = await backend.hold(.change("members"))
        await backend.set(conversations: [group])
        await backend.set(members: crew)
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: now))?.value
        model.select(group.id)
        await stale.reached()
        model.send(.phase(.background, at: now))
        await model.send(.phase(.active, at: now))?.value
        #expect(await model.settle { !model.threadMembers.isEmpty })
        stale.release()
    }

    @Test func savedDraftOfAnOlderVersionStillOpens() throws {
        let old = Data(##"{"owner":1,"texts":{"#5":"@bob"},"held":{}}"##.utf8)
        #expect(try JSONDecoder().decode(SavedDrafts.self, from: old).mentions == nil)
        let draft = SavedDrafts(
            owner: 1, texts: ["#5": "@bob"], held: [:], mentions: ["#5": ["bob": 2]])
        let copy = try JSONDecoder().decode(
            SavedDrafts.self, from: JSONEncoder().encode(draft))
        #expect(copy == draft)
    }

    @Test func commandWaitsInTheComposer() async {
        let model = await opened()
        model.fill("/help")
        #expect(model.drafts[group.id] == "/help" && model.wantsReplyFocus)
        model.fill("/start")
        #expect(model.drafts[group.id] == "/start")
        for typed in ["my words", "/note my words"] {
            model.drafts[group.id] = typed
            model.fill("/help")
            #expect(model.drafts[group.id] == "\(typed) /help", "Nothing typed is lost")
        }
        #expect(await backend.sentMentions.isEmpty)
    }
}
