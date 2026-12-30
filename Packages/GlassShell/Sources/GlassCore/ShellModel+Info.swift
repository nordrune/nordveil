// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// The info sheets of a contact and of a group.

extension ShellModel {
    // MARK: Any chat

    public func set(_ settings: ChatSettings, for chat: Conversation) async {
        await work("Could not change the setting") { generation in
            try await self.current { try await self.backend.set(settings, for: chat.ref) }
            self.edit(chat.id) { $0.settings = settings }
            try await self.readInfo(chat.ref, for: generation)
        }
    }

    /// Deletes the messages on this device only. The chat stays.
    public func clear(_ chat: Conversation) async {
        await work("Could not clear the chat") { _ in
            try await self.current { try await self.backend.clear(chat.ref) }
            self.forgetDraft(of: chat.id)
            self.forgetMessages(of: chat.id)
            await self.refresh()
        }
    }

    private func readInfo(_ ref: ConversationRef, for generation: Int) async throws {
        try requireSheet(generation)
        switch ref {
        case .contact(let id):
            let details = try await currentSheet { try await self.backend.contact(id) }
            content.contact = details
            // The core sends no event when a verification changes.
            edit(ref.id) { $0.isVerified = details.isVerified }
            if thread?.id == ref.id {
                encryptionRead?.cancel()
                threadEncryption = details.encryption
            }
        case .group(let id):
            content.group = try await currentSheet { try await self.backend.group(id) }
        case .pending, .request, .notes: break
        }
    }

    /// Nil follows the profile. A shorter time deletes the older messages at once.
    public func setRetention(_ seconds: Int?, for chat: Conversation) async {
        await work("Could not change the setting") { generation in
            try await self.current { try await self.backend.setRetention(seconds, for: chat.ref) }
            self.receive(.stale(chat.ref))
            try await self.readInfo(chat.ref, for: generation)
        }
    }

    /// Closes the info sheet and looks for messages in the chat it was about.
    public func beginSearch(in chat: Conversation) {
        sheet = nil
        select(chat.id)
        beginSearch()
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
            let accepted = try await self.current {
                try await self.backend.verify(code, contact: id)
            }
            self.edit(ConversationRef.contact(id).id) { $0.isVerified = accepted }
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
        let isShown = await work("Could not renew the encryption") { generation in
            try await self.current {
                try await self.backend.syncEncryption(contact: id, force: force)
            }
            try await self.readInfo(.contact(id), for: generation)
        }
        if !isShown { refreshEncryption() }
    }

    /// Asks the core whether the open contact is still in step. Nobody waits for it, so a failure is
    /// quiet and leaves the last answer. Of several requests only the newest one counts.
    func refreshEncryption() {
        encryptionRead?.cancel()
        guard let chat = selected, thread?.id == chat.id, chat.status == .ready,
            case .contact(let id) = chat.ref
        else {
            threadEncryption = nil
            return
        }
        encryptionRead = Task {
            guard !Task.isCancelled else { return }
            await perform(nil) {
                let details = try await self.current { try await self.backend.contact(id) }
                try Task.checkCancellation()
                self.threadEncryption = details.encryption
                if self.sheet == .contact(id), self.content.contact != nil {
                    self.content.contact = details
                }
            }
        }
    }

    /// The core writes a line into the chat when it cannot decrypt, and when both sides have agreed
    /// again. Anything that gets through may be the first sign that a renewal is over.
    func mayChangeEncryption(_ message: Message) -> Bool {
        if case .notice = message.body { return true }
        return message.delivery == .failed || threadEncryption == .needsSync
            || threadEncryption == .syncing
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
            guard let access = self.content.group?.access else { return }
            if access.canManageLink || access.ownsChannel {
                self.content.groupLink = try await self.currentSheet {
                    try await self.backend.link(of: id)
                }
            }
            if access.ownsChannel {
                self.content.relays = try await self.currentSheet {
                    try await self.backend.relays(of: id)
                }
            }
        }
    }

    /// The rights and the members of a group, without the rest of its sheet.
    public func loadMembers(of id: Int64) async {
        let generation = sheetGeneration
        await perform("Could not read the member") {
            try await self.readInfo(.group(id), for: generation)
            try await self.readMembers(id, for: generation)
        }
    }

    /// The sheet of whoever wrote this message in the open group. Nil for our own messages and for
    /// posts in the name of a channel.
    public func senderSheet(of message: Message) -> Sheet? {
        guard case .group(let group)? = selected?.ref, let member = message.senderMemberID else {
            return nil
        }
        return .member(group: group, id: member)
    }

    // MARK: Channel

    public func createChannel(name: String) async {
        await work("Could not create the channel") { generation in
            let channel = try await self.current {
                try await self.backend.createChannel(name: name)
            }
            self.upsert(channel.conversation)
            try self.requireSheet(generation)
            self.content.channel = channel
        }
    }

    /// Reads the relays of a new channel until none of them is still connecting. The core tells
    /// nobody when a relay fails.
    public func followRelays(every interval: Duration = .seconds(2)) async {
        while let channel = content.channel, case .group(let id) = channel.conversation.ref,
            channel.relays.contains(where: { $0.state == .connecting })
        {
            do { try await Task.sleep(for: interval) } catch { return }
            await perform(nil) {
                // Assigning it through `?` would tell the views before the answer is there.
                let relays = try await self.currentSheet {
                    try await self.backend.relays(of: id)
                }
                self.content.channel?.relays = relays
            }
        }
    }

    public func openChannel() {
        guard let channel = content.channel else { return }
        sheet = nil
        select(channel.conversation.id)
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

    public func setImage(_ read: (@Sendable () async throws -> Data)?, group id: Int64) async {
        await work("Could not change the picture") { generation in
            let image = try await self.profileImage(read)
            let chat = try await self.current { try await self.backend.set(image, group: id) }
            self.upsert(chat)
            try await self.readInfo(.group(id), for: generation)
        }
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

    public func remove(
        _ member: GroupMember, group: Int64, withMessages: Bool = false
    ) async {
        await changeMembers(
            of: group, "Could not remove the member",
            // The core does not say which messages are gone.
            then: { if withMessages { self.receive(.stale(.group(group))) } },
            {
                try await self.backend.remove(
                    member: member.id, group: group, withMessages: withMessages)
            })
    }

    private func changeMembers(
        of group: Int64, _ title: String, then finish: () -> Void = {},
        _ change: @escaping () async throws -> Void
    ) async {
        await work(title) { generation in
            try await self.current { try await change() }
            finish()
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
            self.forgetDraft(of: chat.id)
            await self.refresh()
        }
    }
}
