// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private func recordedGroup() throws -> WireGroup {
    try WireReply.decode(GroupInfoReply.self, from: Fixture.setting("/_info #1", who: "L"))
        .groupInfo
}

private func member(
    _ id: Int64 = 3, _ role: GroupRole = .member, name: String = "Bo", contact: Int64? = nil,
    isCurrent: Bool = true, isInvited: Bool = false, isBlocked: Bool = false
) -> GroupMember {
    GroupMember(
        id: id, name: name, role: role, contactID: contact, isCurrent: isCurrent,
        isInvited: isInvited, isBlocked: isBlocked)
}

private func details(
    _ role: GroupRole, isActive: Bool = true, preferences: GroupPreferences = GroupPreferences()
) -> GroupDetails {
    GroupDetails(
        names: ProfileNames(displayName: "Crew"), identity: .profile("me"),
        access: GroupAccess(
            role: role, isActive: isActive, mustLeaveBeforeDelete: role != .owner, memberCount: 3),
        preferences: preferences)
}

@Suite struct GroupPreferenceTests {
    /// The names the pinned core uses, all of them in its own record.
    @Test func everyFeatureIsInTheRecordOfTheCore() throws {
        let raw = try recordedGroup().preferences.raw
        for feature in GroupFeature.allCases {
            #expect(raw[feature.rawValue]?["enable"]?.string != nil, "\(feature)")
            #expect(raw[feature.rawValue]?["role"] == nil, "No role is the core's default")
        }
        let preferences = GroupPreferences(raw: raw)
        #expect(preferences[.simplexLinks] && preferences[.reports])
    }

    @Test func rolesAreSavedWithoutTouchingTheRest() throws {
        let group = try recordedGroup()
        var edited = group.preferences
        edited[roleFor: .simplexLinks] = .admin
        edited[.reports] = false
        #expect(edited[roleFor: .simplexLinks] == .admin && edited[.simplexLinks])
        var record = group.record
        edited.apply(to: &record, replacing: group.preferences)
        #expect(
            record["groupPreferences"]
                == .object([
                    "history": .object(["enable": .string("on")]),
                    "simplexLinks": .object(["enable": .string("on"), "role": .string("admin")]),
                    "reports": .object(["enable": .string("off")]),
                ]))
    }

    @Test func everyoneLeavesTheRoleOut() throws {
        let original = try recordedGroup().preferences
        var edited = original
        edited[roleFor: .files] = nil
        #expect(edited == original)
        edited[roleFor: .files] = .owner
        edited[roleFor: .files] = nil
        #expect(edited == original, "Back to the start leaves nothing to save")
    }

    @Test func roleOutlivesTheSwitch() {
        var preferences = GroupPreferences()
        preferences[.voice] = true
        preferences[roleFor: .voice] = .moderator
        preferences[.voice] = false
        #expect(!preferences.allows(.voice, for: .owner))
        preferences[.voice] = true
        #expect(preferences.allows(.voice, for: .moderator))
        #expect(!preferences.allows(.voice, for: .member))
    }

    @Test(arguments: [GroupFeature.timedMessages, .history, .reactions, .reports])
    func featuresWithoutARoleNeverGetOne(feature: GroupFeature) {
        var preferences = GroupPreferences()
        preferences[feature] = true
        let before = preferences
        preferences[roleFor: feature] = .admin
        #expect(!feature.hasRole && preferences == before)
    }

    @Test func roleOfAnotherAppStaysSelectable() {
        #expect(GroupPreferences.roles(including: nil) == [nil, .moderator, .admin, .owner])
        #expect(GroupPreferences.roles(including: .admin) == [nil, .moderator, .admin, .owner])
        #expect(
            GroupPreferences.roles(including: .member) == [
                nil, .member, .moderator, .admin, .owner,
            ]
        )
        #expect(GroupPreferences.roleLabel(nil) == "All members")
        #expect(GroupPreferences.roleLabel(.admin) == "Admins")
    }

    @Test func channelsLeaveOutLinksAndReports() {
        #expect(GroupFeature.shown(inChannel: false) == GroupFeature.allCases)
        let channel = GroupFeature.shown(inChannel: true)
        #expect(Set(GroupFeature.allCases).subtracting(channel) == [.simplexLinks, .reports])
    }
}

