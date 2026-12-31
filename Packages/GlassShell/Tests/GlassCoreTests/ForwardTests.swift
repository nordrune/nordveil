// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let now = ContinuousClock.now

@MainActor
private func opened(_ backend: FakeBackend, _ messages: [Message]) async -> ShellModel {
    let chat = conversation(1)
    await backend.set(conversations: [
        chat, conversation(2, "Ann"), conversation(3, "Bo"), conversation(4, "Cleo"),
    ])
    await backend.set(
        page: MessagePage(conversation: chat, messages: messages, cursor: nil, hasOlder: false))
    let model = ShellModel(backend: backend)
    await model.send(.phase(.active, at: now))?.value
    model.select(chat.id)
    _ = await model.settle { model.thread?.isLoading == false }
    model.sheet = .forward(messages.map(\.id))
    return model
}

private func forwards(_ backend: FakeBackend) async -> [String] {
    await backend.calls.compactMap {
        if case .change(let name) = $0, name.hasPrefix("forward") { name } else { nil }
    }
}

@Suite struct ForwardRunTests {
    private let targets = [conversation(3, "Bo"), conversation(2, "Ann")]
    private func name(_ id: Conversation.ID) -> String? { ["@2": "Ann", "@3": "Bo"][id] }

    @Test func eachChatOnceInTheOrderChosen() {
        var run = ForwardRun([5])
        let round = run.add(targets + targets)
        #expect(round == ["@3", "@2"] && run.stops.map(\.id) == round)
        #expect(run.state(of: "@3") == .waiting && run.state(of: "@9") == nil)
    }

    @Test func onlyWhatFailedIsTriedAgain() {
        var run = ForwardRun([5])
        _ = run.add(targets)
        run.set(.sent(1), for: "@3")
        run.set(.failed("x"), for: "@2")
        #expect(run.failed == ["@2"])
        let round = run.add(targets + [conversation(4)])
        #expect(round == ["@2", "@4"] && run.state(of: "@3") == .sent(1))
    }

    @Test func reportNamesTheChatsAndGroupsTheReasons() {
        var run = ForwardRun([5, 6])
        let round = run.add(targets + [conversation(4)])
        for id in round { run.set(.sent(2), for: id) }
        #expect(run.report(on: round, name: name) == nil)
        run.set(.sent(1), for: "@3")
        #expect(
            run.report(on: round, name: name)
                == ShellAlert(
                    title: "Not everything was forwarded",
                    message: "\(["Bo"].formatted()): 1 of 2 messages were sent."))
        run.set(.failed("Offline."), for: "@3")
        run.set(.failed("Offline."), for: "@2")
        #expect(
            run.report(on: round, name: name)
                == ShellAlert(
                    title: "Not forwarded to everyone",
                    message: "\(["Bo", "Ann"].formatted()): Offline."))
        run.set(.failed("Gone."), for: "@4")
        #expect(run.report(on: round, name: name)?.title == "Messages not forwarded")
        #expect(run.report(on: round, name: name)?.message.contains("A chat: Gone.") == true)
        #expect(run.report(on: ["@4"], name: name)?.message == "Gone.")
    }
}

