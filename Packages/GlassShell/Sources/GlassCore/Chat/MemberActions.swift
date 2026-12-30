// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// What the user can do about a member of a group. The core has the final say.
public struct MemberActions: Equatable, Sendable {
    public let canMessage: Bool
    /// Empty when their role cannot change.
    public let roles: [GroupRole]
    public let canBlock: Bool
    public let canRemove: Bool
    /// Someone who was only invited has written nothing.
    public let canRemoveMessages: Bool

    /// `hasChat` says that there is a direct chat with them already.
    public init(for member: GroupMember, in details: GroupDetails, hasChat: Bool) {
        canMessage = hasChat || details.canMessage(member)
        roles = details.access.assignableRoles(for: member)
        canBlock = details.access.canBlock(member)
        canRemove = details.access.canRemove(member)
        canRemoveMessages = canRemove && member.isCurrent
    }

    public var isEmpty: Bool { !canMessage && roles.isEmpty && !canBlock && !canRemove }
}

extension GroupMember {
    /// Shorter lists are quicker to read than to search.
    public static let searchThreshold = 10

    public static func matching(_ query: String, in members: [GroupMember]) -> [GroupMember] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return members.filter { member in
            words.allSatisfy { member.name.localizedStandardContains($0) }
        }
    }

    public var state: String {
        if isInvited { return "Invited" }
        guard isCurrent else { return "Not in the group" }
        return isBlocked ? "Blocked for all" : "In the group"
    }
}

extension ShellModel {
    public func actions(for member: GroupMember, in details: GroupDetails) -> MemberActions {
        let hasChat =
            member.contactID.map { id in conversations.contains { $0.ref == .contact(id) } }
            ?? false
        return MemberActions(for: member, in: details, hasChat: hasChat)
    }
}
