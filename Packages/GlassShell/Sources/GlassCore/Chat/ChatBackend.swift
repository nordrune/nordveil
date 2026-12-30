// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Everything the shell asks of a chat engine.
public protocol ChatBackend: MessageBackend, FileBackend, ProfileBackend, ContactBackend,
    GroupBackend, NetworkBackend, SettingsBackend, TagBackend, CallBackend
{
    /// Changes the engine reports on its own, for every profile. One consumer.
    var events: AsyncStream<CoreEvent> { get }

    /// Opens the database and starts receiving. Nil means there is no profile yet.
    func start() async throws -> ChatProfile?
    func version() async throws -> VersionInfo
    /// Sends the text to the engine as it is, and returns the answer the same way.
    func runRawCommand(_ command: String) async throws -> String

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
    /// With `text`, only the messages that contain it.
    func page(
        of ref: ConversationRef, before cursor: Int64?, matching text: String?
    ) async throws -> MessagePage
    /// `asGroup` writes in the name of a channel.
    func send(
        _ text: String, file: StagedFile?, to ref: ConversationRef, asGroup: Bool, quoting: Int64?
    ) async throws -> [ChatEntry]
    /// Changes the text or the caption, and nothing else.
    func update(
        _ message: Message, in ref: ConversationRef, text: String
    ) async throws -> ChatEntry?
    func react(
        _ emoji: String, _ isOn: Bool, to id: Int64, in ref: ConversationRef
    ) async throws -> ChatEntry?
    /// Can return fewer messages than asked for, and throws when there are none.
    func forward(
        _ ids: [Int64], from source: ConversationRef, to target: ConversationRef, asGroup: Bool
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
    /// Encrypts a photo as it is. Only the picture inside the message is made smaller.
    func stageFullPhoto(_ photo: CleanImage) async throws -> StagedFile
    /// `name` is what the other side sees.
    func stageFile(at url: URL, name: String) async throws -> StagedFile
    /// An empty protected file for the microphone or a video on its way to `stageVoice` or
    /// `stageVideo`. Both delete it, whatever happens. `removeExports` does as well.
    func reserveCapture(name: String) async throws -> URL
    func stageVoice(at file: URL, seconds: Int) async throws -> StagedFile
    func stageVideo(at file: URL, _ clip: VideoClip) async throws -> StagedFile
    func removeCapture(_ file: URL) async
    /// Deletes a staged file that was not sent.
    func discard(_ file: StagedFile) async

    func receive(_ file: Int64, approvesServers: Bool) async throws -> ChatEntry
    func cancel(_ file: Int64) async throws -> ChatEntry?
    /// Decrypts into memory only.
    func contents(of source: FileSource) async throws -> Data
    /// Decrypts into a temporary file for the viewer and the share sheet.
    func export(_ source: FileSource, name: String) async throws -> URL
    func removeExport(_ file: URL) async
    /// Without `keepsCaptures`, everything the microphone, the camera, and the pickers left as well.
    func removeExports(keepsCaptures: Bool) async

    /// False when one of them was deleted from this device, which the messages do not say.
    func hasFiles(_ sources: [FileSource]) async throws -> Bool
    /// The attachments of all profiles.
    func fileUsage() async throws -> FileUsage
    func removeAllFiles() async throws
}

/// The core's app settings, and how long messages stay on this device.
public protocol SettingsBackend: Sendable {
    /// Works without a profile.
    func privacy() async throws -> PrivacyOptions
    func set(_ privacy: PrivacyOptions) async throws

    /// Seconds for the active profile, or zero to keep everything.
    func retention() async throws -> Int
    func setRetention(_ seconds: Int) async throws
    /// Nil follows the profile.
    func setRetention(_ seconds: Int?, for ref: ConversationRef) async throws
}

/// Signalling of calls, which the core encrypts, and their settings for all profiles.
public protocol CallBackend: Sendable {
    /// Calls that still ring, of every profile that is not muted.
    func incomingCalls() async throws -> [IncomingCall]
    func send(_ command: CallCommand, to contact: Int64) async throws
    func callSettings() async throws -> CallSettings
    func set(_ settings: CallSettings) async throws
}

/// Tags of the active profile, in the user's order.
public protocol TagBackend: Sendable {
    func tags() async throws -> [ChatTag]
    func createTag(_ draft: ChatTag.Draft) async throws -> [ChatTag]
    func updateTag(_ id: ChatTag.ID, _ draft: ChatTag.Draft) async throws
    func deleteTag(_ id: ChatTag.ID) async throws
    func reorderTags(_ ids: [ChatTag.ID]) async throws
    /// Returns the tags the chat has now.
    func setTags(_ ids: [ChatTag.ID], for ref: ConversationRef) async throws -> [ChatTag.ID]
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
    /// Shrinks a picked picture to what a profile can hold.
    func profileImage(from data: Data) async throws -> ProfileImage
    /// Contacts get the new picture, or lose the old one.
    func set(_ image: ProfileImage?) async throws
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
    /// Replaces everything on this device with a backup. The old store stays untouched until the new
    /// one has been checked and opened. Returns how many attachments could not be restored.
    func importArchive(from url: URL, passphrase: String) async throws -> Int

    /// Writes a backup for another iPhone and leaves the core stopped. Nothing starts it again before
    /// `cancelMoveExport`.
    func prepareMoveExport() async throws -> ArchiveExport
    /// Call before the other iPhone learns that it has everything. From here on `start` throws
    /// `ChatFailure.moveUnconfirmed`, also after the app was closed. Deletes the backup.
    func sealMove() async throws
    /// The other iPhone did not take over. Deletes the backup and starts the core again.
    func cancelMoveExport() async throws
    /// The other iPhone has the chats. Deletes everything of all profiles from this one, with the
    /// passphrase. After a failure it can be called again.
    func eraseStoreAfterMove() async throws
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
    /// Returns before the relays are ready, so `relays` has to be read again.
    func createChannel(name: String) async throws -> NewChannel
    func relays(of channel: Int64) async throws -> [ChannelRelay]
    func group(_ id: Int64) async throws -> GroupDetails
    func members(of group: Int64) async throws -> [GroupMember]
    func invite(contact: Int64, to group: Int64) async throws
    func leave(group: Int64) async throws
    func rename(group: Int64, _ names: ProfileNames) async throws -> Conversation
    func set(_ image: ProfileImage?, group: Int64) async throws -> Conversation
    func set(_ preferences: GroupPreferences, group: Int64) async throws

    func link(of group: Int64) async throws -> GroupLink?
    func createLink(for group: Int64, role: GroupRole) async throws -> GroupLink
    func setLinkRole(_ role: GroupRole, group: Int64) async throws -> GroupLink
    func deleteLink(of group: Int64) async throws

    func setRole(_ role: GroupRole, member: Int64, group: Int64) async throws
    func block(_ isBlocked: Bool, member: Int64, group: Int64) async throws
    /// `withMessages` also deletes what the member wrote, for everyone in the group.
    func remove(member: Int64, group: Int64, withMessages: Bool) async throws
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

    func subscriptions() async throws -> Subscriptions
    func serverStats() async throws -> ServerStats
    func resetServerStats() async throws
}
