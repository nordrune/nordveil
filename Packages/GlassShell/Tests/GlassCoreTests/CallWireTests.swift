// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

/// The shapes are the derived JSON of `Call.hs` and `Controller.hs` at the pin. The contacts and
/// users inside come from the recorded core.
enum CallFixture {
    /// Text to Base64, made with the LZString library that upstream's app uses.
    static let packedLorem =
        "DIewTgpgtgBAlgBwM4FdYBMQBtwyXAFxgEMoICAaGAYxADskJqDyUwT1E4lq46BzGBCyEqjdDExC4KJFBASWUBLj69O6"
        + "FHSIoiWYgCNwEIUUw5IMKMX51iJEQEcUxAHQwAqkQh04sYhJQfH4wAG4+cKRUztwwdCBIBGAoEhAAHhBgvATEBHD0"
        + "MChY+lC0MPpGYLG++IVExE4oiEJpQva0UPJStAwQzrnuACJNSCS6JnDJluaqdDCQCJAAFj7omYTwc6HYKAg5LGHCG"
        + "xBIjDRwxWiS2MZCKDAAZij8kUR0RfowCMRVuWzuAFE0tQIHsIGw8HwiCBqNRiExcjRdnB0LlEfE5osQCifJQ8FoiH"
        + "wkVhvjAYjAQA8HnBePY1oxktorNgRPVfLAUUJEuVDOA0K4gA="
    static let lorem =
        "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut "
        + "labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco "
        + "laboris nisi ut aliquip ex ea commodo consequat. Duis aute irure dolor in reprehenderit in "
        + "voluptate velit esse cillum dolore eu fugiat nulla pariatur. Excepteur sint occaecat "
        + "cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum."

    private static func object(_ data: Data) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    /// A recorded user and one of their contacts.
    private static var people: (user: [String: Any], contact: [String: Any]) {
        for line in Fixture.lines where line.tag == "contactConnected" {
            let body = object(line.json)["result"] as! [String: Any]
            let fields = body["contactConnected"] as! [String: Any]
            return (fields["user"] as! [String: Any], fields["contact"] as! [String: Any])
        }
        fatalError("no contact in the fixtures")
    }
    static var contactID: Int64 { (people.contact["contactId"] as! NSNumber).int64Value }

    static func invitationRecord(
        media: String = "video", key: String? = "a2V5", at time: String = "2026-12-30T10:00:00.5Z",
        user changes: [String: Any] = [:]
    ) -> [String: Any] {
        var record: [String: Any] = [
            "user": people.user.merging(changes) { $1 }, "contact": people.contact,
            "callType": ["media": media, "capabilities": ["encryption": true]],
            "callUUID": "8d2f7a52-7b0e-4e0c-9b43-5f3d3b1f9f10", "callTs": time,
        ]
        record["sharedKey"] = key
        return record
    }

    static func event(_ tag: String, _ fields: [String: Any]) -> Data {
        var fields = fields
        if tag != "callInvitation", tag != "callInvitations" {
            fields["user"] = people.user
            fields["contact"] = people.contact
        }
        return try! JSONSerialization.data(
            withJSONObject: ["result": ["_owsf": true, tag: fields]])
    }
}

private let offer = SessionDescription(type: .offer, sdp: "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n")
private let candidate = IceCandidate(
    candidate: "candidate:1 1 udp 41885439 198.51.100.7 50000 typ relay raddr 0.0.0.0 rport 0",
    sdpMid: "0", sdpMLineIndex: 0)

