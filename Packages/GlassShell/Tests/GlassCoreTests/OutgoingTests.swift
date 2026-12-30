// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Synchronization
import Testing

@testable import GlassCore

private let now = ContinuousClock.now
private let pdf = URL(filePath: "/tmp/a.pdf")

private final class FakePicture: DecodedPicture {}

@MainActor
private func opened(
    _ backend: FakeBackend, requiresAuthentication: Bool = false, voice: VoiceTools? = nil
) async -> ShellModel {
    await backend.set(conversations: [conversation(1), conversation(2)])
    let model = ShellModel(
        backend: backend, requiresAuthentication: requiresAuthentication,
        decode: { _, _ in FakePicture() }, voice: voice)
    await comeBack(model)
    model.select("@1")
    return model
}

@MainActor
private func comeBack(_ model: ShellModel) async {
    await model.send(.phase(.active, at: now))?.value
}

private func sends(_ backend: FakeBackend) async -> [String] {
    await backend.calls.compactMap {
        if case .send(let text, let chat, _) = $0 { "\(chat) \(text)" } else { nil }
    }
}

private func isKept(_ file: String, by backend: FakeBackend) async -> Bool {
    for _ in 0..<100 { await Task.yield() }
    return await !backend.calls.contains(.discard(file))
}

@MainActor
@Suite struct OutgoingTests {
    let backend = FakeBackend()

    @Test func sendWhilePreparingEmptiesTheComposerAndGoesOutWhenReady() async throws {
        let model = await opened(backend)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        model.replyTarget = message(4, "question")
        model.drafts["@1"] = "look"
        #expect(model.submit(" look ") != nil)
        #expect(!model.isStaging && model.attachment == nil && model.attachmentPicture == nil)
        #expect(model.replyTarget == nil && model.drafts["@1"] == nil)
        let waiting = try #require(model.shownOutgoing.first)
        #expect(waiting.text == "look" && waiting.attachment == .photo && waiting.isPreparing)
        #expect(waiting.quote?.text == "question" && waiting.state == .queued)
        #expect(model.submit("") == nil, "Nothing is left to send")

        #expect(model.submit("next") != nil)
        model.select("@2")
        #expect(await model.send("elsewhere"), "Another chat does not wait")
        #expect(await sends(backend) == ["@2 elsewhere"])

        hold.release()
        await attach.value
        await model.drainOutgoing()
        #expect(await sends(backend) == ["@2 elsewhere", "@1 look", "@1 next"])
        #expect(await backend.calls.contains(.send("look", "@1", 4)))
        #expect(model.outgoing.isEmpty && model.alert == nil)
        #expect(model.attachment == nil, "The late file belongs to the message")
        #expect(await isKept("IMG.jpg", by: backend))
    }

    @Test func nextAttachmentCanFollowAtOnce() async {
        let model = await opened(backend)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        model.submit("")
        await model.attachFile(at: pdf)
        #expect(model.attachment?.name == "a.pdf")
        hold.release()
        await attach.value
        #expect(model.attachment?.name == "a.pdf")
        #expect(await model.send("second"))
        #expect(await sends(backend) == ["@1 ", "@1 second"])
    }

    @Test(arguments: [true, false])
    func submittedMessageAndTheNextDraftOutliveTheScreen(isPurge: Bool) async {
        let model = await opened(backend)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        model.submit("on its way")
        await model.attachFile(at: pdf)
        if isPurge { model.send(.phase(.background, at: now)) } else { model.select("@2") }
        #expect(model.attachment == nil && model.outgoing.count == 1)
        hold.release()
        await attach.value
        await model.drainOutgoing()
        #expect(await sends(backend) == ["@1 on its way"])
        #expect(await isKept("IMG.jpg", by: backend))
        #expect(model.outgoing.isEmpty && model.alert == nil)
        #expect(await isKept("a.pdf", by: backend))
        if isPurge {
            #expect(model.conversations.isEmpty && model.thread == nil)
            await comeBack(model)
        } else {
            model.select("@1")
        }
        #expect(model.attachment?.name == "a.pdf")
    }

