// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let now = ContinuousClock.now

private func friend(_ encryption: ContactDetails.Encryption) -> ContactDetails {
    ContactDetails(name: "Ann", identity: .profile("me"), encryption: encryption)
}

@MainActor
@Suite struct ThreadEncryptionTests {
    private func opened(
        _ backend: FakeBackend, _ encryption: ContactDetails.Encryption = .needsSync
    ) async -> ShellModel {
        await backend.set(conversations: [conversation(1), conversation(2)])
        await backend.set(contact: friend(encryption))
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: now))?.value
        model.select("@1")
        #expect(await model.settle { model.threadEncryption == encryption })
        return model
    }

    @Test func openingAContactReadsItsState() async {
        let model = await opened(FakeBackend())
        model.select(nil)
        #expect(model.threadEncryption == nil)
    }

    @Test func onlyConnectedContactsAreAsked() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        var waiting = conversation(2)
        waiting.status = .connecting
        let hold = await backend.hold(.change("contact 2"))
        model.receive(.conversation(waiting, replaces: nil))
        model.select("@2")
        #expect(await model.settle { model.thread?.isLoading == false })
        #expect(model.threadEncryption == nil)
        model.receive(.conversation(conversation(2), replaces: nil))
        await hold.reached()
        hold.release()
        #expect(await model.settle { model.threadEncryption == .needsSync })
    }

    @Test func lateAnswerDoesNotReachTheNextChat() async {
        let backend = FakeBackend()
        let model = await opened(backend, .fine)
        await backend.set(contact: friend(.needsSync))
        let first = await backend.hold(.change("contact 1"))
        let second = await backend.hold(.change("contact 2"))
        model.receive(.conversation(conversation(1), replaces: nil))
        await first.reached()
        model.select("@2")
        await second.reached()
        first.release()
        for _ in 0..<200 { await Task.yield() }
        #expect(model.threadEncryption == nil)
        second.release()
        #expect(await model.settle { model.threadEncryption == .needsSync })
    }

    @Test func failureStaysQuiet() async {
        let backend = FakeBackend()
        await backend.fail(.change("contact 1"), with: .network)
        await backend.set(conversations: [conversation(1)])
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: now))?.value
        model.select("@1")
        for _ in 0..<200 { await Task.yield() }
        #expect(model.threadEncryption == nil && model.alert == nil)
    }

    @Test func oneTapRenewsAndTheCoreReportsTheEnd() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        let hold = await backend.hold(.change("sync false"))
        let renewal = Task { await model.syncEncryption(contact: 1, force: false) }
        await hold.reached()
        #expect(model.isWorking)
        await backend.set(contact: friend(.syncing))
        hold.release()
        await renewal.value
        #expect(model.threadEncryption == .syncing && !model.isWorking && model.alert == nil)
        await backend.set(contact: friend(.fine))
        model.receive(.conversation(conversation(1), replaces: nil))
        #expect(await model.settle { model.threadEncryption == .fine })
    }

    @Test func renewalFromTheSheetReachesTheThreadAndBack() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        model.sheet = .contact(1)
        await model.loadContact(1)
        await backend.set(contact: friend(.syncing))
        await model.syncEncryption(contact: 1, force: false)
        #expect(model.threadEncryption == .syncing)
        #expect(model.content.contact?.encryption == .syncing)
        await backend.set(contact: friend(.fine))
        model.receive(.conversation(conversation(1), replaces: nil))
        #expect(await model.settle { model.content.contact?.encryption == .fine })
        #expect(model.threadEncryption == .fine)
    }

    @Test func messagesThatFailAskAgain() async {
        let backend = FakeBackend()
        let model = await opened(backend, .fine)
        await backend.set(contact: friend(.needsSync))
        let sent = message(5, outgoing: true, delivery: .sent)
        model.receive(.updatedMessages([entry(conversation(1), sent)]))
        for _ in 0..<200 { await Task.yield() }
        #expect(model.threadEncryption == .fine, "An ordinary message costs no question")
        let failed = message(5, outgoing: true, delivery: .failed)
        model.receive(.updatedMessages([entry(conversation(1), failed)]))
        #expect(await model.settle { model.threadEncryption == .needsSync })
        await backend.set(contact: friend(.fine))
        model.receive(.newMessages([entry(conversation(1), message(6))]))
        #expect(await model.settle { model.threadEncryption == .fine })
    }

    @Test func purgeForgetsItAndDropsLateAnswers() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        let hold = await backend.hold(.change("contact 1"))
        model.receive(.stale(.contact(1)))
        await hold.reached()
        model.send(.phase(.background, at: now))
        #expect(model.threadEncryption == nil)
        hold.release()
        for _ in 0..<200 { await Task.yield() }
        #expect(model.threadEncryption == nil)
    }

    /// Recorded for another change of a contact. Both events carry the contact in the same place.
    @Test func changedEncryptionIsNewsOfTheContact() throws {
        let line = try #require(
            Fixture.lines.first { $0.command == nil && $0.tag == "contactConnected" })
        let json = String(decoding: line.json, as: UTF8.self)
            .replacingOccurrences(of: "contactConnected", with: "contactRatchetSync")
        guard case .conversation(let chat, _) = ChatEvent(json: Data(json.utf8)),
            case .contact = chat.ref
        else { return #expect(Bool(false)) }
    }
}
