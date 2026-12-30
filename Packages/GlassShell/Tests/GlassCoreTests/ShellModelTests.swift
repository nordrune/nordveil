// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let now = ContinuousClock.now

@MainActor
private func loaded(_ backend: FakeBackend) async -> ShellModel {
    let model = ShellModel(backend: backend)
    await model.send(.phase(.active, at: now))?.value
    return model
}

/// A message that was sent at another time than its ID suggests.
private func at(_ id: Int64, _ second: Double, _ text: String = "hi") -> Message {
    var message = message(id, text)
    message.sentAt = Date(timeIntervalSince1970: second)
    return message
}

@MainActor
@Suite struct ShellModelTests {
    @Test func newestChatComesFirst() async {
        let model = await loaded(FakeBackend(conversations: [conversation(1), conversation(2)]))
        #expect(model.stage == .ready)
        #expect(model.conversations.map(\.id) == ["@2", "@1"])
        #expect(model.profile?.displayName == "me")
    }

    @Test func missingProfileAsksForOneAndThenLoads() async throws {
        let model = await loaded(FakeBackend(profile: nil))
        #expect(model.stage == .needsProfile)
        await #expect(throws: ChatFailure.nameTaken) {
            try await model.createProfile(displayName: "taken", fullName: "")
        }
        #expect(model.stage == .needsProfile)
        try await model.createProfile(displayName: "Neo", fullName: "")
        #expect(model.stage == .ready)
        #expect(model.profile?.displayName == "Neo")
    }

    @Test func failedStartCanBeRetried() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.fail(.start, with: .network)
        let model = await loaded(backend)
        #expect(model.stage == .failed(ChatFailure.network.message))
        await backend.fail(.start, with: nil)
        model.retry()
        #expect(await model.settle { model.stage == .ready })
    }

    @Test func newMessageMovesItsChatUpAndCountsOnce() async {
        let model = await loaded(FakeBackend(conversations: [conversation(1), conversation(2)]))
        let incoming = entry(conversation(1), message(10, "news", unread: true))
        model.receive(.newMessages([incoming]))
        model.receive(.newMessages([incoming]))
        #expect(model.conversations.first?.id == "@1")
        #expect(model.conversations.first?.unread == 1)
        #expect(model.conversations.first?.summary == "news")
    }

    @Test func eventsDuringALoadAreReplayedWithoutDoubleCounting() async {
        var counted = conversation(1, unread: 1)
        counted.lastItemID = 10
        let backend = FakeBackend(conversations: [counted])
        let hold = await backend.hold(.conversations)
        let model = ShellModel(backend: backend)
        let load = model.send(.phase(.active, at: now))
        await hold.reached()
        model.receive(.newMessages([entry(conversation(1), message(10, unread: true))]))
        model.receive(.newMessages([entry(conversation(1), message(11, "late", unread: true))]))
        hold.release()
        await load?.value
        #expect(model.conversations.first?.unread == 2)
        #expect(model.conversations.first?.preview?.id == 11)
    }

    @Test func eventsAfterAPurgeLeaveNoTrace() async {
        let model = await loaded(FakeBackend(conversations: [conversation(1)]))
        model.select("@1")
        model.query = "a"
        model.sheet = .connect
        model.send(.phase(.background, at: now))
        model.receive(.newMessages([entry(conversation(1), message(10, "secret"))]))
        #expect(model.conversations.isEmpty && model.thread == nil && model.profile == nil)
        #expect(model.query.isEmpty && model.sheet == nil)
        #expect(model.sections.chats.isEmpty)
    }

    @Test(arguments: [false, true])
    func purgeForgetsOnboardingAndFailures(fails: Bool) async {
        let backend = FakeBackend(profile: nil)
        if fails { await backend.fail(.start, with: .network) }
        let model = await loaded(backend)
        #expect(model.stage == (fails ? .failed(ChatFailure.network.message) : .needsProfile))
        model.send(.phase(.inactive, at: now))
        #expect(model.stage != .starting)
        model.send(.phase(.background, at: now))
        #expect(model.stage == .starting)
    }

    @Test func openChatComesBackAfterAPurge() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [message(3)], cursor: 3, hasOlder: false))
        let model = await loaded(backend)
        model.select("@1")
        model.drafts["@1"] = "half a thought"
        #expect(await model.settle { model.thread?.messages.count == 1 })
        model.send(.phase(.background, at: now))
        #expect(model.thread == nil)
        await model.send(.phase(.active, at: now))?.value
        #expect(await model.settle { model.thread?.messages.count == 1 })
        #expect(model.drafts["@1"] == "half a thought")
    }

    @Test func onlyAnExplicitLockDiscardsDrafts() async {
        let model = ShellModel(
            backend: FakeBackend(conversations: [conversation(1), conversation(2)]),
            authenticate: { true })
        await model.send(.phase(.active, at: now))?.value
        model.drafts = ["@1": "half a thought", "@2": "another"]
        model.send(.lockTapped)
        #expect(model.drafts.count == 2, "Without the lock turned on, nothing locks")
        await model.setRequiresAuthentication(true).value
        model.send(.phase(.background, at: now))
        await model.send(.phase(.active, at: now.advanced(by: .seconds(60))))?.value
        #expect(model.drafts.count == 2)
        model.send(.lockTapped)
        #expect(model.gate.isLocked && model.conversations.isEmpty)
        #expect(model.drafts.isEmpty)
        await model.send(.unlockTapped)?.value
        #expect(model.gate.showsContent && model.drafts.isEmpty)
    }

    @Test func openingAChatMarksItRead() async {
        let backend = FakeBackend(conversations: [conversation(1, unread: 3)])
        let model = await loaded(backend)
        model.select("@1")
        #expect(await model.settle { model.selected?.unread == 0 })
        #expect(await backend.calls.contains(.markRead("@1")))
    }

    @Test func coveredChatIsNotMarkedRead() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        let model = await loaded(backend)
        model.select("@1")
        model.send(.phase(.inactive, at: now))
        model.receive(.newMessages([entry(conversation(1), message(10, unread: true))]))
        #expect(model.selected?.unread == 1)
        #expect(await !backend.calls.contains(.markRead("@1")))
        model.send(.phase(.active, at: now))
        #expect(await model.settle { model.selected?.unread == 0 })
    }

    @Test func purgeDoesNotLeaveMarkingAsReadStuck() async {
        let backend = FakeBackend(conversations: [conversation(1, unread: 3)])
        let stale = await backend.hold(.markRead("@1"))
        let model = await loaded(backend)
        model.select("@1")
        await stale.reached()
        model.send(.phase(.background, at: now))
        let load = model.send(.phase(.active, at: now))
        await load?.value
        #expect(await model.settle { model.selected?.unread == 0 })
        stale.release()
    }

    @Test func lateMarkingFromBeforeAPurgeDoesNotAllowASecondCommand() async {
        let backend = FakeBackend(conversations: [conversation(1, unread: 3)])
        let stale = await backend.hold(.markRead("@1"))
        let model = await loaded(backend)
        model.select("@1")
        await stale.reached()
        model.send(.phase(.background, at: now))
        let current = await backend.hold(.markRead("@1"))
        await model.send(.phase(.active, at: now))?.value
        for _ in 0..<100 { await Task.yield() }
        stale.release()
        for _ in 0..<100 { await Task.yield() }
        model.receive(.newMessages([entry(conversation(1), message(10, unread: true))]))
        for _ in 0..<100 { await Task.yield() }
        #expect(await backend.calls.filter { $0 == .markRead("@1") }.count == 2)
        current.release()
        #expect(await model.settle { model.selected?.unread == 0 })
    }

    @Test func messageThatArrivesWhileOpeningIsKept() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [message(3)], cursor: 3, hasOlder: false))
        let hold = await backend.hold(.page("@1", nil))
        let model = await loaded(backend)
        model.select("@1")
        await hold.reached()
        model.receive(.newMessages([entry(conversation(1), message(4))]))
        hold.release()
        #expect(await model.settle { model.thread?.messages.map(\.id) == [3, 4] })
    }

    @Test func olderPagesArePrepended() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [message(30)], cursor: 30, hasOlder: true))
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [message(20)], cursor: 20, hasOlder: false),
            before: 30)
        let model = await loaded(backend)
        model.select("@1")
        #expect(await model.settle { model.thread?.isLoading == false })
        await model.loadOlder()?.value
        #expect(model.thread?.messages.map(\.id) == [20, 30])
        #expect(model.loadOlder() == nil)
    }

    /// The time decides, and the ID only between messages of the same second.
    @Test func lateArrivalsTakeTheirPlace() async {
        let model = await loaded(FakeBackend(conversations: [conversation(1)]))
        model.select("@1")
        #expect(await model.settle { model.thread?.isLoading == false })
        for new in [at(10, 50), at(12, 60), at(13, 40), at(11, 60), at(14, 70)] {
            model.receive(.newMessages([entry(conversation(1), new)]))
        }
        #expect(model.thread?.messages.map(\.id) == [13, 10, 11, 12, 14])
        let moved = at(10, 65)
        model.receive(.updatedMessages([entry(conversation(1), moved)]))
        #expect(model.thread?.messages.map(\.id) == [13, 11, 12, 10, 14])
        model.receive(.updatedMessages([entry(conversation(1), at(3, 55))]))
        #expect(model.thread?.messages.count == 5, "An update brings nothing that is not loaded")
    }

    @Test func previewIsTheNewestMessage() async {
        let model = await loaded(FakeBackend(conversations: [conversation(1)]))
        func shown(after event: ChatEvent) -> String? {
            model.receive(event)
            return model.conversations.first?.preview?.summary
        }
        #expect(shown(after: .newMessages([entry(conversation(1), at(10, 50, "a"))])) == "a")
        #expect(shown(after: .newMessages([entry(conversation(1), at(12, 40, "old"))])) == "a")
        #expect(shown(after: .newMessages([entry(conversation(1), at(11, 60, "b"))])) == "b")
        #expect(model.conversations.first?.lastActivity == Date(timeIntervalSince1970: 60))
        #expect(shown(after: .updatedMessages([entry(conversation(1), at(10, 50, "a2"))])) == "b")
        #expect(shown(after: .updatedMessages([entry(conversation(1), at(11, 60, "b2"))])) == "b2")
        #expect(model.conversations.first?.lastItemID == 12)
    }

    @Test func openingMergesWhatArrivedMeanwhile() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [at(3, 30), at(5, 50), at(6, 60)],
                cursor: 3, hasOlder: false))
        let hold = await backend.hold(.page("@1", nil))
        let model = await loaded(backend)
        model.select("@1")
        await hold.reached()
        for new in [at(7, 40), at(4, 55), at(6, 60, "edited")] {
            model.receive(.newMessages([entry(conversation(1), new)]))
        }
        hold.release()
        #expect(await model.settle { model.thread?.messages.map(\.id) == [3, 7, 5, 4, 6] })
        #expect(model.thread?.messages.last?.summary == "edited", "The page was read before")
    }

    @Test func olderPageMayOverlap() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [at(30, 30), at(31, 31)], cursor: 30,
                hasOlder: true))
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [at(20, 20), at(29, 32), at(30, 30)],
                cursor: 20, hasOlder: false), before: 30)
        let model = await loaded(backend)
        model.select("@1")
        #expect(await model.settle { model.thread?.isLoading == false })
        model.receive(.newMessages([entry(conversation(1), at(32, 10))]))
        model.receive(.updatedMessages([entry(conversation(1), at(30, 30, "edited"))]))
        await model.loadOlder()?.value
        #expect(model.thread?.messages.map(\.id) == [32, 20, 30, 31, 29])
        #expect(model.thread?.messages[2].summary == "edited")
    }

    @Test func lateReplyDoesNotUndoADeliveredStatus() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        let model = await loaded(backend)
        model.select("@1")
        #expect(await model.settle { model.thread?.isLoading == false })
        let mine = conversation(1)
        await backend.set(sent: [entry(mine, message(9, outgoing: true, delivery: .sending))])
        model.receive(
            .updatedMessages([entry(mine, message(9, outgoing: true, delivery: .delivered))]))
        model.replyTarget = message(4)
        #expect(await model.send(" hi \n"))
        #expect(model.replyTarget == nil)
        #expect(model.thread?.messages.map(\.delivery) == [.delivered])
        #expect(await backend.calls.contains(.send("hi", "@1", 4)))
    }

    @Test func failedSendReportsAndKeepsTheComposer() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.fail(.send("hi", "@1", nil), with: .network)
        let model = await loaded(backend)
        model.select("@1")
        #expect(await !model.send("hi"))
        #expect(model.alert?.message == ChatFailure.network.message)
        #expect(await !model.send("   "))
    }

    @Test func connectionTurnsIntoAContactInPlace() async {
        let pending = Conversation(ref: .pending(2), name: "Invite link")
        let model = await loaded(FakeBackend(conversations: [pending]))
        model.select(":2")
        model.receive(.conversation(conversation(7, "Bo"), replaces: .pending(2)))
        #expect(model.conversations.map(\.id) == ["@7"])
        #expect(model.selection == "@7")
    }

    @Test func infoUpdateKeepsCountersAndPreview() async {
        var chat = conversation(1, unread: 2)
        chat.preview = message(5, "last")
        let model = await loaded(FakeBackend(conversations: [chat]))
        model.receive(.conversation(conversation(1, "Renamed"), replaces: nil))
        #expect(model.conversations.first?.name == "Renamed")
        #expect(model.conversations.first?.unread == 2)
        #expect(model.conversations.first?.summary == "last")
    }

    @Test func requestIsAcceptedOnceAndRemovedOnReject() async {
        var request = conversation(1)
        request.status = .request(.contact(4))
        let backend = FakeBackend(conversations: [request, conversation(2)])
        await backend.set(accepted: conversation(1))
        let model = await loaded(backend)
        #expect(model.sections.requests.map(\.id) == ["@1"])
        let first = model.accept(request)
        let second = model.accept(request)
        await first.value
        await second.value
        #expect(await backend.calls.filter { $0 == .accept("@1", incognito: false) }.count == 1)
        #expect(model.sections.requests.isEmpty)
        await model.remove(conversation(2)).value
        #expect(model.conversations.map(\.id) == ["@1"])
    }

    @Test func groupCreationReportsWhoCouldNotBeInvited() async {
        let backend = FakeBackend(conversations: [conversation(1, "Ann"), conversation(2, "Bo")])
        await backend.fail(.invite(2), with: .other("contactNotReady"))
        let model = await loaded(backend)
        model.sheet = .newGroup
        await model.createGroup(name: "Crew", inviting: ["@1", "@2"])
        #expect(await backend.calls.contains(.invite(1)))
        #expect(model.alert?.message.contains("Bo") == true)
        #expect(model.selected?.name == "Crew" && model.sheet == nil)
    }

    @Test func linkIsShownBeforeAnythingIsSent() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        let model = await loaded(backend)
        model.sheet = .connect
        await model.lookUp("no link here")
        #expect(model.alert?.message == ChatFailure.invalidLink.message)
        await model.lookUp("https://smp.example/a#k")
        #expect(model.content.offer?.title == "Ann")
        #expect(await !backend.calls.contains(.connect(incognito: false)))
        await model.connect(incognito: false)
        #expect(model.sheet == nil && model.content.offer == nil && model.selection == "@1")
    }

    @Test func sheetContentIsPurgedToo() async {
        let model = await loaded(FakeBackend(conversations: [conversation(1)]))
        model.sheet = .connect
        await model.createInvitation(incognito: false)
        await model.createAddress()
        #expect(model.invitation != nil && model.content.address != nil)
        model.replyTarget = message(1)
        model.send(.phase(.background, at: now))
        #expect(model.content == SheetContent() && model.replyTarget == nil)
        #expect(!model.isWorking)
    }

    /// The core can delete everything in a chat at once and only says that it changed.
    @Test func readingAgainDropsWhatIsGone() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        func page(_ messages: [Message]) -> MessagePage {
            MessagePage(
                conversation: conversation(1), messages: messages, cursor: nil, hasOlder: false)
        }
        await backend.set(page: page([message(4), message(5)]))
        let model = await loaded(backend)
        model.select("@1")
        #expect(await model.settle { model.thread?.isLoading == false })
        await backend.set(page: page([]))
        let hold = await backend.hold(.page("@1", nil))
        model.receive(.stale(.contact(1)))
        await hold.reached()
        model.receive(.newMessages([entry(conversation(1), message(6))]))
        hold.release()
        #expect(await model.settle { model.thread?.messages.map(\.id) == [6] })
    }

    @Test func searchMatchesNamesAndPreviews() async {
        var chat = conversation(1, "Ann")
        chat.preview = message(5, "Dinner at eight")
        let model = await loaded(FakeBackend(conversations: [chat, conversation(2, "Bo")]))
        model.query = "dinner ann"
        #expect(model.sections.chats.map(\.id) == ["@1"])
        model.query = ""
        #expect(model.sections.chats.count == 2)
    }
}

