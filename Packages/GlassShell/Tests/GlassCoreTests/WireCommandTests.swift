// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let link = InviteLink(full: "simplex:/contact#/?v=6", short: "https://smp.example/a#k")

@Test(arguments: [
    (WireCommand.showActiveUser, "/u"),
    (.encryptLocalFiles, "/_files_encrypt on"),
    (.start, "/_start main=on snd_files=on"),
    (.suspend(microseconds: 15_000_000), "/_app suspend 15000000"),
    (.activate, "/_app activate restore=on"),
    (
        .networkInfo(NetworkInfo(kind: .wifi, isOnline: true)),
        #"/_network info {"networkType":"wifi","online":true}"#
    ),
    (.version, "/version"),
    (.chats(user: 1), "/_get chats 1 pcc=on"),
    (.chat(.contact(3), before: nil, count: 60), "/_get chat @3 count=60"),
    (.chat(.group(7), before: 40, count: 60), "/_get chat #7 before=40 count=60"),
    (
        .send(.contact(3), text: "a\nb \"c\" / d", quoting: nil),
        #"/_send @3 live=off ttl=default sign=off json "#
            + #"[{"mentions":{},"msgContent":{"text":"a\nb \"c\" / d","type":"text"}}]"#
    ),
    (
        .send(.group(7), text: "hi", quoting: 9),
        #"/_send #7 live=off ttl=default sign=off json "#
            + #"[{"mentions":{},"msgContent":{"text":"hi","type":"text"},"quotedItemId":9}]"#
    ),
    (
        .deleteMessages(.contact(3), ids: [4, 5], forEveryone: true),
        "/_delete item @3 4,5 broadcast"
    ),
    (.deleteMessages(.group(7), ids: [4], forEveryone: false), "/_delete item #7 4 internal"),
    (.markRead(.group(7)), "/_read chat #7"),
    (.deleteChat(.pending(4)), "/_delete :4 full notify=on"),
    (.acceptContact(request: 2, incognito: false), "/_accept incognito=off 2"),
    (.acceptContact(request: 2, incognito: true), "/_accept incognito=on 2"),
    (.rejectContact(request: 2), "/_reject 2"),
    (.acceptMemberContact(6), "/_accept member contact @6"),
    (.showAddress(user: 1), "/_show_address 1"),
    (.createAddress(user: 1), "/_address 1"),
    (.deleteAddress(user: 1), "/_delete_address 1"),
    (.createInvitation(user: 1, incognito: false), "/_connect 1 incognito=off"),
    (.createInvitation(user: 1, incognito: true), "/_connect 1 incognito=on"),
    (.setConnectionIncognito(connection: 4, incognito: true), "/_set incognito :4 on"),
    (.setConnectionIncognito(connection: 4, incognito: false), "/_set incognito :4 off"),
    (
        .plan(user: 1, ConnectLink("https://smp.example/a#k")!),
        "/_connect plan 1 https://smp.example/a#k"
    ),
    (
        .connect(user: 1, link, incognito: true),
        "/_connect 1 incognito=on simplex:/contact#/?v=6 https://smp.example/a#k"
    ),
    (
        .prepareContact(user: 1, link, .object(["business": .bool(false)])),
        #"/_prepare contact 1 simplex:/contact#/?v=6 https://smp.example/a#k {"business":false}"#
    ),
    (
        .prepareGroup(
            user: 1, InviteLink(full: "simplex:/g#x", short: nil), direct: false, .object([:])),
        "/_prepare group 1 simplex:/g#x direct=off {}"
    ),
    (.connectPrepared(.contact(3), incognito: false), "/_connect contact @3 incognito=off"),
    (.connectPrepared(.contact(3), incognito: true), "/_connect contact @3 incognito=on"),
    (.connectPrepared(.group(3), incognito: true), "/_connect group #3 incognito=on"),
    (.reconnect(user: 1, contact: 3, incognito: true), "/_connect contact 1 incognito=on 3"),
    (
        .createGroup(user: 1, name: "team", incognito: false),
        #"/_group 1 incognito=off {"displayName":"team","fullName":"","#
            + #""groupPreferences":{"history":{"enable":"on"}}}"#
    ),
    (.addMember(group: 7, contact: 3), "/_add #7 3 member"),
    (.members(group: 7), "/_members #7"),
    (.joinGroup(7), "/_join #7"),
    (.leaveGroup(7), "/_leave #7"),
])
func commandsFollowTheCoreGrammar(command: WireCommand, text: String) {
    #expect(command.text == text)
}

