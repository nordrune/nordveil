// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Synchronization
import Testing

@testable import GlassCore

private let now = ContinuousClock.now
private let pdf = URL(filePath: "/tmp/a.pdf")

private final class FakePicture: DecodedPicture {}

/// Stands in for the Keychain, and outlives the model like it.
private final class FakeDrafts: DraftStore {
    private let data = Mutex<Data?>(nil)

    func read() throws -> Data? { data.withLock { $0 } }
    func write(_ next: Data) throws { data.withLock { $0 = next } }
    func remove() throws { data.withLock { $0 = nil } }

    var saved: SavedDrafts? {
        data.withLock { $0 }.flatMap { try? JSONDecoder().decode(SavedDrafts.self, from: $0) }
    }
    var isEmpty: Bool { data.withLock { $0 == nil } }

    func settle(until condition: @Sendable (SavedDrafts?) -> Bool) async -> Bool {
        // sleep-ok: bounded poll for a save that runs on its own
        for _ in 0..<5_000 where !condition(saved) { try? await Task.sleep(for: .milliseconds(1)) }
        return condition(saved)
    }
}

@MainActor
private func launched(
    _ backend: FakeBackend, _ store: FakeDrafts, requiresAuthentication: Bool = false
) async -> ShellModel {
    let model = ShellModel(
        backend: backend, requiresAuthentication: requiresAuthentication,
        decode: { _, _ in FakePicture() }, drafts: store)
    await comeBack(model)
    return model
}

@MainActor
private func comeBack(_ model: ShellModel) async {
    await model.send(.phase(.active, at: now))?.value
}

@MainActor
private func leave(_ model: ShellModel) { model.send(.phase(.background, at: now)) }

/// Text, a reply, and a photo in the open chat, and text in the other one.
@MainActor
private func fill(_ model: ShellModel) async {
    model.drafts["@2"] = "for Bo"
    model.select("@1")
    await model.attachPhoto { Data([1]) }
    model.replyTarget = message(4, "question")
    model.drafts["@1"] = "half a thought"
}

@MainActor
@Suite struct DraftTests {
    fileprivate let store = FakeDrafts()
    let backend = FakeBackend(conversations: [conversation(1), conversation(2, "Bo")])

    @Test func typingIsSavedWithoutLeaving() async {
        let model = await launched(backend, store)
        model.select("@1")
        model.drafts["@1"] = "h"
        model.drafts["@1"] = "hi"
        #expect(await store.settle { $0?.texts == ["@1": "hi"] })
    }

    @Test(arguments: [PrivacyGate.Phase.inactive, .background])
    func lastKeystrokeIsSavedBeforeTheAppStops(phase: PrivacyGate.Phase) async {
        let model = await launched(backend, store)
        model.select("@1")
        model.drafts["@1"] = "last words"
        model.send(.phase(phase, at: now))
        #expect(store.saved == SavedDrafts(owner: 1, texts: ["@1": "last words"], held: [:]))
    }

    @Test func appSwitchKeepsTheReplyAndTheAttachmentButNoPicture() async {
        let model = await launched(backend, store)
        await fill(model)
        #expect(await model.settle { model.attachmentPicture != nil })
        leave(model)
        #expect(model.attachment == nil && model.attachmentPicture == nil)
        #expect(model.replyTarget == nil && !model.canChooseSize && model.draftLines.isEmpty)
        await comeBack(model)
        #expect(model.attachment?.name == "IMG.jpg" && model.drafts["@1"] == "half a thought")
        #expect(await model.settle { model.replyTarget?.id == 4 })
        #expect(await model.settle { model.draftPreview == .photo })
        #expect(await !backend.calls.contains(.discard("IMG.jpg")))
        model.openDraft()
        await model.loadDraft()
        #expect(model.content.photo != nil, "From the encrypted file")
        model.sheet = nil
        #expect(await model.send("done"))
        #expect(await backend.calls.contains(.send("done", "@1", 4)))
        #expect(await backend.sentFiles == ["IMG.jpg"])
    }

    @Test func everythingIsBackAfterARestart() async {
        let first = await launched(backend, store)
        await fill(first)
        leave(first)
        let model = await launched(backend, store)
        #expect(model.selection == nil)
        #expect(model.draftLines == ["@1": "half a thought", "@2": "for Bo"])
        model.select("@1")
        #expect(model.draftLines == ["@2": "for Bo"], "The composer shows the other one")
        #expect(model.drafts["@1"] == "half a thought" && model.attachment?.name == "IMG.jpg")
        #expect(await model.settle { model.replyTarget?.id == 4 })
        model.select(nil)
        #expect(model.attachment == nil && model.draftLines["@1"] == "half a thought")
        model.select("@1")
        #expect(model.attachment?.name == "IMG.jpg")
    }

