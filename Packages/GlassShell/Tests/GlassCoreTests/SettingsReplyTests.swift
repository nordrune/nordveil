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

@Test func usersCarryOptionsPreferencesAndUnreadCounts() throws {
    let first = try WireReply.decode(UsersReply.self, from: Fixture.setting("/users", who: "L"))
    let alice = try #require(first.users.first?.profile)
    #expect(alice.isActive && !alice.isMuted)
    // The core still answered `/u` with the old receipts here, so the database is what counts.
    #expect(alice.options == [.memberContacts, .groupInvitations])
    #expect(alice.preferences[.files] == .always && alice.preferences[.fullDelete] == .no)

    let both = try WireReply.decode(
        UsersReply.self, from: Fixture.setting("/users", who: "L", last: true))
    #expect(both.users.map(\.profile.userID) == [1, 2])
    #expect(both.users.map(\.profile.isActive) == [false, true])
    #expect(both.users[0].profile.bio == "hi there")
    #expect(both.users[0].profile.preferences.timer == 86_400)
}

@Test(arguments: [
    ("/_stop", "L"), ("/_mute user", "L"), ("/_delete user", "L"), ("/_profile 1", "L"),
    ("/_clear chat", "L"), ("/_set prefs", "A"), ("/_sync @3 force", "A"), ("/_member role", "A"),
    ("/_block", "A"), ("/_remove", "A"), ("/_delete link", "A"), ("/_operators", "L"),
])
func changesAreConfirmed(command: String, who: String) {
    #expect(failure(Fixture.setting(command, who: who)) == nil)
}

@Test func refusalsBecomeReasons() {
    func refused(_ prefix: String, _ who: String = "A") -> ChatFailure? {
        failure(Fixture.setting(prefix, who: who, failed: true))
    }
    #expect(refused("/_accept incognito=on") == .incognitoNotAllowed)
    #expect(refused("/_address_settings") == .incognitoNotAllowed)
    #expect(refused("/_set incognito") == .identityIsFixed)
    #expect(refused("/_sync @3") == .notPossibleNow)
    #expect(refused("/_get link", "L") == .noGroupLink)
    #expect(refused("/_group_profile", "B") == .roleTooLow)
    #expect(refused("/_delete user", "L") == .other("cantDeleteActiveUser"))
    #expect(refused("/_db export", "L") == .other("chatNotStopped"))
    #expect(refused("/_create member contact", "B") == .other("commandError"))
}

@Test func inviteLinkKeepsItsAddressWhenTheNameChanges() throws {
    let made = try WireReply.decode(
        InvitationReply.self, from: Fixture.setting("/_connect 1 incognito=on")
    )
    .connection.conversation
    let changed = try WireReply.decode(
        ConnectionReply.self, from: Fixture.setting("/_set incognito :1 off")
    )
    .toConnection.conversation
    #expect(made.isIncognito && !changed.isIncognito)
    #expect(made.status == changed.status && made.ref == changed.ref)
}

@Test func addressSaysWhetherItCanAnswerIncognito() throws {
    let plain = try WireReply.decode(AddressReply.self, from: Fixture.setting("/_show_address"))
        .address
    #expect(!plain.settings.acceptsAutomatically && !plain.allowsIncognito)
    let automatic = try WireReply.decode(
        AddressReply.self, from: Fixture.setting("/_address_settings")
    ).address
    #expect(automatic.settings.acceptsAutomatically && !automatic.settings.acceptsIncognito)
    let rotated = try WireReply.decode(
        AddressReply.self, from: Fixture.setting("/_rotate_address_keys")
    ).address
    #expect(rotated.link == plain.link)
}

@Test func contactInfoShowsWhichNameTheyKnow() throws {
    let hidden = try WireReply.decode(
        ContactInfoReply.self, from: Fixture.setting("/_info @3", who: "B"))
    let bob = try #require(hidden.user?.profile)
    #expect(hidden.details(of: bob).identity == .incognito("IndisputableUniversal"))
    #expect(hidden.contact.conversation.isIncognito)

    let open = try WireReply.decode(ContactInfoReply.self, from: Fixture.setting("/_info @3"))
    let alice = try #require(open.user?.profile)
    let details = open.details(of: alice)
    #expect(details.identity == .profile("alice"))
    #expect(details.encryption == .fine && !details.isVerified)
    #expect(details.settings == ChatSettings())
    #expect(details.preferences[.voice] == nil && details.defaults[.voice] == .yes)
}

@Test func securityCodeIsReadAndChecked() throws {
    let code = SecurityCode(
        try WireReply.decode(SecurityCodeReply.self, from: Fixture.setting("/_get code"))
            .connectionCode)
    #expect(code.lines.count == 4 && code.lines[0] == "68575 65805 82277 64686")
    #expect(code.lines.joined(separator: " ") == code.text)
    func verified(_ prefix: String, last: Bool = false) throws -> Bool {
        try WireReply.decode(VerifiedReply.self, from: Fixture.setting(prefix, last: last)).verified
    }
    #expect(try verified("/_verify code @3 68575"))
    #expect(try !verified("/_verify code @3 11111"))
    #expect(try !verified("/_verify code @3", last: true))
}

