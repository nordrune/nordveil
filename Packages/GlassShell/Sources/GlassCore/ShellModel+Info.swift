// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// The info sheets of a contact and of a group.

extension ShellModel {
    // MARK: Any chat

    public func set(_ settings: ChatSettings, for chat: Conversation) async {
        await work("Could not change the setting") { generation in
            try await self.current { try await self.backend.set(settings, for: chat.ref) }
            var updated = chat
            updated.isMuted = settings.alerts == .none
            self.upsert(updated)
            try await self.readInfo(chat.ref, for: generation)
        }
    }

    /// Deletes the messages on this device only. The chat stays.
    public func clear(_ chat: Conversation) async {
        await work("Could not clear the chat") { _ in
            try await self.current { try await self.backend.clear(chat.ref) }
            self.forgetMessages(of: chat.id)
            await self.refresh()
        }
    }

    private func readInfo(_ ref: ConversationRef, for generation: Int) async throws {
        try requireSheet(generation)
        switch ref {
        case .contact(let id):
            content.contact = try await currentSheet { try await self.backend.contact(id) }
        case .group(let id):
            content.group = try await currentSheet { try await self.backend.group(id) }
        case .pending, .request: break
        }
    }

    // MARK: Contact

    public func loadContact(_ id: Int64) async {
        let generation = sheetGeneration
        await perform("Could not read the contact") {
            try await self.readInfo(.contact(id), for: generation)
        }
    }

    public func setAlias(_ alias: String, contact id: Int64) async {
        await work("Could not change the name") { generation in
            let chat = try await self.current {
                try await self.backend.setAlias(alias, contact: id)
            }
            self.upsert(chat)
            try await self.readInfo(.contact(id), for: generation)
        }
    }

    @discardableResult
    public func set(_ preferences: ChatPreferences, contact id: Int64) async -> Bool {
        await work("Could not save the preferences") { generation in
            try await self.current { try await self.backend.set(preferences, contact: id) }
            try await self.readInfo(.contact(id), for: generation)
        }
    }

    public func loadSecurityCode(_ id: Int64) async {
        let generation = sheetGeneration
        await perform("Could not read the code") {
            self.content.securityCode = try await self.currentSheet {
                try await self.backend.securityCode(contact: id)
            }
            // The core forgets an old verification when it finds that the code has changed.
            try await self.readInfo(.contact(id), for: generation)
        }
    }

    /// Records that the user compared the shown code, or forgets it.
    public func setVerified(_ isVerified: Bool, contact id: Int64) async {
        await work("Could not verify the code") { generation in
            let code = isVerified ? self.content.securityCode : nil
            let accepted = try await self.currentSheet {
                try await self.backend.verify(code, contact: id)
            }
            try await self.readInfo(.contact(id), for: generation)
            if isVerified, !accepted {
                let fresh = try? await self.currentSheet {
                    try await self.backend.securityCode(contact: id)
                }
                try self.requireSheet(generation)
                self.content.securityCode = fresh
                self.alert = ShellAlert(
                    title: "The code has changed",
                    message: "Compare the new code before you verify.")
            }
        }
    }

    public func switchServer(contact id: Int64) async {
        await work("Could not switch the server") { generation in
            try await self.current { try await self.backend.switchServer(contact: id) }
            try await self.readInfo(.contact(id), for: generation)
        }
    }

    public func syncEncryption(contact id: Int64, force: Bool) async {
        await work("Could not renew the encryption") { generation in
            try await self.current {
                try await self.backend.syncEncryption(contact: id, force: force)
            }
            try await self.readInfo(.contact(id), for: generation)
        }
    }

    // MARK: Group

    public func createGroup(
        name: String, inviting contacts: Set<Conversation.ID>, incognito: Bool = false
    ) async {
        await work("Could not create the group") { generation in
            let group = try await self.current {
                try await self.backend.createGroup(name: name, incognito: incognito)
            }
            self.upsert(group)
            if case .group(let id) = group.ref, !incognito {
                try await self.sendInvites(contacts, to: id)
            }
            try self.requireSheet(generation)
            self.sheet = nil
            self.select(group.id)
        }
    }

