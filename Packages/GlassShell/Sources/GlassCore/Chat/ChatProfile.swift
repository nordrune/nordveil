// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One of the user's own profiles.
public struct ChatProfile: Identifiable, Equatable, Sendable {
    /// Switches the core keeps for each profile.
    public enum Option: String, CaseIterable, Sendable {
        case contactReceipts
        case groupReceipts
        case memberContacts
        case groupInvitations
    }

    public let userID: Int64
    public let displayName: String
    public let fullName: String
    public let bio: String
    public let isActive: Bool
    public let isMuted: Bool
    public var unread: Int
    public let preferences: ChatPreferences
    public let options: Set<Option>
    public let image: ProfileImage?

    public init(
        userID: Int64, displayName: String, fullName: String = "", bio: String = "",
        isActive: Bool = true, isMuted: Bool = false, unread: Int = 0,
        preferences: ChatPreferences = ChatPreferences(), options: Set<Option> = [],
        image: ProfileImage? = nil
    ) {
        self.userID = userID
        self.displayName = displayName
        self.fullName = fullName
        self.bio = bio
        self.isActive = isActive
        self.isMuted = isMuted
        self.unread = unread
        self.preferences = preferences
        self.options = options
        self.image = image
    }

    public var id: Int64 { userID }
    public var names: ProfileNames {
        ProfileNames(displayName: displayName, fullName: fullName, bio: bio)
    }
}

/// The parts of a profile, or of a group's profile, that the user types.
public struct ProfileNames: Equatable, Sendable {
    public var displayName: String
    public var fullName: String
    public var bio: String

    public init(displayName: String, fullName: String = "", bio: String = "") {
        self.displayName = displayName
        self.fullName = fullName
        self.bio = bio
    }

    public var trimmed: ProfileNames {
        ProfileNames(
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            fullName: fullName.trimmingCharacters(in: .whitespacesAndNewlines),
            bio: bio.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public var isValid: Bool { !trimmed.displayName.isEmpty }

    /// Changes only these names, so the picture, address, and preferences stay as they are.
    func apply(to profile: inout JSONValue) {
        let names = trimmed
        profile["displayName"] = .string(names.displayName)
        profile["fullName"] = .string(names.fullName)
        profile["shortDescr"] = names.bio.isEmpty ? nil : .string(names.bio)
    }
}
