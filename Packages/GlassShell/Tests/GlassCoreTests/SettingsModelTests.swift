// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private func recordedNetwork() throws -> NetworkConfig {
    NetworkConfig(
        raw: try WireReply.decode(NetworkReply.self, from: Fixture.setting("/network", who: "L"))
            .networkConfig)
}

private func recordedServers() throws -> ServerList {
    ServerList(
        raw: try WireReply.decode(ServersReply.self, from: Fixture.setting("/_servers", who: "L"))
            .userServers)
}

@Test func editsKeepFieldsThisAppDoesNotKnow() {
    var profile = JSONValue.object([
        "displayName": .string("a"), "image": .string("data:"), "contactLink": .string("l"),
        "preferences": .object([
            "sessions": .object(["allow": .string("no")]),
            "voice": .object(["allow": .string("no")]),
        ]),
    ])
    let before = profile
    ProfileNames(displayName: " b ", fullName: "B", bio: "").apply(to: &profile)
    #expect(profile["displayName"] == .string("b") && profile["shortDescr"] == nil)
    #expect(profile["preferences"] == before["preferences"] && profile["image"] == before["image"])

    var preferences = ChatPreferences()
    preferences[.voice] = .always
    preferences.timer = 30
    preferences.apply(to: &profile)
    #expect(profile["preferences"]?["sessions"] == before["preferences"]?["sessions"])
    #expect(profile["preferences"]?["voice"] == .object(["allow": .string("always")]))
    #expect(
        profile["preferences"]?["timedMessages"]
            == .object(["allow": .string("yes"), "ttl": .integer(30)]))
}

@Test func contactExceptionsAreLeftOutWhenTheyFollowTheProfile() {
    var preferences = ChatPreferences()
    preferences[.voice] = .no
    preferences[.timedMessages] = .yes
    preferences.timer = 3_600
    #expect(preferences[.voice] == .no && preferences.timer == 3_600)
    preferences[.voice] = nil
    preferences[.timedMessages] = nil
    #expect(preferences == ChatPreferences() && preferences.timer == nil)
}

@Test func groupPreferencesSaveOnlyWhatChanged() throws {
    let group = try WireReply.decode(
        GroupInfoReply.self, from: Fixture.setting("/_info #1", who: "L")
    ).groupInfo
    var edited = group.preferences
    edited[.timedMessages] = true
    var record = group.record
    edited.apply(to: &record, replacing: group.preferences)
    #expect(
        record["groupPreferences"]
            == .object([
                "history": .object(["enable": .string("on")]),
                "timedMessages": .object(["enable": .string("on"), "ttl": .integer(86_400)]),
            ]))
}

@Test func groupFeatureCanAskForARole() {
    let preferences = GroupPreferences(
        raw: .object([
            "directMessages": .object(["enable": .string("on"), "role": .string("admin")])
        ]))
    #expect(!preferences.allows(.directMessages, for: .member))
    #expect(preferences.allows(.directMessages, for: .owner))
}

@Test(arguments: [
    (30, "30 seconds"), (300, "5 minutes"), (3_600, "1 hour"), (86_400, "1 day"),
    (604_800, "1 week"), (2_592_000, "1 month"), (90, "90 seconds"),
])
func timersReadLikeWords(seconds: Int, label: String) {
    #expect(MessageTimer.label(seconds) == label)
}

@Test func unusualTimerStaysSelectable() {
    #expect(MessageTimer.choices(including: 600).contains(600))
    #expect(MessageTimer.choices(including: 300) == MessageTimer.choices)
}

@Test func chatSettingsKeepTheFavorite() {
    var settings = ChatSettings(
        raw: .object(["enableNtfs": .string("all"), "favorite": .bool(true)]))
    settings.alerts = .none
    settings.sendsReceipts = false
    #expect(settings.raw["favorite"] == .bool(true) && settings.raw["sendRcpts"] == .bool(false))
    settings.sendsReceipts = nil
    #expect(settings.raw["sendRcpts"] == nil)
}

@Test func addressSettingsKeepTheWelcomeMessage() {
    var settings = AddressSettings(
        raw: .object(["businessAddress": .bool(false), "autoReply": .string("hi")]))
    settings.acceptsIncognito = true
    #expect(!settings.acceptsAutomatically)
    settings.acceptsAutomatically = true
    #expect(settings.raw["autoAccept"] == .object(["acceptIncognito": .bool(false)]))
    #expect(settings.raw["autoReply"] == .string("hi"))
    settings.acceptsAutomatically = false
    #expect(settings.raw["autoAccept"] == nil)
}

@Test func networkSettingsReadAndChange() throws {
    var network = try recordedNetwork()
    #expect(network.privateRouting == .never && network.onionHosts == .no && !network.hasProxy)
    #expect(network[.connect] == 15_000_000 && network[.ping] == 600_000_000)
    // The core's `onionViaSocks` reads as off, but would use onion hosts with a proxy.
    #expect(network.raw["hostMode"] == .string("onionViaSocks"))
    network.onionHosts = .no
    #expect(network.raw["hostMode"] == .string("public"))
    #expect(network.raw["requiredHostMode"] == .bool(true))
    network.onionHosts = .required
    #expect(network.raw["hostMode"] == .string("onion"))
    #expect(network.raw["requiredHostMode"] == .bool(true))
    network.keepsAlive = false
    #expect(network.raw["tcpKeepAlive"] == nil)
    network.keepsAlive = true
    network[.keepIdle] = 60
    #expect(network[.keepIdle] == 60 && network[.keepCnt] == 4)
    network[.replyInBackground] = 45_000_000
    #expect(network[.replyInBackground] == 45_000_000 && network[.reply] == 10_000_000)
    network.isolation = .entity
    #expect(network.raw["sessionMode"] == .string("entity"))
}

