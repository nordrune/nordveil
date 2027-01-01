// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let start = ContinuousClock.now
private let png = PasteType("public.png", supertypes: ["public.image"], extensions: ["png"])
private let movie = PasteType(
    "com.apple.quicktime-movie", supertypes: ["public.movie"], extensions: ["mov"])
private let pdf = PasteType("com.adobe.pdf", supertypes: ["public.data"], extensions: ["pdf"])
private let link = PasteType("public.url", supertypes: ["public.data"])
private let words = PasteType("public.utf8-plain-text", supertypes: ["public.data"])

private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
}

@Suite struct ShareRuleTests {
    @Test func addressNamesOneShareAndNothingElse() throws {
        let id = UUID()
        #expect(ShareHandoff.id(in: ShareHandoff.url(for: id)) == id)
        #expect(ShareHandoff.url(for: id).absoluteString.hasPrefix("nordveil://share/"))
        for text in [
            "nordveil://share/", "nordveil://share/x", "nordveil://chat/\(id)",
            "https://share/\(id)", "nordveil:share/\(id)", "nordveil://share/\(id)/x",
            "nordveil://share/\(id)?text=a", "nordveil://share/\(id)#a",
            "nordveil://me@share/\(id)", "nordveil://share:1/\(id)", "nordveil://share/../\(id)",
        ] {
            #expect(ShareHandoff.id(in: try #require(URL(string: text))) == nil, "\(text)")
        }
    }

    @Test func planFollowsTheOrderAndSkipsUnknownKinds() {
        let plan = SharePlan([[png], [words], [PasteType("x.unknown")], [link], [pdf], [movie]])
        #expect(plan.skipped == 1)
        let kinds: [PasteSource.Kind?] = plan.parts.map {
            if case .attachment(let source) = $0 { source.kind } else { nil }
        }
        #expect(kinds == [.image, nil, nil, .file, .video])
        #expect(plan.parts[1] == .text(1) && plan.parts[2] == .text(3))
        if case .attachment(let source) = plan.parts[4] { #expect(source.item == 5) }
    }

    @Test func planTakesTenAttachmentsAndTheText() {
        let plan = SharePlan(Array(repeating: [png], count: 12) + [[words]])
        #expect(plan.parts.count == 11 && plan.skipped == 2 && plan.parts.last == .text(12))
    }

    @Test(arguments: [
        (["a", "b"], "a\nb"), ([" a ", "", "a"], "a"),
        (["https://a.example", "See https://a.example"], "See https://a.example"),
        (["See https://a.example", "https://a.example"], "See https://a.example"),
        ([" ", "\n"], nil), ([], nil),
    ])
    func textsBecomeOne(texts: [String], expected: String?) {
        #expect(SharePlan.joined(texts) == expected)
    }

    @Test func summaryCounts() {
        func item(_ kind: PendingShare.Kind, _ name: String) -> PendingShare.Item {
            PendingShare.Item(kind: kind, name: name)
        }
        #expect(PendingShare(text: "a", items: []).summary == "Text")
        let share = PendingShare(
            text: "a", items: [item(.photo, "a"), item(.photo, "b"), item(.file, "c")])
        #expect(share.summary == ["2 photos", "1 file", "text"].formatted())
    }
}

/// A store in a folder of its own, and files as other apps lend them.
private struct Place {
    let root = URL.temporaryDirectory.appending(path: "share-\(UUID().uuidString)")
    var store: PendingShareStore {
        PendingShareStore(root: root.appending(path: "PendingShare"), protection: nil)
    }
    var captures: TemporaryExports {
        TemporaryExports(root: root.appending(path: "capture"), protection: nil)
    }
    func folder(_ id: UUID) -> URL { root.appending(path: "PendingShare/\(id.uuidString)") }

