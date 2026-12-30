// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let now = ContinuousClock.now

@MainActor
private func loaded(
    _ backend: FakeBackend, authenticate: @escaping ShellModel.Authenticate = { true }
) async -> ShellModel {
    let model = ShellModel(backend: backend, authenticate: authenticate)
    await model.send(.phase(.active, at: now))?.value
    return model
}

private let work = ChatProfile(userID: 2, displayName: "work", isActive: false)

@MainActor
@Suite struct SettingsShellTests {
    /// The core sends no event for this, and the badge must never outlive the verification.
    @Test(arguments: [false, true])
    func verificationReachesTheChatList(closesSheet: Bool) async {
        let backend = FakeBackend(conversations: [conversation(1)])
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: .now))?.value
        func isVerified() -> Bool? { model.conversations.first?.isVerified }
        model.sheet = .contact(1)
        await backend.set(
            contact: ContactDetails(name: "Ann", identity: .profile("me"), isVerified: true))
        await model.loadSecurityCode(1)
        #expect(isVerified() == true)
        await backend.set(contact: FakeBackend.friend)
        await model.loadSecurityCode(1)
        #expect(isVerified() == false, "The code changed, so the core forgot it")
        let hold = await backend.hold(.change("verify 11 22"))
        await backend.set(
            contact: ContactDetails(name: "Ann", identity: .profile("me"), isVerified: true))
        async let verifying: Void = model.setVerified(true, contact: 1)
        await hold.reached()
        if closesSheet { model.sheet = nil }
        hold.release()
        await verifying
        #expect(isVerified() == true)
    }

    @Test func switchingLeavesNothingOfTheOldProfile() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.add(profile: work)
        let model = await loaded(backend)
        model.sheet = .settings
        model.select("@1")
        model.replyTarget = message(1)
        model.query = "a"
        await backend.set(conversations: [conversation(2, "Bo")])
        await model.switchProfile(to: 2)
        #expect(model.profile?.userID == 2 && model.stage == .ready)
        #expect(model.conversations.map(\.id) == ["@2"])
        #expect(model.selection == nil && model.thread == nil && model.replyTarget == nil)
        #expect(model.query.isEmpty && model.sheet == nil && !model.isWorking)
    }

    @Test func lateAnswerForTheOldProfileIsDropped() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.add(profile: work)
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [message(3)], cursor: 3, hasOlder: false))
        let model = await loaded(backend)
        let hold = await backend.hold(.page("@1", nil))
        model.select("@1")
        await hold.reached()
        await model.switchProfile(to: 2)
        hold.release()
        for _ in 0..<100 { await Task.yield() }
        #expect(model.thread == nil && model.alert == nil)
    }

    @Test func newsOfOtherProfilesStaysOutOfTheList() async {
        let model = await loaded(FakeBackend(conversations: [conversation(1)]))
        let news = ChatEvent.newMessages([entry(conversation(8), message(10, "secret"))])
        model.receive(CoreEvent(userID: 2, event: news))
        #expect(model.conversations.map(\.id) == ["@1"])
        model.receive(CoreEvent(userID: 1, event: news))
        #expect(model.conversations.count == 2)
    }

    @Test func failedSwitchKeepsTheProfile() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.add(profile: work)
        await backend.fail(.switchProfile(2), with: .network)
        let model = await loaded(backend)
        model.sheet = .settings
        await model.switchProfile(to: 2)
        #expect(model.profile?.userID == 1 && model.sheet == .settings && !model.isWorking)
        #expect(model.alert?.message == ChatFailure.network.message)
    }

    @Test func activeProfileIsDeletedAfterMovingToAnother() async {
        let backend = FakeBackend()
        await backend.add(profile: work)
        let model = await loaded(backend)
        model.sheet = .settings
        await model.loadProfiles()
        #expect(model.content.profiles.count == 2)
        await model.deleteProfile(1)
        let steps = await backend.calls.filter {
            [.switchProfile(2), .deleteProfile(1)].contains($0)
        }
        #expect(steps == [.switchProfile(2), .deleteProfile(1)])
        #expect(model.profile?.userID == 2 && model.stage == .ready)
        #expect(model.content.profiles.map(\.userID) == [2])
    }

    @Test func deletingTheLastProfileAsksForANewOne() async throws {
        let backend = FakeBackend(conversations: [conversation(1)])
        let model = await loaded(backend)
        model.sheet = .settings
        await model.deleteProfile(1)
        #expect(model.stage == .needsProfile && model.profile == nil && model.sheet == nil)
        #expect(model.conversations.isEmpty && model.alert == nil)
        await backend.set(conversations: [])
        try await model.createProfile(displayName: "new", fullName: "")
        #expect(model.stage == .ready && model.profile?.displayName == "new")
    }

    @Test func anotherProfileStartsWithItsOwnList() async throws {
        let backend = FakeBackend(conversations: [conversation(1)])
        let model = await loaded(backend)
        model.sheet = .settings
        await backend.set(conversations: [])
        try await model.createProfile(displayName: "work", fullName: "")
        #expect(model.profile?.userID == 2 && model.conversations.isEmpty && model.sheet == nil)
    }

    @Test func renamingUpdatesTheProfileInPlace() async throws {
        let model = await loaded(FakeBackend())
        try await model.rename(ProfileNames(displayName: "Neo", bio: "hi"))
        #expect(model.profile?.displayName == "Neo" && model.profile?.bio == "hi")
    }

    @Test(arguments: [true, false])
    func chosenNameReachesTheBackend(incognito: Bool) async {
        let backend = FakeBackend(conversations: [conversation(1)])
        let model = await loaded(backend)
        var request = conversation(3)
        request.status = .request(.contact(4))
        #expect(request.canChooseIdentity)
        await model.accept(request, incognito: incognito).value
        model.sheet = .connect
        await model.createInvitation(incognito: incognito)
        #expect(model.invitation?.isIncognito == incognito)
        if let link = model.invitation { await model.setIncognito(!incognito, for: link)?.value }
        #expect(model.invitation?.isIncognito == !incognito)
        await model.lookUp("https://smp.example/a#k")
        await model.connect(incognito: incognito)
        let calls = await backend.calls
        #expect(calls.contains(.accept("@3", incognito: incognito)))
        #expect(calls.contains(.change("incognito 9 \(!incognito)")))
        #expect(calls.contains(.connect(incognito: incognito)))
    }

    @Test func incognitoGroupInvitesNobody() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        let model = await loaded(backend)
        await model.createGroup(name: "Crew", inviting: ["@1"], incognito: true)
        #expect(await backend.calls.contains(.createGroup(incognito: true)))
        #expect(await !backend.calls.contains(.invite(1)))
    }

    @Test func contactsWhoKnowARandomNameCannotBeInvited() async {
        var hidden = conversation(2)
        hidden.isIncognito = true
        let model = await loaded(FakeBackend(conversations: [conversation(1), hidden]))
        #expect(model.contacts.map(\.id) == ["@1"])
    }

    @Test func refusedIncognitoAnswerSaysWhy() async {
        var request = conversation(1)
        request.status = .request(.contact(4))
        let backend = FakeBackend(conversations: [request])
        await backend.fail(.accept("@1", incognito: true), with: .incognitoNotAllowed)
        let model = await loaded(backend)
        await model.accept(request, incognito: true).value
        #expect(model.alert?.message == ChatFailure.incognitoNotAllowed.message)
        #expect(model.sections.requests.map(\.id) == ["@1"])
    }

    @Test func mutingShowsInTheList() async throws {
        let model = await loaded(FakeBackend(conversations: [conversation(1)]))
        model.sheet = .contact(1)
        await model.loadContact(1)
        var settings = try #require(model.content.contact?.settings)
        settings.alerts = .none
        await model.set(settings, for: conversation(1))
        #expect(model.conversations.first?.isMuted == true)
    }

    @Test func clearedChatReadsItsMessagesAgain() async {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [message(3)], cursor: 3, hasOlder: false))
        let model = await loaded(backend)
        model.select("@1")
        #expect(await model.settle { model.thread?.messages.count == 1 })
        await backend.set(
            page: MessagePage(
                conversation: conversation(1), messages: [], cursor: nil, hasOlder: false))
        await model.clear(conversation(1))
        #expect(await model.settle { model.thread?.isLoading == false })
        #expect(model.thread?.messages.isEmpty == true)
        #expect(await backend.calls.contains(.change("clear @1")))
    }

    @Test func onlyTheShownCodeIsVerified() async {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .contact(1)
        await model.loadSecurityCode(1)
        await model.setVerified(true, contact: 1)
        await model.setVerified(false, contact: 1)
        #expect(await backend.calls.suffix(2) == [.change("verify 11 22"), .change("verify ")])
        #expect(model.alert == nil)
    }

    @Test func groupSheetLoadsAndChangesMembers() async throws {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .group(5)
        await model.loadGroup(5)
        let bo = try #require(model.content.members.first)
        #expect(model.content.group?.names.displayName == "Crew" && model.content.groupLink == nil)
        await model.setRole(.admin, member: bo, group: 5)
        await model.block(true, member: bo, group: 5)
        await model.remove(bo, group: 5)
        #expect(
            await backend.calls.suffix(3) == [
                .change("role 3 admin"), .change("block 3 true"), .change("remove 3"),
            ])
        await model.createLink(for: 5)
        await model.setLinkRole(.observer, group: 5)
        #expect(model.content.groupLink?.role == .observer)
        await model.deleteLink(of: 5)
        #expect(model.content.groupLink == nil)
        await model.message(bo, group: 5)
        #expect(model.selection == "@7" && model.sheet == nil)
    }

    @Test func backupNeedsTheOwnerAndIsRemovedWithTheSheet() async {
        let backend = FakeBackend()
        let refused = await loaded(backend, authenticate: { false })
        await refused.exportArchive()
        #expect(refused.content.archive == nil && refused.alert != nil)
        #expect(await !backend.calls.contains(.exportArchive))

        let model = await loaded(backend)
        model.sheet = .settings
        await model.exportArchive()
        #expect(model.content.archive != nil)
        model.send(.phase(.background, at: now))
        #expect(model.content.archive == nil)
        for _ in 0..<100 { await Task.yield() }
        #expect(await backend.calls.contains(.removeArchive))
    }

    @Test func savedNetworkIsShown() async {
        let backend = FakeBackend()
        let model = await loaded(backend)
        await model.loadNetwork()
        var network = model.content.network ?? NetworkConfig()
        network.privateRouting = .unknown
        #expect(await model.set(network))
        #expect(model.content.network?.privateRouting == .unknown)
        await backend.fail(.change("network"), with: .network)
        #expect(await !model.set(NetworkConfig()))
        #expect(model.content.network?.privateRouting == .unknown)
    }

    // MARK: What outlives a sheet

    @Test func draftsDoNotFollowIntoAnotherProfile() async throws {
        let backend = FakeBackend(conversations: [conversation(1)])
        await backend.add(profile: work)
        let model = await loaded(backend)
        model.drafts = ["@1": "for Ann only"]
        model.send(.phase(.background, at: now))
        await model.send(.phase(.active, at: now))?.value
        #expect(model.drafts["@1"] == "for Ann only", "A purge keeps them")
        await model.switchProfile(to: 2)
        #expect(model.drafts.isEmpty)
    }

    @Test func profilesStayLockedUntilTheActiveOneIsGone() async {
        let backend = FakeBackend()
        await backend.add(profile: work)
        let model = await loaded(backend)
        model.sheet = .settings
        let hold = await backend.hold(.deleteProfile(1))
        let deletion = Task { await model.deleteProfile(1) }
        await hold.reached()
        #expect(model.profile?.userID == 2 && model.sheet == .settings)
        #expect(model.isWorking)
        hold.release()
        await deletion.value
        #expect(!model.isWorking && model.content.profiles.map(\.userID) == [2])
    }

    @Test func lateReadStaysOutOfTheNextSheet() async {
        let backend = FakeBackend(conversations: [conversation(1), conversation(2)])
        let model = await loaded(backend)
        model.sheet = .contact(1)
        let hold = await backend.hold(.change("contact 1"))
        let load = Task { await model.loadContact(1) }
        await hold.reached()
        model.sheet = .contact(2)
        hold.release()
        await load.value
        #expect(model.content == SheetContent())
    }

    @Test func lateChangeDoesNotFillTheNextSheet() async {
        let backend = FakeBackend(conversations: [conversation(1), conversation(2)])
        let model = await loaded(backend)
        var settings = ChatSettings()
        settings.alerts = .none
        model.sheet = .contact(1)
        let hold = await backend.hold(.change("settings @1 none"))
        let change = Task { await model.set(settings, for: conversation(1)) }
        await hold.reached()
        model.sheet = .contact(2)
        hold.release()
        await change.value
        #expect(model.conversations.first { $0.id == "@1" }?.isMuted == true)
        #expect(model.content == SheetContent())
    }

    @Test func lateFailureOfAClosedSheetIsQuiet() async {
        let backend = FakeBackend()
        await backend.fail(.change("contact 1"), with: .network)
        let model = await loaded(backend)
        model.sheet = .contact(1)
        let hold = await backend.hold(.change("contact 1"))
        let load = Task { await model.loadContact(1) }
        await hold.reached()
        model.sheet = nil
        hold.release()
        await load.value
        #expect(model.alert == nil)
    }

    @Test func oldWorkDoesNotUnlockTheNextSheet() async {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .settings
        let old = await backend.hold(.change("reconnect"))
        let first = Task { await model.reconnect() }
        await old.reached()
        model.sheet = .connect
        #expect(!model.isWorking)
        let current = await backend.hold(.change("offer"))
        let second = Task { await model.lookUp("https://smp.example/a#k") }
        await current.reached()
        old.release()
        await first.value
        #expect(model.isWorking)
        current.release()
        await second.value
        #expect(!model.isWorking && model.content.offer != nil)
    }

    /// The link exists on the server, so it has to be in the list even when its sheet is gone.
    @Test func linkMadeInAClosedSheetIsListed() async {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .connect
        let hold = await backend.hold(.change("invitation"))
        let creation = Task { await model.createInvitation(incognito: false) }
        await hold.reached()
        model.sheet = .settings
        hold.release()
        await creation.value
        #expect(model.conversations.map(\.id) == [":9"])
        #expect(model.invitation == nil && model.sheet == .settings)
    }

    @Test func renameFromAClosedSheetStillShows() async throws {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .settings
        let hold = await backend.hold(.change("rename"))
        let rename = Task { try await model.rename(ProfileNames(displayName: "Neo")) }
        await hold.reached()
        model.sheet = nil
        hold.release()
        _ = await rename.result
        #expect(model.profile?.displayName == "Neo" && model.content.profiles.isEmpty)
    }

    @Test func replacingTheAddressFinishesWithoutItsSheet() async {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .connect
        let hold = await backend.hold(.change("delete address"))
        let replacement = Task { await model.replaceAddress() }
        await hold.reached()
        model.sheet = nil
        hold.release()
        await replacement.value
        #expect(await backend.calls.last == .change("create address"))
        #expect(model.content.address == nil)
    }

    // MARK: Abandoned backups

    enum Leaving: CaseIterable {
        case screen
        case sheet
        case app
    }

    private func leave(_ model: ShellModel, _ leaving: Leaving) async {
        switch leaving {
        case .screen: await model.discardArchive()
        case .sheet: model.sheet = nil
        case .app: model.send(.phase(.background, at: now))
        }
    }

    @Test(arguments: Leaving.allCases)
    func abandonedExportLeavesNothing(leaving: Leaving) async {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .settings
        let hold = await backend.hold(.exportArchive)
        let export = Task { await model.exportArchive() }
        await hold.reached()
        await leave(model, leaving)
        hold.release()
        await export.value
        #expect(model.content.archive == nil && model.alert == nil && !model.isWorking)
        #expect(await backend.calls.last == .removeArchive)
    }

    @Test(arguments: Leaving.allCases)
    func confirmingAfterLeavingExportsNothing(leaving: Leaving) async {
        let backend = FakeBackend()
        let prompt = Hold()
        let model = await loaded(
            backend,
            authenticate: {
                await prompt.pass()
                return true
            })
        model.sheet = .settings
        let export = Task { await model.exportArchive() }
        await prompt.reached()
        await leave(model, leaving)
        prompt.release()
        await export.value
        #expect(await !backend.calls.contains(.exportArchive))
        #expect(model.content.archive == nil && model.alert == nil)
    }

    @Test func backupCanBeMadeAgainAfterLeavingItsScreen() async {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .settings
        for _ in 0..<2 {
            await model.exportArchive()
            #expect(model.content.archive != nil)
            await model.discardArchive()
            #expect(model.content.archive == nil)
        }
        #expect(await backend.calls.last == .removeArchive)
    }

    @Test func abandonedExportDoesNotRemoveTheNextOne() async {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .settings
        let hold = await backend.hold(.exportArchive)
        let first = Task { await model.exportArchive() }
        await hold.reached()
        model.sheet = nil
        model.sheet = .settings
        let second = Task { await model.exportArchive() }
        for _ in 0..<100 { await Task.yield() }
        #expect(await backend.calls.filter { $0 == .exportArchive }.count == 1)
        hold.release()
        await first.value
        await second.value
        let steps = await backend.calls.filter { [.exportArchive, .removeArchive].contains($0) }
        #expect(steps == [.exportArchive, .removeArchive, .exportArchive])
        #expect(model.content.archive != nil)
    }
}