@Suite struct MemberActionTests {
    private func actions(
        _ member: GroupMember, _ role: GroupRole, hasChat: Bool = false
    ) -> MemberActions {
        MemberActions(for: member, in: details(role), hasChat: hasChat)
    }

    @Test func rightsFollowTheRole() {
        let owner = actions(member(), .owner)
        #expect(owner.canRemove && owner.canRemoveMessages && owner.canBlock)
        #expect(owner.roles.last == .owner && !owner.isEmpty)
        let moderator = actions(member(), .moderator)
        #expect(moderator.canBlock && !moderator.canRemove && !moderator.canRemoveMessages)
        #expect(moderator.roles.isEmpty)
        #expect(actions(member(), .member).isEmpty)
        #expect(actions(member(3, .owner), .admin).isEmpty)
    }

    @Test func invitedPeopleHaveNoMessages() {
        let invited = actions(member(isCurrent: false, isInvited: true), .owner)
        #expect(invited.canRemove && !invited.canRemoveMessages)
    }

    @Test func peopleWhoLeftCanOnlyBeWrittenTo() {
        let left = member(contact: 4, isCurrent: false)
        #expect(actions(left, .owner).isEmpty)
        let known = actions(left, .owner, hasChat: true)
        #expect(known.canMessage && !known.canRemove && !known.canBlock && known.roles.isEmpty)
    }

    @Test func directChatsFollowThePreference() {
        var preferences = GroupPreferences()
        preferences[.directMessages] = true
        let open = MemberActions(
            for: member(), in: details(.member, preferences: preferences), hasChat: false)
        #expect(open.canMessage)
        preferences[roleFor: .directMessages] = .admin
        let closed = MemberActions(
            for: member(), in: details(.member, preferences: preferences), hasChat: false)
        #expect(closed.isEmpty)
    }

    @Test func stateSaysWhereTheyAre() {
        #expect(member().state == "In the group")
        #expect(member(isBlocked: true).state == "Blocked for all")
        #expect(member(isCurrent: false).state == "Not in the group")
        #expect(member(isCurrent: false, isInvited: true).state == "Invited")
    }

    @Test func searchFindsWordsInAnyOrder() {
        let all = [member(1, name: "Ann Lee"), member(2, name: "Bo"), member(3, name: "Élan")]
        #expect(GroupMember.matching(" ", in: all) == all)
        #expect(GroupMember.matching("lee an", in: all).map(\.id) == [1])
        #expect(GroupMember.matching("elan", in: all).map(\.id) == [3])
        #expect(GroupMember.matching("x", in: all).isEmpty)
    }

    /// An owner's `/_delete #` sends `x.grp.del` to every member.
    @Test func onlyAnActiveOwnerEndsTheGroup() {
        #expect(details(.owner).access.deletesForEveryone)
        #expect(!details(.owner, isActive: false).access.deletesForEveryone)
        #expect(!details(.admin).access.deletesForEveryone)
    }
}

@MainActor
@Suite struct MemberSheetTests {
    private let group = Conversation(ref: .group(5), name: "Crew")

