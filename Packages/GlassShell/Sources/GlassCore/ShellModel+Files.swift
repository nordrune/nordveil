// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A decoded picture. This package has no image types, so the app passes in the decoder, and the
/// model keeps what comes out. That way a purge drops it with everything else.
public protocol DecodedPicture: AnyObject, Sendable {}

/// Turns encoded bytes into a picture with no side longer than the given pixels. Runs off the main
/// actor.
public typealias DecodePicture = @Sendable (Data, Int) -> (any DecodedPicture)?

/// The photo on the full screen.
public struct OpenPhoto: Equatable, Sendable {
    public let picture: any DecodedPicture
    /// The bytes to share. Nil for a draft, whose original can still hold a place.
    public let data: Data?
    public let name: String

    public static func == (left: OpenPhoto, right: OpenPhoto) -> Bool {
        left.picture === right.picture && left.name == right.name
    }
}

/// What a tap on the picture in the composer opens.
public enum DraftPreview: Hashable, Sendable {
    case photo
    case video
}

/// A download that needs the user's word first.
public struct FileApproval: Equatable, Sendable {
    public let message: Message
    public let hosts: [String]
}

/// Decoded pictures of the open chat. The oldest go first when there are too many.
struct PictureShelf {
    static let limit = 60
    private(set) var pictures: [Message.ID: (picture: any DecodedPicture, isPreview: Bool)] = [:]
    private var order: [Message.ID] = []

    func needs(_ id: Message.ID, preview: Bool) -> Bool {
        guard let known = pictures[id] else { return true }
        return known.isPreview && !preview
    }

    mutating func add(_ picture: any DecodedPicture, for id: Message.ID, isPreview: Bool) {
        guard needs(id, preview: isPreview) else { return }
        pictures[id] = (picture, isPreview)
        order.removeAll { $0 == id }
        order.append(id)
        if order.count > Self.limit { pictures[order.removeFirst()] = nil }
    }
}

extension ShellModel {
    static let bubblePixels = 1_200
    /// Longest side of a photo on the full screen.
    static let screenPixels = 4_096

    // MARK: Composer

    /// Encrypted and ready to send. The first one when there are several.
    public var attachment: StagedFile? { attachments.first?.file }

    public var isStaging: Bool { attachments.contains(where: \.isPreparing) }

    /// How many more fit into the composer. A voice message makes way for them.
    public var attachmentRoom: Int {
        max(0, MediaSelection.limit - attachments.count { !$0.isVoice })
    }

    private func newStagedID() -> StagedItem.ID {
        lastStagedID += 1
        return lastStagedID
    }

    func newItem(
        _ stage: StagedItem.Stage, id: StagedItem.ID? = nil,
        placeholder: (any DecodedPicture)? = nil, photo: PhotoSource? = nil,
        isFullSize: Bool = false
    ) -> StagedItem {
        StagedItem(
            id: id ?? newStagedID(), stage: stage, placeholder: placeholder, photo: photo,
            isFullSize: isFullSize)
    }

    private func place(of job: StagingJob) -> Int? {
        attachments.firstIndex { $0.job === job }
    }

    /// Encrypts a photo and keeps it in the composer. `read` gets the bytes from the picker or the
    /// camera, and the picture shows as soon as they are there.
    public func attachPhoto(_ read: @escaping MediaPick.Read) async {
        await attach([.photo(read)]).value
    }

    /// Takes the place and the camera out of a still image first. Any other file goes as it is.
    public func attachFile(at url: URL) async { await attach([.file(url)]).value }

    /// See `MediaPick.video`.
    public func attachVideo(
        _ convert: @escaping MediaPick.Convert, cleanUp: @escaping MediaPick.CleanUp = {}
    ) async {
        await attach([.video(convert, cleanUp: cleanUp)]).value
    }

    /// Puts all of them behind what is in the composer, before it returns, so a message that is sent
    /// right after this takes them along. The task ends when they are encrypted.
    @discardableResult
    public func attach(_ picks: [MediaPick]) -> Task<Void, Never> {
        // Like the others, so that one button tells of all.
        let isFullSize = isFullSize
        return stage(picks.map { item(for: $0, isFullSize: isFullSize) })
    }

