// SPDX-License-Identifier: AGPL-3.0-only
import Dispatch
import Foundation
import Observation

/// The open conversation's messages, oldest first.
public struct ChatThread: Equatable, Sendable {
    public let id: Conversation.ID
    public internal(set) var messages: [Message] = [] {
        didSet { rows = ThreadRow.rows(for: messages) }
    }
    public private(set) var rows: [ThreadRow] = []
    public internal(set) var hasOlder = false
    public internal(set) var isLoading = true
    var cursor: Int64?

    init(id: Conversation.ID) {
        self.id = id
    }

    mutating func upsert(_ message: Message) {
        guard !replace(message) else { return }
        messages.insert(message, at: Self.place(for: message, in: messages))
    }

    /// False when the message is not here.
    @discardableResult
    mutating func replace(_ message: Message) -> Bool {
        guard let index = messages.lastIndex(where: { $0.id == message.id }) else { return false }
        let next = message.replacing(messages[index])
        if next.sentAt == messages[index].sentAt {
            messages[index] = next
        } else {
            var others = messages
            others.remove(at: index)
            others.insert(next, at: Self.place(for: next, in: others))
            messages = others
        }
        return true
    }

    /// Almost always the end, so the search starts there.
    private static func place(for message: Message, in messages: [Message]) -> Int {
        messages.lastIndex { $0.isBefore(message) }.map { $0 + 1 } ?? 0
    }

    /// Both together, each message once. The newer copies win.
    static func merge(_ messages: [Message], with newer: [Message]) -> [Message] {
        var merged = Dictionary(messages.map { ($0.id, $0) }) { $1 }
        for message in newer {
            merged[message.id] = merged[message.id].map(message.replacing) ?? message
        }
        return merged.values.sorted { $0.isBefore($1) }
    }
}

public struct ShellAlert: Equatable, Sendable {
    public let title: String
    public let message: String
}

/// What the open sheet shows. Closing the sheet or purging replaces all of it at once.
public struct SheetContent: Equatable, Sendable {
    /// The one-time link made in this sheet. Its chat is in the list.
    public internal(set) var invitationID: Conversation.ID?
    public internal(set) var offer: ConnectOffer?
    public internal(set) var address: ContactAddress?
    public internal(set) var profiles: [ChatProfile] = []
    public internal(set) var contact: ContactDetails?
    public internal(set) var securityCode: SecurityCode?
    public internal(set) var group: GroupDetails?
    public internal(set) var groupLink: GroupLink?
    public internal(set) var members: [GroupMember] = []
    public internal(set) var network: NetworkConfig?
    public internal(set) var callSettings: CallSettings?
    public internal(set) var operators: [ServerOperator] = []
    public internal(set) var servers: ServerList?
    public internal(set) var channel: NewChannel?
    public internal(set) var relays: [ChannelRelay] = []
    public internal(set) var stats: ServerStats?
    /// Seconds for the active profile, or zero to keep everything.
    public internal(set) var retention: Int?
    public internal(set) var usage: FileUsage?
    public internal(set) var archive: ArchiveExport?
    public internal(set) var message: MessageInfo?
    /// Commands of the developer console and the answers, oldest first.
    public internal(set) var console: [ConsoleEntry] = []
    public internal(set) var photo: OpenPhoto?
    public internal(set) var forward: ForwardRun?
    /// Its folder is deleted when the sheet closes.
    public internal(set) var share: IncomingShare?
    /// A decrypted copy, deleted when the sheet closes.
    public internal(set) var file: URL?
}

/// Root state of the shell. Decrypted content lives only here and only while the gate allows it.
@MainActor
@Observable
public final class ShellModel {
    public typealias Authenticate = @Sendable () async -> Bool
    public typealias SetAppIcon = @MainActor @Sendable (AppIconOption) async throws -> Void

    public enum Stage: Equatable, Sendable {
        case starting
        case needsProfile
        /// The chats were sent to another iPhone, and the owner has to say whether they arrived.
        case moveUnconfirmed
        case ready
        case failed(String)
    }

    public enum Sheet: Hashable, Identifiable, Sendable {
        case connect
        case newGroup
        case settings
        case contact(Int64)
        case group(Int64)
        /// One member of a group, with what we can do about them.
        case member(group: Int64, id: Int64)
        case newChannel
        /// Edits the tags, or picks the ones of a chat.
        case tags(Conversation.ID?)
        case servers
        case message(Message.ID)
        case forward([Message.ID])
        /// Asks where to put what another app has shared.
        case incomingShare
        case share(Message.ID)
        case photo(Message.ID)
        case video(Message.ID)
        case file(Message.ID)
        case camera
        /// What waits in the composer.
        case draft(StagedItem.ID, DraftPreview)

        public var id: Self { self }
    }

