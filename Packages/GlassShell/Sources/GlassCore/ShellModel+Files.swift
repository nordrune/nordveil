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

    /// Encrypts a photo and keeps it in the composer. `read` gets the bytes from the picker or the
    /// camera, and the picture shows as soon as they are there.
    public func attachPhoto(_ read: @escaping @Sendable () async throws -> Data) async {
        let photo = PhotoSource(read)
        await stage(photoJob(photo, isFullSize: false), photo: photo)
    }

    private func photoJob(_ photo: PhotoSource, isFullSize: Bool) -> StagingJob {
        StagingJob(.photo) { try await self.staged(photo, isFullSize: isFullSize, for: $0) }
    }

    private func staged(
        _ photo: PhotoSource, isFullSize: Bool, for job: StagingJob
    ) async throws -> StagedFile {
        let data = try await photo.data()
        Task { await self.show(data, for: job) }
        // The other size may be wanted by now.
        try Task.checkCancellation()
        let image = try await images.cleanPhoto(data, isFullSize: isFullSize)
        try Task.checkCancellation()
        return try await backend.stagePhoto(image)
    }

    /// Photos can go in full size. For anything else there is no choice.
    public var canChooseSize: Bool { photoSource != nil }

    /// Encrypts the photo again in the other size, and deletes what there was. A message that is sent
    /// right after this waits for the new one.
    @discardableResult
    public func setFullSize(_ isOn: Bool) -> Task<Void, Never>? {
        guard let photoSource, isOn != isFullSize else { return nil }
        isFullSize = isOn
        dropStaged()
        let job = photoJob(photoSource, isFullSize: isOn)
        staging = job
        return Task { await follow(job) }
    }

    /// Takes the place and the camera out of a still image first. Any other file goes as it is.
    public func attachFile(at url: URL) async {
        await stage(
            StagingJob(.file(name: url.lastPathComponent)) { _ in try await self.staged(url) })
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

    /// `convert` writes a video without location and camera data into the file it gets. It can be
    /// asked again after a failure, so only `cleanUp` deletes the original.
    public func attachVideo(
        _ convert: @escaping @Sendable (URL) async throws -> VideoClip,
        cleanUp: @escaping @Sendable () async -> Void = {}
    ) async {
        await stage(
            StagingJob(.video(seconds: 0), cleanUp: cleanUp) {
                try await self.staged(convert, for: $0)
            })
    }

    private func staged(
        _ convert: @Sendable (URL) async throws -> VideoClip, for job: StagingJob
    ) async throws -> StagedFile {
        let file = try await backend.reserveCapture(name: "video.mp4")
        let clip: VideoClip
        do {
            clip = try await convert(file)
        } catch {
            await backend.removeCapture(file)
            throw error
        }
        Task { await self.show(clip.frame, for: job) }
        return try await backend.stageVideo(at: file, clip)
    }

    /// Whether the composer takes an attachment now. It takes text always.
    public var canAttach: Bool {
        selected?.canSend == true && selected?.canSendFiles == true && editTarget == nil
            && recording == nil && !isStaging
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
        let job = StagingJob(kind, cleanUp: cleanUp) { job in
            let content = try await withTaskCancellationHandler {
                try await reading.value
            } onCancel: {
                reading.cancel()
            }
            try Task.checkCancellation()
            switch content {
            case .photo(let data):
                let photo = PhotoSource { data }
                if self.staging === job { self.photoSource = photo }
                return try await self.staged(photo, isFullSize: false, for: job)
            case .video(let raw):
                return try await self.staged({ try await convert(raw, $0) }, for: job)
            case .file(let file):
                return try await self.staged(file)
            }
        }
        guard canAttach else {
            job.dispose(in: backend)
            return await job.disposed()
        }
        await stage(job)
    }

    /// Voice messages have a permission of their own, whatever the chat says about files.
    func stage(
        _ job: StagingJob, isVoice: Bool = false, photo: PhotoSource? = nil
    ) async {
        guard selected?.canSend == true, isVoice || selected?.canSendFiles == true, !isStaging
        else {
            job.dispose(in: backend)
            return await job.disposed()
        }
        // The parts of the same recording stay, and nothing else is there after one.
        if isVoice { attachmentGeneration += 1 } else { discardAttachment() }
        editTarget = nil
        photoSource = photo
        staging = job
        await follow(job)
    }

    /// Puts what the job makes into the composer, if that still waits for it.
    func follow(_ job: StagingJob) async {
        await perform("Could not attach this") {
            let result = await job.result()
            if self.staging === job, self.attachmentPicture == nil,
                let preview = try? result.get().preview
            {
                await self.show(preview, for: job)
            }
            // The composer gave it up, or a submitted message has it now.
            guard self.staging === job else {
                await job.disposed()
                throw CancellationError()
            }
            self.staging = nil
            do {
                self.attachment = try result.get()
            } catch {
                if self.isFullSize {
                    // The photo itself may be fine, and the camera keeps no other copy.
                    self.setFullSize(false)
                } else {
                    (self.photoSource, self.attachmentPicture) = (nil, nil)
                    self.closeDraft()
                    if let last = self.takeUpLastPart() { Task { await self.follow(last) } }
                }
                job.dispose(in: self.backend)
                await job.disposed()
                throw error
            }
        }
    }

    /// Shows a picture beside the attachment it belongs to, wherever that is by now.
    private func show(_ data: Data, for job: StagingJob) async {
        if staging === job, attachmentPicture != nil { return }
        let picture = await decoded(data, Self.bubblePixels)
        guard isLoaded else { return }
        if staging === job {
            attachmentPicture = attachmentPicture ?? picture
        } else if let index = outgoing.firstIndex(where: { $0.job === job }) {
            outgoing[index].picture = outgoing[index].picture ?? picture
        }
    }

    /// Also gives up one that is still being encrypted. A submitted message keeps its own.
    public func discardAttachment() {
        cancelRecording()
        attachmentGeneration += 1
        dropStaged()
        photoSource?.cancel()
        (photoSource, isFullSize, attachmentPicture) = (nil, false, nil)
        closeDraft()
    }

    /// Nil while there is nothing to look at. A photo opens while it is still being encrypted, and a
    /// video only afterwards, because its viewer plays the encrypted file.
    public var draftPreview: DraftPreview? {
        guard attachmentPicture != nil else { return nil }
        if photoSource != nil { return .photo }
        return switch attachment?.kind {
        case .photo: .photo
        case .video: .video
        case .voice, .file, nil: nil
        }
    }

    public func openDraft() {
        guard sheet == nil, let draftPreview else { return }
        stopPlayback()
        sheet = .draft(draftPreview)
    }

    /// The viewer never outlives what it shows.
    func closeDraft() {
        if case .draft = sheet { sheet = nil }
    }

    public func loadDraft() async {
        if draftPreview == .photo {
            let (photoSource, source) = (photoSource, attachment?.source)
            await loadPhoto {
                // The original is gone once the app was left, but the encrypted copy is not.
                let data =
                    if let photoSource {
                        try await photoSource.data()
                    } else if let source {
                        try await self.backend.contents(of: source)
                    } else {
                        throw ChatFailure.unreadableFile
                    }
                return await self.decoded(data, Self.screenPixels).map {
                    OpenPhoto(picture: $0, data: nil, name: "Photo")
                }
            }
        } else if let attachment {
            await loadFile { (attachment.source, attachment.name) }
        }
    }

    /// Deletes the encrypted file, or the one that is being made.
    private func dropStaged() {
        staging?.dispose(in: backend)
        if let attachment {
            if isCurrent(attachment.source) { stopPlayback() }
            Task { [backend] in await backend.discard(attachment) }
        }
        (staging, attachment) = (nil, nil)
        dropVoiceParts()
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
