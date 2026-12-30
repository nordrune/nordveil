// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let user = ("/u", Fixture.reply("/_create user", who: "B"))

private func started(_ replies: [(String, Data)] = []) async throws -> (ChatClient, ScriptedLink) {
    let link = ScriptedLink(replies + [user])
    let client = ChatClient(link: link)
    _ = try await client.start()
    return (client, link)
}

@Suite struct VersionTests {
    @Test func olderCoresNameNoLibrary() throws {
        let json = Data(#"{"result":{"versionInfo":{"versionInfo":{"version":"1"}}}}"#.utf8)
        let info = try WireReply.decode(VersionReply.self, from: json).versionInfo
        #expect(info == VersionInfo(core: "1") && info.simplexmq == nil)
        #expect(VersionInfo(core: "1", simplexmq: "").simplexmq == nil)
    }

    @Test func reportNamesVersionsOnly() {
        let app = AppVersion(version: "0.1", build: "42")
        #expect(
            app.report(core: VersionInfo(core: "7.1.7.0", simplexmq: "7.1.1.1"), system: "27.2")
                == "Nordveil 0.1 (42) / Core 7.1.7.0 / iOS 27.2")
        #expect(
            app.report(core: nil, system: "27.2")
                == "Nordveil 0.1 (42) / Core not linked / iOS 27.2")
    }

    @Test(arguments: ProjectLink.allCases)
    func linksAreValid(link: ProjectLink) {
        #expect(link.url.scheme == "https" && link.url.absoluteString == link.rawValue)
    }
}

@Suite struct RawCommandTests {
    @Test func textGoesBothWaysUnchanged() async throws {
        let answer = #"{"result":{"_owsf":true,"new":{"a":"é"}}}"#
        let (client, link) = try await started([("/x ", Data(answer.utf8))])
        #expect(try await client.runRawCommand("/x  1 {\"b\":2}") == answer)
        #expect(await link.sent.last == "/x  1 {\"b\":2}")
    }

    @Test func refusalIsAnAnswer() async throws {
        let refusal = #"{"error":{"error":{"errorType":{"commandError":{"message":"x"}}}}}"#
        let (client, _) = try await started([("/bad", Data(refusal.utf8))])
        #expect(try await client.runRawCommand("/bad") == refusal)
    }

    /// The next start of a core that was suspended while it was stopped would never return.
    @Test func coreStoppedByHandIsNotSuspended() async throws {
        let (client, link) = try await started([
            ("/_stop", Fixture.setting("/_stop", who: "L")),
            ("/_start", Data(#"{"result":{"chatStarted":{}}}"#.utf8)),
        ])
        _ = try await client.runRawCommand("/_stop")
        #expect(await !client.suspend())
        #expect(await !link.sent.contains { $0.hasPrefix("/_app suspend") })
        try await client.resume()
        _ = try await client.runRawCommand("/_start")
        #expect(await client.suspend())
    }

    @Test func nothingRunsWhileTheChatsMove() async throws {
        let (client, link) = try await started([
            ("/_db export", Fixture.setting("/_db export", who: "L"))
        ])
        _ = try await client.prepareMoveExport()
        await #expect(throws: ChatFailure.moveUnconfirmed) {
            try await client.runRawCommand("/_start")
        }
        #expect(await link.sent.last?.hasPrefix("/_db export") == true)
    }

    @Test func nothingRunsDuringAnExport() async throws {
        let (client, link) = try await started([
            ("/_db export", Fixture.setting("/_db export", who: "L"))
        ])
        let hold = await link.hold("/_db export")
        let export = Task { try await client.exportArchive() }
        await hold.reached()
        await #expect(throws: ChatFailure.notPossibleNow) {
            try await client.runRawCommand("/_start")
        }
        hold.release()
        _ = try await export.value
    }
}

@MainActor
@Suite struct ConsoleTests {
    private func opened(_ backend: FakeBackend) async -> ShellModel {
        let model = ShellModel(backend: backend)
        await model.send(.phase(.active, at: .now))?.value
        model.sheet = .settings
        return model
    }

    @Test func logKeepsCommandsAnswersAndRefusals() async {
        let backend = FakeBackend()
        await backend.fail(.change("raw /bad"), with: .notPossibleNow)
        let model = await opened(backend)
        await model.runConsole("  /version\n")
        await model.runConsole("/bad")
        await model.runConsole("   ")
        #expect(model.content.console.map(\.command) == ["/version", "/bad"])
        #expect(
            model.content.console.map(\.output) == [
                #"{"result":"/version"}"#, ChatFailure.notPossibleNow.message,
            ])
        #expect(model.alert == nil, "The log says it already")
        model.clearConsole()
        #expect(model.content.console.isEmpty)
    }

    @Test func logIsShortAndGoesWithTheSheet() async {
        let model = await opened(FakeBackend())
        for number in 0...ConsoleEntry.limit { await model.runConsole("/\(number)") }
        #expect(model.content.console.count == ConsoleEntry.limit)
        #expect(model.content.console.first?.command == "/1")
        #expect(Set(model.content.console.map(\.id)).count == ConsoleEntry.limit)
        model.send(.phase(.background, at: .now))
        #expect(model.content.console.isEmpty)
    }

    @Test func answerForAClosedSheetIsDropped() async {
        let backend = FakeBackend()
        let model = await opened(backend)
        let hold = await backend.hold(.change("raw /slow"))
        let run = Task { await model.runConsole("/slow") }
        await hold.reached()
        model.sheet = nil
        hold.release()
        await run.value
        #expect(model.content.console.isEmpty)
    }

    @Test func longAnswersAreShownInPart() {
        let long = String(repeating: "a", count: ConsoleEntry.previewLimit + 1)
        #expect(ConsoleEntry(id: 1, command: "", output: "ab").preview == "ab")
        let preview = ConsoleEntry(id: 1, command: "", output: long).preview
        #expect(preview.count == ConsoleEntry.previewLimit + 3 && preview.hasSuffix("..."))
    }

    @Test func developerOptionsAreOffUntilTurnedOn() {
        #expect(!ShellModel(backend: FakeBackend()).showsDeveloperOptions)
    }
}
