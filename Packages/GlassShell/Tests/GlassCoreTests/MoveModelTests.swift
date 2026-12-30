// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Synchronization
import Testing

@testable import GlassCore

private let now = ContinuousClock.now

/// Both ends of one connection in memory. `cut` ends it right before a frame goes out.
private final class FakeChannel: MoveChannel {
    typealias Cut = @Sendable (MoveFrame) -> Bool
    private let incoming: AsyncStream<Data>
    private let answers: AsyncStream<Data>.Continuation
    private let output: AsyncStream<Data>.Continuation
    private let cut: Cut

    private init(
        _ incoming: (AsyncStream<Data>, AsyncStream<Data>.Continuation),
        _ output: AsyncStream<Data>.Continuation, _ cut: @escaping Cut
    ) {
        (self.incoming, answers) = incoming
        self.output = output
        self.cut = cut
    }

    static func pair(_ cut: @escaping Cut) -> (FakeChannel, FakeChannel) {
        let (left, right) = (AsyncStream<Data>.makeStream(), AsyncStream<Data>.makeStream())
        return (
            FakeChannel((left.stream, left.continuation), right.continuation, cut),
            FakeChannel((right.stream, right.continuation), left.continuation, cut)
        )
    }

    func send(_ data: Data) async throws {
        var decoder = MoveDecoder()
        decoder.append(data)
        if let frame = try decoder.next(), cut(frame) { await close() }
        guard case .enqueued = output.yield(data) else { throw MoveFailure.cutShort }
    }
    func receive() async throws -> Data? {
        for await data in incoming { return data }
        return nil
    }
    func close() async {
        output.finish()
        answers.finish()
    }
}

/// The air between two iPhones.
private actor FakeAir: MoveTransport {
    private var offers: [String: CheckedContinuation<any MoveChannel, any Error>] = [:]
    private var cut: FakeChannel.Cut = { _ in false }
    private nonisolated let count = Mutex<UInt8>(0)
    private nonisolated let free: Int64?

    init(free: Int64? = nil) { self.free = free }

    func set(cut: @escaping FakeChannel.Cut) { self.cut = cut }

    nonisolated func makeCode() throws -> MoveCode {
        moveCode(
            count.withLock {
                $0 += 1
                return $0
            })
    }
    nonisolated func freeBytes() -> Int64? { free }

    func accept(_ code: MoveCode) async throws -> any MoveChannel {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { offers[code.text] = $0 }
        } onCancel: {
            Task { await self.fail(code, CancellationError()) }
        }
    }
    func fail(_ code: MoveCode, _ error: any Error) {
        offers.removeValue(forKey: code.text)?.resume(throwing: error)
    }
    func connect(_ code: MoveCode) async throws -> any MoveChannel {
        guard let offer = offers.removeValue(forKey: code.text) else { throw MoveFailure.wrongCode }
        let (old, new) = FakeChannel.pair(cut)
        offer.resume(returning: old)
        return new
    }
}

private final class Kept: Sendable {
    let data = Mutex<Data?>(nil)
    let forgotten = Mutex(0)
}

/// Two shells with a backup of real bytes between them.
@MainActor
private final class Pair {
    nonisolated let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let archive = Data(MoveIntake.signature) + Data(repeating: 7, count: 200_000)
    let air: FakeAir
    let oldBackend = FakeBackend(conversations: [conversation(1)])
    let newBackend: FakeBackend
    let old: ShellModel
    let new: ShellModel
    let kept = Kept()

