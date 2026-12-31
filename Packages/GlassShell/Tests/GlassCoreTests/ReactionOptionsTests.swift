// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

@Suite struct ReactionOptionsTests {
    private static let usual = ["👍", "❤", "😂", "😢", "😀", "👎", "🚀", "✅"]

    @Test func startsWithTheOrderOfTheCore() {
        #expect(Reaction.choices == Self.usual)
        #expect(ReactionOptions().recent == Self.usual && ReactionOptions().quick == "👍")
    }

    @Test func lastOneUsedComesFirst() {
        var options = ReactionOptions()
        options.promote("🚀")
        options.promote("😢")
        #expect(options.recent == ["😢", "🚀", "👍", "❤", "😂", "😀", "👎", "✅"])
        options.promote("🚀")
        #expect(options.recent == ["🚀", "😢", "👍", "❤", "😂", "😀", "👎", "✅"])
        options.promote("🙏")
        #expect(options.recent.first == "🚀" && Set(options.recent) == Set(Self.usual))
    }

    @Test(arguments: [
        (["✅", "🙏", "✅", "❤\u{FE0F}", "", "❤"], ["✅", "❤", "👍", "😂", "😢", "😀", "👎", "🚀"]),
        ([], usual), (["🙏"], usual), (usual.reversed(), usual.reversed()),
        (usual + usual, usual),
    ])
    func savedOrderIsRepaired(saved: [String], expected: [String]) {
        #expect(ReactionOptions(recent: saved).recent == expected)
    }

    @Test func menuKeepsTheOrderAndOnlyWhatIsAllowed() {
        let options = ReactionOptions(recent: ["🚀", "✅"])
        #expect(options.ordered(["👍", "✅", "🚀"]) == ["🚀", "✅", "👍"])
        #expect(options.ordered([]).isEmpty)
    }

    @Test func bothSurviveARestart() throws {
        let name = "ReactionOptionsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(ReactionOptions(defaults: defaults) == ReactionOptions())
        for quick in [nil] + Reaction.choices.map(Optional.some) {
            let options = ReactionOptions(recent: ["🚀"], quick: quick)
            options.save(to: defaults)
            #expect(ReactionOptions(defaults: defaults) == options)
        }
        for wrong in ["🙏", "", "❤\u{FE0F}", "Off"] {
            defaults.set(wrong, forKey: "quickReaction")
            #expect(ReactionOptions(defaults: defaults).quick == "👍")
        }
        defaults.set(7, forKey: "recentReactions")
        #expect(ReactionOptions(defaults: defaults).recent == Self.usual)
    }

    @Test func quickReactionIsNeverAnythingElse() {
        var options = ReactionOptions(quick: "🙏")
        #expect(options.quick == "👍")
        options.quick = "🚀"
        #expect(options.quick == "🚀")
        options.quick = "🙏"
        #expect(options.quick == "👍")
        options.quick = nil
        #expect(options.quick == nil)
    }

    @Test func quickReactionNeedsAMessageThatTakesIt() {
        var written = message(1)
        let chat = conversation(1)
        func quick(_ emoji: String?, in chat: Conversation) -> String? {
            MessageActions(for: written, in: chat).quickReaction(ReactionOptions(quick: emoji))
        }
        #expect(quick("👍", in: chat) == nil, "It is not shared yet")
        written.isShared = true
        #expect(quick("👍", in: chat) == "👍" && quick(nil, in: chat) == nil)
        #expect(MessageActions(for: written, in: chat).canReact)
        var silent = chat
        silent.canReact = false
        #expect(quick("👍", in: silent) == nil)
        silent = chat
        silent.status = .readOnly
        #expect(quick("👍", in: silent) == nil)
        #expect(quick("👍", in: Conversation(ref: .notes(1), name: "Notes")) == nil)
        written.reactions = ["❤", "😂", "😢"].map { Reaction(emoji: $0, isMine: true, count: 1) }
        #expect(quick("👍", in: chat) == nil, "The core takes three")
        #expect(quick("❤", in: chat) == "❤", "One of ours can go")
        #expect(written.quickReactionTitle("❤") == "Remove ❤\u{FE0F}")
        #expect(written.quickReactionTitle("👍") == "React with 👍")
        written.isDeleted = true
        #expect(quick("❤", in: chat) == nil)
    }
}
