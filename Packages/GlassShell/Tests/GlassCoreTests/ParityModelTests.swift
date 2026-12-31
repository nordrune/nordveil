// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Observation
import Testing

@testable import GlassCore

private let now = ContinuousClock.now

private final class FakePicture: DecodedPicture {}

@MainActor
private func opened(
    _ backend: FakeBackend, _ messages: [Message] = [], _ options: PrivacyOptions = .init(),
    chat: Conversation = conversation(1)
) async -> ShellModel {
    await backend.set(conversations: [chat, conversation(2)])
    await backend.set(options: options)
    await backend.set(
        page: MessagePage(conversation: chat, messages: messages, cursor: nil, hasOlder: false))
    let model = ShellModel(backend: backend, decode: { _, _ in FakePicture() })
    await model.send(.phase(.active, at: now))?.value
    model.select(chat.id)
    _ = await model.settle { model.thread?.isLoading == false }
    return model
}

private func options(_ change: (inout PrivacyOptions) -> Void) -> PrivacyOptions {
    var options = PrivacyOptions()
    change(&options)
    return options
}

private func changes(_ backend: FakeBackend) async -> [String] {
    await backend.calls.compactMap { if case .change(let name) = $0 { name } else { nil } }
}

@MainActor
@Suite struct PrivacyOptionModelTests {
    @Test func optionsAreKnownBeforeAnyChatIsShown() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.fail(.change("privacy"), with: .unreadableReply)
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: now))?.value
        #expect(model.conversations.isEmpty, "Without them the list could show too much")
        guard case .failed = model.stage else { return #expect(Bool(false)) }
    }

    @Test func hiddenPreviewsCannotBeFoundEither() async {
        var chat = conversation(1)
        chat.preview = message(5, "secret word")
        let model = await opened(
            FakeBackend(), [], options { $0.showsPreviews = false }, chat: chat)
        model.query = "secret"
        #expect(model.sections.chats.isEmpty)
        model.query = "Ann"
        #expect(model.sections.chats.count == 2)
        model.query = "secret"
        await model.set(PrivacyOptions())
        #expect(model.sections.chats.count == 1)
    }

    @Test func onlyWrittenLinesAreHidden() {
        var chat = conversation(1)
        #expect(!chat.summaryQuotesMessage)
        chat.preview = message(5)
        #expect(chat.summaryQuotesMessage)
        chat.status = .request(.member)
        #expect(!chat.summaryQuotesMessage)
    }

    @Test func outgoingLinksAreCleanedOnlyWhenAsked() async {
        let link = "https://a.example/?utm_source=1"
        let backend = FakeBackend()
        let model = await opened(backend)
        _ = await model.send(link)
        #expect(model.sharedText(of: message(5, link)) == link)
        await model.set(options { $0.cleansLinks = true })
        _ = await model.send(link)
        #expect(await backend.calls.contains(.send(link, "@1", nil)))
        #expect(await backend.calls.contains(.send("https://a.example/", "@1", nil)))
        #expect(model.sharedText(of: message(5, link)) == "https://a.example/")
    }

    @Test func smallPhotosDownloadWithoutEverApprovingServers() async {
        let backend = FakeBackend()
        let model = await opened(backend, [], options { $0.acceptsPhotos = true })
        await backend.fail(.change("receive 70"), with: .unknownFileServers(["x"]))
        let photo = attachment(7, .photo, .offered)
        model.receive(.newMessages([entry(conversation(1), photo)]))
        model.receive(.newMessages([entry(conversation(1), photo)]))
        for _ in 0..<200 { await Task.yield() }
        #expect(await backend.approvals == [false])
        #expect(model.approval == nil && model.alert == nil, "Nobody asked for it")
        await model.receive(photo)
        #expect(model.approval?.hosts == ["x"], "A tap still asks")
    }

    @Test func onlySmallOfferedMediaIsAccepted() {
        let on = options { $0.acceptsPhotos = true }
        #expect(on.accepts(attachment(1, .photo, .offered, size: 522_240)))
        #expect(!on.accepts(attachment(1, .photo, .offered, size: 522_241)))
        #expect(!on.accepts(attachment(1, .file(name: "a.jpg"), .offered)))
        #expect(on.accepts(attachment(1, .voice(seconds: 3), .offered, size: 522_240)))
        #expect(on.accepts(attachment(1, .video(seconds: 3), .offered, size: 1_047_552)))
        #expect(!on.accepts(attachment(1, .video(seconds: 3), .offered, size: 1_047_553)))
        #expect(!on.accepts(attachment(1, .photo, .done)))
        #expect(!on.accepts(attachment(1, .photo, .offered, outgoing: true)))
        #expect(!PrivacyOptions().accepts(attachment(1, .photo, .offered)))
    }

    @Test func blurredPhotoOpensOnTheSecondTap() async {
        let photo = attachment(5, preview: Data([1]))
        let model = await opened(FakeBackend(), [photo], options { $0.blurRadius = 24 })
        #expect(model.isBlurred(photo))
        await model.open(photo)
        #expect(!model.isBlurred(photo) && model.sheet == nil)
        await model.open(photo)
        #expect(model.sheet == .photo(5))
        model.select("@2")
        model.select("@1")
        #expect(model.isBlurred(photo))
        await model.open(photo)
        model.send(.phase(.background, at: now))
        #expect(model.isBlurred(photo))
    }

    @Test func draftsGoWithTheChatWhenTurnedOff() async {
        let model = await opened(FakeBackend())
        model.drafts = ["@1": "a", "@2": "b"]
        model.select("@2")
        #expect(model.drafts["@1"] == "a")
        await model.set(options { $0.keepsDrafts = false })
        #expect(model.drafts == ["@2": "b"], "The open chat keeps what is in its composer")
        model.select(nil)
        #expect(model.drafts.isEmpty)
    }

    @Test func refusedOptionStaysAsItWas() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        await backend.fail(.change("privacy"), with: .unreadableReply)
        await model.set(options { $0.blurRadius = 48 })
        #expect(model.privacy == PrivacyOptions() && model.alert != nil)
    }
}