    private func item(for pick: MediaPick, isFullSize: Bool) -> StagedItem {
        let id = newStagedID()
        switch pick.source {
        case .photo(let read):
            let photo = PhotoSource(read)
            return newItem(
                .preparing(photoJob(photo, isFullSize: isFullSize, for: id)), id: id,
                placeholder: pick.placeholder, photo: photo, isFullSize: isFullSize)
        case .video(let seconds, let convert, let cleanUp):
            let job = StagingJob(.video(seconds: seconds), cleanUp: cleanUp) { _ in
                try await self.lane.run { try await self.staged(convert, for: id) }
            }
            return newItem(.preparing(job), id: id, placeholder: pick.placeholder)
        case .file(let url):
            let job = StagingJob(.file(name: url.lastPathComponent)) { _ in
                try await self.lane.run { try await self.staged(url) }
            }
            return newItem(.preparing(job), id: id)
        }
    }

    private func photoJob(
        _ photo: PhotoSource, isFullSize: Bool, for id: StagedItem.ID
    ) -> StagingJob {
        StagingJob(.photo) { _ in
            try await self.lane.run {
                try await self.staged(photo, isFullSize: isFullSize, for: id)
            }
        }
    }

    private func staged(
        _ photo: PhotoSource, isFullSize: Bool, for id: StagedItem.ID
    ) async throws -> StagedFile {
        let data = try await photo.data()
        Task { await self.show(data, for: id) }
        // The other size may be wanted by now.
        try Task.checkCancellation()
        let image = try await images.cleanPhoto(data, isFullSize: isFullSize)
        try Task.checkCancellation()
        return try await backend.stagePhoto(image)
    }

    private func staged(_ url: URL) async throws -> StagedFile {
        let name = url.lastPathComponent
        let copy = try await backend.reserveCapture(name: "image")
        let result: Result<StagedFile, any Error>
        do {
            let format = try await images.cleanFile(at: url, into: copy)
            result = .success(
                try await backend.stageFile(
                    at: format == nil ? url : copy,
                    name: format.map { FileName.image(name, as: $0) } ?? name))
        } catch {
            result = .failure(error)
        }
        await backend.removeCapture(copy)
        return try result.get()
    }

    private func staged(
        _ convert: @Sendable (URL) async throws -> VideoClip, for id: StagedItem.ID
    ) async throws -> StagedFile {
        let file = try await backend.reserveCapture(name: "video.mp4")
        let clip: VideoClip
        do {
            clip = try await convert(file)
        } catch {
            await backend.removeCapture(file)
            throw error
        }
        Task { await self.show(clip.frame, for: id) }
        return try await backend.stageVideo(at: file, clip)
    }

    /// Photos can go in full size. For anything else there is no choice.
    public var canChooseSize: Bool { attachments.contains { $0.photo != nil } }

    /// Sends the photos in full size. The first one starts without, and the next ones like it.
    public var isFullSize: Bool {
        canChooseSize && attachments.allSatisfy { $0.photo == nil || $0.isFullSize }
    }

    /// Encrypts the photos again in the other size, and deletes what there was. A message that is
    /// sent right after this waits for the new ones.
    @discardableResult
    public func setFullSize(_ isOn: Bool) -> Task<Void, Never>? {
        resize(attachments.filter { $0.isFullSize != isOn }.map(\.id), isFullSize: isOn)
    }

    @discardableResult
    private func resize(_ ids: [StagedItem.ID], isFullSize: Bool) -> Task<Void, Never>? {
        var jobs: [StagingJob] = []
        for index in attachments.indices where ids.contains(attachments[index].id) {
            guard let photo = attachments[index].photo else { continue }
            drop(attachments[index])
            let job = photoJob(photo, isFullSize: isFullSize, for: attachments[index].id)
            attachments[index].isFullSize = isFullSize
            attachments[index].stage = .preparing(job)
            jobs.append(job)
        }
        return jobs.isEmpty ? nil : follow(jobs)
    }

    /// Whether the composer takes an attachment now. It takes text always.
    public var canAttach: Bool {
        selected?.canSend == true && selected?.canSendFiles == true && editTarget == nil
            && recording == nil && attachmentRoom > 0
    }

    /// Holds the composer from the moment of the paste, so a message that is sent right after it
    /// waits, and a chat that is left takes it along. What was read goes the same way as a picked
    /// photo, video, or file. `convert` is the one of `attachVideo`, with the original first.
    public func attachPaste(
        _ kind: Message.Attachment, _ reading: Task<PastedContent, any Error>,
        convert: @escaping @Sendable (URL, URL) async throws -> VideoClip
    ) async {
        let cleanUp: @Sendable () async -> Void = { [backend] in
            reading.cancel()
            if let file = try? await reading.value.file { await backend.removeCapture(file) }
        }
        let id = newStagedID()
        let job = StagingJob(kind, cleanUp: cleanUp) { job in
            let content = try await withTaskCancellationHandler {
                try await reading.value
            } onCancel: {
                reading.cancel()
            }
            return try await self.lane.run {
                try await self.staged(content, by: job, for: id, convert)
            }
        }
        guard canAttach else {
            job.dispose(in: backend)
            return await job.disposed()
        }
        await stage([newItem(.preparing(job), id: id)]).value
    }