    @Test func savedDraftHoldsNothingThatOthersWrote() async throws {
        let model = await launched(backend, store)
        await fill(model)
        leave(model)
        let text = String(decoding: try #require(try store.read()), as: UTF8.self)
        #expect(text.contains("half a thought") && !text.contains("question"))
    }

    // MARK: Forgetting

    enum Ending: CaseIterable {
        case send, delete, clear, lock, otherProfile, lastProfile, restore, keepsNone, removed
    }

    @Test(arguments: Ending.allCases)
    func draftIsGoneForGood(ending: Ending) async {
        await backend.add(profile: ChatProfile(userID: 2, displayName: "work"))
        let model = await launched(backend, store)
        await model.setRequiresAuthentication(true).value
        model.select("@1")
        await model.attachFile(at: pdf)
        model.replyTarget = message(4)
        model.drafts["@1"] = "secret"
        model.send(.phase(.inactive, at: now))
        await comeBack(model)
        #expect(store.saved?.held["@1"]?.attachment?.name == "a.pdf")
        let resets = model.draftResets
        switch ending {
        case .send: #expect(await model.send("secret"))
        case .delete: await model.remove(conversation(1)).value
        case .clear: await model.clear(conversation(1))
        case .lock: model.send(.lockTapped)
        case .otherProfile: await model.switchProfile(to: 2)
        case .lastProfile: await model.adopt(nil)
        case .restore: #expect(await model.importArchive(from: pdf, passphrase: "p"))
        case .keepsNone:
            model.select("@2")
            var options = PrivacyOptions()
            options.keepsDrafts = false
            await model.set(options)
        case .removed:
            model.select(nil)
            await backend.set(conversations: [conversation(2)])
            await model.refresh()
        }
        #expect(await store.settle { $0 == nil } && store.isEmpty)
        #expect(model.drafts["@1"] == nil && model.held.isEmpty)
        #expect(model.attachment == nil && model.replyTarget == nil && model.draftLines.isEmpty)
        if ending == .clear { #expect(model.draftResets > resets) }
        if ending != .send { #expect(await backend.logged(.discard("a.pdf"))) }
        leave(model)
        let next = await launched(backend, store)
        #expect(next.drafts.isEmpty && next.held.isEmpty && store.isEmpty)
    }

    @Test func automaticLockKeepsDrafts() async {
        let model = await launched(backend, store)
        await model.setRequiresAuthentication(true).value
        await fill(model)
        leave(model)
        await model.send(.phase(.active, at: now.advanced(by: .seconds(60))))?.value
        #expect(model.drafts["@1"] == "half a thought" && model.attachment != nil)
        #expect(store.saved?.texts.count == 2)
    }

    @Test func withoutKeptDraftsNothingIsSavedOrWaits() async {
        var options = PrivacyOptions()
        options.keepsDrafts = false
        await backend.set(options: options)
        let model = await launched(backend, store)
        await fill(model)
        leave(model)
        #expect(store.isEmpty && model.held.isEmpty)
        #expect(await backend.logged(.discard("IMG.jpg")))
    }

    /// The app can end before a restore or an erasure is through.
    @Test(arguments: [true, false])
    func storeIsEmptyWhileTheChatsAreReplaced(succeeds: Bool) async {
        let model = await launched(backend, store)
        await fill(model)
        leave(model)
        await comeBack(model)
        if !succeeds { await backend.fail(.change("import p"), with: .wrongPassphrase) }
        let hold = await backend.hold(.change("import p"))
        let restore = Task { await model.importArchive(from: pdf, passphrase: "p") }
        await hold.reached()
        #expect(store.isEmpty)
        model.send(.phase(.inactive, at: now))
        #expect(store.isEmpty, "Nothing puts the old drafts back meanwhile")
        await comeBack(model)
        hold.release()
        #expect(await restore.value == succeeds)
        #expect(model.drafts.isEmpty == succeeds)
        #expect(await store.settle { ($0 == nil) == succeeds })
    }

    @Test func failedRestoreTakesTheLineOfADroppedAttachment() async {
        let model = await launched(backend, store)
        model.drafts["@2"] = "for Bo"
        model.select("@1")
        await model.attachFile(at: pdf)
        model.select(nil)
        #expect(model.draftLines == ["@1": "a.pdf", "@2": "for Bo"])
        await backend.fail(.change("import p"), with: .wrongPassphrase)
        #expect(await !model.importArchive(from: pdf, passphrase: "p"))
        #expect(await backend.logged(.discard("a.pdf")))
        #expect(model.held.isEmpty && model.draftLines == ["@2": "for Bo"])
    }

    @Test(arguments: [true, false])
    func leavingAGroupForgetsItsDraft(isOpen: Bool) async {
        let group = Conversation(ref: .group(3), name: "Team")
        await backend.set(conversations: [conversation(1), group])
        let model = await launched(backend, store)
        await fillAndSave(model, group.id, isOpen: isOpen)
        await model.leave(group)?.value
        await expectNoDraft(model)
    }

    enum Closing: CaseIterable { case event, refresh, nextLaunch }

    /// Nothing shows a composer for a closed chat, so nobody could delete its draft.
    @Test(arguments: Closing.allCases, [true, false])
    func closedChatForgetsItsDraft(closing: Closing, isOpen: Bool) async {
        var model = await launched(backend, store)
        await fillAndSave(model, "@1", isOpen: isOpen)
        var closed = conversation(1)
        closed.status = .closed("Contact deleted")
        await backend.set(conversations: [closed, conversation(2)])
        switch closing {
        case .event: model.receive(.conversation(closed, replaces: nil))
        case .refresh: await model.refresh()
        case .nextLaunch:
            leave(model)
            model = await launched(backend, store)
        }
        await expectNoDraft(model)
    }

    @Test func attachmentThatIsNotReadyDoesNotOutliveItsChat() async {
        let model = await launched(backend, store)
        model.select("@1")
        let hold = await backend.hold(.attach)
        let attaching = Task { await model.attachFile(at: pdf) }
        await hold.reached()
        model.edit("@1") { $0.status = .closed("Contact deleted") }
        hold.release()
        await attaching.value
        #expect(model.attachment == nil && !model.isStaging)
    }

    private func fillAndSave(
        _ model: ShellModel, _ id: Conversation.ID, isOpen: Bool
    ) async {
        model.select(id)
        await model.attachFile(at: pdf)
        model.replyTarget = message(4)
        model.drafts[id] = "secret"
        if !isOpen { model.select(nil) }
        #expect(await store.settle { $0?.texts[id] == "secret" && $0?.held[id]?.reply == 4 })
    }

    private func expectNoDraft(_ model: ShellModel) async {
        #expect(await backend.logged(.discard("a.pdf")))
        #expect(await store.settle { $0 == nil } && store.isEmpty)
        #expect(model.drafts.isEmpty && model.held.isEmpty && model.draftLines.isEmpty)
        #expect(model.attachment == nil && model.replyTarget == nil)
    }

    @Test func erasureAfterAMoveTakesDraftsThatWereNeverRead() async {
        try? store.write(
            JSONEncoder().encode(SavedDrafts(owner: 1, texts: ["@1": "old"], held: [:])))
        await backend.fail(.start, with: .moveUnconfirmed)
        let model = await launched(backend, store)
        #expect(model.stage == .moveUnconfirmed && !store.isEmpty)
        let hold = await backend.hold(.change("move erase"))
        let erasure = model.eraseAfterMove()
        await hold.reached()
        #expect(store.isEmpty)
        hold.release()
        await erasure?.value
        #expect(model.stage == .needsProfile && store.isEmpty)
    }

    @Test(arguments: [true, false])
    func draftsOfAnotherStoreAreNeverShown(hasProfile: Bool) async throws {
        try store.write(
            JSONEncoder().encode(
                SavedDrafts(owner: hasProfile ? 7 : 1, texts: ["@1": "old"], held: [:])))
        let backend = FakeBackend(
            conversations: [conversation(1)],
            profile: hasProfile ? ChatProfile(userID: 1, displayName: "me") : nil)
        let model = await launched(backend, store)
        #expect(model.drafts.isEmpty && model.draftLines.isEmpty)
        #expect(await store.settle { $0 == nil } && store.isEmpty)
    }

    // MARK: What is gone when the app comes back

    @Test func attachmentWithoutItsFileIsDropped() async {
        let model = await launched(backend, store)
        await fill(model)
        leave(model)
        await backend.loseFiles()
        await comeBack(model)
        #expect(await model.settle { model.attachment == nil })
        #expect(model.drafts["@1"] == "half a thought")
    }

    @Test func replyToADeletedMessageIsDropped() async {
        let model = await launched(backend, store)
        await fill(model)
        leave(model)
        await backend.fail(.change("info 4"), with: .notFound)
        await comeBack(model)
        for _ in 0..<5_000 where model.awaitedReply != nil { await Task.yield() }
        #expect(model.awaitedReply == nil && model.replyTarget == nil && model.alert == nil)
    }

    @Test func sendBeforeTheReplyIsBackStillAnswersIt() async {
        let model = await launched(backend, store)
        await fill(model)
        leave(model)
        let hold = await backend.hold(.change("info 4"))
        await comeBack(model)
        await hold.reached()
        #expect(model.replyTarget == nil)
        #expect(await model.send("yes"))
        hold.release()
        #expect(await backend.calls.contains(.send("yes", "@1", 4)))
        for _ in 0..<100 { await Task.yield() }
        #expect(model.replyTarget == nil, "The next message answers nothing")
    }

    @Test func onlyAChosenReplyAsksForTheKeyboard() async {
        let model = await launched(backend, store)
        await fill(model)
        leave(model)
        await comeBack(model)
        #expect(await model.settle { model.replyTarget?.id == 4 })
        #expect(!model.wantsReplyFocus)
        model.reply(to: message(4))
        #expect(model.wantsReplyFocus)
        model.select("@2")
        #expect(!model.wantsReplyFocus, "The next chat has its own composer")
    }

    // MARK: Chat list

    @Test func listShowsOneLineOfEachWaitingDraft() async {
        let model = await launched(backend, store)
        model.select("@1")
        await model.attachPhoto { Data([1]) }
        model.drafts["@2"] = "  two\n\nlines "
        model.select(nil)
        #expect(model.draftLines == ["@1": "Photo", "@2": "two lines"])
        model.select("@2")
        model.drafts["@2"] = " \n"
        model.select(nil)
        #expect(model.draftLines == ["@1": "Photo"])
    }
}
