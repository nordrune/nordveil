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
    (.acceptContact(request: 2), "/_accept incognito=off 2"),
    (.rejectContact(request: 2), "/_reject 2"),
    (.acceptMemberContact(6), "/_accept member contact @6"),
    (.showAddress(user: 1), "/_show_address 1"),
    (.createAddress(user: 1), "/_address 1"),
    (.deleteAddress(user: 1), "/_delete_address 1"),
    (.createInvitation(user: 1), "/_connect 1 incognito=off"),
    (
        .plan(user: 1, ConnectLink("https://smp.example/a#k")!),
        "/_connect plan 1 https://smp.example/a#k"
    ),
    (
        .connect(user: 1, link),
        "/_connect 1 incognito=off simplex:/contact#/?v=6 https://smp.example/a#k"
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
    (.connectPrepared(.contact(3)), "/_connect contact @3 incognito=off"),
    (.connectPrepared(.group(3)), "/_connect group #3 incognito=off"),
    (.reconnect(user: 1, contact: 3), "/_connect contact 1 incognito=off 3"),
    (
        .createGroup(user: 1, name: "team"),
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