    @Test func purgeSparesOnlyTheFilesOfASubmittedVideo() async {
        let model = await opened(backend)
        let hold = Hold()
        let cleaned = Mutex(false)
        let attach = Task {
            await model.attachVideo { _ in
                await hold.pass()
                return VideoClip(frame: Data([1]), seconds: 3)
            } cleanUp: {
                cleaned.withLock { $0 = true }
            }
        }
        await hold.reached()
        model.submit("")
        model.send(.phase(.background, at: now))
        for _ in 0..<100 { await Task.yield() }
        #expect(await backend.sweeps == [.exports])
        #expect(!cleaned.withLock { $0 })
        hold.release()
        await attach.value
        await model.drainOutgoing()
        for _ in 0..<100 { await Task.yield() }
        #expect(await sends(backend) == ["@1 "] && cleaned.withLock { $0 })
        #expect(await backend.sweeps == [.exports, .everything], "The rest goes afterwards")
        model.send(.phase(.background, at: now))
        for _ in 0..<100 { await Task.yield() }
        #expect(await backend.sweeps.last == .everything)
    }

    @Test func answerDuringAPurgePutsNothingBack() async {
        let model = await opened(backend)
        await backend.set(sent: [entry(conversation(1), message(9, "secret", outgoing: true))])
        let hold = await backend.hold(.send("secret", "@1", nil))
        model.submit("secret")
        await hold.reached()
        #expect(model.outgoing.first?.canRemove == false)
        model.send(.phase(.background, at: now))
        hold.release()
        await model.drainOutgoing()
        #expect(model.outgoing.isEmpty && model.conversations.isEmpty && model.thread == nil)
    }

    @Test func sentMessageShowsAfterANewerOneArrived() async {
        let model = await opened(backend)
        #expect(await model.settle { model.thread?.isLoading == false })
        await backend.set(sent: [entry(conversation(1), message(9, outgoing: true))])
        let hold = await backend.hold(.send("hi", "@1", nil))
        model.submit("hi")
        await hold.reached()
        model.receive(.newMessages([entry(conversation(1), message(10))]))
        hold.release()
        await model.drainOutgoing()
        #expect(model.outgoing.isEmpty && model.thread?.messages.map(\.id) == [9, 10])
    }

    @Test func refusalWhileAwayShowsOnReturnAndCanBeRetried() async throws {
        let model = await opened(backend)
        await model.attachFile(at: pdf)
        await backend.fail(.send("hi", "@1", nil), with: .network)
        let hold = await backend.hold(.send("hi", "@1", nil))
        model.submit("hi")
        await hold.reached()
        model.send(.phase(.background, at: now))
        hold.release()
        await model.drainOutgoing()
        #expect(!model.hasPendingSends, "A refused message never keeps the app awake")
        await comeBack(model)
        let refused = try #require(model.shownOutgoing.first)
        #expect(refused.failure != nil && model.alert?.title == "Message not sent")
        #expect(await !backend.calls.contains(.discard("a.pdf")))
        await backend.fail(.send("hi", "@1", nil), with: nil)
        model.retry(refused.id)
        await model.drainOutgoing()
        #expect(await sends(backend) == ["@1 hi", "@1 hi"] && model.outgoing.isEmpty)
    }

    @Test func explicitLockForgetsWhatWasRefused() async {
        let model = await opened(backend)
        await model.setRequiresAuthentication(true).value
        await model.attachFile(at: pdf)
        await backend.fail(.send("no", "@1", nil), with: .network)
        #expect(await !model.send("no"))
        let hold = await backend.hold(.send("yes", "@1", nil))
        model.submit("yes")
        await hold.reached()
        model.send(.lockTapped)
        #expect(model.outgoing.map(\.text) == ["yes"])
        #expect(await backend.logged(.discard("a.pdf")))
        hold.release()
        await model.drainOutgoing()
        #expect(model.outgoing.isEmpty)
    }

    @Test func failedPreparationLetsTheNextOnePassAndCanBeRepeated() async throws {
        let model = await opened(backend)
        await backend.fail(.attach, with: .unreadableFile)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        model.submit("photo")
        model.submit("text")
        hold.release()
        await attach.value
        await model.drainOutgoing()
        #expect(await sends(backend) == ["@1 text"])
        let failed = try #require(model.shownOutgoing.first)
        #expect(failed.failure == ChatFailure.unreadableFile.message && failed.canRetry)
        #expect(model.alert?.title == "Message not sent" && !model.isStaging)
        await backend.fail(.attach, with: nil)
        model.retry(failed.id)
        await model.drainOutgoing()
        #expect(await sends(backend) == ["@1 text", "@1 photo"])
    }