    public internal(set) var stage = Stage.starting
    public internal(set) var profile: ChatProfile?
    public internal(set) var conversations: [Conversation] = [] {
        didSet {
            filterList()
            if mediaPanel.current != nil,
                selected?.canSend != true || selected?.canSendFiles != true
            {
                mediaPanel.close()
            }
        }
    }
    public private(set) var sections = ChatList.Sections(requests: [], chats: [])
    /// Tags of the active profile, in the user's order.
    public internal(set) var tags: [ChatTag] = []
    public internal(set) var thread: ChatThread?
    /// Nil until the core has answered, and for anything but a connected contact.
    public internal(set) var threadEncryption: ContactDetails.Encryption?
    /// Everyone in the open group, for mentions. Empty in any other chat.
    public internal(set) var threadMembers: [GroupMember] = []
    @ObservationIgnored var isReadingMembers = false
    @ObservationIgnored var encryptionRead: Task<Void, Never>?
    /// The search in the open chat. Nil while there is none.
    public internal(set) var search: ThreadSearch?
    /// Messages marked for one action. Nil while nothing is being picked.
    public internal(set) var picked: Set<Message.ID>?
    /// Blurred photos of the open chat that the user uncovered.
    public internal(set) var revealed: Set<Message.ID> = []
    public internal(set) var privacy = PrivacyOptions() {
        didSet { if privacy.showsPreviews != oldValue.showsPreviews { filterList() } }
    }
    /// Nil until the core has answered.
    public internal(set) var subscriptions: Subscriptions?
    /// Shows on own messages whether they went through private routing.
    public var showsRouting: Bool
    public var appearance: AppearanceOptions
    public var reactionOptions: ReactionOptions
    public internal(set) var appIcon: AppIconOption
    public internal(set) var isChangingAppIcon = false
    var supportsAppIcons = true
    /// Shows the database IDs of chats and messages on their info sheets.
    public var showsDeveloperOptions: Bool
    public internal(set) var selection: Conversation.ID?
    public private(set) var busy: Set<Conversation.ID> = []
    public internal(set) var gate: PrivacyGate
    public var query = "" {
        didSet { filterList() }
    }
    public var filter = ChatList.Filter.all {
        didSet { filterList() }
    }
    public var sheet: Sheet? {
        didSet { if sheet != oldValue { clearSheetContent() } }
    }
    public var alert: ShellAlert?
    /// The message the composer answers.
    public var replyTarget: Message? {
        didSet {
            awaitedReply = nil
            draftsChanged()
        }
    }
    /// The user has just chosen what to answer, and the composer has not taken the keyboard yet. A reply
    /// that comes back with a draft leaves it alone.
    public var wantsReplyFocus = false {
        didSet { if wantsReplyFocus { replyFocusClaims += 1 } }
    }
    /// Still tells of a claim after the composer has taken the keyboard.
    @ObservationIgnored public private(set) var replyFocusClaims = 0
    /// The reply of a draft, until the core has given its message back.
    @ObservationIgnored var awaitedReply: Message.ID?
    /// The message the composer replaces.
    public var editTarget: Message? {
        didSet { if editTarget?.id != oldValue?.id { editMentions = editTarget?.mentions ?? [:] } }
    }
    /// What goes with the next message, in the order it is sent. Those that are ready wait with the
    /// draft when the chat or the app is left. A voice message is always alone here.
    public internal(set) var attachments: [StagedItem] = [] {
        didSet { draftsChanged() }
    }
    @ObservationIgnored var lastStagedID = 0
    @ObservationIgnored let lane = StagingLane()
    /// What the user has sent and the core has not taken yet. See `ShellModel+Outgoing`.
    public internal(set) var outgoing: [OutgoingMessage] = []
    public internal(set) var recording: VoiceRecording?
    /// What came before the piece that is being recorded, or that is the attachment. There is always
    /// one of these two while this is not empty.
    public internal(set) var voiceParts: [VoicePart] = [] {
        didSet { draftsChanged() }
    }
    public internal(set) var playback: VoicePlayback?
    /// How new messages are reported while the app is closed.
    public internal(set) var alerts: AlertOptions
    /// A backup is taking the place of the chats. Leaving the app gives up.
    public internal(set) var isImporting = false
    /// The chats on their way to a new iPhone.
    public internal(set) var moveOut = MoveOut()
    /// The chats of another iPhone on their way to this one.
    public internal(set) var moveIn = MoveIn()
    @ObservationIgnored var moveTask: Task<Void, Never>?
    /// Changes when nobody waits for a move any more.
    @ObservationIgnored var moveGeneration = 0
    /// Starts the core again after a move that was given up. The next load waits for it.
    @ObservationIgnored var moveRelease: Task<Void, any Error>?
    @ObservationIgnored var moveArchive: ArchiveExport?
    /// How long the new iPhone waits to hear that the old one is empty. Many attachments take a while.
    @ObservationIgnored var moveAnswerLimit = DispatchTimeInterval.seconds(8)
    /// What is open over the composer. It goes with the chat, and with everything that takes the place
    /// of the composer.
    public var mediaPanel = MediaPanelState()
    /// The camera records a video.
    public var isFilming = false
    /// A download that waits for the user's word.
    public var approval: FileApproval?
    var shelf = PictureShelf()
    var avatars = AvatarShelf()
    /// Photos that were asked for without a tap, so a repeated event does not ask again.
    @ObservationIgnored private var acceptedPhotos: Set<MessageFile.ID> = []