    init(
        profile: ChatProfile? = nil, isNewOwner: Bool = true, skipped: Int = 0, free: Int64? = nil,
        cut: @escaping FakeChannel.Cut = { _ in false }
    ) async throws {
        air = FakeAir(free: free)
        await air.set(cut: cut)
        newBackend = FakeBackend(profile: profile)
        old = ShellModel(
            backend: oldBackend, mover: air,
            forgetDevice: { [kept] in kept.forgotten.withLock { $0 += 1 } })
        new = ShellModel(backend: newBackend, authenticate: { isNewOwner }, mover: air)
        new.moveAnswerLimit = .milliseconds(200)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "backup.zip")
        try archive.write(to: file)
        await oldBackend.set(
            archive: ArchiveExport(file: file, passphrase: "00ff", skippedFiles: skipped))
        await newBackend.set(
            captures: TemporaryExports(root: folder.appending(path: "in"), protection: nil))
        await newBackend.onImport { [kept] url in
            kept.data.withLock { $0 = try? Data(contentsOf: url) }
        }
        await old.send(.phase(.active, at: now))?.value
        await new.send(.phase(.active, at: now))?.value
        old.sheet = .settings
        old.alerts = AlertOptions(mode: .periodic)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// The code on the screen of the old iPhone.
    func code() async -> String {
        var text = ""
        _ = await old.settle {
            if case .waiting(let code) = old.moveOut.phase { text = code.text }
            return !text.isEmpty
        }
        return text
    }

    func move() async {
        let sending = old.beginMoveOut()
        await new.receiveMove(await code())?.value
        await sending?.value
    }

    func steps(_ backend: FakeBackend) async -> [String] {
        await backend.calls.compactMap {
            if case .change(let name) = $0, name.hasPrefix("move") || name.hasPrefix("import") {
                name
            } else {
                nil
            }
        }
    }
    var leftovers: [String] {
        (try? FileManager.default.contentsOfDirectory(
            atPath: folder.appending(path: "in").path())) ?? []
    }
}

@MainActor
@Suite struct MoveModelTests {
    @Test func everythingMovesAndNothingStaysBehind() async throws {
        let pair = try await Pair()
        await pair.move()
        #expect(await pair.steps(pair.newBackend) == ["import 00ff"])
        #expect(pair.kept.data.withLock { $0 } == pair.archive && pair.leftovers.isEmpty)
        #expect(pair.new.stage == .ready && pair.new.alert == nil && pair.new.moveIn == MoveIn())
        #expect(await pair.steps(pair.oldBackend) == ["move export", "move seal", "move erase"])
        #expect(pair.old.moveOut.phase == .erased && pair.old.stage == .needsProfile)
        #expect(pair.old.conversations.isEmpty && pair.old.profile == nil)
        #expect(pair.old.alerts.mode == .off, "Nothing wakes an empty app")
        #expect(pair.kept.forgotten.withLock { $0 } == 1)
        #expect(!pair.old.keepsScreenOn && !pair.new.keepsScreenOn)
        pair.old.closeMove()
        #expect(pair.old.sheet == nil && pair.old.moveOut.phase == .idle)
    }