    @Test func recordedVideoIsKeptForARetryAndDeletedWithItsMessage() async throws {
        let model = await opened(backend)
        let cleanUps = Mutex(0)
        let hold = Hold()
        let attach = Task {
            await model.attachVideo { _ in
                await hold.pass()
                throw ChatFailure.unreadableFile
            } cleanUp: {
                cleanUps.withLock { $0 += 1 }
            }
        }
        await hold.reached()
        model.submit("")
        hold.release()
        await attach.value
        await model.drainOutgoing()
        let failed = try #require(model.outgoing.first)
        #expect(failed.canRetry && cleanUps.withLock { $0 } == 0)
        #expect(await backend.calls.contains(.change("remove capture video.mp4")))
        model.removeOutgoing(failed.id)
        for _ in 0..<100 { await Task.yield() }
        #expect(cleanUps.withLock { $0 } == 1 && model.outgoing.isEmpty)
    }

    /// iOS stops the encoder and locks protected files behind an app that has left.
    @Test func preparationThatFailsWhileAwayStartsAgainOnReturn() async {
        let model = await opened(backend)
        await backend.fail(.attach, with: .unreadableFile)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        model.submit("photo")
        model.send(.phase(.background, at: now))
        hold.release()
        await attach.value
        await model.drainOutgoing()
        #expect(model.outgoing.first?.state == .parked && !model.hasPendingSends)
        await backend.fail(.attach, with: nil)
        await comeBack(model)
        await model.drainOutgoing()
        #expect(await sends(backend) == ["@1 photo"])
        #expect(model.outgoing.isEmpty && model.alert == nil)
    }

    @Test func removedMessageLeavesNoFile() async throws {
        let model = await opened(backend)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        let id = try #require(model.submit("never mind"))
        model.removeOutgoing(id)
        #expect(model.outgoing.isEmpty && !model.hasPendingSends)
        hold.release()
        await attach.value
        #expect(await backend.logged(.discard("IMG.jpg")))
        #expect(await sends(backend).isEmpty)
    }

    @Test func pictureShowsBeforeTheFileIsReadyAndGoesWithAPurge() async {
        let model = await opened(backend)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        #expect(await model.settle { model.attachmentPicture != nil })
        #expect(model.isStaging)
        model.submit("")
        #expect(model.outgoing.first?.picture != nil)
        model.send(.phase(.background, at: now))
        #expect(model.outgoing.first?.picture == nil)
        hold.release()
        await attach.value
    }

    /// The core sends as the active profile.
    @Test func switchingTheProfileWaitsForWhatWasSent() async {
        let model = await opened(backend)
        await backend.add(profile: ChatProfile(userID: 2, displayName: "other"))
        let hold = await backend.hold(.send("hi", "@1", nil))
        model.submit("hi")
        await hold.reached()
        let change = Task { await model.switchProfile(to: 2) }
        for _ in 0..<100 { await Task.yield() }
        #expect(await !backend.calls.contains(.switchProfile(2)))
        hold.release()
        await change.value
        #expect(model.profile?.userID == 2 && model.outgoing.isEmpty)
    }

    @Test func deletedChatTakesItsMessagesAlong() async {
        let model = await opened(backend)
        await model.attachFile(at: pdf)
        await backend.fail(.send("hi", "@1", nil), with: .network)
        #expect(await !model.send("hi"))
        await model.remove(conversation(1)).value
        #expect(model.outgoing.isEmpty)
        #expect(await backend.logged(.discard("a.pdf")))
    }
}

/// The shell, the client, and the way to the background, wired like in the app.
@MainActor
private struct Rig {
    let link = ScriptedLink([
        ("/u", Fixture.reply("/_create user", who: "B")),
        ("/_get chats", Fixture.reply("/_get chats", who: "B", last: true)),
        ("/_send", Fixture.file("/_send")),
    ])
    let latch = SuspensionLatch()
    let activity: CoreActivity
    let model: ShellModel

    init() async {
        let client = ChatClient(link: link)
        let activity = CoreActivity(client: client, latch: latch)
        self.activity = activity
        model = ShellModel(
            isCoreLinked: true, requiresAuthentication: false, backend: client,
            authenticate: { true }, images: FakeImages(), waitForCore: { await activity.settled() })
        activity.outgoing = model
        await comeBack(model)
        model.select(model.conversations.first { $0.canSend && !$0.ref.isNotes }?.id)
        #expect(model.selected?.canSendFiles == true)
        _ = await model.settle { model.thread?.isLoading == false }
    }