    public internal(set) var content = SheetContent()
    public private(set) var isWorking = false
    public let isCoreLinked: Bool

    /// First choice wherever the user picks a name for a new chat.
    public var incognitoByDefault: Bool

    /// Text the user typed and has not sent, by conversation. It stays until an explicit lock, and
    /// `DraftStore` has a copy for the next launch.
    @ObservationIgnored public var drafts: [Conversation.ID: String] = [:] {
        didSet {
            if !draftMentions.isEmpty {
                draftMentions = draftMentions.filter { drafts[$0.key] != nil }
            }
            draftsChanged()
        }
    }
    /// Members chosen for the drafts. They go with the text.
    @ObservationIgnored var draftMentions: [Conversation.ID: Mentions.Names] = [:]
    /// Members named in the message that is being edited.
    @ObservationIgnored var editMentions: Mentions.Names = [:]
    /// Drafts of the chats that are not open, for the list.
    public internal(set) var draftLines: [Conversation.ID: String] = [:]
    /// Changes when the open chat loses its draft without the composer.
    public internal(set) var draftResets = 0
    @ObservationIgnored var held: [Conversation.ID: HeldDraft] = [:]
    /// The profile of the drafts in memory. Nil until they were read.
    @ObservationIgnored var draftOwner: Int64?
    @ObservationIgnored var isDraftSaveDue = false
    let draftKeeper: DraftKeeper?

    /// The chat list beside the thread.
    public var split: SplitState {
        didSet {
            guard split != oldValue else { return }
            saveSplit(split)
            if split.mode == .rail { showAllChats() }
        }
    }
    @ObservationIgnored private let saveSplit: @MainActor (SplitState) -> Void

    /// What the microphone writes. Nil until it does.
    @ObservationIgnored var capture: URL?
    /// Where the recorder goes on at the limit. Nil until that is near.
    @ObservationIgnored var nextCapture: URL?
    @ObservationIgnored var lastOutgoingID = 0
    /// The last delivery of each chat, which the next one waits for.
    @ObservationIgnored var deliveries: [Conversation.ID: Task<Void, Never>] = [:]
    /// The core has to stay awake for these as well.
    @ObservationIgnored var forwardsUnderway = 0
    /// What a forward could not send while nobody could be told.
    @ObservationIgnored var unreportedForward: (run: ForwardRun, chats: [Conversation.ID])?
    @ObservationIgnored var outgoingWaiters: [AsyncStream<Void>.Continuation] = []
    /// The core has stopped, and takes nothing before the next load.
    @ObservationIgnored var isCoreStopped = false
    /// A purge left files that a submitted message still needed.
    @ObservationIgnored var mustRemoveLeftovers = false
    /// Changes when another sound is wanted, or none.
    @ObservationIgnored var playbackGeneration = 0
    /// The voice message that was tapped before it was here. It plays as soon as it is.
    var pendingVoicePlay: Message.ID?
    /// Stays for all voice messages until the app ends.
    public internal(set) var voiceSpeed = VoiceSpeed.normal

    /// Nil in a build without the App Group.
    let shares: PendingShareStore?
    /// Waits for the lock and the chats.
    @ObservationIgnored var awaitedShare: UUID?
    @ObservationIgnored var knownShares: Set<UUID> = []
    let voice: VoiceTools?
    /// Nil where the app has no WebRTC.
    public let calls: CallCenter?
    let askForAlerts: @Sendable () async -> Bool
    let backend: any ChatBackend
    let authenticate: Authenticate
    let setAppIcon: SetAppIcon?
    let decode: DecodePicture
    let images: any ImageCleaner
    let mover: (any MoveTransport)?
    /// Takes back what the app has asked of iOS for chats that are gone.
    let forgetDevice: @MainActor () -> Void
    private let waitForCore: @MainActor () async -> Void
    /// Changes with a purge and with the active profile. Outdates everything about chats.
    private(set) var contentGeneration = 0
    /// Changes when the sheet does. Outdates what the sheet was reading, but not a change it made.
    private(set) var sheetGeneration = 0
    /// Changes when nobody waits for a recording any more.
    var attachmentGeneration = 0
    /// Changes when nobody waits for a backup any more.
    var archiveGeneration = 0
    /// Holds no result, because that would keep the passphrase in memory.
    var lastExport: Task<Void, any Error>?
    /// Events that arrive while the list is being read. Nil when they can be applied at once.
    private var backlog: [ChatEvent]?
    private(set) var isLoaded = false
    private var mustReadAgain = false
    private var isMarkingRead = false
    private var listener: Task<Void, Never>?