/// Bob's side of the recording: a request, messages, a deletion, and a group from invite to exit.
@MainActor
@Test func recordedSessionReplaysIntoTheRightState() async {
    let model = await loaded(FakeBackend())
    for line in Fixture.lines where line.who == "B" && line.command == nil {
        model.receive(ChatEvent(json: line.json))
    }
    let contact = model.conversations.first { $0.ref == .contact(3) }
    #expect(contact?.status == .ready)
    #expect((contact?.unread ?? 0) >= 1)
    #expect(model.conversations.first { $0.ref == .group(1) }?.name == "team")
    #expect(model.conversations.allSatisfy { $0.lastItemID > 0 })
}

@Test func threadFoldsSettingsAndSplitsDays() {
    func setting(_ id: Int64) -> Message {
        Message(id: id, body: .setting("Setting \(id)"), isOutgoing: false, sentAt: .distantPast)
    }
    var first = message(4)
    first.sender = "Ann"
    var second = message(5)
    second.sender = "Ann"
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let rows = ThreadRow.rows(for: [setting(1), setting(2), first, second], calendar: calendar)
    #expect(rows.count == 5)
    #expect(rows[1] == .settings(id: 1, lines: ["Setting 1", "Setting 2"]))
    #expect(rows[3] == .message(first, showsSender: true))
    #expect(rows[4] == .message(second, showsSender: false))
}