@MainActor
@Suite struct ThreadToolTests {
    private func page(_ messages: [Message], cursor: Int64? = nil) -> MessagePage {
        MessagePage(
            conversation: conversation(1), messages: messages, cursor: cursor,
            hasOlder: cursor != nil)
    }

    @Test func searchShowsResultsAndGoesBackToTheChat() async {
        let backend = FakeBackend()
        var chat = conversation(1)
        chat.lastItemID = 6
        let model = await opened(backend, [message(5), message(6)], chat: chat)
        await backend.set(results: page([message(2, "old hit")], cursor: 2), for: "hit")
        model.beginSearch()
        #expect(model.shownThread?.messages.count == 2, "Nothing typed yet")
        await model.find(" hit\n")
        #expect(model.shownThread?.messages.map(\.id) == [2])
        #expect(await changes(backend) == ["search @1 hit"])
        model.receive(.updatedMessages([entry(conversation(1), message(2, "edited"))]))
        #expect(model.shownThread?.messages.first?.copyText == "edited")
        await backend.set(results: page([message(1, "hit")]), for: "hit")
        await model.loadOlderShown()?.value
        #expect(model.shownThread?.messages.map(\.id) == [1, 2])
        #expect(model.loadOlderShown() == nil)
        await model.find("")
        #expect(model.shownThread?.messages.count == 2 && model.search != nil)
        model.endSearch()
        #expect(model.search == nil)
    }