    public init(
        isCoreLinked: Bool,
        requiresAuthentication: Bool,
        lockDelay: LockDelay = .standard,
        incognitoByDefault: Bool = false,
        showsRouting: Bool = false,
        showsDeveloperOptions: Bool = false,
        appearance: AppearanceOptions = AppearanceOptions(),
        reactionOptions: ReactionOptions = ReactionOptions(),
        appIcon: AppIconOption = .oledFog,
        setAppIcon: SetAppIcon? = nil,
        alerts: AlertOptions = AlertOptions(),
        split: SplitState = SplitState(),
        saveSplit: @escaping @MainActor (SplitState) -> Void = { _ in },
        drafts: (any DraftStore)? = nil,
        shares: PendingShareStore? = nil,
        voice: VoiceTools? = nil,
        calls: CallCenter? = nil,
        backend: any ChatBackend,
        authenticate: @escaping Authenticate,
        decode: @escaping DecodePicture = { _, _ in nil },
        images: any ImageCleaner,
        mover: (any MoveTransport)? = nil,
        forgetDevice: @escaping @MainActor () -> Void = {},
        askForAlerts: @escaping @Sendable () async -> Bool = { false },
        waitForCore: @escaping @MainActor () async -> Void = {}
    ) {
        self.isCoreLinked = isCoreLinked
        self.incognitoByDefault = incognitoByDefault
        self.showsRouting = showsRouting
        self.showsDeveloperOptions = showsDeveloperOptions
        self.appearance = appearance
        self.reactionOptions = reactionOptions
        self.appIcon = appIcon
        self.setAppIcon = setAppIcon
        self.alerts = alerts
        self.split = split
        self.saveSplit = saveSplit
        draftKeeper = drafts.map(DraftKeeper.init)
        self.shares = shares
        self.voice = voice
        self.calls = calls
        self.askForAlerts = askForAlerts
        gate = PrivacyGate(requiresAuthentication: requiresAuthentication, lockDelay: lockDelay)
        self.backend = backend
        self.authenticate = authenticate
        self.decode = decode
        self.images = images
        self.mover = mover
        self.forgetDevice = forgetDevice
        self.waitForCore = waitForCore
        calls?.shell = self
    }

    /// A connection link in the search field.
    public var queriedLink: ConnectLink? { ConnectLink(searching: query) }

    public var gap: ChatList.Gap? {
        guard queriedLink == nil else { return nil }
        return ChatList.gap(in: conversations, showing: sections, query: query, filter: filter)
    }

    /// The avatars alone have no place that tells of a search or a filter.
    public func showAllChats() {
        if !query.isEmpty { query = "" }
        if filter != .all { filter = .all }
    }

    public var selected: Conversation? {
        conversations.first { $0.id == selection }
    }

    /// Contacts that can be invited to a group. The core refuses the ones who know us by a random
    /// name, because the group would show them another.
    public var contacts: [Conversation] {
        conversations.filter {
            if case .contact = $0.ref { $0.status == .ready && !$0.isIncognito } else { false }
        }
    }

    // MARK: Privacy

    /// Changes the lock only after a successful check, so a device that cannot authenticate never
    /// locks its owner out.
    @discardableResult
    public func setRequiresAuthentication(_ required: Bool) -> Task<Void, Never> {
        Task {
            if await authenticate() { send(.requirementChanged(required)) }
        }
    }

    /// Covers and purges before returning. The task finishes any prompt or load that follows.
    @discardableResult
    public func send(_ event: PrivacyGate.Event) -> Task<Void, Never>? {
        // At once, because iOS may end the app without another word.
        if case .phase(let phase, _) = event, phase != .active { saveDrafts(waits: true) }
        let effects = gate.reduce(event)
        if effects.contains(.purgePlaintext) { purge() }
        if effects.contains(.discardDrafts) {
            forgetDrafts()
            removeOutgoing { $0.failure != nil }
        }
        if effects.contains(.authenticate) {
            return Task { await send(.authenticated(authenticate()))?.value }
        }
        if effects.contains(.load) {
            return Task { await load() }
        }
        if gate.showsContent {
            markOpenThreadRead()
            presentShare()
        }
        return nil
    }