@MainActor
@Suite struct ForwardModelTests {
    @Test func everyoneGetsItOneAfterTheOther() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(5)])
        await backend.set(sent: [entry(conversation(2), message(9, outgoing: true))])
        let hold = await backend.hold(.change("forward [5] @1 @3"))
        let work = Task {
            await model.forward(
                [5], to: [conversation(3), conversation(2), conversation(3)])
        }
        await hold.reached()
        #expect(await forwards(backend) == ["forward [5] @1 @3"], "The next one waits")
        #expect(model.content.forward?.state(of: "@3") == .sending)
        #expect(model.content.forward?.state(of: "@2") == .waiting)
        #expect(model.hasPendingSends, "The core stays awake")
        hold.release()
        await work.value
        #expect(await forwards(backend) == ["forward [5] @1 @3", "forward [5] @1 @2"])
        #expect(model.sheet == nil && model.alert == nil && model.content.forward == nil)
        #expect(model.selection == "@1", "There is no single chat to show")
        #expect(!model.hasPendingSends)
    }

    @Test func failedChatsStayForAnotherTry() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(5)])
        await backend.set(sent: [entry(conversation(2), message(9, outgoing: true))])
        await backend.fail(.change("forward [5] @1 @3"), with: .network)
        let targets = [conversation(2, "Ann"), conversation(3, "Bo"), conversation(4, "Cleo")]
        await model.forward([5], to: targets)
        #expect(await forwards(backend).count == 3, "One failure does not stop the others")
        #expect(model.sheet == .forward([5]) && !model.isWorking)
        #expect(model.content.forward?.failed == ["@3"])
        #expect(model.content.forward?.state(of: "@4") == .sent(1))
        #expect(model.alert?.title == "Not forwarded to everyone")
        #expect(model.alert?.message.hasPrefix("Bo: ") == true)
        await backend.fail(.change("forward [5] @1 @3"), with: nil)
        await model.forward([5], to: targets)
        #expect(await forwards(backend).suffix(2) == ["forward [5] @1 @4", "forward [5] @1 @3"])
        #expect(model.sheet == nil)
    }

    @Test func closedSheetStillTellsWhatFailed() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(5)])
        await backend.fail(.change("forward [5] @1 @3"), with: .network)
        let hold = await backend.hold(.change("forward [5] @1 @2"))
        let work = Task { await model.forward([5], to: [conversation(2), conversation(3)]) }
        await hold.reached()
        model.sheet = nil
        hold.release()
        await work.value
        #expect(await forwards(backend).count == 2)
        #expect(model.alert?.title == "Not forwarded to everyone" && model.sheet == nil)
        #expect(model.content.forward == nil)
    }

    @Test func leavingTheAppFinishesItAndReportsOnReturn() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(5)])
        let hold = await backend.hold(.change("forward [5] @1 @2"))
        let work = Task { await model.forward([5], to: [conversation(2), conversation(3, "Bo")]) }
        await hold.reached()
        model.send(.phase(.background, at: now))
        #expect(model.hasPendingSends && model.content.forward == nil)
        model.pauseOutgoing()
        hold.release()
        await work.value
        #expect(await forwards(backend) == ["forward [5] @1 @2"], "The core has stopped")
        #expect(model.alert == nil, "It would name a chat behind the lock")
        await model.send(.phase(.active, at: now))?.value
        #expect(model.alert?.message.contains("Bo: The app was left") == true)
    }

    /// Each profile numbers its chats on its own, so the same reference is another person there.
    @Test func anotherProfileNeverGetsWhatWasForwarded() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(5)])
        await backend.set(sent: [entry(conversation(3), message(9, "secret", outgoing: true))])
        let first = await backend.hold(.change("forward [5] @1 @2"))
        let second = await backend.hold(.change("forward [5] @1 @3"))
        let work = Task { await model.forward([5], to: [conversation(2), conversation(3)]) }
        await first.reached()
        model.send(.phase(.background, at: now))
        first.release()
        await second.reached()
        await backend.add(profile: ChatProfile(userID: 2, displayName: "other"))
        _ = try? await backend.switchProfile(to: 2)
        await model.send(.phase(.active, at: now))?.value
        #expect(model.profile?.userID == 2)
        second.release()
        await work.value
        #expect(model.conversations.count == 4)
        #expect(model.conversations.allSatisfy { $0.preview == nil })
    }

    @Test func reactingPutsTheReactionFirst() async {
        let backend = FakeBackend()
        var written = message(5)
        written.isShared = true
        let model = await opened(backend, [written])
        await model.react("🚀", to: written)?.value
        #expect(model.reactionOptions.recent.first == "🚀")
        var mine = written
        mine.reactions = [Reaction(emoji: "👍", isMine: true, count: 1)]
        model.receive(.updatedMessages([entry(conversation(1), mine)]))
        await model.react("👍", to: mine)?.value
        #expect(await backend.calls.last == .change("react @1 5 👍 false"))
        #expect(model.reactionOptions.recent.first == "🚀", "Taking one back is no use of it")
        model.showErasedStore()
        #expect(model.reactionOptions == ReactionOptions())
    }
}
