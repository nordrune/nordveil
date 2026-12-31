// SPDX-License-Identifier: AGPL-3.0-only
import Testing

@testable import GlassCore

@MainActor
private final class HomeScreen {
    var requests: [AppIconOption] = []
    var failure: ChatFailure?
    var hold: Hold?

    func set(_ option: AppIconOption) async throws {
        requests.append(option)
        await hold?.pass()
        if let failure { throw failure }
    }
}

@MainActor
private func model(_ screen: HomeScreen, icon: AppIconOption = .oledFog) -> ShellModel {
    ShellModel(
        isCoreLinked: true, requiresAuthentication: false, appIcon: icon,
        setAppIcon: { try await screen.set($0) }, backend: FakeBackend(),
        authenticate: { true }, images: FakeImages())
}

@MainActor
@Suite struct AppIconTests {
    @Test func namesOfIconsLeadBackToThem() {
        for option in AppIconOption.allCases {
            #expect(AppIconOption(alternateIconName: option.alternateIconName) == option)
        }
        #expect(AppIconOption(alternateIconName: nil) == .oledFog)
        #expect(AppIconOption(alternateIconName: "AppIconOfANewerVersion") == .oledFog)
    }

    @Test func choosingAnIconChangesItOnce() async {
        let screen = HomeScreen()
        let model = model(screen)
        await model.selectAppIcon(.oledFog)
        #expect(screen.requests.isEmpty, "Already chosen")
        await model.selectAppIcon(.fjordMist)
        await model.selectAppIcon(.fjordMist)
        #expect(screen.requests == [.fjordMist] && model.appIcon == .fjordMist)
        #expect(!model.isChangingAppIcon && model.alert == nil)
    }

    @Test func secondChoiceWaitsForTheFirst() async {
        let screen = HomeScreen()
        let hold = Hold()
        screen.hold = hold
        let model = model(screen)
        async let first: Void = model.selectAppIcon(.warmDusk)
        await hold.reached()
        #expect(model.isChangingAppIcon && model.appIcon == .oledFog)
        await model.selectAppIcon(.fjordMist)
        hold.release()
        await first
        #expect(screen.requests == [.warmDusk] && model.appIcon == .warmDusk)
    }

    @Test func failureKeepsTheIcon() async {
        let screen = HomeScreen()
        screen.failure = .network
        let model = model(screen, icon: .warmDusk)
        await model.selectAppIcon(.auroraHorizon)
        #expect(model.appIcon == .warmDusk && !model.isChangingAppIcon)
        #expect(model.alert?.message == ChatFailure.network.message)
        screen.failure = nil
        await model.selectAppIcon(.auroraHorizon)
        #expect(model.appIcon == .auroraHorizon)
    }

    @Test func syncOnlyReadsTheIcon() async {
        let screen = HomeScreen()
        let model = model(screen)
        model.syncAppIcon(.auroraHorizon)
        #expect(model.appIcon == .auroraHorizon && model.canChangeAppIcon)
        model.syncAppIcon(.oledFog, isSupported: false)
        await model.selectAppIcon(.fjordMist)
        #expect(!model.canChangeAppIcon && screen.requests.isEmpty)
        #expect(!ShellModel(backend: FakeBackend()).canChangeAppIcon)
    }
}