    /// Drops everything decrypted, except for drafts and messages that are on their way to the core.
    /// `selection` is only a row ID, so the same chat reopens later.
    private func purge() {
        abandonMove()
        forgetAwaitedShare()
        forgetChats()
        profile = nil
        sheet = nil
        alert = nil
        clearSheetContent()
        for index in outgoing.indices { outgoing[index].picture = nil }
        mustRemoveLeftovers = outgoing.contains { $0.job != nil }
        Task { [backend, keepsCaptures = mustRemoveLeftovers] in
            await backend.removeExports(keepsCaptures: keepsCaptures)
        }
    }

    /// Drops the chats of the current profile, and every answer about them that is still on its way.
    /// The open sheet stays, because deleting the active profile goes on in it.
    private func forgetChats() {
        contentGeneration += 1
        isLoaded = false
        backlog = nil
        mustReadAgain = false
        isMarkingRead = false
        isReadingMembers = false
        conversations = []
        draftLines = [:]
        tags = []
        avatars = AvatarShelf()
        subscriptions = nil
        acceptedPhotos = []
        query = ""
        filter = .all
        clearThread()
        busy = []
        stage = .starting
    }

    /// Everything that belongs to the open chat.
    private func clearThread() {
        holdDraft()
        thread = nil
        encryptionRead?.cancel()
        threadEncryption = nil
        threadMembers = []
        search = nil
        picked = nil
        mediaPanel.close()
        revealed = []
        replyTarget = nil
        wantsReplyFocus = false
        editTarget = nil
        approval = nil
        shelf = PictureShelf()
        stopPlayback()
        discardAttachment()
    }

    func clearSheetContent() {
        if let file = content.file { Task { [backend] in await backend.removeExport(file) } }
        if let share = content.share { removeShare(share.id) }
        if content.archive != nil { Task { [backend] in await backend.removeArchive() } }
        sheetGeneration += 1
        archiveGeneration += 1
        content = SheetContent()
        isWorking = false
    }

    // MARK: Loading

    public func retry() {
        stage = .starting
        Task { await load() }
    }

    func load() async {
        do {
            // A purge while waiting means the core is stopping again, so it must not be started.
            try await current {
                await self.waitForCore()
                await self.settleMove()
            }
            let profile = try await current { try await self.backend.start() }
            isCoreStopped = false
            // Before any chat is shown, because this says what of it may be seen.
            privacy = try await current { try await self.backend.privacy() }
            listen()
            guard let profile else {
                // The Keychain outlives a deleted app, and with it the drafts of chats that are gone.
                forgetDrafts()
                draftOwner = nil
                stage = .needsProfile
                return
            }
            try await loadDrafts(of: profile.userID)
            self.profile = profile
            try await readList()
            reportForward()
            lookForShare()
            await calls?.refresh()
        } catch is CancellationError {
        } catch ChatFailure.moveUnconfirmed {
            _ = moveOut.reduce(.foundUnconfirmed)
            stage = .moveUnconfirmed
        } catch {
            stage = .failed(Self.describe(error))
        }
    }

    /// Shows the chats of another profile. Nil means that none is left.
    func adopt(_ next: ChatProfile?) async {
        forgetDrafts()
        draftOwner = next?.userID
        forgetChats()
        selection = nil
        removeOutgoing { _ in true }
        profile = next
        guard next != nil else {
            stage = .needsProfile
            return
        }
        // The first profile after an erased move comes without a load that got this far.
        isCoreStopped = false
        unreportedForward = nil
        listen()
        do {
            try await readList()
            lookForShare()
        } catch is CancellationError {
        } catch {
            stage = .failed(Self.describe(error))
        }
    }

    /// Everything here is about chats that are gone. If the app was left meanwhile, the next load
    /// reads the new ones.
    func showRestoredStore() async {
        calls?.abandon()
        let isShown = gate.showsContent
        sheet = nil
        forgetDrafts()
        draftOwner = nil
        forgetChats()
        selection = nil
        removeOutgoing { _ in true }
        profile = nil
        if isShown { await load() }
    }

    /// The chats of all profiles are deleted. The open sheet stays, because it says so.
    func showErasedStore() {
        calls?.abandon()
        forgetDrafts()
        draftOwner = nil
        forgetChats()
        clearSheetContent()
        selection = nil
        removeOutgoing { _ in true }
        profile = nil
        privacy = PrivacyOptions()
        alerts = AlertOptions()
        incognitoByDefault = false
        showsRouting = false
        appearance = AppearanceOptions()
        reactionOptions = ReactionOptions()
        showsDeveloperOptions = false
        stage = .needsProfile
        forgetDevice()
    }

    /// The failure is on the root view, so nothing may cover it.
    func showFailure(_ error: any Error) {
        sheet = nil
        forgetChats()
        stage = .failed(Self.describe(error))
    }

