// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let user = ("/u", Fixture.reply("/_create user", who: "B"))
private let refusal = Data(
    #"{"error":{"_owsf":true,"error":{"errorType":{"_owsf":true,"chatNotStarted":{}}}}}"#.utf8)

/// Fails a wait that never ends instead of hanging the run.
@MainActor
func finishes(_ work: Task<Void, Never>) async -> Bool {
    let (done, finish) = AsyncStream<Void>.makeStream()
    finish.finishAtDeadline()
    var isDone = false
    Task {
        await work.value
        isDone = true
        finish.finish()
    }
    for await _ in done {}
    return isDone
}

/// A core with a profile, and a shell that waits for it the way the app does.
@MainActor
private struct Rig {
    let link = ScriptedLink([user, ("/_get chats", Fixture.reply("/_get chats", who: "B"))])
    let latch = SuspensionLatch()
    let client: ChatClient
    let activity: CoreActivity
    let model: ShellModel

    init() {
        let client = ChatClient(link: link)
        let activity = CoreActivity(client: client, latch: latch)
        self.client = client
        self.activity = activity
        model = ShellModel(
            isCoreLinked: true, requiresAuthentication: false, backend: client,
            authenticate: { true }, images: FakeImages(), waitForCore: { await activity.settled() })
    }

    func verbs(after count: Int = 0) async -> [String] {
        await link.sent.dropFirst(count).map {
            $0.split(separator: " ").prefix(2).joined(separator: " ")
        }
    }
}

@MainActor
@Suite struct CoreActivityTests {
    @Test func leavingWithoutAProfileOnlyClosesTheStore() async {
        let rig = Rig()
        #expect(await finishes(rig.activity.suspend()))
        #expect(await rig.verbs() == [ScriptedLink.close])
    }

    @Test func suspendingAfterAFailedStartDoesNotWait() async {
        let rig = Rig()
        await rig.link.answer("/_start", with: refusal)
        await #expect(throws: ChatFailure.self) { try await rig.client.start() }
        #expect(await finishes(rig.activity.suspend()))
        #expect(await !rig.link.sent.contains { $0.hasPrefix("/_app") })
        #expect(await rig.verbs().last == ScriptedLink.close)
    }

    @Test func refusedSuspendDoesNotWait() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        await rig.link.answer("/_app suspend", with: refusal)
        #expect(await finishes(rig.activity.suspend()))
        #expect(await rig.verbs().suffix(2) == ["/_app suspend", ScriptedLink.close])
    }

    @Test func suspendWaitsForTheCore() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        var isDone = false
        let stopped = rig.activity.suspend()
        let watcher = Task {
            await stopped.value
            isDone = true
        }
        await rig.activity.settled()
        #expect(!isDone)
        #expect(await rig.verbs().last == "/_app suspend")
        await rig.latch.didSuspend()
        await watcher.value
        #expect(await rig.verbs().last == ScriptedLink.close)
    }

    @Test func expiryStopsAtOnceAndClosesTheStore() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        let before = await rig.link.sent.count
        rig.activity.suspend()
        await rig.activity.settled()
        #expect(await finishes(rig.activity.stopNow()))
        #expect(
            await Array(rig.link.sent.dropFirst(before)) == [
                "/_app suspend 15000000", "/_app suspend 0", ScriptedLink.close,
            ])
    }

    @Test func expiryDoesNotWaitForAStuckCommand() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        let hold = await rig.link.hold("/_app suspend 15000000")
        rig.activity.suspend()
        await hold.reached()
        #expect(await finishes(rig.activity.stopNow()))
        #expect(await rig.link.sent.suffix(2) == ["/_app suspend 0", ScriptedLink.close])
        hold.release()
    }

    @Test func terminationClosesTheStoreBeforeReturning() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        #expect(rig.activity.stopAndWait())
        #expect(await rig.link.sent.suffix(2) == ["/_app suspend 0", ScriptedLink.close])
    }

    @Test func resumeWaitsForTheExpiredStop() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        let before = await rig.link.sent.count
        let hold = await rig.link.hold(ScriptedLink.close)
        rig.activity.stopNow()
        await hold.reached()
        rig.activity.resume()
        for _ in 0..<100 { await Task.yield() }
        #expect(await rig.verbs(after: before) == ["/_app suspend", ScriptedLink.close])
        hold.release()
        await rig.activity.settled()
        #expect(
            await rig.verbs(after: before) == [
                "/_app suspend", ScriptedLink.close, ScriptedLink.reopen, "/_app activate",
            ])
    }

    /// The resume was wanted when it set out, and reaches the store after the stop has returned.
    @Test(arguments: [ScriptedLink.reopenRequest, ScriptedLink.reopen], [true, false])
    func stopWinsOverAResumeUnderWay(step: String, isRefresh: Bool) async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        rig.activity.stopAndWait()
        let before = await rig.link.sent.count
        let hold = await rig.link.hold(step)
        let wake = Task { isRefresh ? await rig.activity.wake() : false }
        if !isRefresh { rig.activity.resume() }
        await hold.reached()
        #expect(rig.activity.stopAndWait())
        hold.release()
        #expect(await !wake.value)
        await rig.activity.settled()
        let sent = await Array(rig.link.sent.dropFirst(before))
        #expect(sent.contains(ScriptedLink.reopen) == (step == ScriptedLink.reopen))
        #expect(sent.last == ScriptedLink.close, "Neither activated nor started")
        await #expect(throws: (any Error).self) { try await rig.link.exchange("/u") }
    }

    @Test func stopDuringTheActivationPreventsTheStart() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        rig.activity.stopAndWait()
        let hold = await rig.link.hold("/_app activate")
        let wake = Task { await rig.activity.wake() }
        await hold.reached()
        #expect(rig.activity.stopAndWait())
        hold.release()
        #expect(await !wake.value)
        #expect(await rig.link.sent.last == ScriptedLink.close)
    }

    @Test func overlappingStopsShareOneAndALaterOneStopsAgain() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        let before = await rig.link.sent.count
        let hold = await rig.link.hold(ScriptedLink.close)
        let first = rig.activity.stopNow()
        await hold.reached()
        rig.activity.resume()
        let second = rig.activity.stopNow()
        hold.release()
        #expect(await finishes(first))
        #expect(await finishes(second))
        await rig.activity.settled()
        let stop = ["/_app suspend", ScriptedLink.close]
        #expect(await rig.verbs(after: before) == stop, "The resume in between is dropped")
        rig.activity.resume()
        await rig.activity.settled()
        #expect(rig.activity.stopAndWait())
        #expect(await rig.verbs(after: before + 4) == stop)
    }

    @Test func leavingDuringTheStartLetsItFinish() async throws {
        let rig = Rig()
        let hold = await rig.link.hold("/_start")
        let start = Task { try await rig.client.start() }
        await hold.reached()
        let stopped = rig.activity.suspend()
        for _ in 0..<100 { await Task.yield() }
        #expect(await rig.verbs().last == "/_start main=on")
        hold.release()
        _ = try await start.value
        await rig.activity.settled()
        #expect(await rig.verbs().last == "/_app suspend")
        await rig.latch.didSuspend()
        #expect(await finishes(stopped))
        #expect(await rig.verbs().last == ScriptedLink.close)
    }

    @Test func aStartCutShortIsActivatedLater() async throws {
        let rig = Rig()
        await rig.link.answer("/_start", with: refusal)
        let hold = await rig.link.hold("/_start")
        let start = Task { try await rig.client.start() }
        await hold.reached()
        #expect(await finishes(rig.activity.stopNow()))
        hold.release()
        await #expect(throws: ChatFailure.self) { try await start.value }
        rig.activity.resume()
        await rig.activity.settled()
        await rig.link.answer("/_start", with: Data(#"{"result":{"cmdOk":{}}}"#.utf8))
        _ = try await rig.client.start()
        #expect(await rig.verbs().suffix(2) == ["/_start main=on", "/_app activate"])
    }

    @Test func failedReopenShowsAnErrorAndRetryRepeatsIt() async {
        let rig = Rig()
        await rig.model.send(.phase(.active, at: .now))?.value
        rig.model.send(.phase(.background, at: .now))
        #expect(await finishes(rig.activity.stopNow()))
        let before = await rig.link.sent.count
        await rig.link.failReopens(2)

        rig.activity.resume()
        await rig.model.send(.phase(.active, at: .now))?.value
        guard case .failed = rig.model.stage else {
            Issue.record("Expected a failure, got \(rig.model.stage)")
            return
        }
        #expect(
            await rig.verbs(after: before) == [ScriptedLink.reopen, ScriptedLink.reopen])

        rig.model.retry()
        #expect(await rig.model.settle { rig.model.stage == .ready })
        #expect(
            await rig.verbs(after: before + 2) == [
                ScriptedLink.reopen, "/_app activate", "/u", "/_start main=on", "/_get app",
                "/_get chats", "/_get tags",
            ])
    }

    @Test func returningReleasesTheWait() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        let hold = await rig.link.hold("/_app suspend")
        let stopped = rig.activity.suspend()
        await hold.reached()
        rig.activity.resume()
        hold.release()
        #expect(await finishes(stopped))
        await rig.activity.settled()
        #expect(
            await rig.verbs().suffix(3) == [
                "/_app suspend", ScriptedLink.reopen, "/_app activate",
            ])
    }

    @Test func staleGenerationNeverWaits() async {
        let latch = SuspensionLatch()
        let first = await latch.willSuspend()
        await latch.willResume()
        #expect(await finishes(Task { await latch.waitUntilSuspended(generation: first) }))
        let second = await latch.willSuspend()
        #expect(await finishes(Task { await latch.waitUntilSuspended(generation: first) }))
        await latch.didSuspend()
        #expect(await finishes(Task { await latch.waitUntilSuspended(generation: second) }))
    }

    @Test func reloadWaitsForSuspendAndResume() async {
        let rig = Rig()
        await rig.model.send(.phase(.active, at: .now))?.value
        #expect(rig.model.stage == .ready)
        let before = await rig.link.sent.count

        let hold = await rig.link.hold("/_app suspend")
        rig.activity.suspend()
        rig.model.send(.phase(.background, at: .now))
        await hold.reached()
        rig.activity.resume()
        let load = rig.model.send(.phase(.active, at: .now))
        for _ in 0..<100 { await Task.yield() }
        #expect(await rig.verbs(after: before) == ["/_app suspend"])

        hold.release()
        await load?.value
        #expect(
            await rig.verbs(after: before) == [
                "/_app suspend", ScriptedLink.reopen, "/_app activate", "/u", "/_start main=on",
                "/_get app", "/_get chats", "/_get tags",
            ])
        #expect(rig.model.stage == .ready)
    }

    @Test func reloadWaitsUntilTheStoreIsOpenAgain() async {
        let rig = Rig()
        await rig.model.send(.phase(.active, at: .now))?.value
        let before = await rig.link.sent.count
        let stopped = rig.activity.suspend()
        rig.model.send(.phase(.background, at: .now))
        await rig.activity.settled()
        await rig.latch.didSuspend()
        #expect(await finishes(stopped))

        let hold = await rig.link.hold(ScriptedLink.reopen)
        rig.activity.resume()
        let load = rig.model.send(.phase(.active, at: .now))
        await hold.reached()
        for _ in 0..<100 { await Task.yield() }
        #expect(
            await rig.verbs(after: before) == [
                "/_app suspend", ScriptedLink.close, ScriptedLink.reopen,
            ])
        hold.release()
        await load?.value
        #expect(
            await rig.verbs(after: before) == [
                "/_app suspend", ScriptedLink.close, ScriptedLink.reopen, "/_app activate", "/u",
                "/_start main=on", "/_get app", "/_get chats", "/_get tags",
            ])
        #expect(rig.model.stage == .ready)
    }

    @Test func leavingAgainWhileWaitingDoesNotStartTheCore() async {
        let rig = Rig()
        await rig.model.send(.phase(.active, at: .now))?.value
        let before = await rig.link.sent.count
        rig.model.send(.phase(.background, at: .now))
        let hold = await rig.link.hold("/_app activate")
        rig.activity.resume()
        let load = rig.model.send(.phase(.active, at: .now))
        await hold.reached()
        rig.model.send(.phase(.background, at: .now))
        hold.release()
        await load?.value
        #expect(await rig.verbs(after: before) == [ScriptedLink.reopen, "/_app activate"])
    }
}
