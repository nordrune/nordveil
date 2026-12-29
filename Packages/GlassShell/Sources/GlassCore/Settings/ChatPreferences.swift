// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// What a person allows in a direct chat. Raw values are the core's field names.
public enum ChatFeature: String, CaseIterable, Identifiable, Sendable {
    case timedMessages
    case fullDelete
    case reactions
    case voice
    case files
    case calls

    public enum Allowed: String, CaseIterable, Sendable {
        /// Allowed for the contact even when they do not allow it back.
        case always
        case yes
        case no
    }

    public var id: Self { self }

    public var title: String {
        switch self {
        case .timedMessages: "Disappearing messages"
        case .fullDelete: "Delete for everyone"
        case .reactions: "Reactions"
        case .voice: "Voice messages"
        case .files: "Files and media"
        case .calls: "Calls"
        }
    }

    /// Both sides have to agree on a timer, so the core has no one-sided form of it.
    public var choices: [Allowed] { self == .timedMessages ? [.yes, .no] : Allowed.allCases }
}

/// `Preferences`: the defaults of a profile, or the exceptions made for one contact, where a missing
/// feature follows the profile.
public struct ChatPreferences: Equatable, Sendable {
    var raw: JSONValue

    init(raw: JSONValue) { self.raw = raw }
    public init() { raw = .object([:]) }

    public subscript(feature: ChatFeature) -> ChatFeature.Allowed? {
        get { raw[feature.rawValue]?["allow"]?.string.flatMap(ChatFeature.Allowed.init) }
        set {
            guard let newValue else { return raw[feature.rawValue] = nil }
            var preference = raw[feature.rawValue] ?? .object([:])
            preference["allow"] = .string(newValue.rawValue)
            raw[feature.rawValue] = preference
        }
    }

    /// Seconds until a message disappears. Nil leaves the choice to each message.
    public var timer: Int? {
        get { raw[ChatFeature.timedMessages.rawValue]?["ttl"]?.int }
        set {
            var preference =
                raw[ChatFeature.timedMessages.rawValue] ?? .object(["allow": .string("yes")])
            preference["ttl"] = newValue.map { .integer(Int64($0)) }
            raw[ChatFeature.timedMessages.rawValue] = preference
        }
    }

    /// Writes the features this app knows into a profile and keeps the others.
    func apply(to profile: inout JSONValue) {
        var preferences = profile["preferences"] ?? .object([:])
        for feature in ChatFeature.allCases {
            preferences[feature.rawValue] = raw[feature.rawValue]
        }
        profile["preferences"] = preferences
    }
}

/// What a group allows. Raw values are the core's field names.
public enum GroupFeature: String, CaseIterable, Identifiable, Sendable {
    case timedMessages
    case history
    case directMessages
    case reactions
    case fullDelete
    case files
    case voice

    public var id: Self { self }

    public var title: String {
        switch self {
        case .timedMessages: "Disappearing messages"
        case .history: "Recent history for new members"
        case .directMessages: "Direct messages between members"
        case .reactions: "Reactions"
        case .fullDelete: "Delete for everyone"
        case .files: "Files and media"
        case .voice: "Voice messages"
        }
    }
}

/// `FullGroupPreferences`. Some features also name the lowest role that may use them.
public struct GroupPreferences: Equatable, Sendable {
    static let defaultTimer = 86_400
    var raw: JSONValue

    init(raw: JSONValue) { self.raw = raw }
    public init() { raw = .object([:]) }

    public subscript(feature: GroupFeature) -> Bool {
        get { raw[feature.rawValue]?["enable"]?.string == "on" }
        set {
            var preference = raw[feature.rawValue] ?? .object([:])
            preference["enable"] = .string(newValue ? "on" : "off")
            if feature == .timedMessages, newValue, preference["ttl"] == nil {
                preference["ttl"] = .integer(Int64(Self.defaultTimer))
            }
            raw[feature.rawValue] = preference
        }
    }

    public var timer: Int {
        get { raw[GroupFeature.timedMessages.rawValue]?["ttl"]?.int ?? Self.defaultTimer }
        set {
            var preference = raw[GroupFeature.timedMessages.rawValue] ?? .object([:])
            preference["ttl"] = .integer(Int64(newValue))
            raw[GroupFeature.timedMessages.rawValue] = preference
        }
    }

    func allows(_ feature: GroupFeature, for role: GroupRole) -> Bool {
        self[feature]
            && role >= (raw[feature.rawValue]?["role"]?.string.flatMap(GroupRole.init) ?? .relay)
    }

    /// Writes only what differs from `old`, so defaults that nobody touched stay defaults.
    func apply(to profile: inout JSONValue, replacing old: GroupPreferences) {
        var preferences = profile["groupPreferences"] ?? .object([:])
        for feature in GroupFeature.allCases
        where raw[feature.rawValue] != old.raw[feature.rawValue] {
            preferences[feature.rawValue] = raw[feature.rawValue]
        }
        profile["groupPreferences"] = preferences
    }
}

public enum MessageTimer {
    public static let choices = [30, 300, 3_600, 28_800, 86_400, 604_800, 2_592_000]

    /// The usual choices, plus the current value when another app set a different one.
    public static func choices(including current: Int?) -> [Int] {
        guard let current, !choices.contains(current) else { return choices }
        return (choices + [current]).sorted()
    }

    public static func label(_ seconds: Int) -> String {
        let units = [
            (2_592_000, "month"), (604_800, "week"), (86_400, "day"), (3_600, "hour"),
            (60, "minute"),
        ]
        for (size, name) in units where seconds >= size && seconds % size == 0 {
            let count = seconds / size
            return "\(count) \(name)\(count == 1 ? "" : "s")"
        }
        return "\(seconds) second\(seconds == 1 ? "" : "s")"
    }
}

/// `ChatSettings`: alerts and receipts of one chat.
public struct ChatSettings: Equatable, Sendable {
    public enum Alerts: String, CaseIterable, Sendable {
        case all
        case mentions
        case none
    }

    var raw: JSONValue

    init(raw: JSONValue) { self.raw = raw }
    public init() {
        raw = .object(["enableNtfs": .string("all"), "favorite": .bool(false)])
    }

    public var alerts: Alerts {
        get { raw["enableNtfs", default: .all] }
        set { raw["enableNtfs", default: .all] = newValue }
    }

    /// Nil follows the profile.
    public var sendsReceipts: Bool? {
        get { raw["sendRcpts"]?.bool }
        set { raw["sendRcpts"] = newValue.map(JSONValue.bool) }
    }
}