    /// Submits a photo that is still being encrypted, and leaves the app.
    func leaveWhilePreparing() async -> (hold: Hold, stopped: Task<Void, Never>) {
        let hold = await link.hold("store ")
        Task { [model] in await model.attachPhoto { Data([1]) } }
        await hold.reached()
        #expect(model.submit("photo") != nil)
        let stopped = activity.suspend()
        model.send(.phase(.background, at: now))
        for _ in 0..<100 { await Task.yield() }
        return (hold, stopped)
    }

    /// What matters here, in order.
    func steps() async -> [String] {
        await link.sent.compactMap { command in
            ["/_send", "/_app suspend 0", "/_app suspend", "/_app activate", ScriptedLink.close]
                .first(where: command.hasPrefix)
        }
    }
}

@MainActor
@Suite struct BackgroundDeliveryTests {
    @Test func coreStopsOnlyAfterItHasTakenEveryMessage() async {
        let rig = await Rig()
        let (hold, stopped) = await rig.leaveWhilePreparing()
        #expect(await rig.steps().isEmpty, "Neither sent nor suspended")
        hold.release()
        #expect(await rig.model.settle { !rig.model.hasPendingSends })
        for _ in 0..<100 { await Task.yield() }
        await rig.activity.settled()
        #expect(await rig.steps() == ["/_send", "/_app suspend"])
        await rig.latch.didSuspend()
        #expect(await finishes(stopped))
        #expect(await rig.steps() == ["/_send", "/_app suspend", ScriptedLink.close])
        #expect(rig.model.outgoing.isEmpty && rig.model.alert == nil)
    }

    /// The task of `suspend` holds the background time, so it must not end before the store is closed.
    @Test func expiryClosesTheStoreWithoutWaitingAndTheMessageGoesOutLater() async {
        let rig = await Rig()
        let (hold, stopped) = await rig.leaveWhilePreparing()
        let closing = await rig.link.hold(ScriptedLink.close)
        let stop = rig.activity.stopNow()
        await closing.reached()
        let isOver = Mutex(false)
        let watcher = Task {
            await stopped.value
            isOver.withLock { $0 = true }
        }
        for _ in 0..<100 { await Task.yield() }
        #expect(!isOver.withLock { $0 })
        closing.release()
        #expect(await finishes(stop))
        #expect(await finishes(watcher))
        let expired = ["/_app suspend 0", ScriptedLink.close]
        #expect(await rig.steps() == expired)

        hold.release()
        #expect(await rig.model.settle { rig.model.outgoing.first?.state == .parked })
        #expect(await rig.steps() == expired, "Nothing touches a closed store")
        rig.activity.resume()
        await comeBack(rig.model)
        await rig.model.drainOutgoing()
        #expect(await rig.steps() == expired + ["/_app activate", "/_send"])
        #expect(rig.model.outgoing.isEmpty)
        #expect(rig.model.alert?.title != "Message not sent")
    }

    @Test func terminationDoesNotWaitForMessages() async {
        let rig = await Rig()
        let (hold, stopped) = await rig.leaveWhilePreparing()
        #expect(rig.activity.stopAndWait())
        #expect(await rig.steps() == ["/_app suspend 0", ScriptedLink.close])
        #expect(await finishes(stopped))
        hold.release()
    }

    @Test func returningWhileMessagesGoOutKeepsTheCoreAwake() async {
        let rig = await Rig()
        let (hold, stopped) = await rig.leaveWhilePreparing()
        rig.activity.resume()
        #expect(await finishes(stopped))
        await comeBack(rig.model)
        #expect(rig.model.stage == .ready)
        hold.release()
        await rig.model.drainOutgoing()
        #expect(await rig.steps().filter { $0 != "/_app activate" } == ["/_send"])
        #expect(rig.model.outgoing.isEmpty)
    }

    @Test func cancelledWaitEndsAtOnce() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        let hold = await backend.hold(.send("hi", "@1", nil))
        model.submit("hi")
        await hold.reached()
        let drain = Task { await model.drainOutgoing() }
        for _ in 0..<100 { await Task.yield() }
        drain.cancel()
        await drain.value
        #expect(model.hasPendingSends)
        hold.release()
        await model.drainOutgoing()
        #expect(!model.hasPendingSends)
    }
}