    public func loadGroup(_ id: Int64) async {
        let generation = sheetGeneration
        await perform("Could not read the group") {
            try await self.readInfo(.group(id), for: generation)
            try await self.readMembers(id, for: generation)
            if self.content.group?.access.canManageLink == true {
                self.content.groupLink = try await self.currentSheet {
                    try await self.backend.link(of: id)
                }
            }
        }
    }

    private func readMembers(_ id: Int64, for generation: Int) async throws {
        try requireSheet(generation)
        content.members = try await currentSheet { try await self.backend.members(of: id) }
    }

    /// Throws `ChatFailure`, which the form shows beside the field.
    public func rename(group id: Int64, _ names: ProfileNames) async throws {
        let generation = sheetGeneration
        let chat = try await current { try await self.backend.rename(group: id, names) }
        upsert(chat)
        try await readInfo(.group(id), for: generation)
    }

    @discardableResult
    public func set(_ preferences: GroupPreferences, group id: Int64) async -> Bool {
        await work("Could not save the preferences") { generation in
            try await self.current { try await self.backend.set(preferences, group: id) }
            try await self.readInfo(.group(id), for: generation)
        }
    }

    public func createLink(for group: Int64) async {
        await work("Could not create a link") { _ in
            self.content.groupLink = try await self.currentSheet {
                try await self.backend.createLink(for: group, role: .member)
            }
        }
    }

    public func setLinkRole(_ role: GroupRole, group: Int64) async {
        await work("Could not change the role") { _ in
            self.content.groupLink = try await self.currentSheet {
                try await self.backend.setLinkRole(role, group: group)
            }
        }
    }

    public func deleteLink(of group: Int64) async {
        await work("Could not delete the link") { _ in
            try await self.currentSheet { try await self.backend.deleteLink(of: group) }
            self.content.groupLink = nil
        }
    }

    public func setRole(_ role: GroupRole, member: GroupMember, group: Int64) async {
        await changeMembers(of: group, "Could not change the role") {
            try await self.backend.setRole(role, member: member.id, group: group)
        }
    }

    public func block(_ isBlocked: Bool, member: GroupMember, group: Int64) async {
        await changeMembers(of: group, "Could not change the member") {
            try await self.backend.block(isBlocked, member: member.id, group: group)
        }
    }

    public func remove(_ member: GroupMember, group: Int64) async {
        await changeMembers(of: group, "Could not remove the member") {
            try await self.backend.remove(member: member.id, group: group)
        }
    }

    private func changeMembers(
        of group: Int64, _ title: String, _ change: @escaping () async throws -> Void
    ) async {
        await work(title) { generation in
            try await self.current { try await change() }
            try await self.readMembers(group, for: generation)
        }
    }

    /// Opens the direct chat with a member, and starts it when there is none.
    public func message(_ member: GroupMember, group: Int64) async {
        if let id = member.contactID,
            let chat = conversations.first(where: { $0.ref == .contact(id) })
        {
            sheet = nil
            return select(chat.id)
        }
        await work("Could not start the chat") { generation in
            let chat = try await self.current {
                try await self.backend.message(member: member.id, group: group)
            }
            self.upsert(chat)
            try self.requireSheet(generation)
            self.sheet = nil
            self.select(chat.id)
        }
    }

    public func invite(_ contacts: Set<Conversation.ID>, to group: Int64) async {
        await work("Could not invite") { generation in
            try await self.sendInvites(contacts, to: group)
            try await self.readMembers(group, for: generation)
        }
    }

    /// One contact that cannot be invited does not stop the others.
    private func sendInvites(_ ids: Set<Conversation.ID>, to group: Int64) async throws {
        var failed: [String] = []
        for contact in contacts where ids.contains(contact.id) {
            guard case .contact(let id) = contact.ref else { continue }
            do {
                try await current { try await self.backend.invite(contact: id, to: group) }
            } catch is ChatFailure {
                failed.append(contact.name)
            }
        }
        if !failed.isEmpty {
            alert = ShellAlert(
                title: "Not everyone was invited",
                message: "Try again later: \(failed.formatted()).")
        }
    }

    @discardableResult
    public func leave(_ chat: Conversation) -> Task<Void, Never>? {
        guard case .group(let id) = chat.ref else { return nil }
        return act(on: chat, "Could not leave the group") {
            try await self.current { try await self.backend.leave(group: id) }
            await self.refresh()
        }
    }
}