@Test(arguments: [
    (true, true, DatabaseKeyPolicy.useStored), (true, false, .useStored),
    (false, false, .create), (false, true, .lost),
])
func existingDatabaseNeverGetsANewKey(stored: Bool, exists: Bool, policy: DatabaseKeyPolicy) {
    #expect(DatabaseKeyPolicy(hasStoredKey: stored, databaseExists: exists) == policy)
}

@Test(arguments: [
    (true, false, false, StoreLocation.appGroup), (true, true, false, .appGroup),
    (true, false, true, .strayDatabase), (true, true, true, .strayDatabase),
    (false, true, false, .sandbox), (false, true, true, .sandbox),
    (false, false, false, .missingAppGroup), (false, false, true, .missingAppGroup),
])
func databaseNeverSplits(group: Bool, simulator: Bool, stray: Bool, location: StoreLocation) {
    #expect(
        StoreLocation(hasAppGroup: group, isSimulator: simulator, sandboxHasDatabase: stray)
            == location)
}

@Test func passphraseIsPaddedHex() {
    #expect(DatabaseKeyPolicy.passphrase(from: [0, 10, 255]) == "000aff")
    let long = DatabaseKeyPolicy.passphrase(from: Array(repeating: 1, count: 32))
    #expect(long.count == 64)
}