@Suite struct CallWireTests {
    @Test func commandsMatchTheGrammarOfTheCore() {
        let session = CallSession(rtcSession: "s", rtcIceCandidates: "c")
        let commands: [(CallCommand, String)] = [
            (
                .invite(CallType(media: .video)),
                #"invite @3 {"capabilities":{"encryption":true},"media":"video"}"#
            ),
            (.reject, "reject @3"),
            (
                .offer(CallOffer(callType: CallType(media: .audio), rtcSession: session)),
                #"offer @3 {"callType":{"capabilities":{"encryption":true},"media":"audio"},"#
                    + #""rtcSession":{"rtcIceCandidates":"c","rtcSession":"s"}}"#
            ),
            (.answer(session), #"answer @3 {"rtcIceCandidates":"c","rtcSession":"s"}"#),
            (.extra(CallExtraInfo(rtcIceCandidates: "c")), #"extra @3 {"rtcIceCandidates":"c"}"#),
            (
                .extra(CallExtraInfo(rtcSession: "s", rtcIceCandidates: "c")),
                #"extra @3 {"rtcIceCandidates":"c","rtcSession":"s"}"#
            ),
            (.end, "end @3"),
            (.status(.connected), "status @3 connected"),
            (.status(.disconnected), "status @3 disconnected"),
            (.status(.failed), "status @3 failed"),
        ]
        for (command, text) in commands {
            #expect(WireCommand.call(3, command).text == "/_call " + text)
        }
        #expect(WireCommand.callInvitations.text == "/_call get")
    }

    @Test func recordsSurviveARoundTrip() throws {
        func roundTrip<Value: Codable & Equatable>(_ value: Value) throws {
            let data = try JSONEncoder().encode(value)
            #expect(try JSONDecoder().decode(Value.self, from: data) == value)
        }
        let session = CallCodec.session(offer, [candidate])
        try roundTrip(CallType(media: .audio, isEncrypted: false))
        try roundTrip(session)
        try roundTrip(CallOffer(callType: CallType(media: .video), rtcSession: session))
        try roundTrip(CallExtraInfo(rtcIceCandidates: "c"))
        try roundTrip(CallExtraInfo(rtcSession: "s", rtcIceCandidates: "c"))
        try roundTrip(offer)
        try roundTrip(candidate)
    }

    @Test func readsAnInvitationWithItsProfile() throws {
        let json = CallFixture.event(
            "callInvitation", ["callInvitation": CallFixture.invitationRecord()])
        let update = CoreEvent(json: json)
        #expect(update.userID != nil)
        #expect(!update.isSilenced)
        guard case .call(.invitation(let call)) = update.event else {
            Issue.record("not an invitation")
            return
        }
        #expect(call.id.uuidString.lowercased() == "8d2f7a52-7b0e-4e0c-9b43-5f3d3b1f9f10")
        #expect(call.media == .video)
        #expect(call.key?.rawValue == "a2V5")
        #expect(call.isEncrypted)
        #expect(call.peer.contactID == CallFixture.contactID)
        #expect(!call.peer.name.isEmpty)
        #expect(call.sentAt == Date(timeIntervalSince1970: 1_798_624_800.5))
    }

    @Test func aMutedOrHiddenProfileIsSilenced() throws {
        let states: [[String: Any]] = [
            ["showNtfs": false], ["viewPwdHash": ["hash": "h", "salt": "s"]],
        ]
        for changes in states {
            let record = CallFixture.invitationRecord(user: changes)
            let event = CallFixture.event("callInvitation", ["callInvitation": record])
            #expect(CoreEvent(json: event).isSilenced)
            let reply = CallFixture.event("callInvitations", ["callInvitations": [record]])
            #expect(try WireReply.decode(CallInvitationsReply.self, from: reply).calls.isEmpty)
        }
    }

    @Test func readsAllInvitationsThatStillRing() throws {
        let reply = CallFixture.event(
            "callInvitations",
            [
                "callInvitations": [
                    CallFixture.invitationRecord(media: "audio", key: nil), ["user": 1],
                ]
            ])
        let calls = try WireReply.decode(CallInvitationsReply.self, from: reply).calls
        #expect(calls.map(\.media) == [.audio])
        #expect(calls.first?.isEncrypted == false)
    }

    @Test func readsTheOtherEvents() {
        let id = CallFixture.contactID
        let session = ["rtcSession": "s", "rtcIceCandidates": "c"]
        let type: [String: Any] = ["media": "audio", "capabilities": ["encryption": true]]
        let expected = CallSession(rtcSession: "s", rtcIceCandidates: "c")
        #expect(
            ChatEvent(
                json: CallFixture.event(
                    "callOffer",
                    [
                        "callType": type, "offer": session, "sharedKey": "a2V5",
                        "askConfirmation": false,
                    ])) == .call(.offer(contact: id, expected, key: CallKey("a2V5"))))
        #expect(
            ChatEvent(
                json: CallFixture.event(
                    "callOffer", ["callType": type, "offer": session, "askConfirmation": true]))
                == .call(.offer(contact: id, expected, key: nil)))
        #expect(
            ChatEvent(json: CallFixture.event("callAnswer", ["answer": session]))
                == .call(.answer(contact: id, expected)))
        #expect(
            ChatEvent(
                json: CallFixture.event(
                    "callExtraInfo", ["extraInfo": ["rtcIceCandidates": "c"]]))
                == .call(.extra(contact: id, CallExtraInfo(rtcIceCandidates: "c"))))
        #expect(
            ChatEvent(json: CallFixture.event("callEnded", [:])) == .call(.ended(contact: id)))
    }

    @Test func secretsStayOutOfDescriptions() {
        let call = IncomingCall(
            id: UUID(), peer: CallPeer(contactID: 1, name: "Ann"), media: .audio,
            key: CallKey("topsecret"), sentAt: .now)
        let values: [Any] = [
            CallKey("topsecret"), CallSession(rtcSession: "topsecret", rtcIceCandidates: ""),
            CallExtraInfo(rtcSession: "topsecret", rtcIceCandidates: ""), call,
            SessionDescription(type: .offer, sdp: "topsecret"),
            IceCandidate(candidate: "topsecret", sdpMid: nil, sdpMLineIndex: nil),
            IceServer(host: "h", username: "topsecret", credential: "topsecret"),
        ]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!"\(value) \(String(reflecting: value)) \(dumped)".contains("topsecret"))
        }
    }

    @Test func aContactSaysWhetherItCanBeCalled() {
        let group = Conversation(ref: .group(1), name: "g")
        #expect(group.callPeer == nil)
        let chat = Conversation(ref: .contact(4), name: "Ann", canResumeCalls: true)
        #expect(chat.callPeer == CallPeer(contactID: 4, name: "Ann", canResume: true))
    }
}