    @Test func lateAnswerToAnOlderSearchIsDropped() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        await backend.set(results: page([message(1)]), for: "a")
        await backend.set(results: page([message(2)]), for: "ab")
        model.beginSearch()
        let hold = await backend.hold(.change("search @1 a"))
        async let first: Void = model.find("a")
        await hold.reached()
        await model.find("ab")
        hold.release()
        await first
        #expect(model.search?.results.messages.map(\.id) == [2])
    }

    @Test func resultsThatMayBeGoneAreNotKept() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(5)])
        await backend.set(results: page([message(2)]), for: "a")
        model.beginSearch()
        await model.find("a")
        model.receive(.stale(.contact(2)))
        #expect(model.search != nil, "Another chat")
        let hold = await backend.hold(.change("search @1 ab"))
        async let late: Void = model.find("ab")
        await hold.reached()
        model.receive(.stale(.contact(1)))
        hold.release()
        await late
        #expect(model.search == nil && model.shownThread?.messages.map(\.id) == [5])
    }

    @Test func resultsArePurged() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        await backend.set(results: page([message(1)]), for: "a")
        model.beginSearch()
        await model.find("a")
        model.send(.phase(.background, at: now))
        #expect(model.search == nil && model.shownThread == nil)
    }

    @Test func pickedMessagesAreForwardedInTheOrderOfTheChat() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(4), message(5), message(6)])
        model.beginPicking(message(6))
        model.togglePick(message(4))
        model.togglePick(message(5))
        model.togglePick(message(5))
        #expect(model.pickedActions?.count == 2 && model.pickedActions?.canForward == true)
        model.forwardPicked()
        #expect(model.sheet == .forward([4, 6]))
        await backend.set(sent: [entry(conversation(2), message(9, outgoing: true))])
        await model.forward([4, 6], to: [conversation(2)])
        #expect(await changes(backend) == ["forward [4, 6] @1 @2"])
        #expect(model.alert?.message == "1 of 2 messages were sent.")
        #expect(model.picked == nil && model.selection == "@2")
    }

    @Test func forwardedMessageShowsAfterANewerOneArrived() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(4)])
        await backend.set(sent: [entry(conversation(1), message(9, outgoing: true))])
        let hold = await backend.hold(.change("forward [4] @1 @1"))
        let forward = Task { await model.forward([4], to: [conversation(1)]) }
        await hold.reached()
        model.receive(.newMessages([entry(conversation(1), message(10))]))
        hold.release()
        await forward.value
        #expect(model.thread?.messages.map(\.id) == [4, 9, 10])
    }

    @Test func copyingSeveralAlsoCleansTheirLinks() async {
        var gone = message(6, "secret")
        gone.isDeleted = true
        let photo = attachment(7)
        let model = await opened(
            FakeBackend(),
            [message(4, "one"), message(5, "https://a.example/?id=1&utm_source=x"), gone, photo],
            options { $0.cleansLinks = true })
        model.beginPicking(photo)
        #expect(model.pickedActions?.canCopy == false)
        model.togglePick(gone)
        model.togglePick(message(5))
        model.togglePick(message(4))
        #expect(model.pickedActions?.copyText == "one\nhttps://a.example/?id=1")
    }

    @Test func oneMissingFileStopsTheForward() async {
        let backend = FakeBackend()
        let waiting = attachment(5, .photo, .offered)
        let model = await opened(backend, [message(4), waiting, attachment(6)])
        model.beginPicking(message(4))
        model.togglePick(waiting)
        #expect(model.pickedActions?.canForward == false, "It was never downloaded")
        model.forwardPicked()
        #expect(model.sheet == nil)
        await backend.loseFiles()
        await model.forward([4, 6], to: [conversation(2)])
        #expect(await changes(backend).isEmpty, "The core would send it without the file")
        #expect(model.alert?.message == ChatFailure.fileRemoved.message)
    }

    @Test func deletingForEveryoneNeedsAllOfThem() async {
        let backend = FakeBackend()
        var mine = message(5, outgoing: true)
        mine.canDeleteForEveryone = true
        let model = await opened(backend, [message(4), mine])
        model.beginPicking(mine)
        #expect(model.pickedActions?.canDeleteForEveryone == true)
        model.togglePick(message(4))
        #expect(model.pickedActions?.canDeleteForEveryone == false)
        #expect(model.deletePicked(forEveryone: true) == nil)
        await model.deletePicked(forEveryone: false)?.value
        #expect(await changes(backend) == ["delete [4, 5] false"])
        #expect(model.thread?.messages.isEmpty == true && model.picked == nil)
    }

    @Test func messageThatIsGoneIsNoLongerPicked() async {
        let model = await opened(FakeBackend(), [message(4), message(5)])
        model.beginPicking(message(4))
        model.receive(.removedMessages([.gone(.contact(1), id: 4)]))
        #expect(model.picked == [] && model.pickedActions?.canForward == false)
        model.select("@2")
        #expect(model.picked == nil)
    }

    @Test func ownerPostsInTheNameOfTheChannel() async {
        func channel(_ role: GroupRole) -> Conversation {
            Conversation(
                ref: .group(1), name: "News",
                group: GroupAccess(
                    role: role, usesRelays: true, mustLeaveBeforeDelete: false, memberCount: 1))
        }
        let backend = FakeBackend()
        let model = await opened(backend, [], chat: channel(.owner))
        _ = await model.send("post")
        #expect(await changes(backend) == ["as group"])
        #expect(!channel(.member).sendsAsGroup && !conversation(1).sendsAsGroup)
    }

    @Test func sharedFileIsDeletedWithItsSheet() async {
        let backend = FakeBackend()
        let model = await opened(backend, [attachment(5, .file(name: "a.pdf")), attachment(6)])
        model.sheet = .share(5)
        await model.loadShared(5)
        #expect(model.content.file != nil && model.content.photo == nil)
        model.sheet = .share(6)
        await model.loadShared(6)
        #expect(model.content.file == nil && model.content.photo != nil)
        for _ in 0..<100 { await Task.yield() }
        #expect(await backend.calls.contains(.removeExport))
    }
}

