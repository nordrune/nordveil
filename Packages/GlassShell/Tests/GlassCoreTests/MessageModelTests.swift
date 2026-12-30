// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let now = ContinuousClock.now

private final class FakePicture: DecodedPicture {
    let text: String
    init(_ text: String) { self.text = text }
}

@MainActor
private func opened(
    _ backend: FakeBackend, _ messages: [Message] = [], chat: Conversation = conversation(1)
) async -> ShellModel {
    await backend.set(conversations: [chat, conversation(2)])
    await backend.set(
        page: MessagePage(conversation: chat, messages: messages, cursor: nil, hasOlder: false))
    let model = ShellModel(
        backend: backend,
        decode: { data, pixels in
            FakePicture("\(String(decoding: data, as: UTF8.self)) \(pixels)")
        })
    await model.send(.phase(.active, at: now))?.value
    model.select(chat.id)
    _ = await model.settle { model.thread?.isLoading == false }
    return model
}

@MainActor
@Suite struct MessageModelTests {
    @Test func editReplacesTheMessageAndLeavesTheReply() async {
        let backend = FakeBackend()
        var mine = message(5, "old", outgoing: true)
        mine.isEditable = true
        let model = await opened(backend, [mine])
        model.reply(to: message(4))
        model.beginEditing(mine)
        #expect(model.replyTarget == nil)
        #expect(await model.send("old") && model.editTarget == nil)
        #expect(await backend.calls.allSatisfy { $0 != .change("update @1 5 old") })
        model.beginEditing(mine)
        await backend.set(updated: entry(conversation(1), message(5, "new", outgoing: true)))
        #expect(await model.send(" new "))
        #expect(model.editTarget == nil)
        #expect(model.thread?.messages.map(\.copyText) == ["new"])
        #expect(await backend.calls.contains(.change("update @1 5 new")))
    }

    @Test func refusedEditStaysInTheComposer() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(5, "old", outgoing: true)])
        await backend.fail(.change("update @1 5 new"), with: .notPossibleNow)
        model.beginEditing(message(5, "old", outgoing: true))
        #expect(await !model.send("new"))
        #expect(model.editTarget != nil && model.alert != nil)
        model.send(.phase(.background, at: now))
        #expect(model.editTarget == nil)
    }

    @Test func tappingAReactionTogglesIt() async {
        let backend = FakeBackend()
        var written = message(5)
        written.isShared = true
        let model = await opened(backend, [written])
        var liked = written
        liked.reactions = [Reaction(emoji: "👍", isMine: true, count: 1)]
        await backend.set(updated: entry(conversation(1), liked))
        await model.react("👍", to: written)?.value
        #expect(model.thread?.messages.first?.reactions.count == 1)
        // The bubble that was tapped may be older than the thread.
        await model.react("👍", to: written)?.value
        #expect(model.react("🙏", to: written) == nil)
        let changes = await backend.calls.filter { if case .change = $0 { true } else { false } }
        #expect(changes == [.change("react @1 5 👍 true"), .change("react @1 5 👍 false")])
    }

    @Test func forwardShowsWhereItWent() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(5)])
        await backend.set(sent: [entry(conversation(2), message(9, "hi", outgoing: true))])
        model.sheet = .forward([5])
        await model.forward([5], to: conversation(2))
        #expect(await backend.calls.contains(.change("forward [5] @1 @2")))
        #expect(model.sheet == nil && model.selection == "@2")
    }

    @Test func notesComeFirstAsATarget() async {
        let notes = Conversation(ref: .notes(1), name: "Notes")
        var closed = conversation(3)
        closed.status = .readOnly
        let backend = FakeBackend(conversations: [conversation(2), notes, closed])
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: now))?.value
        #expect(model.forwardTargets.map(\.id) == ["*1", "@2"])
    }

    @Test func infoIsPurged() async {
        let model = await opened(FakeBackend(), [message(5)])
        model.sheet = .message(5)
        await model.loadMessageInfo(5)
        #expect(model.content.message != nil)
        model.send(.phase(.background, at: now))
        #expect(model.content.message == nil && model.sheet == nil)
    }

    @Test func unreadMarkNeedsItsOwnCommand() async {
        let backend = FakeBackend(conversations: [conversation(1), conversation(2, unread: 3)])
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: now))?.value
        await model.toggleUnread(conversation(1))?.value
        #expect(model.conversations.first { $0.id == "@1" }?.isMarkedUnread == true)
        await model.toggleUnread(model.conversations.first { $0.id == "@1" }!)?.value
        await model.toggleUnread(model.conversations.first { $0.id == "@2" }!)?.value
        #expect(model.conversations.allSatisfy { !$0.isUnread })
        #expect(
            await backend.calls.suffix(3) == [
                .change("unread @1 true"), .change("unread @1 false"), .markRead("@2"),
            ])
        #expect(model.toggleUnread(Conversation(ref: .pending(1), name: "")) == nil)
    }

    @Test func openingAMarkedChatClearsTheMark() async {
        var marked = conversation(1)
        marked.isMarkedUnread = true
        let backend = FakeBackend()
        let model = await opened(backend, chat: marked)
        #expect(await model.settle { model.selected?.isUnread == false })
        #expect(await backend.calls.contains(.change("unread @1 false")))
        #expect(await !backend.calls.contains(.markRead("@1")))
    }

    @Test func muteKeepsTheOtherSettings() async {
        var chat = conversation(1)
        chat.settings = ChatSettings()
        chat.settings?.sendsReceipts = false
        let model = await opened(FakeBackend(), chat: chat)
        await model.toggleMute(chat)?.value
        #expect(model.selected?.isMuted == true && model.selected?.settings?.sendsReceipts == false)
        await model.toggleMute(model.selected!)?.value
        #expect(model.selected?.isMuted == false)
        #expect(model.toggleMute(Conversation(ref: .notes(1), name: "")) == nil)
    }

    @Test func filterIsForgottenWithTheChats() async {
        let model = await opened(FakeBackend())
        model.filter = .groups
        #expect(model.sections.chats.isEmpty && model.conversations.count == 2)
        model.send(.phase(.background, at: now))
        #expect(model.filter == .all)
    }
}