@Suite struct CallCodecTests {
    @Test func agreesWithTheLibraryOfUpstream() {
        #expect(LZString.compress(CallFixture.lorem) == CallFixture.packedLorem)
        #expect(
            LZString.decompress(CallFixture.packedLorem, limit: CallCodec.limit)
                == CallFixture.lorem)
    }

    @Test(arguments: [
        "a", "aa", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "abababababab", "ÿĀ", "🥺 é \u{0}\r\n",
        String(repeating: "candidate:1 udp typ host ", count: 400),
    ])
    func everyTextSurvives(text: String) {
        let packed = LZString.compress(text)
        #expect(packed.count % 4 == 0)
        #expect(LZString.decompress(packed, limit: CallCodec.limit) == text)
    }

    @Test func randomTextSurvives() {
        var generator = SystemRandomNumberGenerator()
        for length in [2, 3, 17, 255, 3_000] {
            for alphabet in [2, 90, 0xD7FF] {
                let units = (0..<length).map { _ in
                    UInt16(Int.random(in: 1...alphabet, using: &generator))
                }
                let text = String(decoding: units, as: UTF16.self)
                #expect(
                    LZString.decompress(LZString.compress(text), limit: CallCodec.limit) == text)
            }
        }
    }

    @Test func damageAndBombsAreRefused() {
        #expect(LZString.decompress("!!!!", limit: 100) == nil)
        #expect(LZString.decompress("Q", limit: 100) == nil)
        #expect(
            LZString.decompress(String(CallFixture.packedLorem.prefix(80)), limit: 9_999) == nil)
        let bomb = LZString.compress(String(repeating: "a", count: 200_000))
        #expect(bomb.count < 2_000)
        #expect(LZString.decompress(bomb, limit: 100_000) == nil)
    }

    @Test func sessionsSurviveAndForeignFieldsAreIgnored() {
        let session = CallCodec.session(offer, [candidate])
        #expect(CallCodec.unpack(session.rtcSession) == offer)
        #expect(CallCodec.unpack(session.rtcIceCandidates) == [candidate])
        let browser = LZString.compress(
            #"[{"candidate":"c","sdpMid":"1","sdpMLineIndex":1,"usernameFragment":"x"}]"#)
        #expect(
            CallCodec.unpack(browser)
                == [IceCandidate(candidate: "c", sdpMid: "1", sdpMLineIndex: 1)])
        #expect(CallCodec.unpack("", as: SessionDescription.self) == nil)
    }

    @Test func onlyRelayCandidatesCountAsRelayed() {
        #expect(candidate.isRelayed)
        for type in ["host", "srflx", "prflx"] {
            let direct = IceCandidate(
                candidate: "candidate:1 1 udp 1 192.0.2.1 5 typ \(type)", sdpMid: nil,
                sdpMLineIndex: nil)
            #expect(!direct.isRelayed)
        }
        #expect(!IceCandidate(candidate: "relay typ", sdpMid: nil, sdpMLineIndex: nil).isRelayed)
    }
}