@Test func resetWritesEveryFieldTheCoreNeeds() throws {
    var network = try recordedNetwork()
    network.proxy = SocksProxy()
    network.reset()
    #expect(network == NetworkConfig())
    #expect(!network.hasProxy && network.privateRouting == .always)
    guard case .object(let standard) = network.raw,
        case .object(let recorded) = try recordedNetwork().raw
    else {
        Issue.record("expected objects")
        return
    }
    #expect(Set(standard.keys) == Set(recorded.keys))
}

@Test(arguments: [
    ("127.0.0.1:9050", SocksProxy()),
    ("@192.0.2.2:9050", SocksProxy(host: "192.0.2.2", access: .open)),
    (
        "u:p@[::1]:9150",
        SocksProxy(host: "::1", port: 9_150, access: .login(user: "u", password: "p"))
    ),
])
func proxyFollowsTheCoreGrammar(text: String, proxy: SocksProxy) {
    #expect(SocksProxy(text) == proxy && proxy.text == text && proxy.isValid)
}

@Test(arguments: [
    SocksProxy(host: "localhost"), SocksProxy(host: ""), SocksProxy(port: 0),
    SocksProxy(port: 70_000), SocksProxy(access: .login(user: "a@b", password: "")),
    SocksProxy(access: .login(user: "", password: "x")), SocksProxy(host: "1.1.1.1 x"),
])
func proxyTheCoreRefusesIsInvalid(proxy: SocksProxy) {
    #expect(!proxy.isValid)
}

@Test(arguments: [
    (" smp://key=@a.org,b.onion ", ServerAddress.Kind.smp, ["a.org", "b.onion"]),
    ("xftp://key:pass@a.org:443", .xftp, ["a.org"]),
    ("smp://key@[::1]:5223", .smp, ["::1"]),
])
func serverAddressIsTakenApart(text: String, kind: ServerAddress.Kind, hosts: [String]) throws {
    let address = try #require(ServerAddress(text))
    #expect(address.kind == kind && address.hosts == hosts)
    #expect(!address.text.contains(" "))
}

@Test(arguments: [
    "", "smp://", "smp://bad", "https://key@a.org", "smp://key@", "smp://key@a.org extra",
    "smp://key@a.org\n/_stop", "ntf://key@a.org",
])
func brokenServerAddressIsRefused(text: String) {
    #expect(ServerAddress(text) == nil)
}

@Test func serversKeepTheirGroups() throws {
    var servers = try recordedServers()
    let original = servers
    #expect(servers.groups.map(\.id) == [1, 2, 0])
    #expect(servers.groups[0].operator?.domains == ["simplex.im"])
    let preset = try #require(servers.groups[0].servers(.smp).first)
    servers.remove(preset)
    #expect(servers == original, "Preset servers can only be turned off")
    servers.setEnabled(!preset.isEnabled, preset)
    #expect(servers.groups[0].servers(.smp).first?.isEnabled == !preset.isEnabled)
    servers.setEnabled(preset.isEnabled, preset)
    #expect(servers == original)

    let own = try #require(ServerAddress("smp://key@relay.example.org"))
    let known = try #require(ServerAddress("xftp://key@new.simplex.im"))
    let lookalike = try #require(ServerAddress("smp://key@notsimplex.im"))
    [own, own, known, lookalike].forEach { servers.add($0) }
    #expect(servers.groups[2].servers(.smp).map(\.name) == ["relay.example.org", "notsimplex.im"])
    #expect(servers.groups[0].servers(.xftp).last?.name == "new.simplex.im")
    servers.groups[2].servers(.smp).forEach { servers.remove($0) }
    #expect(servers.groups[2] == original.groups[2], "An unsaved server leaves no trace")
}

@Test func savedServerIsMarkedForDeletion() {
    let saved = JSONValue.object([
        "serverId": .integer(33), "server": .string("smp://k@a.org"), "preset": .bool(false),
        "enabled": .bool(true), "deleted": .bool(false), "roles": .object([:]),
    ])
    var servers = ServerList(raw: [
        .object([
            "smpServers": .array([saved]), "xftpServers": .array([]), "chatRelays": .array([]),
        ])
    ])
    servers.remove(servers.groups[0].servers(.smp)[0])
    #expect(servers.groups[0].servers(.smp).isEmpty)
    #expect(servers.groups[0].raw["smpServers"]?.array?.first?["deleted"] == .bool(true))
}

@Test func operatorRolesChangeInPlace() throws {
    let reply = try WireReply.decode(
        OperatorsReply.self, from: Fixture.setting("/_operators", who: "L"))
    var flux = try #require(reply.conditions.serverOperators.map(ServerOperator.init).last)
    #expect(flux.name == "Flux" && flux.isEnabled && !flux[.receiveMessages] && flux[.sendFiles])
    let conditions = flux.raw["conditionsAcceptance"]
    flux[.receiveMessages] = true
    flux.isEnabled = false
    #expect(flux[.receiveMessages] && !flux.isEnabled && flux[.routeMessages])
    #expect(flux.raw["smpRoles"]?["names"] == .bool(true))
    #expect(flux.raw["conditionsAcceptance"] == conditions)
}

@Test(arguments: [IdentityAudience.request, .contact, .group, .invitation])
func captionSaysWhichNameIsSent(audience: IdentityAudience) {
    let open = audience.caption(profile: "alice", incognito: false)
    let hidden = audience.caption(profile: "alice", incognito: true)
    #expect(open.contains("“alice”") && !open.contains("random"))
    #expect(hidden.contains("random name") && hidden.contains("“alice” is not shared"))
}
