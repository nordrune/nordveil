// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

@Suite struct AvatarSeedTests {
    private static let many = (0..<2_000).map { AvatarSeed("member \($0)") }

    /// The published FNV-1a vectors.
    @Test(
        arguments: [
            ("", 0xCBF2_9CE4_8422_2325), ("a", 0xAF63_DC4C_8601_EC8C),
            ("foobar", 0x8594_4171_F739_67E8),
        ] as [(String, UInt64)])
    func bitsAreFNV1a(text: String, bits: UInt64) {
        #expect(AvatarSeed(text).bits == bits)
    }

    /// A change here gives everyone a new face.
    @Test func drawingsStayTheSameBetweenLaunches() {
        let seed = AvatarSeed("TDQzZ0JUdWtIeWMwRUZQMw==")
        #expect((0..<8).map { seed.pick($0, of: 100) } == [0, 0, 36, 2, 74, 42, 14, 88])
        #expect(
            seed.identicon.map { $0.map { $0 ? "#" : "." }.joined() }
                == ["..#..", "#.#.#", "..#..", ".#.#.", "#.#.#"])
    }

    @Test func picksStayInRangeAndSpreadOut() {
        for slot in 0..<4 {
            let counts = Self.many.reduce(into: [Int: Int]()) {
                $0[$1.pick(slot, of: 10), default: 0] += 1
            }
            #expect(Set(counts.keys) == Set(0..<10))
            #expect(counts.values.allSatisfy { (130...270).contains($0) }, "\(counts)")
        }
        #expect(Self.many.contains { $0.pick(1, of: 10) != $0.pick(2, of: 10) })
    }

    @Test func identiconsAreMirroredAndNeverEmptyOrFull() {
        for seed in Self.many {
            let rows = seed.identicon
            #expect(rows.count == 5 && rows.allSatisfy { $0.count == 5 && $0 == $0.reversed() })
            #expect((6...10).contains(rows.joined { $0.prefix(3) }.filter(\.self).count))
        }
        #expect(Set(Self.many.map(\.identicon)).count > 1_800)
    }

    @Test func facesAreMirroredAndHaveEyesAndAMouth() {
        for seed in Self.many {
            let rows = seed.face
            #expect(rows.count == 8 && rows.allSatisfy { $0.count == 8 && $0 == $0.reversed() })
            #expect(rows.joined().filter { $0 == .eye }.count == 2)
            #expect(rows.joined().contains(.mouth) && rows.joined().contains(.hair))
        }
        #expect(Set(Self.many.map(\.face)).count == 64)
    }
}

extension Sequence {
    fileprivate func joined<Part: Sequence>(_ part: (Element) -> Part) -> [Part.Element] {
        flatMap(part)
    }
}

@Suite struct AppearanceTests {
    @Test func avatarsAreOffWithInitialsUntilTheUserChooses() throws {
        let name = "AppearanceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppearanceOptions(defaults: defaults) == AppearanceOptions())
        #expect(!AppearanceOptions().showsGroupAvatars && AppearanceOptions().fallback == .initials)
        for fallback in FallbackAvatar.allCases {
            let chosen = AppearanceOptions(showsGroupAvatars: true, fallback: fallback)
            chosen.save(to: defaults)
            #expect(AppearanceOptions(defaults: defaults) == chosen)
        }
        defaults.set("newer style", forKey: "fallbackAvatar")
        #expect(AppearanceOptions(defaults: defaults).fallback == .initials)
    }

    @Test func appearanceFollowsTheSystemUntilTheUserChooses() throws {
        let name = "AppearanceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppearanceOptions(defaults: defaults).mode == .system)
        for mode in AppearanceMode.allCases.reversed() {
            let chosen = AppearanceOptions(mode: mode)
            chosen.save(to: defaults)
            #expect(AppearanceOptions(defaults: defaults) == chosen)
        }
        AppearanceOptions(mode: .light).save(to: defaults)
        defaults.set("newer mode", forKey: "appearanceMode")
        #expect(AppearanceOptions(defaults: defaults).mode == .system)
    }