@Suite struct CallSettingsTests {
    @Test func readsTheTextFormOfUpstream() throws {
        let turn = try #require(IceServer("turns:me:se%3Acret@turn.example:443?transport=tcp"))
        #expect(turn.url == "turns:turn.example:443?transport=tcp")
        #expect((turn.username, turn.credential) == ("me", "se:cret"))
        #expect(turn.isRelay)
        #expect(turn.name == "turn.example:443")
        #expect(IceServer(turn.text) == turn)
        let stun = try #require(IceServer(" stun:stun.example:3478 "))
        #expect(stun.url == "stun:stun.example:3478")
        #expect(!stun.isRelay)
        #expect(IceServer("stun:[2001:db8::1]:3478")?.url == "stun:[2001:db8::1]:3478")
    }

    @Test(arguments: [
        "", "turn.example:443", "http://turn.example:443", "turns:turn.example:443",
        "turns:me@turn.example:443", "stun:stun.example", "stun:stun.example:0",
        "stun:stun.example:99999", "stun:stun.example:1/path", "stun:s.example:1?transport=sctp",
        "stun:s.example:1?a=b",
    ])
    func refusesOtherText(text: String) { #expect(IceServer(text) == nil) }

    @Test func presetsAreTheOnesOfUpstream() {
        #expect(
            IceServer.presets.map(\.text) == [
                "stuns:stun.simplex.im:443",
                "turns:private2:Hxuq2QxUjnhj96Zq2r4HjqHRj@turn.simplex.im:443?transport=tcp",
            ])
        #expect(IceServer.presets.allSatisfy { $0.isValid })
        #expect(IceServer.presets.map(\.text).map(IceServer.init) == IceServer.presets)
    }

    @Test func hidesTheAddressUntilToldOtherwise() {
        let settings = CallSettings(settings: .object([:]))
        #expect(settings == CallSettings())
        #expect(settings.hidesAddress && settings.usesSystem)
        #expect(settings.servers == IceServer.presets)
        #expect(settings.problem == nil)
    }

    @Test func changesOnlyItsOwnFields() throws {
        var saved = JSONValue.object([
            "webrtcPolicyRelay": .bool(false), "iosCallKitEnabled": .bool(false),
            "webrtcICEServers": .array([.string("stun:stun.example:3478")]), "other": .integer(7),
        ])
        var settings = CallSettings(settings: saved)
        #expect(!settings.hidesAddress && !settings.usesSystem)
        #expect(settings.servers.map(\.name) == ["stun.example:3478"])
        settings.hidesAddress = true
        #expect(settings.problem != nil, "a STUN server cannot hide an address")
        settings.setServers([IceServer(host: "t.example", username: "u", credential: "p")])
        #expect(settings.problem == nil)
        settings.apply(to: &saved)
        #expect(saved["webrtcPolicyRelay"] == .bool(true))
        #expect(saved["webrtcICEServers"] == .array([.string("turns:u:p@t.example:443")]))
        #expect(saved["other"] == .integer(7))
        #expect(CallSettings(settings: saved) == settings)
    }