    public func refresh() async {
        guard isLoaded else { return }
        await perform("Could not refresh") { try await self.readList() }
    }

    /// Reads the list while holding back events, then replays them on the fresh copy. Replay is
    /// safe because items up to `lastItemID` are already counted.
    private func readList() async throws {
        guard backlog == nil else {
            mustReadAgain = true
            return
        }
        backlog = []
        do {
            repeat {
                mustReadAgain = false
                conversations = ChatList.sorted(
                    try await current { try await self.backend.conversations() })
                // A list without its tags is still useful.
                tags = try await current { try? await self.backend.tags() } ?? tags
            } while mustReadAgain
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            replayBacklog()
            throw error
        }
        isLoaded = true
        stage = .ready
        replayBacklog()
        forgetDraftsOfLostChats()
        if let selection {
            if selected == nil {
                select(nil)
            } else if thread?.id != selection {
                openThread(selection)
            }
        }
        showDraftLines()
        mustRemoveLeftovers = false
        resumeOutgoing()
    }

    private func replayBacklog() {
        let held = backlog ?? []
        backlog = nil
        held.forEach(apply)
    }

    private func listen() {
        guard listener == nil else { return }
        listener = Task { [weak self, events = backend.events] in
            for await update in events { self?.receive(update) }
        }
    }

    // MARK: Events

    /// The core reports on all profiles. The others keep their news until someone switches to them.
    func receive(_ update: CoreEvent) {
        if case .call(let event) = update.event {
            calls?.receive(event, isSilenced: update.isSilenced)
            return
        }
        if let owner = update.userID, owner != profile?.userID { return }
        receive(update.event)
    }

    /// Drops events while the content is purged. The core has them on disk for the next load.
    func receive(_ event: ChatEvent) {
        if backlog != nil {
            backlog?.append(event)
        } else if isLoaded {
            apply(event)
        }
    }

    private func apply(_ event: ChatEvent) {
        switch event {
        case .newMessages(let entries):
            for entry in entries {
                apply(entry, isArrival: true)
                if let message = entry.message { acceptPhoto(message) }
            }
        case .updatedMessages(let entries):
            entries.forEach { apply($0) }
        case .removedMessages(let removals):
            apply(removals)
        case .conversation(let info, let replaced):
            upsert(info, replacing: replaced)
            if info.id == selection { refreshEncryption() }
        case .stale(let ref):
            if thread?.id == ref.id { openThread(ref.id) }
            // The results may be gone as well, and an answer on its way is already old.
            if search?.results.id == ref.id, search?.text.isEmpty == false { endSearch() }
            Task { await refresh() }
        case .call, .suspended, .other:
            break
        }
    }

    /// Never approves servers, so a photo that would show the IP address waits for a tap.
    private func acceptPhoto(_ message: Message) {
        guard privacy.accepts(message), let file = message.file,
            acceptedPhotos.insert(file.id).inserted
        else { return }
        Task {
            await perform(nil) {
                self.apply(
                    try await self.current {
                        try await self.backend.receive(file.id, approvesServers: false)
                    })
            }
        }
    }

    /// `isArrival` says that nobody has seen the message yet. It can still have a lower ID than the
    /// last one, because replies and events reach us on two ways.
    func apply(_ entry: ChatEntry, isArrival: Bool = false) {
        var chat = upserted(entry.conversation)
        let isNew = entry.itemID > chat.lastItemID
        let isReading = isReading(chat.id)
        if isNew { chat.lastItemID = entry.itemID }
        if let message = entry.message {
            if isNew, message.isUnread { chat.unread += 1 }
            if isNew || isArrival {
                chat.lastActivity = max(chat.lastActivity, message.sentAt)
            }
            if case .setting = message.body {
            } else if let preview = chat.preview, preview.id == message.id {
                chat.preview = message.replacing(preview)
            } else if isNew || isArrival, chat.preview?.isBefore(message) != false {
                chat.preview = message
            }
            if thread?.id == chat.id {
                // An update can be about a message that is not loaded, or deleted by now.
                if isNew || isArrival { thread?.upsert(message) } else { thread?.replace(message) }
            }
            if search?.results.id == chat.id { search?.results.replace(message) }
        }
        store(chat)
        if chat.id == selection, entry.message.map(mayChangeEncryption) == true {
            refreshEncryption()
        }
        if let message = entry.message { playIfPending(message, in: chat.id) }
        if isReading { markOpenThreadRead() }
    }