private let server = ServerAddress("smp://key=@relay.example.org")!

/// Each of these was accepted by the pinned core in this form. See `Fixtures/README.md`.
@Test(arguments: [
    (WireCommand.stop, "/_stop"),
    (.exportArchive(path: "/t/a b.zip"), #"/_db export {"archivePath":"/t/a b.zip"}"#),
    (.users, "/users"),
    (.activateUser(2), "/_user 2"),
    (
        .updateProfile(user: 1, .object(["displayName": .string("a"), "fullName": .string("")])),
        #"/_profile 1 {"displayName":"a","fullName":""}"#
    ),
    (
        .setUserOption(user: 1, .contactReceipts, true),
        "/_set receipts contacts 1 on clear_overrides=off"
    ),
    (
        .setUserOption(user: 1, .groupReceipts, false),
        "/_set receipts groups 1 off clear_overrides=off"
    ),
    (.setUserOption(user: 1, .memberContacts, true), "/_set accept member contacts 1 on"),
    (.setUserOption(user: 1, .groupInvitations, false), "/_set accept group invitations 1 off"),
    (.muteUser(2, true), "/_mute user 2"),
    (.muteUser(2, false), "/_unmute user 2"),
    (.deleteUser(2), "/_delete user 2 del_smp=on"),
    (.clearChat(.group(7)), "/_clear chat #7"),
    (
        .setChatSettings(.contact(3), .object(["enableNtfs": .string("none")])),
        #"/_settings @3 {"enableNtfs":"none"}"#
    ),
    (
        .setAddressSettings(user: 1, .object(["businessAddress": .bool(false)])),
        #"/_address_settings 1 {"businessAddress":false}"#
    ),
    (.rotateAddressKeys(user: 1), "/_rotate_address_keys 1"),
    (.contactInfo(3), "/_info @3"),
    (.setContactAlias(3, "Bobby B"), "/_set alias @3 Bobby B"),
    (.setContactAlias(3, ""), "/_set alias @3"),
    (.setContactPreferences(3, .object([:])), "/_set prefs @3 {}"),
    (.securityCode(contact: 3), "/_get code @3"),
    (.verify(contact: 3, code: "123 456"), "/_verify code @3 123 456"),
    (.verify(contact: 3, code: nil), "/_verify code @3"),
    (.switchContact(3), "/_switch @3"),
    (.syncContact(3, force: false), "/_sync @3"),
    (.syncContact(3, force: true), "/_sync @3 force=on"),
    (.groupInfo(7), "/_info #7"),
    (
        .updateGroup(7, .object(["displayName": .string("t")])),
        ##"/_group_profile #7 {"displayName":"t"}"##
    ),
    (.groupLink(7), "/_get link #7"),
    (.createGroupLink(7, .member), "/_create link #7 member"),
    (.setGroupLinkRole(7, .observer), "/_set link role #7 observer"),
    (.deleteGroupLink(7), "/_delete link #7"),
    (.setRole(group: 7, member: 2, .admin), "/_member role #7 2 admin"),
    (.block(group: 7, member: 2, true), "/_block #7 2 blocked=on"),
    (.removeMember(group: 7, member: 2), "/_remove #7 2 messages=off"),
    (
        .removeMember(group: 7, member: 2, withMessages: true),
        "/_remove #7 2 messages=on"
    ),
    (.createMemberContact(group: 7, member: 2), "/_create member contact #7 2"),
    (.inviteMemberContact(4), "/_invite member contact @4"),
    (.network, "/network"),
    (.setNetwork(.object(["smpPingCount": .integer(3)])), #"/_network {"smpPingCount":3}"#),
    (
        .appSettings(default: .object(["networkConfig": .object([:])])),
        #"/_get app settings {"networkConfig":{}}"#
    ),
    (
        .saveAppSettings(.object(["oneHandUI": .bool(true)])),
        #"/_save app settings {"oneHandUI":true}"#
    ),
    (.reconnectServers, "/reconnect"),
    (.operators, "/_operators"),
    (.setOperators(.array([])), "/_operators []"),
    (.servers(user: 1), "/_servers 1"),
    (.setServers(user: 1, .array([])), "/_servers 1 []"),
    (.validateServers(user: 1, .array([])), "/_validate_servers 1 []"),
    (.testServer(user: 1, server), "/_server test 1 smp://key=@relay.example.org"),
])
func settingsCommandsFollowTheCoreGrammar(command: WireCommand, text: String) {
    #expect(command.text == text)
}

@Test(arguments: [
    (
        WireCommand.chat(.group(7), before: 40, count: 60, matching: "a b"),
        "/_get chat #7 before=40 count=60 search=a b"
    ),
    (.chat(.notes(1), before: nil, count: 60, matching: "x"), "/_get chat *1 count=60 search=x"),
    (
        .forward(to: .group(2), from: .contact(3), ids: [4, 5], asGroup: true),
        "/_forward #2 as_group=on @3 4,5 ttl=default"
    ),
    (.retention(user: 1), "/_ttl 1"),
    (.setRetention(user: 1, 0), "/_ttl 1 0"),
    (.setChatRetention(user: 1, .contact(3), 86_400), "/_ttl 1 @3 86400"),
    (.setChatRetention(user: 1, .group(7), nil), "/_ttl 1 #7 default"),
    (.tags(user: 1), "/_get tags 1"),
    (.createTag(.init(emoji: "🏔", text: "A")), #"/_create tag {"emoji":"🏔","text":"A"}"#),
    (.updateTag(2, .init(text: "B")), #"/_update tag 2 {"text":"B"}"#),
    (.deleteTag(2), "/_delete tag 2"),
    (.reorderTags([2, 1]), "/_reorder tags 2,1"),
    (.setTags(.contact(3), [1, 2]), "/_tags @3 1,2"),
    (.setTags(.contact(3), []), "/_tags @3"),
    (
        .createChannel(user: 1, name: "News", relays: [1, 2]),
        #"/_public group 1 incognito=off 1,2 {"displayName":"News","fullName":"","#
            + #""groupPreferences":{"history":{"enable":"on"},"support":{"enable":"off"}}}"#
    ),
    (.relays(group: 7), "/_get relays #7"),
    (.subscriptions(user: 1), "/get subs total 1"),
    (.serverStats(user: 1), "/get servers summary 1"),
    (.resetServerStats, "/reset servers stats"),
])
func parityCommandsFollowTheCoreGrammar(command: WireCommand, text: String) {
    #expect(command.text == text)
}

@Test func channelPostsAreSentAsTheGroup() {
    let post = WireCommand.send(.group(7), text: "a", quoting: nil, asGroup: true).text
    #expect(post.hasPrefix("/_send #7(as_group=on) live=off "))
}

@Test func profileNamesAreJSONEncoded() {
    let command = WireCommand.createUser(displayName: #"a"b"#, fullName: "é")
    #expect(
        command.text
            == #"/_create user {"pastTimestamp":false,"profile":{"displayName":"a\"b","fullName":"é"}}"#
    )
    let paths = CorePaths(files: "/a b/f", temporary: "/t", assets: "/w")
    #expect(
        WireCommand.setFilePaths(paths).text
            == #"/set file paths {"appAssetsFolder":"/w","appFilesFolder":"/a b/f","appTempFolder":"/t"}"#
    )
}

@Test(arguments: [
    ("  https://smp.example/a#k\n", "https://smp.example/a#k"),
    ("Join me: simplex:/invitation#/?v=6 thanks", "simplex:/invitation#/?v=6"),
    ("https://smp.example/a#k resolve=never", "https://smp.example/a#k"),
])
func linkIsTheOnlyThingTakenFromPastedText(text: String, link: String) {
    #expect(ConnectLink(text)?.value == link)
}

@Test(arguments: ["", "hello", "https://example.org", "ftp://a#b", "https://smp.example/a#k\u{0}"])
func textWithoutALinkIsRejected(text: String) {
    #expect(ConnectLink(text) == nil)
}

@Test func fullLinksAreSharedAsWebLinks() {
    #expect(InviteLink(full: "simplex:/a#b", short: nil).shareable == "https://simplex.chat/a#b")
    #expect(link.shareable == "https://smp.example/a#k")
}
