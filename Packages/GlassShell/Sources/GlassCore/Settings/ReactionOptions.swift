// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

extension Message {
    /// Says what the swipe does now, for those who cannot see it.
    public func quickReactionTitle(_ emoji: String) -> String {
        let isMine = reactions.contains { $0.emoji == emoji && $0.isMine }
        return "\(isMine ? "Remove" : "React with") \(Reaction.label(emoji))"
    }
}

/// The order of the reactions in the menu, and the one that a swipe gives. The core knows only
/// `Reaction.choices`, so nothing else gets in here. Holds nothing about chats, so it can stay in
/// `UserDefaults`.
public struct ReactionOptions: Equatable, Sendable {
    private static let recentKey = "recentReactions"
    private static let quickKey = "quickReaction"
    private static let off = "off"
    public static let standardQuick = "👍"

    /// All of `Reaction.choices`, the last one used first.
    public private(set) var recent: [String]
    /// Nil turns the swipe off.
    public var quick: String? {
        didSet { quick = Self.valid(quick) }
    }

    public init(recent: [String] = [], quick: String? = standardQuick) {
        self.recent = Self.completed(recent)
        self.quick = Self.valid(quick)
    }

    public init(defaults: UserDefaults) {
        let quick = defaults.string(forKey: Self.quickKey) ?? Self.standardQuick
        self.init(
            recent: defaults.stringArray(forKey: Self.recentKey) ?? [],
            quick: quick == Self.off ? nil : quick)
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(recent, forKey: Self.recentKey)
        defaults.set(quick ?? Self.off, forKey: Self.quickKey)
    }

    public mutating func promote(_ emoji: String) {
        recent = Self.completed([emoji] + recent)
    }

    /// What a message allows, in the order of the menu.
    public func ordered(_ allowed: [String]) -> [String] { recent.filter(allowed.contains) }

    private static func valid(_ emoji: String?) -> String? {
        emoji.map { Reaction.choices.contains($0) ? $0 : standardQuick }
    }

    /// Every choice once: the saved ones first, and the missing ones in their usual order.
    private static func completed(_ saved: [String]) -> [String] {
        var seen: Set<String> = []
        return (saved + Reaction.choices).filter {
            Reaction.choices.contains($0) && seen.insert($0).inserted
        }
    }
}