    private func apply(_ removals: [MessageRemoval]) {
        var previewIsGone = false
        for removal in removals {
            switch removal {
            case .marked(let entry):
                apply(entry)
            case .gone(let ref, let id):
                if thread?.id == ref.id {
                    thread?.messages.removeAll { $0.id == id }
                    search?.results.messages.removeAll { $0.id == id }
                    picked?.remove(id)
                    if pendingVoicePlay == id { pendingVoicePlay = nil }
                }
                if conversations.contains(where: { $0.id == ref.id && $0.preview?.id == id }) {
                    previewIsGone = true
                }
            }
        }
        if previewIsGone { Task { await refresh() } }
    }

    private func upserted(_ info: Conversation) -> Conversation {
        conversations.first { $0.id == info.id }?.updated(from: info) ?? info
    }

    func upsert(_ info: Conversation, replacing replaced: ConversationRef? = nil) {
        store(upserted(info))
        guard let replaced, replaced != info.ref else { return }
        conversations.removeAll { $0.id == replaced.id }
        if selection == replaced.id { select(info.id) }
    }

    private func store(_ chat: Conversation) {
        var next = conversations.filter { $0.id != chat.id }
        next.append(chat)
        conversations = ChatList.sorted(next)
        if chat.isClosed, hasDraft(chat.id) { forgetDraft(of: chat.id) }
    }

    /// Changes one chat in the list, if it is still there.
    func edit(_ id: Conversation.ID, _ change: (inout Conversation) -> Void) {
        guard var chat = conversations.first(where: { $0.id == id }) else { return }
        change(&chat)
        store(chat)
    }

    private func filterList() {
        sections = ChatList.sections(
            conversations, matching: query, filter: filter,
            searchesMessages: privacy.showsPreviews)
    }

    // MARK: Thread

    public func select(_ id: Conversation.ID?) {
        guard id != selection else { return }
        if !privacy.keepsDrafts, let selection { drafts[selection] = nil }
        clearThread()
        selection = id
        if let id { openThread(id) }
        showDraftLines()
    }

    private func openThread(_ id: Conversation.ID) {
        guard isLoaded, let chat = conversations.first(where: { $0.id == id }), chat.ref.hasMessages
        else { return }
        if thread?.id != id { thread = ChatThread(id: id) }
        takeUpDraft(of: chat)
        refreshEncryption()
        markOpenThreadRead()
        // What is shown now is read again, because some of it may be deleted.
        let shown = Dictionary((thread?.messages ?? []).map { ($0.id, $0) }) { $1 }
        Task {
            await perform("Could not open the chat") {
                let page = try await self.current {
                    try await self.backend.page(of: chat.ref, before: nil, matching: nil)
                }
                guard let live = self.thread, live.id == id else { return }
                let known = Set(page.messages.map(\.id))
                // What arrived or changed meanwhile can be newer than the page.
                let newer = live.messages.filter {
                    known.contains($0.id) ? shown[$0.id] != $0 : shown[$0.id] == nil
                }
                self.thread?.messages = ChatThread.merge(page.messages, with: newer)
                self.thread?.cursor = page.cursor
                self.thread?.hasOlder = page.hasOlder
            }
            if thread?.id == id { thread?.isLoading = false }
            await loadThreadMembers()
        }
    }

    /// Reads the open chat again from nothing, after its messages were deleted.
    func forgetMessages(of id: Conversation.ID) {
        guard thread?.id == id else { return }
        clearThread()
        openThread(id)
    }

    @discardableResult
    public func loadOlder() -> Task<Void, Never>? {
        guard let thread, thread.hasOlder, !thread.isLoading, let cursor = thread.cursor,
            let chat = conversations.first(where: { $0.id == thread.id })
        else { return nil }
        self.thread?.isLoading = true
        return Task {
            await perform("Could not load older messages") {
                let page = try await self.current {
                    try await self.backend.page(of: chat.ref, before: cursor, matching: nil)
                }
                guard let live = self.thread, live.id == chat.id, live.cursor == cursor else {
                    return
                }
                self.thread?.messages = ChatThread.merge(page.messages, with: live.messages)
                self.thread?.cursor = page.cursor
                self.thread?.hasOlder = page.hasOlder
            }
            if self.thread?.id == chat.id { self.thread?.isLoading = false }
        }
    }

    private func isReading(_ id: Conversation.ID) -> Bool {
        gate.showsContent && selection == id
    }

    /// One command at a time. Messages that arrive meanwhile are picked up by another round.
    private func markOpenThreadRead() {
        guard let chat = selected, chat.isUnread, chat.ref.hasMessages, isReading(chat.id),
            !isMarkingRead
        else { return }
        isMarkingRead = true
        let seen = chat.unread
        let generation = contentGeneration
        Task {
            var succeeded = false
            await perform(nil) {
                try await self.current { try await self.backend.read(chat) }
                succeeded = true
                self.edit(chat.id) {
                    $0.unread = max(0, $0.unread - seen)
                    $0.isMarkedUnread = false
                }
            }
            guard generation == contentGeneration else { return }
            isMarkingRead = false
            if succeeded { markOpenThreadRead() }
        }
    }