    private func opened(_ backend: FakeBackend, _ messages: [Message] = []) async -> ShellModel {
        await backend.set(
            page: MessagePage(conversation: group, messages: messages, cursor: nil, hasOlder: false)
        )
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: .now))?.value
        model.select("#5")
        _ = await model.settle { model.thread?.isLoading == false }
        return model
    }

    @Test func senderOpensTheirSheet() async throws {
        var theirs = message(1)
        theirs.sender = "Bo"
        theirs.senderMemberID = 3
        let backend = FakeBackend(conversations: [group, conversation(1)])
        let model = await opened(backend, [theirs])
        #expect(model.senderSheet(of: theirs) == .member(group: 5, id: 3))
        #expect(model.senderSheet(of: message(2, outgoing: true)) == nil)
        model.sheet = model.senderSheet(of: theirs)
        await model.loadMembers(of: 5)
        let bo = try #require(model.content.members.first)
        let group = try #require(model.content.group)
        #expect(model.actions(for: bo, in: group).canRemoveMessages)
        model.sheet = nil
        #expect(model.content.members.isEmpty)
        model.select("@1")
        #expect(model.senderSheet(of: theirs) == nil, "Only groups have members")
    }

    @Test func removingWithMessagesReadsTheThreadAgain() async throws {
        let backend = FakeBackend(conversations: [group])
        let model = await opened(backend, [message(1)])
        model.sheet = .member(group: 5, id: 3)
        await model.loadMembers(of: 5)
        let bo = try #require(model.content.members.first)
        let reads = { await backend.calls.filter { $0 == .page("#5", nil) }.count }
        await model.remove(bo, group: 5)
        #expect(await backend.calls.contains(.change("remove 3")))
        let before = await reads()
        await backend.set(
            page: MessagePage(conversation: group, messages: [], cursor: nil, hasOlder: false))
        await model.remove(bo, group: 5, withMessages: true)
        #expect(await backend.calls.contains(.change("remove 3 with messages")))
        #expect(await model.settle { model.thread?.messages.isEmpty == true })
        #expect(await reads() == before + 1)
    }

    @Test func refusedRemovalKeepsTheThread() async throws {
        let backend = FakeBackend(conversations: [group])
        await backend.fail(.change("remove 3 with messages"), with: .roleTooLow)
        let model = await opened(backend, [message(1)])
        model.sheet = .member(group: 5, id: 3)
        await model.loadMembers(of: 5)
        let bo = try #require(model.content.members.first)
        let calls = await backend.calls.count
        await model.remove(bo, group: 5, withMessages: true)
        #expect(model.alert?.message == ChatFailure.roleTooLow.message)
        #expect(await backend.calls.count == calls + 1 && model.thread?.messages.count == 1)
    }
}

@Test func groupMessagesNameTheirSender() throws {
    let messages = Fixture.lines.compactMap { line -> [ChatEntry]? in
        guard case .newMessages(let entries) = ChatEvent(json: line.json) else { return nil }
        return entries
    }.joined()
    let group = messages.filter { $0.conversation.ref == .group(1) }.compactMap(\.message)
    let direct = messages.filter { $0.conversation.ref == .contact(3) }.compactMap(\.message)
    #expect(!group.isEmpty && !direct.isEmpty)
    #expect(group.allSatisfy { ($0.senderMemberID != nil) == ($0.sender != nil) })
    #expect(group.contains { $0.sender == "alice" && $0.senderMemberID == 1 })
    #expect(direct.allSatisfy { $0.senderMemberID == nil })
}

@Test(arguments: [(true, true), (false, false)])
func removalByAnotherAdminCanTakeMessagesAlong(withMessages: Bool, isStale: Bool) throws {
    let info = try JSONDecoder().decode(
        JSONValue.self, from: Fixture.setting("/_info #1", who: "L"))
    let group = try #require(info["result"]?["groupInfo"]?["groupInfo"])
    let event = JSONValue.object([
        "result": .object([
            "deletedMember": .object([
                "groupInfo": group, "withMessages": .bool(withMessages),
            ])
        ])
    ])
    let read = ChatEvent(json: try JSONEncoder().encode(event))
    #expect((read == .stale(.group(1))) == isStale)
    if !isStale {
        guard case .conversation(let chat, nil) = read else {
            Issue.record("expected the group")
            return
        }
        #expect(chat.ref == .group(1))
    }
}