    private func staged(
        _ content: PastedContent, by job: StagingJob, for id: StagedItem.ID,
        _ convert: @escaping @Sendable (URL, URL) async throws -> VideoClip
    ) async throws -> StagedFile {
        switch content {
        case .photo(let data):
            let photo = PhotoSource { data }
            // The choice can change during a long read. Once the message is submitted, the
            // composer has the choice for the next one.
            let isFullSize: Bool
            if let index = place(of: job) {
                isFullSize = self.isFullSize
                attachments[index].photo = photo
                attachments[index].isFullSize = isFullSize
            } else {
                isFullSize = job.isFullSize
            }
            return try await staged(photo, isFullSize: isFullSize, for: id)
        case .video(let raw):
            return try await staged({ try await convert(raw, $0) }, for: id)
        case .file(let file):
            return try await staged(file)
        }
    }

    /// Like pasted ones, but each is read only when its turn comes, because ten photos at once would
    /// take too much memory.
    @discardableResult
    func attachShared(
        _ files: [SharedFile],
        read: @escaping @Sendable (URL, PendingShare.Kind) async throws -> PastedContent,
        convert: @escaping @Sendable (URL, URL) async throws -> VideoClip
    ) -> Task<Void, Never> {
        stage(
            files.map { file in
                let id = newStagedID()
                let kind = PendingShare.Item(kind: file.kind, name: file.url.lastPathComponent)
                    .attachment
                let cleanUp: @Sendable () async -> Void = { [backend] in
                    await backend.removeCapture(file.url)
                }
                let job = StagingJob(kind, cleanUp: cleanUp) { job in
                    try await self.lane.run {
                        let content = try await read(file.url, file.kind)
                        return try await self.staged(content, by: job, for: id, convert)
                    }
                }
                return newItem(.preparing(job), id: id)
            })
    }

    /// What does not fit is given up, and the user is told.
    private func stage(_ items: [StagedItem]) -> Task<Void, Never> {
        let isAllowed = selected?.canSend == true && selected?.canSendFiles == true
        let taken = items.prefix(isAllowed ? attachmentRoom : 0)
        let refused = items.dropFirst(taken.count).compactMap(\.job)
        refused.forEach { $0.dispose(in: backend) }
        if isAllowed, !refused.isEmpty {
            alert = ShellAlert(
                title: "Not everything was attached",
                message: "You can send \(MediaSelection.limit) attachments at a time.")
        }
        guard !taken.isEmpty else {
            return Task { for job in refused { await job.disposed() } }
        }
        // A voice message goes alone.
        if recording != nil || attachments.contains(where: \.isVoice) { discardAttachment() }
        editTarget = nil
        attachments += taken
        let work = follow(taken.compactMap(\.job))
        return Task {
            for job in refused { await job.disposed() }
            await work.value
        }
    }

    /// Starts all of them in this order.
    private func follow(_ jobs: [StagingJob]) -> Task<Void, Never> {
        jobs.forEach { $0.start() }
        let tasks = jobs.map { job in Task { await self.follow(job) } }
        return Task { for task in tasks { await task.value } }
    }

    /// Puts what the job makes into the composer, if that still waits for it.
    func follow(_ job: StagingJob) async {
        await perform("Could not attach this") {
            let result = await job.result()
            if let index = self.place(of: job), self.attachments[index].picture == nil,
                let preview = try? result.get().preview
            {
                // Small, so it only fills in until the original is decoded.
                let picture = await self.decoded(preview, Self.bubblePixels)
                if self.isLoaded, let index = self.place(of: job) {
                    self.attachments[index].placeholder = picture
                }
            }
            // The composer gave it up, or a submitted message has it now.
            guard let index = self.place(of: job) else {
                await job.disposed()
                throw CancellationError()
            }
            switch result {
            case .success(let file):
                self.attachments[index].stage = .ready(file)
            case .failure(let error):
                let item = self.attachments[index]
                if item.isFullSize {
                    // The photo itself may be fine, and the camera keeps no other copy.
                    self.resize([item.id], isFullSize: false)
                } else {
                    self.attachments.remove(at: index)
                    self.closeDraft(of: item.id)
                    if let last = self.takeUpLastPart() { Task { await self.follow(last) } }
                }
                job.dispose(in: self.backend)
                await job.disposed()
                throw error
            }
        }
    }