    @Test func onlyTheOwnerMovesTheChats() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        let model = ShellModel(backend: backend, authenticate: { false }, mover: FakeAir())
        await model.send(.phase(.active, at: now))?.value
        await model.beginMoveOut()?.value
        #expect(await !backend.calls.contains(.change("move export")))
        #expect(model.moveOut.phase == .idle && model.alert != nil && model.stage == .ready)
    }

    @Test func onlyTheOwnerReplacesChats() async throws {
        let pair = try await Pair(
            profile: ChatProfile(userID: 1, displayName: "other"), isNewOwner: false)
        _ = pair.old.beginMoveOut()
        await pair.new.receiveMove(await pair.code())?.value
        #expect(await pair.steps(pair.newBackend).isEmpty && pair.new.stage == .ready)
        guard case .failed = pair.new.moveIn.phase else { return #expect(Bool(false)) }
        guard case .waiting = pair.old.moveOut.phase else { return #expect(Bool(false)) }
        await pair.old.cancelMoveOut()
    }

    @Test func cancellingBeforeAnyoneCameStartsTheCoreAgain() async throws {
        let pair = try await Pair()
        let sending = pair.old.beginMoveOut()
        _ = await pair.code()
        #expect(pair.old.keepsScreenOn)
        await pair.old.cancelMoveOut()
        await sending?.value
        #expect(await pair.steps(pair.oldBackend) == ["move export", "move cancel"])
        #expect(pair.old.stage == .ready && pair.old.moveOut.phase == .idle)
        #expect(!pair.old.conversations.isEmpty && !pair.old.keepsScreenOn)
    }

    @Test func cancelledMoveTakesTheLineOfADroppedAttachment() async throws {
        let pair = try await Pair()
        pair.old.select("@1")
        await pair.old.attachFile(at: URL(filePath: "/tmp/a.pdf"))
        pair.old.select(nil)
        #expect(pair.old.draftLines == ["@1": "a.pdf"])
        let sending = pair.old.beginMoveOut()
        _ = await pair.code()
        await pair.old.cancelMoveOut()
        await sending?.value
        #expect(pair.old.held.isEmpty && pair.old.draftLines.isEmpty)
    }

    @Test func linkLostWhileSendingIsTriedAgainWithANewCode() async throws {
        let isCut = Kept()
        let pair = try await Pair(cut: { frame in
            guard case .chunk = frame else { return false }
            return isCut.forgotten.withLock {
                $0 += 1
                return $0 == 2
            }
        })
        let sending = pair.old.beginMoveOut()
        let first = await pair.code()
        await pair.new.receiveMove(first)?.value
        await sending?.value
        guard case .interrupted = pair.old.moveOut.phase else { return #expect(Bool(false)) }
        guard case .failed = pair.new.moveIn.phase else { return #expect(Bool(false)) }
        #expect(await pair.steps(pair.newBackend).isEmpty && pair.leftovers.isEmpty)
        #expect(await pair.steps(pair.oldBackend) == ["move export"], "The core stays off")
        let again = pair.old.retryMoveOut()
        let second = await pair.code()
        #expect(second != first)
        await pair.new.receiveMove(second)?.value
        await again?.value
        #expect(pair.old.moveOut.phase == .erased && pair.new.stage == .ready)
    }

    @Test(arguments: [true, false])
    func linkLostBeforeTheWordAsksTheOwner(erases: Bool) async throws {
        let pair = try await Pair(cut: { $0 == .committed })
        await pair.move()
        #expect(pair.old.moveOut.phase == .unconfirmed)
        #expect(await pair.steps(pair.oldBackend) == ["move export", "move seal"])
        #expect(pair.new.stage == .ready && pair.new.alert != nil, "It says what is left to do")
        if erases {
            await pair.old.eraseAfterMove()?.value
            #expect(pair.old.moveOut.phase == .erased && pair.old.stage == .needsProfile)
            #expect(await pair.steps(pair.oldBackend).last == "move erase")
        } else {
            await pair.old.keepChatsAfterMove()
            #expect(pair.old.moveOut.phase == .idle && pair.old.stage == .ready)
            #expect(await pair.steps(pair.oldBackend).last == "move cancel")
        }
    }

    @Test func failedRestoreGoesOnHere() async throws {
        let pair = try await Pair()
        await pair.newBackend.fail(.change("import 00ff"), with: .damagedBackup)
        await pair.move()
        #expect(pair.old.moveOut.phase == .refused && pair.old.stage == .ready)
        #expect(
            await pair.steps(pair.oldBackend) == ["move export", "move seal", "move cancel"])
        #expect(pair.new.stage == .needsProfile && pair.leftovers.isEmpty)
        guard case .failed = pair.new.moveIn.phase else { return #expect(Bool(false)) }
    }

    /// The new iPhone has the store, so the old one may neither erase its copy nor start it.
    @Test(arguments: [(2, true), (0, false), (2, false)])
    func incompleteRestoreLeavesTheOldIPhoneToItsOwner(skipped: Int, opens: Bool) async throws {
        let pair = try await Pair(skipped: 3)
        await pair.newBackend.skipInImport(skipped)
        if !opens { await pair.newBackend.fail(.start, with: .network) }
        await pair.move()
        #expect(pair.old.moveOut.phase == .unconfirmed)
        #expect(await pair.steps(pair.oldBackend) == ["move export", "move seal"])
        #expect((pair.new.stage == .ready) == opens && pair.new.moveIn == MoveIn())
        #expect(pair.new.alert?.title == "The old iPhone was not erased")
        let message = pair.new.alert?.message ?? ""
        #expect(message.hasPrefix("\(skipped + 3) attachments are missing here."))
        #expect(message.contains("have not opened") == !opens)
    }

    @Test func leavingEndsTheWaitForTheErasure() async throws {
        let pair = try await Pair()
        pair.new.moveAnswerLimit = .seconds(60)
        let hold = await pair.oldBackend.hold(.change("move erase"))
        let sending = pair.old.beginMoveOut()
        let receiving = pair.new.receiveMove(await pair.code())
        await hold.reached()
        let start = ContinuousClock.now
        pair.new.send(.phase(.background, at: now))
        await receiving?.value
        #expect(ContinuousClock.now - start < .seconds(10))
        #expect(pair.new.alert?.title == "Your chats are here", "It says what is left to do")
        hold.release()
        await sending?.value
    }

    @Test func failedResumeIsNotHiddenByTheSheet() async throws {
        let pair = try await Pair()
        await pair.oldBackend.fail(.change("move cancel"), with: .network)
        let sending = pair.old.beginMoveOut()
        _ = await pair.code()
        await pair.old.cancelMoveOut()
        await sending?.value
        #expect(pair.old.stage == .failed(ChatFailure.network.message) && pair.old.sheet == nil)
    }

    @Test func newProfileAfterAnUnansweredMoveIsAlive() async throws {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.fail(.start, with: .moveUnconfirmed)
        let model = ShellModel(backend: backend, mover: FakeAir())
        model.pauseOutgoing()
        await model.send(.phase(.active, at: now))?.value
        await model.eraseAfterMove()?.value
        #expect(model.stage == .needsProfile)
        try await model.createProfile(displayName: "me", fullName: "")
        #expect(model.stage == .ready && !model.isCoreStopped)
        backend.emit.yield(
            CoreEvent(
                userID: model.profile?.userID,
                event: .newMessages([entry(conversation(5), message(1))])))
        #expect(await model.settle { model.conversations.map(\.id) == ["@5"] })
    }

    @Test func fullIPhoneTakesNothing() async throws {
        let pair = try await Pair(free: 300_000)
        await pair.move()
        #expect(await pair.steps(pair.newBackend).isEmpty)
        #expect(
            pair.new.moveIn.phase
                == .failed(reason: ShellModel.describe(MoveFailure.notEnoughSpace)))
        #expect(await !pair.steps(pair.oldBackend).contains("move erase"))
    }

    @Test func leavingBeforeTheEndStartsTheCoreBeforeTheNextLoad() async throws {
        let pair = try await Pair()
        let hold = await pair.oldBackend.hold(.change("move cancel"))
        _ = pair.old.beginMoveOut()
        _ = await pair.code()
        pair.old.send(.phase(.background, at: now))
        #expect(pair.old.moveOut.phase == .idle && !pair.old.keepsScreenOn)
        await hold.reached()
        let load = pair.old.send(.phase(.active, at: now))
        for _ in 0..<200 { await Task.yield() }
        #expect(await pair.oldBackend.calls.count { $0 == .start } == 1)
        hold.release()
        await load?.value
        #expect(pair.old.stage == .ready)
    }

    /// The backup is sealed, but the other side has not heard that it is complete.
    @Test func leavingRightBeforeTheEndIsNotTooLate() async throws {
        let pair = try await Pair()
        let hold = await pair.oldBackend.hold(.change("move seal"))
        let sending = pair.old.beginMoveOut()
        let receiving = pair.new.receiveMove(await pair.code())
        await hold.reached()
        pair.old.send(.phase(.background, at: now))
        hold.release()
        await sending?.value
        await receiving?.value
        await pair.old.send(.phase(.active, at: now))?.value
        #expect(pair.old.stage == .ready)
        #expect(await pair.steps(pair.oldBackend).last == "move cancel")
        #expect(await pair.steps(pair.newBackend).isEmpty)
    }

    @Test func leavingAfterTheEndKeepsTheCoreOffAndAsks() async throws {
        let pair = try await Pair()
        let hold = await pair.newBackend.hold(.change("import 00ff"))
        let sending = pair.old.beginMoveOut()
        let receiving = pair.new.receiveMove(await pair.code())
        await hold.reached()
        #expect(await pair.old.settle { pair.old.moveOut.phase == .confirming })
        await pair.oldBackend.fail(.start, with: .moveUnconfirmed)
        pair.old.send(.phase(.background, at: now))
        await sending?.value
        await pair.old.send(.phase(.active, at: now))?.value
        #expect(pair.old.stage == .moveUnconfirmed && pair.old.moveOut.phase == .unconfirmed)
        #expect(await !pair.steps(pair.oldBackend).contains("move cancel"))
        hold.release()
        await receiving?.value
        await pair.oldBackend.fail(.start, with: nil)
        await pair.old.eraseAfterMove()?.value
        #expect(pair.old.stage == .needsProfile && pair.old.moveOut.phase == .idle)
    }

    @Test func unansweredMoveCanBeKeptAfterALaunch() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.fail(.start, with: .moveUnconfirmed)
        let model = ShellModel(backend: backend, mover: FakeAir())
        await model.send(.phase(.active, at: now))?.value
        #expect(model.stage == .moveUnconfirmed && model.conversations.isEmpty)
        await backend.fail(.start, with: nil)
        await model.keepChatsAfterMove()
        #expect(model.stage == .ready && model.moveOut.phase == .idle)
        #expect(await backend.calls.contains(.change("move cancel")))
    }

    @Test func failedErasureNeverGoesBack() async throws {
        let pair = try await Pair()
        await pair.oldBackend.fail(.change("move erase"), with: .notPossibleNow)
        await pair.move()
        #expect(pair.old.moveOut.phase == .eraseFailed && pair.old.alert != nil)
        #expect(pair.new.alert != nil, "The old one never said that it is empty")
        await pair.old.keepChatsAfterMove()
        await pair.old.cancelMoveOut()
        #expect(pair.old.moveOut.phase == .eraseFailed)
        await pair.oldBackend.fail(.start, with: .moveUnconfirmed)
        pair.old.send(.phase(.background, at: now))
        await pair.old.send(.phase(.active, at: now))?.value
        #expect(pair.old.stage == .moveUnconfirmed && pair.old.moveOut.phase == .eraseFailed)
        await pair.oldBackend.fail(.change("move erase"), with: nil)
        await pair.old.eraseAfterMove()?.value
        #expect(pair.old.stage == .needsProfile && pair.old.moveOut.phase == .idle)
        #expect(await !pair.steps(pair.oldBackend).contains("move cancel"))
    }

    @Test func foreignCodeStartsNothing() async {
        let model = ShellModel(backend: FakeBackend(profile: nil), mover: FakeAir())
        await model.send(.phase(.active, at: now))?.value
        #expect(model.receiveMove("https://simplex.chat/contact#a") == nil)
        await model.receiveMove(moveCode(9).text)?.value
        #expect(model.moveIn.phase == .failed(reason: ShellModel.describe(MoveFailure.wrongCode)))
        model.cancelMoveIn()
        #expect(model.moveIn.phase == .idle)
    }
}
