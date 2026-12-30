// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let user = ("/u", Fixture.reply("/_create user", who: "B"))

@Suite struct LinkCleanerTests {
    @Test(arguments: [
        ("https://a.example/p?utm_source=x&id=7&utm_medium=y", "https://a.example/p?id=7"),
        ("https://a.example/p?fbclid=1", "https://a.example/p"),
        ("https://a.example/p?UTM_Source=1&gclid=2#part", "https://a.example/p#part"),
        ("https://a.example/?utm%5Fsource=1&b", "https://a.example/?b"),
        ("https://youtu.be/abc?si=xyz&t=30", "https://youtu.be/abc?t=30"),
        ("http://a.example?mc_cid=1&mc_eid=2&q=a+b%20c", "http://a.example?q=a+b%20c"),
        ("HTTPS://A.example/?igshid=1", "HTTPS://A.example/"),
        ("https://a.example/?spm=1&ref_src=2&ref_url=3&yclid=4&x=", "https://a.example/?x="),
        // Around the link.
        ("see (https://a.example/?utm_id=1), ok?", "see (https://a.example/), ok?"),
        (
            "*https://a.example/?utm_id=1* and\nhttp://b.example/?gclid=1.",
            "*https://a.example/* and\nhttp://b.example/."
        ),
        ("<https://a.example/?a=1&fbclid=2>", "<https://a.example/?a=1>"),
    ])
    func trackersGo(text: String, expected: String) { #expect(LinkCleaner.clean(text) == expected) }

    @Test(arguments: [
        "no link, but utm_source=1&fbclid=2?", "https://a.example/?q=utm_source",
        "https://a.example/?a=1&&b=2", "https://a.example/?", "https://a.example/utm_source=1",
        "https://a.example/wiki/A_(b)?x=(1)", "https://",
        // Keys of connection links are behind the `#`.
        "https://simplex.chat/contact/#/?v=2&smp=smp%3A%2F%2F&si=1&utm_source=2",
        "https://smp4.example/a#key?si=1", "simplex:/invitation#/?v=2&si=3",
        "https://a.example/?u=https%3A%2F%2Fb.example%2F%3Futm_source%3D1",
    ])
    func everythingElseStays(text: String) { #expect(LinkCleaner.clean(text) == text) }
}

@Suite struct AppSettingsTests {
    private func started(_ settings: String) async throws -> (ChatClient, ScriptedLink) {
        let network = String(
            decoding: try JSONEncoder().encode(NetworkConfig().raw), as: UTF8.self)
        let saved = #"{"networkConfig":\#(network),\#(settings)}"#
        let link = ScriptedLink([
            user,
            (
                "/_get app settings",
                Data(#"{"result":{"appSettings":{"appSettings":\#(saved)}}}"#.utf8)
            ),
        ])
        let client = ChatClient(link: link)
        _ = try await client.start()
        return (client, link)
    }

    private func saved(_ link: ScriptedLink) async throws -> JSONValue {
        let command = try #require(await link.sent.last { $0.hasPrefix("/_save app settings ") })
        let json = command.dropFirst("/_save app settings ".count)
        return try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    private static let others =
        #""privacyMediaBlurRadius":7,"uiProfileImageCornerRadius":22.5,"webrtcICEServers":["stun:a"],"newer":{"a":[1,null]}"#

    @Test func networkSaveKeepsEverythingElse() async throws {
        let (client, link) = try await started(Self.others)
        var network = NetworkConfig()
        network.proxy = SocksProxy()
        try await client.set(network)
        let record = try await saved(link)
        #expect(record["networkConfig"] == network.raw)
        #expect(record["privacyMediaBlurRadius"] == .integer(7))
        #expect(record["uiProfileImageCornerRadius"] == .number(22.5))
        #expect(record["webrtcICEServers"] == .array([.string("stun:a")]))
        #expect(record["newer"] == .object(["a": .array([.integer(1), .null])]))
    }

    @Test func privacySaveKeepsTheProxy() async throws {
        let (client, link) = try await started(Self.others)
        var options = try await client.privacy()
        #expect(options.blurRadius == 7 && options.showsPreviews && !options.acceptsPhotos)
        options.showsPreviews = false
        options.cleansLinks = true
        options.blurRadius = 24
        try await client.set(options)
        let record = try await saved(link)
        #expect(PrivacyOptions(settings: record) == options)
        #expect(record["networkConfig"] == NetworkConfig().raw)
        #expect(record["newer"] != nil)
    }

    /// The core's own network defaults never route privately, and saving would make them permanent.
    @Test func everyReadBringsOurNetworkDefaults() async throws {
        let link = ScriptedLink([user])
        let client = ChatClient(link: link)
        await #expect(throws: ChatFailure.self) { try await client.set(PrivacyOptions()) }
        #expect(await !link.sent.contains { $0.hasPrefix("/_save") }, "Not known before the start")
        _ = try await client.start()
        try await client.set(PrivacyOptions())
        #expect(try await saved(link)["networkConfig"]?["smpProxyMode"] == .string("always"))
        let reads = await link.sent.filter { $0.hasPrefix("/_get app settings") }
        #expect(reads.allSatisfy { $0.contains(#""smpProxyMode":"always""#) })
        #expect(reads.allSatisfy { $0.contains(#""privacyAcceptImages":false"#) })
    }

    @Test func overlappingChangesWaitForEachOther() async throws {
        let (client, link) = try await started(Self.others)
        let hold = await link.hold("/_save app settings")
        async let first: Void = client.set(PrivacyOptions())
        await hold.reached()
        async let second: Void = client.set(NetworkConfig())
        for _ in 0..<100 { await Task.yield() }
        #expect(await link.sent.last?.hasPrefix("/_get") == false)
        hold.release()
        _ = try await (first, second)
        let order = await link.sent.suffix(4).map { $0.prefix(10) }
        #expect(order.filter { $0 == "/_save app" }.count == 2)
        #expect(order.suffix(2) == ["/_get app ", "/_save app"])
    }

    @Test func unusualRadiusIsStillAChoice() {
        #expect(PrivacyOptions.blurChoices(including: 7) == [0, 7, 12, 24, 48])
        #expect(
            PrivacyOptions.blurChoices.map(PrivacyOptions.blurLabel)
                == ["Off", "Soft", "Medium", "Strong"])
    }
}

@Suite struct RetentionTests {
    @Test(arguments: [
        (Int?.some(0), Int?.some(86_400), true), (604_800, 86_400, true), (86_400, 604_800, false),
        (86_400, 0, false), (86_400, 86_400, false), (nil, 86_400, true), (nil, 0, false),
        (0, nil, true), (nil, nil, false),
    ])
    func onlyAShorterTimeDeletes(old: Int?, new: Int?, expected: Bool) {
        #expect(Retention.deletesNow(from: old, to: new) == expected)
    }

    @Test func labels() {
        #expect(
            Retention.choices.map(Retention.label)
                == ["Never", "1 day", "1 week", "1 month", "3 months", "1 year"])
        #expect(Retention.choices(including: 3_600).contains(3_600))
    }
}

@Suite struct FileFolderTests {
    @Test func countsAndRemovesFilesButKeepsTheFolder() throws {
        let root = URL.temporaryDirectory.appending(path: "files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = FileFolder(root: root)
        #expect(folder.usage() == FileUsage(count: 0, bytes: 0), "There is no folder yet")
        try FileManager.default.createDirectory(
            at: root.appending(path: "inner"), withIntermediateDirectories: true)
        try Data(count: 5).write(to: root.appending(path: "a.jpg"))
        try Data(count: 7).write(to: root.appending(path: "b"))
        #expect(folder.usage() == FileUsage(count: 2, bytes: 12))
        try folder.removeAll()
        #expect(folder.usage().count == 0)
        #expect(FileManager.default.fileExists(atPath: root.path()))
        #expect(FileUsage(count: 0, bytes: 0).detail == "None")
        #expect(FileUsage(count: 1, bytes: 5).detail.hasPrefix("1 file, "))
    }
}