    /// Shows a picture beside the attachment it belongs to, wherever that is by now. By its ID,
    /// because the job is gone once the file is ready, which can be before the picture is.
    private func show(_ data: Data, for id: StagedItem.ID) async {
        if attachments.first(where: { $0.id == id })?.decoded != nil { return }
        let picture = await decoded(data, Self.bubblePixels)
        guard isLoaded, let picture else { return }
        if let index = attachments.firstIndex(where: { $0.id == id }) {
            attachments[index].decoded = picture
        } else if let index = outgoing.firstIndex(where: { $0.stagedID == id }) {
            // Better than the small one of the picker.
            outgoing[index].picture = picture
        }
    }

    /// Also gives up what is still being encrypted. A submitted message keeps its own.
    public func discardAttachment() {
        cancelRecording()
        attachmentGeneration += 1
        let items = attachments
        attachments = []
        for item in items {
            drop(item)
            item.photo?.cancel()
        }
        dropVoiceParts()
        closeDraft()
    }

    /// One of several. The parts of a long recording go together.
    public func discardAttachment(_ id: StagedItem.ID) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
        guard !attachments[index].isVoice else { return discardAttachment() }
        let item = attachments.remove(at: index)
        drop(item)
        item.photo?.cancel()
        closeDraft(of: id)
    }

    /// Deletes the encrypted file, or the one that is being made.
    private func drop(_ item: StagedItem) {
        switch item.stage {
        case .preparing(let job): job.dispose(in: backend)
        case .ready(let file):
            if isCurrent(file.source) { stopPlayback() }
            Task { [backend] in await backend.discard(file) }
        }
    }

    public func openDraft(_ id: StagedItem.ID) {
        guard sheet == nil, let preview = attachments.first(where: { $0.id == id })?.preview
        else { return }
        stopPlayback()
        sheet = .draft(id, preview)
    }

    /// The one in the open viewer.
    private var openedDraft: StagedItem? {
        guard case .draft(let id, _) = sheet else { return nil }
        return attachments.first { $0.id == id }
    }

    public func discardOpenDraft() {
        if let openedDraft { discardAttachment(openedDraft.id) }
    }

    /// The viewer never outlives what it shows. Nil closes it whatever that is.
    func closeDraft(of id: StagedItem.ID? = nil) {
        if case .draft(let shown, _) = sheet, id == nil || id == shown { sheet = nil }
    }

    public func loadDraft() async {
        guard let item = openedDraft else { return }
        if item.preview == .photo {
            let (photo, source) = (item.photo, item.file?.source)
            await loadPhoto {
                // The original is gone once the app was left, but the encrypted copy is not.
                let data =
                    if let photo {
                        try await photo.data()
                    } else if let source {
                        try await self.backend.contents(of: source)
                    } else {
                        throw ChatFailure.unreadableFile
                    }
                return await self.decoded(data, Self.screenPixels).map {
                    OpenPhoto(picture: $0, data: nil, name: "Photo")
                }
            }
        } else if let file = item.file {
            await loadFile { (file.source, file.name) }
        }
    }

    // MARK: Transfers

    /// Only for a tap, because a voice message plays as soon as it is here. Asks first when the file
    /// is on servers the user never chose.
    public func receive(_ message: Message, approvesServers: Bool = false) async {
        guard let file = message.file, file.canReceive else { return }
        let chat = selection
        if case .voice = message.attachment { pendingVoicePlay = message.id }
        await perform("Could not get the file") {
            do {
                self.apply(
                    try await self.current {
                        try await self.backend.receive(file.id, approvesServers: approvesServers)
                    })
            } catch let error where !(error is CancellationError) {
                if self.pendingVoicePlay == message.id { self.pendingVoicePlay = nil }
                guard case ChatFailure.unknownFileServers(let hosts) = error else { throw error }
                guard chat == self.selection else { return }
                self.approval = FileApproval(message: message, hosts: hosts)
            }
        }
    }

    public func cancelTransfer(_ message: Message) async {
        guard let file = message.file, file.canCancel else { return }
        if pendingVoicePlay == message.id { pendingVoicePlay = nil }
        await perform("Could not cancel") {
            var entry = try await self.current { try await self.backend.cancel(file.id) }
            entry?.message?.file?.isOfferedAgain = true
            if let entry { self.apply(entry) }
        }
    }

    /// The one thing a tap on an attachment does.
    public func open(_ message: Message) async {
        guard let file = message.file else { return }
        if isBlurred(message) {
            revealed.insert(message.id)
        } else if let source = file.source, message.isPlayable {
            await togglePlayback(of: source)
        } else if file.source != nil {
            stopPlayback()
            sheet =
                message.opensAsPhoto
                ? .photo(message.id)
                : message.opensAsVideo ? .video(message.id) : .file(message.id)
        } else if file.canReceive {
            await receive(message)
        } else if file.canCancel {
            await cancelTransfer(message)
        }
    }

    // MARK: Pictures

    /// The first tap on a blurred picture only uncovers it. It is covered again when the chat closes.
    public func isBlurred(_ message: Message) -> Bool {
        privacy.blurRadius > 0 && message.preview != nil && !message.isDeleted
            && !revealed.contains(message.id)
    }

    public func avatar(for image: ProfileImage) -> (any DecodedPicture)? {
        avatars.pictures[image]
    }

    public func loadAvatar(_ image: ProfileImage) async {
        guard avatars.pictures[image] == nil else { return }
        await perform(nil) {
            let picture = try await self.current {
                guard let data = image.data else { return (any DecodedPicture)?.none }
                return await self.decoded(data, ProfileImage.pixels)
            }
            if let picture { self.avatars.add(picture, for: image) }
        }
    }

    public func picture(for id: Message.ID) -> (any DecodedPicture)? { shelf.pictures[id]?.picture }

    /// The small picture at once, and the photo itself when it is on this device.
    public func loadPicture(for message: Message) async {
        if let preview = message.preview, shelf.needs(message.id, preview: true) {
            await shelve(message.id, isPreview: true) { preview }
        }
        guard message.attachment == .photo, let file = message.file, let source = file.source,
            file.size <= MessageFile.photoLimit, shelf.needs(message.id, preview: false)
        else { return }
        await shelve(message.id, isPreview: false) {
            try await self.backend.contents(of: source)
        }
    }

    private func shelve(
        _ id: Message.ID, isPreview: Bool, _ read: @escaping () async throws -> Data
    ) async {
        let chat = selection
        await perform(nil) {
            let picture = try await self.current {
                await self.decoded(try await read(), Self.bubblePixels)
            }
            guard let picture, chat == self.selection else { return }
            self.shelf.add(picture, for: id, isPreview: isPreview)
        }
    }

    func decoded(_ data: Data, _ pixels: Int) async -> (any DecodedPicture)? {
        await Task.detached(priority: .userInitiated) { [decode] in decode(data, pixels) }.value
    }

    private func openFile(_ id: Message.ID) throws -> (file: MessageFile, source: FileSource) {
        guard let file = message(id)?.file,
            let source = file.source
        else { throw ChatFailure.notFound }
        return (file, source)
    }

    public func loadPhoto(_ id: Message.ID) async {
        await loadPhoto {
            let (file, source) = try self.openFile(id)
            let data = try await self.backend.contents(of: source)
            return await self.decoded(data, Self.screenPixels).map {
                OpenPhoto(picture: $0, data: data, name: FileName.safe(file.name))
            }
        }
    }

    private func loadPhoto(_ read: @escaping () async throws -> OpenPhoto?) async {
        await perform("Could not open the photo") {
            let photo = try await self.currentSheet(read)
            guard let photo else { throw ChatFailure.unreadableFile }
            self.content.photo = photo
        }
    }

    /// Decrypts a copy for other apps to read. It is deleted with the sheet.
    public func loadFile(_ id: Message.ID) async {
        await loadFile {
            let (file, source) = try self.openFile(id)
            return (source, file.name)
        }
    }

    private func loadFile(_ find: () throws -> (source: FileSource, name: String)) async {
        let generation = sheetGeneration
        await perform("Could not open the file") {
            let (source, name) = try find()
            let result: Result<URL, any Error>
            do {
                result = .success(try await self.backend.export(source, name: name))
            } catch {
                result = .failure(error)
            }
            guard generation == self.sheetGeneration else {
                if case .success(let late) = result { await self.backend.removeExport(late) }
                throw CancellationError()
            }
            self.content.file = try result.get()
        }
    }
}
