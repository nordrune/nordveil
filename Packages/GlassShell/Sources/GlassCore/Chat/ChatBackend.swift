// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Everything the shell asks of a chat engine.
public protocol ChatBackend: MessageBackend, FileBackend, ProfileBackend, ContactBackend,
    GroupBackend, NetworkBackend
{
    /// Changes the engine reports on its own, for every profile. One consumer.
    var events: AsyncStream<CoreEvent> { get }

    /// Opens the database and starts receiving. Nil means there is no profile yet.
    func start() async throws -> ChatProfile?
    func version() async throws -> String

    func conversations() async throws -> [Conversation]
    func remove(_ conversation: Conversation) async throws
    func clear(_ ref: ConversationRef) async throws
    func set(_ settings: ChatSettings, for ref: ConversationRef) async throws

    /// Accepts a request or invitation, or starts a prepared chat. `incognito` counts only while
    /// `Conversation.canChooseIdentity` is true.
    func accept(_ conversation: Conversation, incognito: Bool) async throws -> Conversation

    func createInvitation(incognito: Bool) async throws -> Conversation
    /// Changes the name behind a one-time link that nobody used yet. The link stays the same.
    func setIncognito(_ incognito: Bool, connection: Int64) async throws -> Conversation
    func offer(for link: ConnectLink) async throws -> ConnectOffer
    func connect(_ offer: ConnectOffer, incognito: Bool) async throws -> Conversation
}

public protocol MessageBackend: Sendable {
    func page(of ref: ConversationRef, before cursor: Int64?) async throws -> MessagePage
    func send(
        _ text: String, file: StagedFile?, to ref: ConversationRef, quoting: Int64?
    ) async throws -> [ChatEntry]
    func update(_ id: Int64, in ref: ConversationRef, text: String) async throws -> ChatEntry?
    func react(
        _ emoji: String, _ isOn: Bool, to id: Int64, in ref: ConversationRef
    ) async throws -> ChatEntry?
    func forward(
        _ ids: [Int64], from source: ConversationRef, to target: ConversationRef
    ) async throws -> [ChatEntry]
    func info(of id: Int64, in ref: ConversationRef) async throws -> MessageInfo
    func delete(
        _ ids: [Int64], in ref: ConversationRef, forEveryone: Bool
    ) async throws
        -> [MessageRemoval]
    func markRead(_ ref: ConversationRef) async throws
    /// The user's own mark. `markRead` leaves it in place.
    func setUnread(_ isUnread: Bool, _ ref: ConversationRef) async throws
}

public protocol FileBackend: Sendable {
    /// Shrinks and encrypts a photo for the next message.
    func stagePhoto(_ data: Data) async throws -> StagedFile
    func stageFile(at url: URL) async throws -> StagedFile
    /// Deletes a staged file that was not sent.
    func discard(_ file: StagedFile) async

    func receive(_ file: Int64, approvesServers: Bool) async throws -> ChatEntry
    func cancel(_ file: Int64) async throws -> ChatEntry?
    /// Decrypts into memory only.
    func contents(of source: FileSource) async throws -> Data
    /// Decrypts into a temporary file for the viewer and the share sheet.
    func export(_ source: FileSource, name: String) async throws -> URL
    func removeExport(_ file: URL) async
    func removeExports() async
}

/// The user's own profiles, and the address of the active one.
public protocol ProfileBackend: Sendable {
    func profiles() async throws -> [ChatProfile]
    /// Makes the new profile the active one.
    func createProfile(displayName: String, fullName: String) async throws -> ChatProfile
    func switchProfile(to id: Int64) async throws -> ChatProfile
    /// The core refuses the active profile unless it is the last one.
    func deleteProfile(_ id: Int64) async throws
    func muteProfile(_ id: Int64, _ isMuted: Bool) async throws
    func rename(_ names: ProfileNames) async throws
    /// Also tells every contact whose permissions change.
    func set(_ preferences: ChatPreferences) async throws
    func set(_ option: ChatProfile.Option, _ isOn: Bool) async throws

    func address() async throws -> ContactAddress?
    func createAddress() async throws -> ContactAddress
    func deleteAddress() async throws
    func set(_ settings: AddressSettings) async throws -> ContactAddress
    func rotateAddressKeys() async throws -> ContactAddress

    /// Writes a backup to a temporary file. Nothing is received meanwhile.
    func exportArchive() async throws -> ArchiveExport
    func removeArchive() async
}

public protocol ContactBackend: Sendable {
    func contact(_ id: Int64) async throws -> ContactDetails
    func setAlias(_ alias: String, contact: Int64) async throws -> Conversation
    func set(_ preferences: ChatPreferences, contact: Int64) async throws
    func securityCode(contact: Int64) async throws -> SecurityCode
    /// Nil forgets the verification. Returns whether the contact is verified now.
    func verify(_ code: SecurityCode?, contact: Int64) async throws -> Bool
    func switchServer(contact: Int64) async throws
    /// `force` starts over even when the core sees no problem.
    func syncEncryption(contact: Int64, force: Bool) async throws
}

public protocol GroupBackend: Sendable {
    func createGroup(name: String, incognito: Bool) async throws -> Conversation
    func group(_ id: Int64) async throws -> GroupDetails
    func members(of group: Int64) async throws -> [GroupMember]
    func invite(contact: Int64, to group: Int64) async throws
    func leave(group: Int64) async throws
    func rename(group: Int64, _ names: ProfileNames) async throws -> Conversation
    func set(_ preferences: GroupPreferences, group: Int64) async throws

    func link(of group: Int64) async throws -> GroupLink?
    func createLink(for group: Int64, role: GroupRole) async throws -> GroupLink
    func setLinkRole(_ role: GroupRole, group: Int64) async throws -> GroupLink
    func deleteLink(of group: Int64) async throws

    func setRole(_ role: GroupRole, member: Int64, group: Int64) async throws
    func block(_ isBlocked: Bool, member: Int64, group: Int64) async throws
    func remove(member: Int64, group: Int64) async throws
    func message(member: Int64, group: Int64) async throws -> Conversation
}

public protocol NetworkBackend: Sendable {
    func network() async throws -> NetworkConfig
    func set(_ network: NetworkConfig) async throws
    func reconnect() async throws
    func operators() async throws -> [ServerOperator]
    func set(_ operators: [ServerOperator]) async throws
    func servers() async throws -> ServerList
    func set(_ servers: ServerList) async throws
    func test(_ server: ServerAddress) async throws -> ServerTest
}
