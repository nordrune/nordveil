// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// MARK: Profiles

extension ChatClient {
    /// Without hidden profiles, which only upstream's app can make.
    public func profiles() async throws -> [ChatProfile] {
        try await ask(.users, UsersReply.self).users.filter { !$0.user.isHidden }.map(\.profile)
    }

    public func muteProfile(_ id: Int64, _ isMuted: Bool) async throws {
        try await run(.muteUser(id, isMuted))
    }

    public func rename(_ names: ProfileNames) async throws {
        try await editProfile { names.apply(to: &$0) }
    }

    /// The core makes the picture again from the pixels, like a photo.
    public func profileImage(from data: Data) async throws -> ProfileImage {
        let uri = try await link.imageURI(data, limit: ProfileImage.characters)
        guard let image = ProfileImage(uri) else { throw ChatFailure.unreadableFile }
        return image
    }

    public func set(_ image: ProfileImage?) async throws {
        try await editProfile { ProfileImage.set(image, in: &$0) }
    }

    public func set(_ preferences: ChatPreferences) async throws {
        try await editProfile { preferences.apply(to: &$0) }
    }

    /// Reads the record right before the change, so nothing in it is lost or out of date.
    private func editProfile(
        _ change: @escaping @Sendable (inout JSONValue) -> Void
    ) async throws {
        let id = try user()
        try await inTurn(.profile(id)) {
            let users = try await self.ask(.users, UsersReply.self).users
            guard var record = users.first(where: { $0.profile.userID == id })?.user.record else {
                throw ChatFailure.noActiveUser
            }
            change(&record)
            try await self.run(.updateProfile(user: id, record))
        }
    }

    public func set(_ option: ChatProfile.Option, _ isOn: Bool) async throws {
        try await run(.setUserOption(user: user(), option, isOn))
    }

    // MARK: Address

    public func address() async throws -> ContactAddress? {
        do {
            return try await ask(.showAddress(user: user()), AddressReply.self).address
        } catch ChatFailure.noAddress {
            return nil
        }
    }

    public func createAddress() async throws -> ContactAddress {
        _ = try await ask(.createAddress(user: user()), AddressCreatedReply.self)
        return try await ask(.showAddress(user: user()), AddressReply.self).address
    }

    public func deleteAddress() async throws {
        try await run(.deleteAddress(user: user()))
    }

    public func set(_ settings: AddressSettings) async throws -> ContactAddress {
        try await ask(.setAddressSettings(user: user(), settings.raw), AddressReply.self).address
    }

    public func rotateAddressKeys() async throws -> ContactAddress {
        try await ask(.rotateAddressKeys(user: user()), AddressReply.self).address
    }
}

// MARK: Contacts

extension ChatClient {
    public func contact(_ id: Int64) async throws -> ContactDetails {
        let reply = try await ask(.contactInfo(id), ContactInfoReply.self)
        guard let profile = reply.user?.profile else { throw ChatFailure.unreadableReply }
        return reply.details(of: profile)
    }

    public func setAlias(_ alias: String, contact id: Int64) async throws -> Conversation {
        let alias = alias.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return try await ask(.setContactAlias(id, alias), AliasReply.self).toContact.conversation
    }

    public func set(_ preferences: ChatPreferences, contact: Int64) async throws {
        try await run(.setContactPreferences(contact, preferences.raw))
    }

    public func securityCode(contact: Int64) async throws -> SecurityCode {
        SecurityCode(
            try await ask(.securityCode(contact: contact), SecurityCodeReply.self).connectionCode)
    }

    public func verify(_ code: SecurityCode?, contact: Int64) async throws -> Bool {
        try await ask(.verify(contact: contact, code: code?.text), VerifiedReply.self).verified
    }

    public func switchServer(contact: Int64) async throws {
        try await run(.switchContact(contact))
    }

    public func syncEncryption(contact: Int64, force: Bool) async throws {
        try await run(.syncContact(contact, force: force))
    }
}

// MARK: Groups

