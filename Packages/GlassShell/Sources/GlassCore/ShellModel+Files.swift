// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A decoded picture. This package has no image types, so the app passes in the decoder, and the
/// model keeps what comes out. That way a purge drops it with everything else.
public protocol DecodedPicture: AnyObject, Sendable {}

/// Turns encoded bytes into a picture with no side longer than the given pixels. Runs off the main
/// actor.
public typealias DecodePicture = @Sendable (Data, Int) -> (any DecodedPicture)?

/// The photo on the full screen, with the bytes to share.
public struct OpenPhoto: Equatable, Sendable {
    public let picture: any DecodedPicture
    public let data: Data
    public let name: String

    public static func == (left: OpenPhoto, right: OpenPhoto) -> Bool {
        left.picture === right.picture && left.name == right.name
    }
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
    /// Longest side of a photo on the full screen, and of one that has to be converted.
    public nonisolated static let screenPixels = 4_096

    // MARK: Composer

    /// Encrypts a picked photo and keeps it in the composer. `read` gets the bytes from the picker.
    public func attachPhoto(_ read: @escaping @Sendable () async throws -> Data) async {
        await stage { try await self.backend.stagePhoto(read()) }
    }

    public func attachFile(at url: URL) async {
        await stage { try await self.backend.stageFile(at: url) }
    }

    /// `convert` writes a video without location and camera data into the file it gets.
    public func attachVideo(
        _ convert: @escaping @Sendable (URL) async throws -> VideoClip
    ) async {
        await stage {
            let file = try await self.backend.reserveCapture(name: "video.mp4")
            let clip: VideoClip
            do {
                clip = try await convert(file)
            } catch {
                await self.backend.removeCapture(file)
                throw error
            }
            return try await self.backend.stageVideo(at: file, clip)
        }
    }

    /// Voice messages have a permission of their own, whatever the chat says about files.
    func stage(
        isVoice: Bool = false, _ work: @escaping () async throws -> StagedFile
    ) async {
        guard selected?.canSend == true, isVoice || selected?.canSendFiles == true, !isStaging
        else { return }
        discardAttachment()
        editTarget = nil
        isStaging = true
        let generation = attachmentGeneration
        await perform("Could not attach this") {
            let job = Task { try await work() }
            self.staging = job
            let result = await job.result
            var picture: (any DecodedPicture)?
            if let preview = try? result.get().preview {
                picture = await self.decoded(preview, Self.bubblePixels)
            }
            guard generation == self.attachmentGeneration else {
                if case .success(let late) = result { await self.backend.discard(late) }
                throw CancellationError()
            }
            (self.isStaging, self.staging) = (false, nil)
            self.attachment = try result.get()
            self.attachmentPicture = picture
        }
    }

    /// Also outdates one that is still being encrypted. The core owns a file that is being sent.
    public func discardAttachment() {
        cancelRecording()
        attachmentGeneration += 1
        staging?.cancel()
        (isStaging, staging) = (false, nil)
        if let attachment, isCurrent(attachment.source) { stopPlayback() }
        if let attachment, attachment != sendingAttachment {
            Task { [backend] in await backend.discard(attachment) }
        }
        (attachment, attachmentPicture) = (nil, nil)
    }

    // MARK: Transfers

    /// Asks first when the file is on servers the user never chose.
    public func receive(_ message: Message, approvesServers: Bool = false) async {
        guard let file = message.file, file.canReceive else { return }
        let chat = selection
        await perform("Could not get the file") {
            do {
                self.apply(
                    try await self.current {
                        try await self.backend.receive(file.id, approvesServers: approvesServers)
                    })
            } catch ChatFailure.unknownFileServers(let hosts) {
                guard chat == self.selection else { return }
                self.approval = FileApproval(message: message, hosts: hosts)
            }
        }
    }

    public func cancelTransfer(_ message: Message) async {
        guard let file = message.file, file.canCancel else { return }
        await perform("Could not cancel") {
            let entry = try await self.current { try await self.backend.cancel(file.id) }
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

    private func decoded(_ data: Data, _ pixels: Int) async -> (any DecodedPicture)? {
        await Task.detached(priority: .userInitiated) { [decode] in decode(data, pixels) }.value
    }

    private func openFile(_ id: Message.ID) throws -> (file: MessageFile, source: FileSource) {
        guard let file = message(id)?.file,
            let source = file.source
        else { throw ChatFailure.notFound }
        return (file, source)
    }

    public func loadPhoto(_ id: Message.ID) async {
        await perform("Could not open the photo") {
            let (file, source) = try self.openFile(id)
            let photo = try await self.currentSheet {
                let data = try await self.backend.contents(of: source)
                return await self.decoded(data, Self.screenPixels).map {
                    OpenPhoto(picture: $0, data: data, name: FileName.safe(file.name))
                }
            }
            guard let photo else { throw ChatFailure.unreadableFile }
            self.content.photo = photo
        }
    }

    /// Decrypts a copy for other apps to read. It is deleted with the sheet.
    public func loadFile(_ id: Message.ID) async {
        let generation = sheetGeneration
        await perform("Could not open the file") {
            let (file, source) = try self.openFile(id)
            let result: Result<URL, any Error>
            do {
                result = .success(try await self.backend.export(source, name: file.name))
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