@Test func aliasReplacesTheNameUntilItIsCleared() throws {
    let named = try WireReply.decode(AliasReply.self, from: Fixture.setting("/_set alias @3 B"))
    #expect(named.toContact.conversation.name == "Bobby B")
    let cleared = try WireReply.decode(
        AliasReply.self, from: Fixture.setting("/_set alias @3", last: true))
    #expect(cleared.toContact.conversation.name != "Bobby B")
}

@Test func groupInfoShowsRoleNameAndPreferences() throws {
    let owner = try WireReply.decode(
        GroupInfoReply.self, from: Fixture.setting("/_info #1", who: "L")
    ).details
    #expect(owner.identity.isIncognito && owner.access.canEdit && owner.access.canManageLink)
    #expect(!owner.access.canInvite, "Contacts know the owner by another name")
    #expect(owner.preferences[.history] && !owner.preferences[.timedMessages])

    let joined = try WireReply.decode(
        GroupInfoReply.self, from: Fixture.setting("/_info #1", who: "C")
    ).details
    #expect(joined.identity == .incognito("FavoriteMoving"))
    #expect(joined.access.role == .member && !joined.access.canEdit && !joined.access.canManageLink)
}

@Test func memberRightsFollowTheCore() throws {
    let members = try WireReply.decode(
        MembersReply.self, from: Fixture.setting("/_members", last: true)
    ).group.members.map(\.member)
    let blocked = try #require(members.first { $0.isBlocked })
    #expect(blocked.role == .observer)

    func access(_ role: GroupRole, relays: Bool = false) -> GroupAccess {
        GroupAccess(role: role, usesRelays: relays, mustLeaveBeforeDelete: true, memberCount: 3)
    }
    func member(_ role: GroupRole) -> GroupMember {
        GroupMember(
            id: 1, name: "", role: role, contactID: nil, isCurrent: true, isInvited: false)
    }
    #expect(access(.admin).assignableRoles(for: member(.member)).last == .admin)
    #expect(access(.admin).assignableRoles(for: member(.owner)).isEmpty)
    #expect(access(.owner).assignableRoles(for: member(.admin)).last == .owner)
    #expect(!access(.moderator).canRemove(member(.member)))
    #expect(access(.moderator).canBlock(member(.member)))
    #expect(!access(.owner).canBlock(member(.admin)))
    #expect(!access(.admin).canEdit && access(.owner).canEdit)
    #expect(!access(.admin, relays: true).canRemove(member(.member)))
}

@Test func directChatWithAMemberStartsUnsent() throws {
    let made = try WireReply.decode(
        ContactReply.self, from: Fixture.setting("/_create member contact", who: "B"))
    #expect(made.contact.conversation.status == .unsentInvite)
    let sent = try WireReply.decode(
        ContactReply.self, from: Fixture.setting("/_invite member contact", who: "B"))
    #expect(sent.contact.conversation.status == .connecting)
}

@Test func groupLinkHasARole() throws {
    let made = try WireReply.decode(GroupLinkReply.self, from: Fixture.setting("/_create link"))
        .link
    let changed = try WireReply.decode(
        GroupLinkReply.self, from: Fixture.setting("/_set link role")
    ).link
    #expect(made.role == .member && changed.role == .observer)
    #expect(made.link == changed.link)
}

@Test func serverTestsNameTheStepAndHideTheAddress() throws {
    let broken = try WireReply.decode(
        ServerTestReply.self, from: Fixture.setting("/_server test", who: "L")
    ).result
    guard case .failed(let reason) = broken else {
        Issue.record("expected a failure")
        return
    }
    #expect(reason.contains("connect") && !reason.contains("example.org"))
    let working = try WireReply.decode(ServerTestReply.self, from: Fixture.setting("/_server test"))
    #expect(working.result == .passed)
}

@Test func serverProblemsAreExplained() throws {
    let replies = Fixture.settingsLines.filter {
        $0.command?.hasPrefix("/_validate_servers") == true
    }
    let problems = try replies.map {
        try WireReply.decode(ServersValidationReply.self, from: $0.json).serverErrors.map(\.message)
    }
    #expect(problems.contains([]))
    #expect(problems.contains { $0.first == "Two servers use relay.example.org." })
    #expect(problems.contains(["No message servers are on."]))
}

@Test func eventsNameTheirProfile() throws {
    let line = try #require(Fixture.settingsLines.last { $0.command == nil })
    let update = CoreEvent(json: line.json)
    #expect(update.userID == 1)
    #expect(update.event == ChatEvent(json: line.json) && update.event != .other)
    let suspended = try #require(Fixture.lines.first { $0.tag == "chatSuspended" })
    #expect(CoreEvent(json: suspended.json) == CoreEvent(userID: nil, event: .suspended))
}
