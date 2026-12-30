// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let everything = AlertOptions(mode: .periodic, preview: .message)

private func news(_ message: Message, _ chat: Conversation = conversation(1)) -> CoreEvent {
    CoreEvent(userID: 1, event: .newMessages([entry(chat, message)]))
}

private func alerts(_ preview: PreviewMode, _ events: CoreEvent...) -> [MessageAlert] {
    var digest = AlertDigest()
    events.forEach { digest.add($0) }
    return digest.alerts(preview)
}

@Suite struct AlertDigestTests {
    private let secret = news(message(5, "the secret", unread: true))

    @Test func hiddenAlertsSayNothingAtAll() {
        let other = news(message(6, "more", unread: true), conversation(2, "Bo"))
        let shown = alerts(.hidden, secret, other)
        #expect(shown.count == 1, "Not even how many chats there are")
        #expect(!"\(shown)".contains("Ann") && !"\(shown)".contains("secret"))
        #expect(!"\(shown)".contains("@1"))
        let named = alerts(.contact, secret, other)
        #expect(named.map(\.content.title) == ["Ann", "Bo"])
        #expect(!"\(named)".contains("secret"))
    }

    @Test func eachChatShowsItsNewestMessage() {
        let next = news(message(6, "second", unread: true))
        #expect(alerts(.message, secret, next).map(\.content.body) == ["second"])
        let gone = CoreEvent(userID: 1, event: .removedMessages([.gone(.contact(1), id: 6)]))
        #expect(alerts(.message, secret, next, gone).map(\.content.body) == ["the secret"])
    }

    @Test func textThatMustNotStayIsLeftOut() {
        var timed = message(5, "gone soon", unread: true)
        timed.timer = 30
        var covered = message(5, "covered", unread: true)
        covered.hasSecret = true
        for message in [timed, covered] {
            #expect(
                alerts(.message, news(message)).map(\.content) == [
                    AlertContent(sender: "Ann", text: "", preview: .message)
                ])
        }
    }

    @Test func mutedOwnAndReadMessagesAreQuiet() {
        var muted = conversation(1)
        muted.settings = ChatSettings()
        muted.settings?.alerts = .none
        var mentions = muted
        mentions.settings?.alerts = .mentions
        var named = message(5, "hi", unread: true)
        #expect(alerts(.message, news(named, muted)).isEmpty)
        #expect(alerts(.message, news(named, mentions)).isEmpty)
        named.mentionsUser = true
        #expect(alerts(.message, news(named, mentions)).count == 1)
        #expect(alerts(.message, news(message(5, outgoing: true))).isEmpty)
        #expect(alerts(.message, news(message(5))).isEmpty)
        let silenced = CoreEvent(userID: 2, isSilenced: true, event: secret.event)
        #expect(alerts(.message, silenced).isEmpty)
    }

    @Test func recordedMessageIsReported() throws {
        let line = try #require(
            Fixture.mediaLines.last { $0.command == nil && $0.tag == "newChatItems" })
        let event = CoreEvent(json: line.json)
        #expect(!event.isSilenced)
        #expect(alerts(.message, event).map(\.content.body) == ["while away"])
    }

    @Test func hiddenChatListAlsoHidesTheLockScreen() {
        var privacy = PrivacyOptions()
        #expect(everything.preview(under: privacy) == .message)
        privacy.showsPreviews = false
        #expect(everything.preview(under: privacy) == .contact)
        #expect(AlertOptions(mode: .periodic).preview(under: privacy) == .hidden)
    }
}

@MainActor
private final class Rig {
    let link = ScriptedLink([("/u", Fixture.reply("/_create user", who: "B"))])
    let router = EventRouter()
    let activity: CoreActivity
    var posted: [MessageAlert] = []
    /// Runs before each second of the window.
    var second: @MainActor (Int) async -> Void = { _ in }
    private(set) var seconds = 0
    private(set) var refresh: BackgroundRefresh!

    init() {
        let client = ChatClient(link: link)
        activity = CoreActivity(client: client, latch: SuspensionLatch())
        refresh = BackgroundRefresh(
            client: client, activity: activity, router: router,
            tick: { [weak self] in await self?.pass() }
        ) { [weak self] in self?.posted += $0 }
    }

    private func pass() async {
        seconds += 1
        await second(seconds)
    }
}

@MainActor
@Suite struct BackgroundRefreshTests {
    private let rig = Rig()
    private let arrival = news(message(5, "hi", unread: true))

    /// iOS kills an app that it suspends with an open database in a shared container.
    @Test func roundEndsWithAClosedDatabase() async {
        rig.second = { [rig, arrival] in if $0 == 2 { rig.router.send(arrival) } }
        #expect(await rig.refresh.run(everything))
        let sent = await rig.link.sent
        #expect(sent.first == ScriptedLink.reopen)
        #expect(sent.contains("/_start main=on snd_files=on"))
        #expect(sent.suffix(2) == ["/_app suspend 0", ScriptedLink.close])
        #expect(rig.posted.map(\.content.body) == ["hi"])
        #expect(rig.seconds == 8, "Six quiet seconds after the last message")
    }

    @Test func busyRoundIsStillShort() async {
        rig.second = { [rig, arrival] _ in rig.router.send(arrival) }
        #expect(await rig.refresh.run(everything))
        #expect(rig.seconds == RefreshWindow.limit && rig.posted.count == 1)
    }

    @Test func expiryClosesTheDatabaseBeforeItReturns() async {
        rig.second = { [rig, arrival] in
            guard $0 == 1 else { return }
            rig.router.send(arrival)
            rig.refresh.expire()
            #expect(rig.posted.count == 1)
        }
        _ = await rig.refresh.run(everything)
        #expect(await rig.link.sent.suffix(2) == ["/_app suspend 0", ScriptedLink.close])
        #expect(rig.posted.count == 1 && rig.seconds == 1, "Reported once")
    }

    @Test func openingTheAppKeepsTheCoreRunning() async {
        rig.second = { [rig] in if $0 == 1 { rig.refresh.yield() } }
        #expect(await rig.refresh.run(everything))
        rig.router.send(arrival)
        var events = rig.router.events.makeAsyncIterator()
        #expect(await events.next() == arrival, "The shell gets the events again")
        #expect(await !rig.link.sent.contains(ScriptedLink.close))
        #expect(rig.posted.isEmpty)
    }

    @Test func failedStartStillClosesTheDatabase() async {
        await rig.link.failReopens(1)
        #expect(await !rig.refresh.run(everything))
        #expect(await rig.link.sent.last == ScriptedLink.close)
        #expect(rig.seconds == 0)
    }

    @Test func nothingRunsWhileItIsOff() async {
        #expect(await rig.refresh.run(AlertOptions()))
        #expect(await rig.link.sent.isEmpty)
    }

    @Test func deliveryNeedsThePermission() async {
        let refused = ShellModel(backend: FakeBackend(), askForAlerts: { false })
        await refused.setDelivery(.periodic)
        #expect(refused.alerts.mode == .off && refused.alert != nil)
        let allowed = ShellModel(backend: FakeBackend())
        #expect(allowed.alerts == AlertOptions(mode: .off, preview: .hidden))
        await allowed.setDelivery(.periodic)
        #expect(allowed.alerts.mode == .periodic)
    }
}