extension ChatClient {
    public func createGroup(name: String, incognito: Bool) async throws -> Conversation {
        let command = WireCommand.createGroup(user: try user(), name: name, incognito: incognito)
        return try await ask(command, GroupReply.self).groupInfo.conversation
    }

    public func group(_ id: Int64) async throws -> GroupDetails {
        try await ask(.groupInfo(id), GroupInfoReply.self).details
    }

    public func members(of group: Int64) async throws -> [GroupMember] {
        try await ask(.members(group: group), MembersReply.self).group.members.map(\.member)
    }

    public func invite(contact: Int64, to group: Int64) async throws {
        try await run(.addMember(group: group, contact: contact))
    }

    public func leave(group: Int64) async throws { try await run(.leaveGroup(group)) }

    public func rename(group: Int64, _ names: ProfileNames) async throws -> Conversation {
        try await editGroup(group) { names.apply(to: &$0.record) }
    }

    public func set(_ image: ProfileImage?, group: Int64) async throws -> Conversation {
        try await editGroup(group) { ProfileImage.set(image, in: &$0.record) }
    }

    public func createChannel(name: String) async throws -> NewChannel {
        var random = SystemRandomNumberGenerator()
        let relays = try await servers().pickRelays(using: &random)
        guard !relays.isEmpty else { throw ChatFailure.noRelays }
        let command = WireCommand.createChannel(user: try user(), name: name, relays: relays)
        return try await ask(command, ChannelReply.self).channel.get()
    }

    public func relays(of channel: Int64) async throws -> [ChannelRelay] {
        try await ask(.relays(group: channel), RelaysReply.self).groupRelays.map(\.relay)
    }

    public func set(_ preferences: GroupPreferences, group: Int64) async throws {
        _ = try await editGroup(group) {
            preferences.apply(to: &$0.record, replacing: $0.preferences)
        }
    }

    private func editGroup(
        _ id: Int64,
        _ change:
            @escaping @Sendable (inout (record: JSONValue, preferences: GroupPreferences)) -> Void
    ) async throws -> Conversation {
        try await inTurn(.group(id)) {
            let group = try await self.ask(.groupInfo(id), GroupInfoReply.self).groupInfo
            var edited = (record: group.record, preferences: group.preferences)
            change(&edited)
            return try await self.ask(.updateGroup(id, edited.record), GroupUpdatedReply.self)
                .toGroup.conversation
        }
    }

    public func link(of group: Int64) async throws -> GroupLink? {
        do {
            return try await ask(.groupLink(group), GroupLinkReply.self).link
        } catch ChatFailure.noGroupLink {
            return nil
        }
    }

    public func createLink(for group: Int64, role: GroupRole) async throws -> GroupLink {
        try await ask(.createGroupLink(group, role), GroupLinkReply.self).link
    }

    public func setLinkRole(_ role: GroupRole, group: Int64) async throws -> GroupLink {
        try await ask(.setGroupLinkRole(group, role), GroupLinkReply.self).link
    }

    public func deleteLink(of group: Int64) async throws {
        try await run(.deleteGroupLink(group))
    }

    public func setRole(_ role: GroupRole, member: Int64, group: Int64) async throws {
        try await run(.setRole(group: group, member: member, role))
    }

    public func block(_ isBlocked: Bool, member: Int64, group: Int64) async throws {
        try await run(.block(group: group, member: member, isBlocked))
    }

    public func remove(member: Int64, group: Int64, withMessages: Bool) async throws {
        try await run(.removeMember(group: group, member: member, withMessages: withMessages))
    }

    /// Two steps, like a link: the chat exists first, so an invitation that fails can be sent again
    /// from it. The core makes only one such chat for each member.
    public func message(member: Int64, group: Int64) async throws -> Conversation {
        let chat = try await contact(.createMemberContact(group: group, member: member))
        return (try? await accept(chat, incognito: false)) ?? chat
    }
}

// MARK: Network

extension ChatClient {
    public func network() async throws -> NetworkConfig {
        NetworkConfig(raw: try await ask(.network, NetworkReply.self).networkConfig)
    }

