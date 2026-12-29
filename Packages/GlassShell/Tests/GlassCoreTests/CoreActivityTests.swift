// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let user = ("/u", Fixture.reply("/_create user", who: "B"))
private let refusal = Data(
    #"{"error":{"_owsf":true,"error":{"errorType":{"_owsf":true,"chatNotStarted":{}}}}}"#.utf8)

/// Fails a wait that never ends instead of hanging the run.
@MainActor
private func finishes(_ work: Task<Void, Never>) async -> Bool {
    var isDone = false
    Task {
        await work.value
        isDone = true
    }
    for _ in 0..<2_000 where !isDone { try? await Task.sleep(for: .milliseconds(1)) }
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
            authenticate: { true }, waitForCore: { await activity.settled() })
    }

    func verbs(after count: Int = 0) async -> [String] {
        await link.sent.dropFirst(count).map {
            $0.split(separator: " ").prefix(2).joined(separator: " ")
        }
    }
}

@MainActor
@Suite struct CoreActivityTests {
    @Test func suspendingBeforeTheCoreStartedDoesNotWait() async {
        let rig = Rig()
        #expect(await finishes(rig.activity.suspend { true }))
        #expect(await rig.link.sent.isEmpty)
    }

    @Test func suspendingAfterAFailedStartDoesNotWait() async {
        let rig = Rig()
        await rig.link.answer("/_start", with: refusal)
        await #expect(throws: ChatFailure.self) { try await rig.client.start() }
        #expect(await finishes(rig.activity.suspend { true }))
        #expect(await !rig.link.sent.contains { $0.hasPrefix("/_app") })
    }

    @Test func refusedSuspendDoesNotWait() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        await rig.link.answer("/_app suspend", with: refusal)
        #expect(await finishes(rig.activity.suspend { true }))
        #expect(await rig.verbs().last == "/_app suspend")
    }

    @Test func suspendWithoutBackgroundTimeDoesNotWait() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        #expect(await finishes(rig.activity.suspend { false }))
        #expect(await rig.verbs().last == "/_app suspend")
    }

    @Test func suspendWaitsForTheCore() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        var isDone = false
        let stopped = rig.activity.suspend { true }
        let watcher = Task {
            await stopped.value
            isDone = true
        }
        await rig.activity.settled()
        #expect(!isDone)
        await rig.latch.didSuspend()
        await watcher.value
    }

    @Test func returningReleasesTheWait() async throws {
        let rig = Rig()
        _ = try await rig.client.start()
        let hold = await rig.link.hold("/_app suspend")
        let stopped = rig.activity.suspend { true }
        await hold.reached()
        rig.activity.resume()
        hold.release()
        #expect(await finishes(stopped))
        #expect(await rig.verbs().last == "/_app activate")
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
        rig.activity.suspend { true }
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
                "/_app suspend", "/_app activate", "/u", "/_start main=on", "/_get chats",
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
        #expect(await rig.verbs(after: before) == ["/_app activate"])
    }
}