    /// Returns false when the message was not changed, so the composer keeps its text.
    public func saveEdit(_ text: String) async -> Bool {
        guard let chat = selected, chat.canSend, let message = editTarget else { return false }
        let text = privacy.outgoing(text.trimmingCharacters(in: .whitespacesAndNewlines))
        // Only a caption can go away.
        guard !text.isEmpty || message.attachment != nil else { return false }
        let mentions = Mentions.used(editMentions, in: text)
        guard text != message.editText || mentions != message.mentions else {
            editTarget = nil
            return true
        }
        return await perform("Message not changed") {
            let entry = try await self.current {
                try await self.backend.update(
                    message, in: chat.ref, text: text, mentions: mentions)
            }
            if self.editTarget?.id == message.id { self.editTarget = nil }
            if let entry { self.apply(entry) }
        }
    }

    @discardableResult
    public func delete(_ ids: [Message.ID], forEveryone: Bool) -> Task<Void, Never>? {
        guard let chat = selected, !ids.isEmpty else { return nil }
        return Task {
            await perform(ids.count == 1 ? "Message not deleted" : "Messages not deleted") {
                let removals = try await self.current {
                    try await self.backend.delete(ids, in: chat.ref, forEveryone: forEveryone)
                }
                self.apply(removals)
            }
        }
    }

    // MARK: Conversations

    /// Accepts a request or invitation, or retries a prepared chat.
    @discardableResult
    public func accept(_ chat: Conversation, incognito: Bool = false) -> Task<Void, Never> {
        act(on: chat, "Could not connect") {
            let accepted = try await self.current {
                try await self.backend.accept(chat, incognito: incognito)
            }
            self.upsert(accepted, replacing: chat.ref)
        }
    }

    /// Deletes a chat, leaves and deletes a group, or rejects a request.
    @discardableResult
    public func remove(_ chat: Conversation) -> Task<Void, Never> {
        act(on: chat, "Could not delete the chat") {
            try await self.current { try await self.backend.remove(chat) }
            self.conversations.removeAll { $0.id == chat.id }
            self.forgetDraft(of: chat.id)
            self.removeOutgoing { $0.chat == chat.id }
            if self.selection == chat.id { self.select(nil) }
        }
    }

    func act(
        on chat: Conversation, _ title: String, _ work: @escaping () async throws -> Void
    ) -> Task<Void, Never> {
        guard busy.insert(chat.id).inserted else { return Task {} }
        return Task {
            await perform(title, work)
            busy.remove(chat.id)
        }
    }

    // MARK: Work

    /// `perform` for a sheet, one operation at a time. The operation gets the `sheetGeneration` it
    /// started with, because the sheet may change while it waits.
    @discardableResult
    func work(_ title: String, _ operation: (Int) async throws -> Void) async -> Bool {
        guard !isWorking else { return false }
        let generation = sheetGeneration
        isWorking = true
        let succeeded = await perform(title) { try await operation(generation) }
        if generation == sheetGeneration { isWorking = false }
        return succeeded
    }

    /// Runs `work` and throws `CancellationError` when the content was purged meanwhile, so a late
    /// answer never puts plaintext back.
    func current<Value: Sendable>(
        _ work: @escaping () async throws -> Value
    ) async throws -> Value {
        let generation = contentGeneration
        let result: Result<Value, any Error>
        do {
            result = .success(try await work())
        } catch {
            result = .failure(error)
        }
        guard generation == contentGeneration else { throw CancellationError() }
        return try result.get()
    }

    /// `current` for what only the open sheet shows. Use `current` alone for a change whose result
    /// also belongs in the chat list or the profile, and `requireSheet` before touching the sheet.
    func currentSheet<Value: Sendable>(
        _ work: @escaping () async throws -> Value
    ) async throws -> Value {
        let generation = sheetGeneration
        let result: Result<Value, any Error>
        do {
            result = .success(try await current(work))
        } catch {
            result = .failure(error)
        }
        try requireSheet(generation)
        return try result.get()
    }

    func requireSheet(_ generation: Int) throws {
        guard generation == sheetGeneration else { throw CancellationError() }
    }

    /// Reports failures under `title`. Nil keeps them quiet.
    @discardableResult
    func perform(_ title: String?, _ work: () async throws -> Void) async -> Bool {
        do {
            try await work()
            return true
        } catch is CancellationError {
            return false
        } catch {
            if let title { alert = ShellAlert(title: title, message: Self.describe(error)) }
            return false
        }
    }

    public static func describe(_ error: any Error) -> String {
        (error as? ChatFailure)?.message ?? (error as? any LocalizedError)?.errorDescription
            ?? "Something went wrong (\(type(of: error)))."
    }
}