    /// The core checks the settings when it applies them, and drops bad ones silently when it saves.
    /// So they are applied first.
    public func set(_ network: NetworkConfig) async throws {
        try await run(.setNetwork(network.raw))
        try await editAppSettings { $0["networkConfig"] = network.raw }
    }

    public func reconnect() async throws { try await run(.reconnectServers) }

    public func operators() async throws -> [ServerOperator] {
        try await ask(.operators, OperatorsReply.self).conditions.serverOperators
            .map(ServerOperator.init)
    }

    /// The core does not check operators on their own, and would accept a choice without servers.
    public func set(_ operators: [ServerOperator]) async throws {
        var servers = try await servers()
        servers.setOperators(operators)
        try await validate(servers)
        try await run(.setOperators(.array(operators.map(\.raw))))
    }

    public func servers() async throws -> ServerList {
        ServerList(raw: try await ask(.servers(user: user()), ServersReply.self).userServers)
    }

    public func set(_ servers: ServerList) async throws {
        try await validate(servers)
        try await run(.setServers(user: user(), servers.raw))
    }

    private func validate(_ servers: ServerList) async throws {
        let command = WireCommand.validateServers(user: try user(), servers.raw)
        let problems = try await ask(command, ServersValidationReply.self).serverErrors
        guard !problems.isEmpty else { return }
        var seen: Set<String> = []
        throw ChatFailure.invalidServers(
            problems.map(\.message).filter { seen.insert($0).inserted }.joined(separator: "\n"))
    }

    public func test(_ server: ServerAddress) async throws -> ServerTest {
        try await ask(.testServer(user: user(), server), ServerTestReply.self).result
    }
}

// MARK: Calls

extension ChatClient {
    public func incomingCalls() async throws -> [IncomingCall] {
        try await ask(.callInvitations, CallInvitationsReply.self).calls
    }

    public func send(_ command: CallCommand, to contact: Int64) async throws {
        try await run(.call(contact, command))
    }

    public func set(_ settings: CallSettings) async throws {
        try await editAppSettings { settings.apply(to: &$0) }
    }
}

// MARK: App settings and local data

extension ChatClient {
    public func set(_ privacy: PrivacyOptions) async throws {
        try await editAppSettings { privacy.apply(to: &$0) }
    }

    public func retention() async throws -> Int {
        try await ask(.retention(user: user()), RetentionReply.self).chatItemTTL ?? Retention.never
    }

    public func setRetention(_ seconds: Int) async throws {
        try await run(.setRetention(user: user(), seconds))
    }

    public func setRetention(_ seconds: Int?, for ref: ConversationRef) async throws {
        try await run(.setChatRetention(user: user(), ref, seconds))
    }

    public func subscriptions() async throws -> Subscriptions {
        try await ask(.subscriptions(user: user()), SubscriptionsReply.self).subscriptions
    }

    public func serverStats() async throws -> ServerStats {
        try await ask(.serverStats(user: user()), ServerStatsReply.self).stats
    }

    public func resetServerStats() async throws { try await run(.resetServerStats) }
}

// MARK: Tags

extension ChatClient {
    public func tags() async throws -> [ChatTag] {
        try await ask(.tags(user: user()), TagsReply.self).userTags.map(\.tag)
    }

    public func createTag(_ draft: ChatTag.Draft) async throws -> [ChatTag] {
        try await ask(.createTag(draft), TagsReply.self).userTags.map(\.tag)
    }

    public func updateTag(_ id: ChatTag.ID, _ draft: ChatTag.Draft) async throws {
        try await run(.updateTag(id, draft))
    }

    public func deleteTag(_ id: ChatTag.ID) async throws { try await run(.deleteTag(id)) }
    public func reorderTags(_ ids: [ChatTag.ID]) async throws { try await run(.reorderTags(ids)) }

    public func setTags(
        _ ids: [ChatTag.ID], for ref: ConversationRef
    ) async throws -> [ChatTag.ID] {
        try await ask(.setTags(ref, ids), TagsReply.self).chatTags ?? ids
    }
}
