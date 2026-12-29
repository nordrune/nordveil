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

    @Test func backupThatFinishesAfterAPurgeIsRemoved() async {
        let backend = FakeBackend()
        let model = await loaded(backend)
        model.sheet = .settings
        let hold = await backend.hold(.exportArchive)
        let export = Task { await model.exportArchive() }
        await hold.reached()
        model.send(.phase(.background, at: now))
        hold.release()
        await export.value
        #expect(model.content.archive == nil)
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
}
