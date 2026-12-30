// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

@Suite struct ParityReplyTests {
    @Test func tagsKeepTheirOrder() throws {
        let tags = try WireReply.decode(
            TagsReply.self, from: Fixture.parity("/_get tags", last: true)
        ).userTags.map(\.tag)
        #expect(
            tags == [
                ChatTag(id: 2, emoji: "💼", text: "Work"), ChatTag(id: 1, emoji: "🏔", text: "Trips"),
            ]
        )
        #expect(tags[0].title == "💼 Work")
        let changed = try WireReply.decode(TagsReply.self, from: Fixture.parity("/_tags #1 1,2"))
        #expect(changed.chatTags == [1, 2])
        let cleared = try WireReply.decode(
            TagsReply.self, from: Fixture.parity("/_tags #1", last: true))
        #expect(cleared.chatTags == [])
    }

    @Test func chatsCarryTagsPicturesAndRetention() throws {
        let tagged = try WireReply.decode(GroupInfoReply.self, from: Fixture.parity("/_info #1"))
        #expect(tagged.groupInfo.conversation.tags == [2] && tagged.details.retention == nil)
        let details = Fixture.parityLines.filter { $0.command == "/_info #1" }.compactMap {
            try? WireReply.decode(GroupInfoReply.self, from: $0.json).details.retention
        }
        #expect(details == [86_400, 0], "Zero keeps everything and differs from no setting")
        let group = try WireReply.decode(
            GroupUpdatedReply.self, from: Fixture.parity("/_group_profile")
        ).toGroup
        #expect(group.conversation.image?.data?.starts(with: [0x89, 0x50]) == true)
    }

    @Test func profileRetention() throws {
        #expect(
            try WireReply.decode(RetentionReply.self, from: Fixture.parity("/_ttl 1")).chatItemTTL
                == 0)
        #expect(
            try WireReply.decode(
                RetentionReply.self,
                from: Fixture.parityLines.filter { $0.command == "/_ttl 1" }[1].json
            ).chatItemTTL == 7_776_000)
        #expect(throws: ChatFailure.other("commandError")) {
            try WireReply.decode(DoneReply.self, from: Fixture.parity("/_ttl 1 off"))
        }
    }

    @Test func searchFindsOnlyWhatMatches() throws {
        func texts(_ query: String) throws -> [String] {
            try WireReply.decode(
                ChatReply.self, from: Fixture.parity("/_get chat *1 count=60 search=\(query)")
            ).chat.items.compactMap(\.message?.copyText)
        }
        #expect(try texts("50%") == ["Hello 50% Off"])
        #expect(
            try texts("ärger").isEmpty, "The core folds case for Latin letters without marks only")
        #expect(try texts("nothing").isEmpty)
    }

    @Test func disappearingMessagesAndTheirRoute() throws {
        let messages = try WireReply.decode(ChatReply.self, from: Fixture.parity("/_get chat @3"))
            .chat.items.compactMap(\.message)
        let written = messages.filter(\.isBubble)
        #expect(written.map(\.timer) == [3_600, 3_600])
        #expect(written.map(\.isPrivatelyRouted) == [false, false])
        #expect(messages.filter { !$0.isBubble }.allSatisfy { $0.timer == nil })
    }

    @Test func severalMessagesGoAtOnce() throws {
        let sent = try WireReply.decode(ItemsReply.self, from: Fixture.parity("/_forward")).entries
        #expect(sent.count == 2 && sent.allSatisfy { $0.message?.isForwarded == true })
        let removals = try WireReply.decode(
            DeletionsReply.self, from: Fixture.parity("/_delete item")
        )
        .removals
        #expect(removals.count == 2)
    }

    @Test func contactShowsItsConnection() throws {
        let reply = try WireReply.decode(ContactInfoReply.self, from: Fixture.parity("/_info @3"))
        let route = try #require(reply.route)
        #expect(route.state == .connected)
        #expect(route.receiving.count == 1 && route.sending.count == 1)
        #expect((route.receiving + route.sending).allSatisfy { $0.hasSuffix(".simplex.im") })
        #expect(reply.contact.connection?.isQuantumResistant == true)
        #expect(reply.contact.conversation.tags == [1])
    }

    @Test(arguments: [
        (#""pqSndEnabled":true,"pqRcvEnabled":true"#, true),
        (#""pqSndEnabled":true,"pqRcvEnabled":false"#, false), (#""pqSupport":true"#, false),
    ])
    func bothDirectionsHaveToBeQuantumResistant(fields: String, expected: Bool) throws {
        let json =
            #"{"connId":1,"connStatus":{"ready":{}},"connLevel":0,"viaGroupLink":false,"authErrCounter":0,"#
            + fields + "}"
        let connection = try JSONDecoder().decode(WireConnection.self, from: Data(json.utf8))
        #expect(connection.isQuantumResistant == expected)
    }

    @Test func subscriptionsAndCounters() throws {
        let subscriptions = try WireReply.decode(
            SubscriptionsReply.self, from: Fixture.parity("/get subs total")
        ).subscriptions
        #expect(subscriptions == Subscriptions(active: 1, pending: 0, hasSession: true))
        let stats = try WireReply.decode(
            ServerStatsReply.self, from: Fixture.parity("/get servers summary")
        ).stats
        let messages = stats.profile.messages
        #expect(messages.sent > 0 && messages.received > 0 && messages.sentPrivately == 0)
        #expect(messages.subscriptions.active == 1)
        #expect(messages.connected.first?.name.hasSuffix(".simplex.im") == true)
        #expect(messages.connected.first?.health == .connected)
        #expect(stats.profile.files.uploaded == 0 && stats.everyone.messages.sent == messages.sent)
    }

    @Test(arguments: [
        (0, 0, false, Subscriptions.Health.idle), (0, 0, true, .connected), (0, 4, false, .offline),
        (0, 4, true, .partial), (3, 1, true, .partial), (4, 0, true, .connected),
    ])
    func health(active: Int, pending: Int, session: Bool, expected: Subscriptions.Health) {
        #expect(
            Subscriptions(active: active, pending: pending, hasSession: session).health == expected)
    }

    @Test func newChannelHasALinkBeforeItsRelaysAreReady() throws {
        let channel = try WireReply.decode(
            ChannelReply.self, from: Fixture.parity("/_public group 1 incognito=off 1,2,3")
        ).channel.get()
        #expect(channel.conversation.isChannel && channel.conversation.sendsAsGroup)
        #expect(channel.conversation.group?.memberCount == 1)
        #expect(channel.relays.count == 3 && channel.relays.allSatisfy { $0.state == .connecting })
        #expect(channel.link.role == .observer && channel.link.link.short?.contains("/c#") == true)
        let later = try WireReply.decode(
            RelaysReply.self, from: Fixture.parity("/_get relays", last: true)
        ).groupRelays.map(\.relay)
        #expect(later.allSatisfy { $0.state == .active })
        let post = try WireReply.decode(ItemsReply.self, from: Fixture.parity("/_send #2")).entries
        #expect(post.first?.message?.isOutgoing == true)
    }

    @Test func refusedRelaysAreNamed() throws {
        let json = Data(
            #"""
            {"result":{"publicGroupCreationFailed":{"addRelayResults":[
            {"relay":{"address":"a","relayProfile":{"displayName":"One"}}},
            {"relay":{"address":"b","relayProfile":{"displayName":"Two"}},"relayError":{"x":{}}}]}}}
            """#.utf8)
        let reply = try WireReply.decode(ChannelReply.self, from: json)
        #expect(throws: ChatFailure.relaysRefused(["Two"])) { try reply.channel.get() }
    }
}

@Suite struct RelayTests {
    private func servers() throws -> ServerList {
        ServerList(
            raw: try WireReply.decode(
                ServersReply.self, from: Fixture.setting("/_servers 1", who: "L")
            )
            .userServers)
    }

    @Test func relaysSurviveAnEdit() throws {
        var servers = try servers()
        let before = servers.groups.map { $0.raw["chatRelays"] }
        #expect(servers.groups[0].relays.count == 3)
        #expect(servers.groups[0].relays[0].host.hasSuffix(".simplex.im"))
        servers.add(try #require(ServerAddress("smp://key@smp.example.org")))
        servers.setEnabled(false, servers.groups[0].servers(.smp)[0])
        #expect(servers.groups.prefix(before.count).map { $0.raw["chatRelays"] } == before)
    }

    @Test func channelUsesUpToThreeRelaysThatAreOn() throws {
        var random = SystemRandomNumberGenerator()
        var servers = try servers()
        #expect(Set(servers.pickRelays(using: &random)) == [1, 2, 3])
        var off = try #require(servers.groups[0].operator)
        off.isEnabled = false
        servers.setOperators([off])
        #expect(servers.pickRelays(using: &random).isEmpty)
    }

    @Test func relaysAreSpreadOverOperators() {
        func relay(_ id: Int64, isEnabled: Bool = true) -> JSONValue {
            .object([
                "chatRelayId": .integer(id), "address": .string("https://\(id).example/r#k"),
                "enabled": .bool(isEnabled),
            ])
        }
        func group(_ id: Int64?, _ relays: [JSONValue]) -> JSONValue {
            var group = JSONValue.object(["chatRelays": .array(relays)])
            group["operator"] = id.map {
                .object(["operatorId": .integer($0), "enabled": .bool(true)])
            }
            return group
        }
        let servers = ServerList(raw: [
            group(1, [relay(1), relay(2), relay(3)]), group(2, [relay(4), relay(5)]),
            group(nil, [relay(6), relay(7, isEnabled: false)]),
        ])
        var random = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            let picked = servers.pickRelays(using: &random)
            #expect(picked.first == 6, "The user's own relay comes first")
            #expect(!Set(picked).isDisjoint(with: [1, 2, 3]))
            #expect(!Set(picked).isDisjoint(with: [4, 5]))
        }
    }
}