    @MainActor
    @Test func onlyACallOnScreenOverridesTheAppearance() {
        for mode in AppearanceMode.allCases {
            #expect(mode.shown(underCall: false) == mode)
            #expect(mode.shown(underCall: true) == .dark)
            let model = ShellModel(backend: FakeBackend())
            model.appearance.mode = mode
            #expect(model.shownAppearance == mode)
        }
    }

    @Test func repliesSwipeLeftToRightUntilTheUserChooses() throws {
        let name = "AppearanceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppearanceOptions(defaults: defaults).replySwipeDirection == .leftToRight)
        for direction in ReplySwipeDirection.allCases.reversed() {
            let chosen = AppearanceOptions(replySwipeDirection: direction)
            chosen.save(to: defaults)
            #expect(AppearanceOptions(defaults: defaults) == chosen)
        }
        AppearanceOptions(replySwipeDirection: .rightToLeft).save(to: defaults)
        defaults.set("newer direction", forKey: "replySwipeDirection")
        #expect(AppearanceOptions(defaults: defaults).replySwipeDirection == .leftToRight)
    }

    @MainActor
    @Test func onlyOthersInGroupsHaveAnAvatar() async {
        let group = Conversation(ref: .group(5), name: "Crew")
        let model = ShellModel(
            backend: FakeBackend(conversations: [group, conversation(1)]))
        await model.send(.phase(.active, at: .now))?.value
        var theirs = message(1)
        theirs.sender = "Bo"
        model.select("#5")
        #expect(!model.showsAvatar(of: theirs), "Off by default")
        model.appearance.showsGroupAvatars = true
        #expect(model.showsAvatar(of: theirs))
        #expect(!model.showsAvatar(of: message(2, outgoing: true)))
        #expect(!model.showsAvatar(of: message(3)), "A post in the name of a channel")
        model.select("@1")
        #expect(!model.showsAvatar(of: theirs), "Never in a direct chat")
    }

    @MainActor
    @Test func erasingTheStoreResetsAppearance() {
        let model = ShellModel(backend: FakeBackend())
        model.appearance.mode = .light
        model.appearance.showsGroupAvatars = true
        model.appearance.fallback = .pixelFace
        model.appearance.replySwipeDirection = .rightToLeft
        model.showErasedStore()
        #expect(model.appearance == AppearanceOptions())
    }
}

@Suite struct SenderTests {
    private func direction(_ json: String) throws -> WireDirection {
        try JSONDecoder().decode(WireDirection.self, from: Data(json.utf8))
    }