    func lent(_ text: String) throws -> URL {
        let file = root.appending(path: "lent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    func stage(
        text: String? = nil, _ files: [(PendingShare.Kind, String)] = [], skipped: Int = 0
    ) throws -> UUID {
        let id = try store.begin()
        let items = try files.map { kind, name in
            PendingShare.Item(kind: kind, name: try store.keep(lent(name), name: name, in: id))
        }
        try store.finish(id, PendingShare(text: text, items: items, skipped: skipped))
        return id
    }

    func clean() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct PendingShareStoreTests {
    @Test func shareComesBackAsItWas() throws {
        let place = Place()
        defer { place.clean() }
        let id = try place.stage(
            text: "hi", [(.photo, "a.jpg"), (.photo, "a.jpg"), (.file, "../x/b.pdf")], skipped: 2)
        let share = try place.store.read(id)
        #expect(share.items.map(\.name) == ["a.jpg", "a_1.jpg", "b.pdf"])
        #expect(share.text == "hi" && share.skipped == 2)
        let target = place.root.appending(path: "taken")
        try Data().write(to: target)
        try place.store.move(share.items[2], of: id, to: target)
        #expect(try Data(contentsOf: target) == Data("../x/b.pdf".utf8))
        place.store.remove(id)
        #expect(!exists(place.folder(id)))
    }

    @Test func incompleteAndForgedSharesAreRefused() throws {
        let place = Place()
        defer { place.clean() }
        let open = try place.store.begin()
        #expect(throws: (any Error).self) { try place.store.read(open) }
        #expect(throws: (any Error).self) { try place.store.read(UUID()) }
        #expect(place.store.newest(at: .now) == nil, "Its manifest comes last")
        #expect(throws: (any Error).self) {
            try place.store.finish(open, PendingShare(text: nil, items: []))
        }
        func forge(_ json: String) throws {
            try Data(json.utf8).write(to: place.folder(open).appending(path: "share.json"))
        }
        for json in [
            #"{"version":2,"text":"a","items":[],"skipped":0}"#,
            #"{"version":1,"items":[{"kind":"file","name":"../share.json"}],"skipped":0}"#,
            #"{"version":1,"items":[{"kind":"file","name":"missing"}],"skipped":0}"#,
            "{",
        ] {
            try forge(json)
            #expect(throws: (any Error).self, "\(json)") { try place.store.read(open) }
        }
        let secret = try place.lent("secret")
        try FileManager.default.createSymbolicLink(
            at: place.folder(open).appending(path: "files/link"), withDestinationURL: secret)
        try forge(#"{"version":1,"items":[{"kind":"file","name":"link"}],"skipped":0}"#)
        #expect(throws: (any Error).self) { try place.store.read(open) }
    }

    @Test func limitsHold() {
        let many = (0...PendingShare.limit).map { PendingShare.Item(kind: .file, name: "\($0)") }
        #expect(!PendingShare(text: nil, items: many).isValid)
        #expect(PendingShare(text: nil, items: many.dropLast()).isValid)
        let long = String(repeating: "a", count: PendingShare.textLimit)
        #expect(PendingShare(text: long, items: []).isValid)
        #expect(!PendingShare(text: long + "a", items: []).isValid)
    }

    @Test func foldersAreNotFiles() throws {
        let place = Place()
        defer { place.clean() }
        let id = try place.store.begin()
        #expect(throws: (any Error).self) { try place.store.keep(place.root, name: "a", in: id) }
    }

    @Test func sweepTakesOnlyOldOnes() throws {
        let place = Place()
        defer { place.clean() }
        let (complete, open) = (try place.stage(text: "a"), try place.store.begin())
        place.store.sweep(at: .now)
        #expect(exists(place.folder(complete)) && exists(place.folder(open)))
        #expect(place.store.newest(at: .now) == complete)
        let later = Date.now.addingTimeInterval(PendingShareStore.lifetime + 60)
        #expect(place.store.newest(at: later) == nil)
        place.store.sweep(at: later)
        #expect(!exists(place.folder(complete)) && !exists(place.folder(open)))
    }

    @Test func clockThatWentBackKeepsNothing() throws {
        let place = Place()
        defer { place.clean() }
        let id = try place.stage(text: "a")
        place.store.sweep(at: .now.addingTimeInterval(-PendingShareStore.lifetime - 60))
        #expect(!exists(place.folder(id)))
    }
}

@MainActor
@Suite struct ShareModelTests {
    private func model(
        _ place: Place, _ backend: FakeBackend, isLocked: Bool = false,
        authenticate: @escaping ShellModel.Authenticate = { true }
    ) async -> ShellModel {
        await backend.set(captures: place.captures)
        return ShellModel(
            isCoreLinked: true, requiresAuthentication: isLocked, shares: place.store,
            backend: backend, authenticate: authenticate, images: FakeImages())
    }

    private var chats: [Conversation] {
        var noFiles = conversation(2, "Bo")
        noFiles.canSendFiles = false
        var closed = conversation(3, "Cleo")
        closed.status = .readOnly
        return [conversation(1, "Ann"), noFiles, closed]
    }

    private func deliver(_ model: ShellModel, to chat: Conversation) async {
        await model.deliverShare(to: chat) { file, kind in
            switch kind {
            case .photo: .photo(try Data(contentsOf: file))
            case .video: .video(file)
            case .file: .file(file)
            }
        } convert: { raw, _ in
            VideoClip(frame: try Data(contentsOf: raw), seconds: 3)
        }
    }

    private func isGone(_ folder: URL) async -> Bool {
        // sleep-ok: bounded poll, the file system reports no deletion
        for _ in 0..<5_000 where exists(folder) { try? await Task.sleep(for: .milliseconds(1)) }
        return !exists(folder)
    }

    @Test func shareWaitsForFaceID() async throws {
        let place = Place()
        defer { place.clean() }
        let id = try place.stage(text: "hi")
        let answer = Hold()
        let model = await model(
            place, FakeBackend(conversations: chats), isLocked: true,
            authenticate: {
                await answer.pass()
                return true
            })
        model.open(ShareHandoff.url(for: id))
        let unlock = model.send(.phase(.active, at: start))
        await answer.reached()
        #expect(model.sheet == nil && model.content.share == nil)
        answer.release()
        await unlock?.value
        #expect(await model.settle { model.content.share != nil })
        #expect(model.sheet == .incomingShare && model.content.share?.share.text == "hi")
    }

    @Test func onlyChatsThatTakeAllOfItAreOffered() async throws {
        let place = Place()
        defer { place.clean() }
        let model = await model(place, FakeBackend(conversations: chats))
        await model.send(.phase(.active, at: start))?.value
        model.open(ShareHandoff.url(for: try place.stage(text: "hi")))
        #expect(await model.settle { model.content.share != nil })
        #expect(Set(model.shareTargets.map(\.id)) == ["@1", "@2"])
        model.open(ShareHandoff.url(for: try place.stage([(.file, "a.pdf")])))
        #expect(await model.settle { model.content.share?.share.needsFiles == true })
        #expect(model.shareTargets.map(\.id) == ["@1"])
    }

    @Test func everythingWaitsInTheComposerOfTheChat() async throws {
        let place = Place()
        defer { place.clean() }
        let backend = FakeBackend(conversations: chats)
        let model = await model(place, backend)
        await model.send(.phase(.active, at: start))?.value
        model.drafts["@1"] = "before"
        let id = try place.stage(
            text: "https://a.example/?id=1&utm_source=x",
            [(.photo, "a.jpg"), (.video, "b.mov"), (.file, "c.pdf")])
        model.open(ShareHandoff.url(for: id))
        #expect(await model.settle { model.content.share != nil })
        let resets = model.draftResets
        await deliver(model, to: conversation(1))
        #expect(model.selection == "@1" && model.sheet == nil && model.alert == nil)
        #expect(model.drafts["@1"] == "before\nhttps://a.example/?id=1&utm_source=x")
        #expect(model.draftResets == resets + 1, "The open composer reads it again")
        #expect(model.attachments.count == 3)
        #expect(await model.settle { !model.isStaging })
        #expect(model.attachments.compactMap(\.file?.attachment).count == 3)
        #expect(model.attachments.map(\.kind).first == .photo)
        #expect(await isGone(place.folder(id)))
        let sent = await backend.calls.contains { if case .send = $0 { true } else { false } }
        #expect(!sent, "The user has the last word")
        let left =
            FileManager.default.enumerator(
                atPath: place.root.appending(path: "capture").path(percentEncoded: false))?
            .compactMap { ($0 as? String)?.split(separator: "/").last.map(String.init) } ?? []
        #expect(
            Set(left).isDisjoint(with: ["a.jpg", "b.mov", "c.pdf"]),
            "The copies are encrypted now, but found \(left)")
    }

    @Test(arguments: [
        (false, "https://a.example/?id=1&utm_source=x&fbclid=y"), (true, "https://a.example/?id=1"),
    ])
    func trackersGoOnlyWhenTheSettingIsOn(cleansLinks: Bool, expected: String) async throws {
        let place = Place()
        defer { place.clean() }
        let model = await model(place, FakeBackend(conversations: chats))
        await model.send(.phase(.active, at: start))?.value
        if cleansLinks {
            var options = model.privacy
            options.cleansLinks = true
            await model.set(options)
        }
        let id = try place.stage(text: "https://a.example/?id=1&utm_source=x&fbclid=y")
        model.open(ShareHandoff.url(for: id))
        #expect(await model.settle { model.content.share != nil })
        await deliver(model, to: conversation(1))
        #expect(model.drafts["@1"] == expected)
    }

    @Test func whatDoesNotFitIsToldAndDeleted() async throws {
        let place = Place()
        defer { place.clean() }
        let model = await model(place, FakeBackend(conversations: chats))
        await model.send(.phase(.active, at: start))?.value
        model.select("@1")
        await model.attach((0..<8).map { _ in .photo { Data("x".utf8) } }).value
        let id = try place.stage((0..<4).map { (.file, "\($0).pdf") })
        model.open(ShareHandoff.url(for: id))
        #expect(await model.settle { model.content.share != nil })
        await deliver(model, to: conversation(1))
        #expect(model.attachments.count == 10)
        #expect(model.alert?.title == "Not everything was attached")
        #expect(await isGone(place.folder(id)))
    }

    @Test func closingTheSheetDeletesTheShare() async throws {
        let place = Place()
        defer { place.clean() }
        let model = await model(place, FakeBackend(conversations: chats))
        await model.send(.phase(.active, at: start))?.value
        let id = try place.stage([(.file, "a.pdf")])
        model.open(ShareHandoff.url(for: id))
        #expect(await model.settle { model.content.share != nil })
        model.sheet = nil
        #expect(await isGone(place.folder(id)))
        await deliver(model, to: conversation(1))
        #expect(model.attachments.isEmpty)
    }

    @Test(arguments: [false, true])
    func purgeDeletesTheShare(isShown: Bool) async throws {
        let place = Place()
        defer { place.clean() }
        let model = await model(place, FakeBackend(conversations: chats))
        if isShown { await model.send(.phase(.active, at: start))?.value }
        let id = try place.stage(text: "hi")
        model.open(ShareHandoff.url(for: id))
        if isShown { #expect(await model.settle { model.content.share != nil }) }
        model.send(.phase(.background, at: start))
        #expect(model.content.share == nil && model.awaitedShare == nil && model.sheet == nil)
        #expect(await isGone(place.folder(id)))
    }

    /// iOS may not let the extension open the app, and then the user does it.
    @Test func shareIsFoundWithoutItsAddress() async throws {
        let place = Place()
        defer { place.clean() }
        let id = try place.stage(text: "hi")
        let model = await model(place, FakeBackend(conversations: chats))
        await model.send(.phase(.active, at: start))?.value
        #expect(await model.settle { model.content.share != nil })
        await deliver(model, to: conversation(2))
        #expect(model.drafts["@2"] == "hi")
        model.open(ShareHandoff.url(for: id))
        #expect(model.awaitedShare == nil && model.alert == nil, "The address came late")
    }

    @Test func purgeDropsAShareThatIsStillLookedFor() async throws {
        let place = Place()
        defer { place.clean() }
        let model = await model(place, FakeBackend(conversations: chats))
        await model.send(.phase(.active, at: start))?.value
        let id = try place.stage(text: "hi")
        let search = model.lookForShare()
        model.send(.phase(.background, at: start))
        await search?.value
        #expect(model.awaitedShare == nil && model.knownShares.isEmpty)
        #expect(exists(place.folder(id)), "The next load finds it")
        await model.send(.phase(.active, at: start))?.value
        #expect(await model.settle { model.content.share?.id == id })
    }

    @Test func unknownAddressShowsOnlyAProblem() async throws {
        let place = Place()
        defer { place.clean() }
        let model = await model(place, FakeBackend(conversations: chats))
        await model.send(.phase(.active, at: start))?.value
        model.open(try #require(URL(string: "nordveil://share/x")))
        #expect(model.alert == nil)
        model.open(ShareHandoff.url(for: UUID()))
        #expect(await model.settle { model.alert != nil })
        #expect(model.alert?.message == ChatFailure.shareGone.message && model.sheet == nil)
    }
}
