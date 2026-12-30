// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Lowest first, as the core orders them.
public enum GroupRole: String, CaseIterable, Comparable, Sendable {
    case relay
    case observer
    case author
    case member
    case moderator
    case admin
    case owner

    /// Roles upstream's apps assign. The other two belong to channels.
    public static let assignable: [GroupRole] = [.observer, .member, .moderator, .admin, .owner]
    /// The core refuses any higher role for people who join through a link.
    public static let forLink: [GroupRole] = [.observer, .member]

    public static func < (left: GroupRole, right: GroupRole) -> Bool {
        left.rank < right.rank
    }

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// `AddressSettings` and what the core allows for this address.
public struct ContactAddress: Equatable, Sendable {
    public let link: InviteLink
    public var settings: AddressSettings
    /// The core refuses to answer incognito when the link itself shows the user's profile, which is
    /// so for every address it makes now.
    public let allowsIncognito: Bool

    public init(link: InviteLink, settings: AddressSettings, allowsIncognito: Bool) {
        self.link = link
        self.settings = settings
        self.allowsIncognito = allowsIncognito
    }
}

public struct AddressSettings: Equatable, Sendable {
    var raw: JSONValue

    init(raw: JSONValue) { self.raw = raw }
    public init() { raw = .object(["businessAddress": .bool(false)]) }

    public var acceptsAutomatically: Bool {
        get { raw["autoAccept"] != nil }
        set {
            guard newValue != acceptsAutomatically else { return }
            raw["autoAccept"] = newValue ? .object(["acceptIncognito": .bool(false)]) : nil
        }
    }

    public var acceptsIncognito: Bool {
        get { raw["autoAccept"]?["acceptIncognito"]?.bool ?? false }
        set {
            guard acceptsAutomatically else { return }
            raw["autoAccept"] = .object(["acceptIncognito": .bool(newValue)])
        }
    }

    var isBusiness: Bool { raw["businessAddress", default: false] }
}

/// `contactInfo`.
public struct ContactDetails: Equatable, Sendable {
    /// Whether both sides still agree on the encryption state.
    public enum Encryption: Equatable, Sendable {
        case fine
        /// The core noticed a mismatch and can repair it.
        case needsSync
        case syncing
        /// Not connected, or the contact's app cannot do it.
        case unavailable
    }

    /// The servers between us and this contact.
    public struct Route: Equatable, Sendable {
        public enum State: Equatable, Sendable {
            case connected
            case connecting
            case failed
            case unknown
        }

        public let state: State
        public let receiving: [String]
        public let sending: [String]

        public init(state: State, receiving: [String], sending: [String]) {
            self.state = state
            self.receiving = receiving
            self.sending = sending
        }
    }

    public let name: String
    public let fullName: String
    public let bio: String
    public let alias: String
    public let identity: ChatIdentity
    public let isConnected: Bool
    public let isVerified: Bool
    public let encryption: Encryption
    public let settings: ChatSettings
    public let preferences: ChatPreferences
    /// What the profile allows, for features without an exception.
    public let defaults: ChatPreferences
    public let image: ProfileImage?
    public let isQuantumResistant: Bool
    /// Nil while there is no connection.
    public let route: Route?
    /// Seconds that messages stay here. Nil follows the profile.
    public let retention: Int?

    public init(
        name: String, fullName: String = "", bio: String = "", alias: String = "",
        identity: ChatIdentity, isConnected: Bool = true, isVerified: Bool = false,
        encryption: Encryption = .fine, settings: ChatSettings = ChatSettings(),
        preferences: ChatPreferences = ChatPreferences(),
        defaults: ChatPreferences = ChatPreferences(), image: ProfileImage? = nil,
        isQuantumResistant: Bool = false, route: Route? = nil, retention: Int? = nil
    ) {
        self.name = name
        self.fullName = fullName
        self.bio = bio
        self.alias = alias
        self.identity = identity
        self.isConnected = isConnected
        self.isVerified = isVerified
        self.encryption = encryption
        self.settings = settings
        self.preferences = preferences
        self.defaults = defaults
        self.image = image
        self.isQuantumResistant = isQuantumResistant
        self.route = route
        self.retention = retention
    }
}

/// The code both sides compare to rule out someone in the middle.
public struct SecurityCode: Equatable, Sendable {
    public let text: String

    public init(_ text: String) { self.text = text }

    /// Four groups of digits in a line, as other apps show it.
    public var lines: [String] {
        let groups = text.split(separator: " ")
        return stride(from: 0, to: groups.count, by: 4).map {
            groups[$0..<min($0 + 4, groups.count)].joined(separator: " ")
        }
    }
}

/// `groupInfo`.
public struct GroupDetails: Equatable, Sendable {
    public let names: ProfileNames
    public let identity: ChatIdentity
    public let access: GroupAccess
    public let settings: ChatSettings
    public let preferences: GroupPreferences
    public let image: ProfileImage?
    /// Seconds that messages stay here. Nil follows the profile.
    public let retention: Int?

    public init(
        names: ProfileNames, identity: ChatIdentity, access: GroupAccess,
        settings: ChatSettings = ChatSettings(), preferences: GroupPreferences = GroupPreferences(),
        image: ProfileImage? = nil, retention: Int? = nil
    ) {
        self.names = names
        self.identity = identity
        self.access = access
        self.settings = settings
        self.preferences = preferences
        self.image = image
        self.retention = retention
    }

    /// The core starts one chat for each member, and only where the group allows direct messages.
    public func canMessage(_ member: GroupMember) -> Bool {
        access.isActive && member.isCurrent && member.contactID == nil
            && access.role >= .author
            && preferences.allows(.directMessages, for: access.role)
    }
}

public struct GroupLink: Equatable, Sendable {
    public let link: InviteLink
    public let role: GroupRole

    public init(link: InviteLink, role: GroupRole) {
        self.link = link
        self.role = role
    }
}

/// A backup the core wrote. The database inside keeps the passphrase it has on this device.
public struct ArchiveExport: Equatable, Sendable {
    public let file: URL
    public let passphrase: String
    /// Attachments the core could not add.
    public let skippedFiles: Int

    public init(file: URL, passphrase: String, skippedFiles: Int = 0) {
        self.file = file
        self.passphrase = passphrase
        self.skippedFiles = skippedFiles
    }
}