    /// A second tap arrives after the list has changed.
    @Test func serversAreFoundByValue() {
        let (a, b, c) = (
            IceServer(scheme: .stun, host: "a"), IceServer(scheme: .stun, host: "b"),
            IceServer(scheme: .stun, host: "c")
        )
        var settings = CallSettings()
        for server in [a, b, b] { settings.replaceServer(nil, with: server) }
        #expect(settings.ownServers == [a, b])
        for _ in 0..<2 { settings.replaceServer(a, with: c) }
        #expect(settings.ownServers == [c, b])
        for _ in 0..<2 { settings.replaceServer(b, with: nil) }
        #expect(settings.ownServers == [c])
    }

    /// Falling back to the presets would send the call to servers nobody chose.
    @Test func unreadableServersStopCallsAndAreKept() {
        var saved = JSONValue.object(["webrtcICEServers": .array([.string("turnx:?")])])
        var settings = CallSettings(settings: saved)
        #expect(settings.problem != nil)
        settings.usesSystem = false
        settings.apply(to: &saved)
        #expect(saved["webrtcICEServers"] == .array([.string("turnx:?")]))
        settings.setServers([])
        #expect(settings.problem == nil)
        settings.apply(to: &saved)
        #expect(saved["webrtcICEServers"] == .array([]))
    }

    @Test func theClientKeepsThemInTheEncryptedDatabase() throws {
        let reply = Fixture.parity("/_get app settings")
        let settings = CallSettings(
            settings: try WireReply.decode(AppSettingsReply.self, from: reply).appSettings)
        #expect(settings.hidesAddress)
        #expect(settings.ownServers.isEmpty)
    }
}

@Suite struct CallRecordTests {
    private func message(_ tag: String, _ status: String, _ duration: Int) throws -> Message? {
        let direction = tag == "sndCall" ? "directSnd" : "directRcv"
        let state = tag == "sndCall" ? "sndSent" : "rcvRead"
        let json = """
            {"chatDir":{"\(direction)":{}},"meta":{"itemId":5,"itemTs":"2026-12-30T10:00:00Z",\
            "itemText":"x","itemStatus":{"\(state)":{}},"itemEdited":false,"deletable":false,\
            "editable":false},"content":{"\(tag)":{"status":"\(status)","duration":\(duration)}},\
            "reactions":[]}
            """
        return try JSONDecoder().decode(WireItem.self, from: Data(json.utf8)).message
    }

    @Test func callItemsBecomeRowsOfTheirOwn() throws {
        let made = try #require(try message("sndCall", "ended", 125))
        #expect(made.body == .call(CallRecord(status: .ended, seconds: 125)))
        #expect(made.isOutgoing && !made.isBubble && made.copyText == nil)
        #expect(made.summary == "Call, 2:05")
        #expect(try message("rcvCall", "missed", 0)?.summary == "Missed call")
        #expect(try message("sndCall", "missed", 0)?.summary == "No answer")
        #expect(try message("rcvCall", "later", 0)?.body == .notice("x"))
        let rows = ThreadRow.rows(for: [made])
        #expect(rows.last == .message(made, showsSender: false))
    }

    @Test(arguments: [
        "pending", "missed", "rejected", "accepted", "negotiated", "progress", "ended", "error",
    ])
    func everyStateOfTheCoreHasWords(status: String) throws {
        let status = try #require(CallRecord.Status(rawValue: status))
        for isOutgoing in [true, false] {
            let record = CallRecord(status: status)
            #expect(!record.label(isOutgoing: isOutgoing).isEmpty)
            #expect(!record.symbol(isOutgoing: isOutgoing).isEmpty)
        }
    }

    @Test func clockGrowsWithTheCall() {
        #expect(
            [0, 7, 750, 3_750, -4].map(CallClock.text) == [
                "0:00", "0:07", "12:30", "1:02:30", "0:00",
            ])
    }

    @Test func aRoundInTheBackgroundReportsACall() throws {
        var digest = AlertDigest()
        digest.add(
            CoreEvent(
                json: CallFixture.event(
                    "callInvitation", ["callInvitation": CallFixture.invitationRecord()])))
        #expect(digest.alerts(.message).map(\.content.body) == ["Incoming call"])
        #expect(digest.alerts(.hidden).map(\.content.title) == ["New message"])
    }
}