    /// The recorded sender, with or without a photo.
    private func recorded(image: String? = nil) throws -> WireDirection {
        let line = try #require(
            Fixture.lines.first { String(decoding: $0.json, as: UTF8.self).contains("groupRcv") })
        var member = try #require(
            Self.sender(in: JSONDecoder().decode(JSONValue.self, from: line.json)))
        var profile = try #require(member["memberProfile"])
        profile["image"] = image.map(JSONValue.string)
        member["memberProfile"] = profile
        let json = try JSONEncoder().encode(
            JSONValue.object(["groupRcv": .object(["groupMember": member])]))
        return try JSONDecoder().decode(WireDirection.self, from: json)
    }

    private static func sender(in value: JSONValue) -> JSONValue? {
        switch value {
        case .object(let fields):
            fields["groupRcv"]?["groupMember"]
                ?? fields.values.lazy.compactMap { sender(in: $0) }.first
        case .array(let values): values.lazy.compactMap { sender(in: $0) }.first
        default: nil
        }
    }

    @Test func groupMessagesCarryIDsAndPhoto() throws {
        let plain = try recorded()
        #expect(plain.member == "alice" && plain.memberID == 1)
        #expect(plain.senderID == "TDQzZ0JUdWtIeWMwRUZQMw==" && plain.senderImage == nil)
        let photo = "data:image/jpg;base64,AAAA"
        #expect(try recorded(image: photo).senderImage == ProfileImage(photo))
        #expect(try recorded(image: "https://example.org/a.jpg").senderImage == nil)
    }

    @Test func otherMessagesHaveNoSender() throws {
        for json in [#"{"directRcv":{}}"#, #"{"groupSnd":{}}"#, #"{"localRcv":{}}"#] {
            let read = try direction(json)
            #expect(read.member == nil && read.memberID == nil && read.senderID == nil)
            #expect(read.senderImage == nil)
        }
    }

    @Test func membersAndMessagesShareTheSeed() throws {
        let members = try WireReply.decode(
            MembersReply.self, from: Fixture.setting("/_members", last: true)
        ).group.members.map(\.member)
        #expect(members.allSatisfy { $0.memberID?.isEmpty == false })
        #expect(Set(members.map(\.memberID)).count == members.count)
    }

    @Test func membersWithOneNameAreToldApart() {
        func from(_ id: Int64, _ member: String?) -> Message {
            var message = message(id)
            message.sender = "Ann"
            message.senderID = member
            return message
        }
        func shown(_ messages: [Message]) -> [Bool] {
            ThreadRow.rows(for: messages).compactMap {
                if case .message(_, let showsSender) = $0 { showsSender } else { nil }
            }
        }
        #expect(shown([from(1, "a"), from(2, "a"), from(3, "b")]) == [true, false, true])
        #expect(shown([from(1, nil), from(2, nil)]) == [true, false])
    }
}

@Suite struct AvatarStandInTests {
    @Test func everyContactAndGroupHasADrawingOfItsOwn() {
        let refs = (1...200).flatMap {
            [ConversationRef.contact($0), .group($0), .request($0)]
        }
        let seeds = refs.map { AvatarSeed($0) }
        #expect(Set(seeds).count == refs.count)
        #expect(Set(seeds.prefix(60).map { $0.pick(0, of: 10) }).count == 10, "Every colour")
    }

    @Test(arguments: [ConversationRef.contact(4), .group(4), .request(4)])
    func aNewNameKeepsTheDrawing(ref: ConversationRef) {
        let before = Conversation(ref: ref, name: "Crew")
        let after = Conversation(ref: ref, name: "Old crew")
        #expect(before.avatarStandIn == .drawing(AvatarSeed(ref)))
        #expect(before.avatarStandIn == after.avatarStandIn)
    }

    @Test func linksAndNotesKeepTheirSymbols() {
        #expect(Conversation(ref: .pending(1), name: "").avatarStandIn == .symbol("link"))
        #expect(Conversation(ref: .notes(1), name: "").avatarStandIn == .symbol("note.text"))
    }

    @Test func aCallLooksLikeItsContact() throws {
        let peer = try #require(Conversation(ref: .contact(7), name: "Ann").callPeer)
        #expect(AvatarSeed(peer) == AvatarSeed(.contact(7)))
    }

    @Test func membersGoByTheirRandomID() {
        #expect(
            AvatarSeed(memberID: "abc", name: "Bo") == AvatarSeed(memberID: "abc", name: "Bob"))
        #expect(AvatarSeed(memberID: "abc", name: "Bo") != AvatarSeed(memberID: "abd", name: "Bo"))
        #expect(AvatarSeed(memberID: nil, name: "Bo") == AvatarSeed("Bo"))
    }

    @Test(arguments: [
        ("Ann", "A"), ("ann lee moss", "AL"), ("  Book\nclub ", "BC"), ("", ""),
    ])
    func initialsComeFromTwoWords(name: String, initials: String) {
        #expect(AvatarStandIn.initials(of: name) == initials)
    }

    @Test(arguments: [(0, nil), (1, "1"), (99, "99"), (100, "99+")] as [(Int, String?)])
    func unreadMarkStaysShort(unread: Int, mark: String?) {
        #expect(Conversation(ref: .contact(1), name: "Ann", unread: unread).unreadMark == mark)
    }
}