@MainActor
@Suite struct TagModelTests {
    private func rig() async -> (ShellModel, FakeBackend) {
        let backend = FakeBackend()
        await backend.set(tags: [ChatTag(id: 1, text: "A"), ChatTag(id: 2, emoji: "🏔", text: "B")])
        var chat = conversation(1)
        chat.tags = [1]
        return (await opened(backend, chat: chat), backend)
    }

    @Test func tagIsAFilter() async {
        let (model, _) = await rig()
        #expect(model.tags.count == 2)
        model.filter = .tag(1)
        #expect(model.sections.chats.map(\.id) == ["@1"])
        #expect(ChatList.Filter.tag(2).title(among: model.tags) == "🏔 B")
        await model.deleteTag(1)
        #expect(model.filter == .all && model.tags.map(\.id) == [2])
        #expect(model.conversations.allSatisfy { $0.tags.isEmpty })
        model.send(.phase(.background, at: now))
        #expect(model.tags.isEmpty)
    }

    @Test func newTagGoesToTheChatItWasMadeFor() async {
        let (model, backend) = await rig()
        let chat = model.conversations.first { $0.id == "@1" }!
        #expect(await model.save(.init(emoji: "🏖️x", text: " C\n"), as: nil, for: chat))
        #expect(await changes(backend) == ["create tag C", "tags @1 [1, 9]"])
        #expect(model.conversations.first { $0.id == "@1" }?.tags == [1, 9])
        #expect(model.tags.last?.emoji == "🏖️")
    }

    @Test func namesAndEmojisAreUnique() async {
        let (model, _) = await rig()
        #expect(await !model.save(.init(text: "A"), as: nil))
        #expect(await !model.save(.init(emoji: "🏔", text: "C"), as: nil))
        #expect(await !model.save(.init(text: "  "), as: nil))
        #expect(await model.save(.init(emoji: "🏔", text: "New"), as: 2))
        #expect(model.tags.last == ChatTag(id: 2, emoji: "🏔", text: "New"))
    }

    @Test func refusedOrderGoesBack() async {
        let (model, backend) = await rig()
        await model.moveTags(from: [0], to: 2)
        #expect(model.tags.map(\.id) == [2, 1])
        await backend.fail(.change("reorder [1, 2]"), with: .notPossibleNow)
        await model.moveTags(from: [1], to: 0)
        #expect(model.tags.map(\.id) == [2, 1] && model.alert != nil)
    }
}

@MainActor
@Suite struct ChatDataModelTests {
    @Test func deletingAllFilesForgetsPicturesToo() async {
        let backend = FakeBackend()
        let model = await opened(backend, [attachment(5)])
        await model.loadPicture(for: attachment(5))
        #expect(model.picture(for: 5) != nil)
        await model.attachFile(at: URL(filePath: "/a.pdf"))
        await model.loadLocalData()
        #expect(model.content.usage?.count == 2 && model.content.retention == 0)
        await model.removeAllFiles()
        #expect(model.content.usage?.count == 0)
        #expect(model.picture(for: 5) == nil && model.attachment == nil)
    }