@MainActor
@Suite struct FileModelTests {
    @Test func sentFileBelongsToTheCore() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        await model.attachFile(at: URL(filePath: "/tmp/a.pdf"))
        #expect(model.attachment?.name == "a.pdf")
        #expect(await model.send(""))
        #expect(model.attachment == nil)
        #expect(await !backend.calls.contains(.discard("a.pdf")))
        #expect(await !model.send(""), "Nothing is left to send")
    }

    @Test func refusedFileStaysAndIsDeletedWhenDropped() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        await model.attachFile(at: URL(filePath: "/tmp/a.pdf"))
        await backend.fail(.send("", "@1", nil), with: .featureNotAllowed)
        #expect(await !model.send(""))
        #expect(model.attachment != nil)
        let hold = await backend.hold(.discard("a.pdf"))
        model.select("@2")
        #expect(model.attachment == nil)
        await hold.reached()
        hold.release()
    }

    @Test func photoThatIsReadyAfterAPurgeIsDeleted() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        #expect(model.isStaging)
        model.send(.phase(.background, at: now))
        #expect(!model.isStaging)
        hold.release()
        await attach.value
        #expect(model.attachment == nil && model.alert == nil)
        #expect(await backend.calls.contains(.discard("IMG.jpg")))
    }

    @Test(arguments: [false, true])
    func purgeWhileSendingDeletesOnlyARefusedFile(isRefused: Bool) async {
        let backend = FakeBackend()
        let model = await opened(backend)
        await model.attachFile(at: URL(filePath: "/tmp/a.pdf"))
        if isRefused { await backend.fail(.send("", "@1", nil), with: .network) }
        let hold = await backend.hold(.send("", "@1", nil))
        let send = Task { await model.send("") }
        await hold.reached()
        model.send(.phase(.background, at: now))
        #expect(model.attachment == nil)
        hold.release()
        _ = await send.value
        #expect(await backend.calls.contains(.discard("a.pdf")) == isRefused)
    }

    @Test func unknownServersNeedTheUsersWord() async {
        let backend = FakeBackend()
        let offered = attachment(5, .file(name: "a.jpg"), .offered)
        let model = await opened(backend, [offered])
        await backend.fail(.change("receive 50"), with: .unknownFileServers(["x.example"]))
        await backend.set(
            updated: entry(conversation(1), attachment(5, .file(name: "a.jpg"), .waiting)))
        await model.open(offered)
        #expect(model.approval?.hosts == ["x.example"] && model.alert == nil)
        await model.receive(offered, approvesServers: true)
        #expect(await backend.approvals == [false, true])
        #expect(model.thread?.messages.first?.file?.transfer == .waiting)
        model.send(.phase(.background, at: now))
        #expect(model.approval == nil)
    }

    @Test func lateQuestionAboutServersStaysOutOfAnotherChat() async {
        let backend = FakeBackend()
        let offered = attachment(5, .file(name: "a.jpg"), .offered)
        let model = await opened(backend, [offered])
        await backend.fail(.change("receive 50"), with: .unknownFileServers(["x.example"]))
        let hold = await backend.hold(.change("receive 50"))
        let receive = Task { await model.receive(offered) }
        await hold.reached()
        model.select("@2")
        hold.release()
        await receive.value
        #expect(model.approval == nil && model.alert == nil)
    }

    @Test func leavingAChatDropsItsQuestion() async {
        let backend = FakeBackend()
        let offered = attachment(5, .file(name: "a.jpg"), .offered)
        let model = await opened(backend, [offered])
        await backend.fail(.change("receive 50"), with: .unknownFileServers(["x.example"]))
        await model.receive(offered)
        #expect(model.approval != nil)
        model.select("@2")
        #expect(model.approval == nil)
    }

    @Test func tapOpensCancelsOrGets() async {
        let backend = FakeBackend()
        let model = await opened(backend, [attachment(5)])
        await model.open(attachment(5))
        #expect(model.sheet == .photo(5))
        await model.open(attachment(5, size: MessageFile.photoLimit + 1))
        #expect(model.sheet == .file(5), "Too big for the memory")
        await model.open(attachment(6, .file(name: "a.jpg"), .moving(0.5)))
        #expect(await backend.calls.contains(.change("cancel 60")))
        model.sheet = nil
        await model.open(attachment(7, .video(seconds: 3), .moving(0.5), outgoing: true))
        #expect(model.sheet == .file(7), "Our own file is here while it is sent")
    }

    @Test func previewComesFirstAndAPurgeDropsBoth() async throws {
        let model = await opened(FakeBackend())
        let offered = attachment(5, .photo, .offered, preview: Data("small".utf8))
        await model.loadPicture(for: offered)
        #expect((model.picture(for: 5) as? FakePicture)?.text == "small 1200")
        await model.loadPicture(for: attachment(5, preview: Data("small".utf8)))
        #expect((model.picture(for: 5) as? FakePicture)?.text == "a.jpg 1200")
        await model.loadPicture(for: offered)
        #expect((model.picture(for: 5) as? FakePicture)?.text == "a.jpg 1200")
        model.send(.phase(.background, at: now))
        #expect(model.picture(for: 5) == nil)
    }

    @Test func pictureThatIsReadyAfterAPurgeIsDropped() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        let hold = await backend.hold(.change("contents"))
        let load = Task { await model.loadPicture(for: attachment(5)) }
        await hold.reached()
        model.send(.phase(.background, at: now))
        hold.release()
        await load.value
        #expect(model.picture(for: 5) == nil)
    }

    @Test func shelfKeepsTheNewestPictures() {
        var shelf = PictureShelf()
        for id in 1...Int64(PictureShelf.limit + 1) {
            shelf.add(FakePicture(""), for: id, isPreview: true)
        }
        #expect(shelf.pictures.count == PictureShelf.limit && shelf.pictures[1] == nil)
    }

    @Test func openPhotoIsPurged() async {
        let model = await opened(FakeBackend(), [attachment(5)])
        model.sheet = .photo(5)
        await model.loadPhoto(5)
        #expect(model.content.photo?.data == Data("a.jpg".utf8))
        model.send(.phase(.background, at: now))
        #expect(model.content.photo == nil && model.sheet == nil)
    }

    @Test func decryptedCopyGoesWithItsSheet() async {
        let backend = FakeBackend()
        let model = await opened(backend, [attachment(5)])
        model.sheet = .file(5)
        await model.loadFile(5)
        #expect(model.content.file?.lastPathComponent == "a.jpg")
        let hold = await backend.hold(.removeExport)
        model.sheet = nil
        await hold.reached()
        hold.release()
        #expect(model.content.file == nil)
    }

    @Test func copyThatIsReadyAfterItsSheetIsDeleted() async {
        let backend = FakeBackend()
        let model = await opened(backend, [attachment(5)])
        model.sheet = .file(5)
        let hold = await backend.hold(.change("export"))
        let load = Task { await model.loadFile(5) }
        await hold.reached()
        model.send(.phase(.background, at: now))
        hold.release()
        await load.value
        #expect(model.content.file == nil)
        #expect(await backend.calls.contains(.removeExport))
    }

    /// Nobody waits for this copy any more, so its failure is no news either.
    @Test(arguments: [false, true])
    func failedCopyOfAClosedSheetIsQuiet(isPurged: Bool) async {
        let backend = FakeBackend()
        let model = await opened(backend, [attachment(5)])
        model.sheet = .file(5)
        await backend.fail(.change("export"), with: .unreadableFile)
        let hold = await backend.hold(.change("export"))
        let load = Task { await model.loadFile(5) }
        await hold.reached()
        if isPurged { model.send(.phase(.background, at: now)) } else { model.sheet = nil }
        hold.release()
        await load.value
        #expect(model.alert == nil && model.content.file == nil)
    }
}