    @Test func retentionReadsTheChatAgain() async {
        let backend = FakeBackend()
        let model = await opened(backend, [message(5)])
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [], cursor: nil, hasOlder: false))
        await model.setRetention(86_400)
        #expect(await model.settle { model.thread?.messages.isEmpty == true })
        #expect(model.content.retention == 86_400)
        await model.setRetention(nil, for: conversation(1))
        #expect(await changes(backend) == ["retention 86400", "retention @1 default"])
    }

    @Test func subscriptionsAreNotReadWhileCovered() async {
        let model = await opened(FakeBackend())
        await model.refreshSubscriptions()
        #expect(model.subscriptions?.health == .partial && model.subscriptions?.share == 0.75)
        model.send(.phase(.background, at: now))
        await model.refreshSubscriptions()
        #expect(model.subscriptions == nil)
    }

    @Test func avatarsAreDecodedOnceAndPurged() async {
        let model = await opened(FakeBackend())
        let image = ProfileImage("data:image/png;base64,AAAA")!
        await model.loadAvatar(image)
        let first = model.avatar(for: image)
        await model.loadAvatar(ProfileImage(image.uri)!)
        #expect(first != nil && model.avatar(for: image) === first)
        model.send(.phase(.background, at: now))
        #expect(model.avatar(for: image) == nil)
        #expect(ProfileImage("https://a.example/a.png") == nil && ProfileImage(nil) == nil)
    }

    @Test func avatarShelfIsCapped() {
        var shelf = AvatarShelf()
        let images = (0...AvatarShelf.limit).map { ProfileImage("data:image/png;base64,\($0)")! }
        images.forEach { shelf.add(FakePicture(), for: $0) }
        #expect(shelf.pictures.count == AvatarShelf.limit && shelf.pictures[images[0]] == nil)
    }

    @Test func pictureIsSetAndRemoved() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        await model.setImage { Data([1]) }
        #expect(model.profile?.image != nil)
        await model.setImage(nil)
        #expect(model.profile?.image == nil)
        await model.setImage({ Data([1]) }, group: 5)
        #expect(await changes(backend) == ["image new", "image none", "group image new"])
    }

    @Test func newChannelWaitsForItsRelays() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        model.sheet = .newChannel
        await model.createChannel(name: "News")
        #expect(model.content.channel?.relays.first?.state == .connecting)
        await backend.set(relays: [ChannelRelay(id: 1, name: "R", state: .active)])
        // Reads the value once after the change is announced, like a view does.
        let hold = await backend.hold(.change("relays"))
        let (shown, show) = AsyncStream<ChannelRelay.State?>.makeStream()
        withObservationTracking {
            _ = model.content.channel
        } onChange: {
            Task { @MainActor in show.yield(model.content.channel?.relays.first?.state) }
        }
        let following = Task { await model.followRelays(every: .zero) }
        await hold.reached()
        for _ in 0..<100 { await Task.yield() }
        hold.release()
        var first: ChannelRelay.State??
        for await state in shown {
            first = state
            break
        }
        #expect(first == .active)
        await following.value
        model.openChannel()
        #expect(model.sheet == nil && model.selection == "#8")
    }
}

@MainActor
@Suite struct QueriedLinkTests {
    @Test(arguments: [
        ("simplex:/contact#/?v=2", true), ("look https://simplex.chat/invitation#/?v=2", true),
        ("https://smp11.example/a#key", true), ("https://smp11.example/a#", false),
        ("https://a.example/page#part", false), ("https://a.example/a", false), ("Ann", false),
    ])
    func onlyConnectionLinksAreOffered(text: String, isLink: Bool) {
        #expect((ConnectLink(searching: text) != nil) == isLink)
    }

    @Test func linkInTheSearchFieldOpensTheOffer() async {
        let model = await opened(FakeBackend())
        model.query = "https://smp11.example/a#key"
        #expect(model.queriedLink != nil && model.gap == nil)
        await model.openQueriedLink()
        #expect(model.sheet == .connect && model.content.offer != nil && model.query.isEmpty)
    }

    @Test func contactsAreSortedAndHideBehindALink() async {
        let model = await opened(FakeBackend(), chat: conversation(1, "zoe"))
        #expect(model.contacts(matching: "").map(\.name) == ["Ann", "zoe"])
        #expect(model.contacts(matching: "ZO").map(\.name) == ["zoe"])
        #expect(model.contacts(matching: "simplex:/contact#/?v=2").isEmpty)
    }
}
