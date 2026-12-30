// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

extension ChatClient {
    // MARK: Messages

    public func send(
        _ text: String, file: StagedFile?, to ref: ConversationRef, asGroup: Bool, quoting: Int64?
    ) async throws -> [ChatEntry] {
        try await ask(
            .send(ref, text: text, quoting: quoting, file: file, asGroup: asGroup), ItemsReply.self
        ).entries
    }

    public func update(
        _ message: Message, in ref: ConversationRef, text: String
    ) async throws -> ChatEntry? {
        try await ask(
            .updateMessage(ref, id: message.id, text: text, content: message.content),
            ItemReply.self
        ).entry
    }

    public func react(
        _ emoji: String, _ isOn: Bool, to id: Int64, in ref: ConversationRef
    ) async throws -> ChatEntry? {
        try await ask(.react(ref, id: id, emoji: emoji, isOn), ItemReply.self).entry
    }

    public func forward(
        _ ids: [Int64], from source: ConversationRef, to target: ConversationRef, asGroup: Bool
    ) async throws -> [ChatEntry] {
        let entries = try await ask(
            .forward(to: target, from: source, ids: ids, asGroup: asGroup), ItemsReply.self
        ).entries
        // The core skips what it cannot forward and reports success.
        guard !entries.isEmpty else { throw ChatFailure.notPossibleNow }
        return entries
    }

    public func info(of id: Int64, in ref: ConversationRef) async throws -> MessageInfo {
        let reply = try await ask(.messageInfo(ref, id: id), ItemInfoReply.self)
        guard let message = reply.message else { throw ChatFailure.notFound }
        var recipients: [MessageInfo.Recipient] = []
        var reactors: [MessageInfo.Reactors] = []
        if case .group(let group) = ref {
            if !reply.members.isEmpty {
                let names = Dictionary(
                    try await members(of: group).map { ($0.id, $0.name) }, uniquingKeysWith: { $1 })
                recipients = reply.members.map {
                    .init(id: $0.member, name: names[$0.member] ?? "Former member", state: $0.state)
                }
            }
            for reaction in message.reactions where Reaction.choices.contains(reaction.emoji) {
                let command = WireCommand.reactionMembers(
                    user: try user(), group: group, id: id, emoji: reaction.emoji)
                let names = try await ask(command, ReactionMembersReply.self).names
                reactors.append(.init(emoji: reaction.emoji, names: names))
            }
        }
        return MessageInfo(
            message: message, receivedAt: reply.receivedAt, versions: reply.versions,
            recipients: recipients, reactors: reactors)
    }

    public func setUnread(_ isUnread: Bool, _ ref: ConversationRef) async throws {
        try await run(.setUnread(ref, isUnread))
    }

    // MARK: Files

    /// The core makes both pictures again from the pixels, so nothing the camera wrote about the
    /// place and the device is sent.
    public func stagePhoto(_ data: Data) async throws -> StagedFile {
        let photo = try await link.resizeImage(data, limit: Self.photoBytes)
        let preview = try await link.imageURI(data, limit: Self.previewCharacters)
        let isPNG = photo.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let source = try await link.storeFile(photo, name: FileName.photo(isPNG: isPNG))
        return StagedFile(
            source: source, kind: .photo(preview: preview), size: Int64(photo.count))
    }

    public func stageFullPhoto(_ photo: CleanImage) async throws -> StagedFile {
        guard photo.data.count <= MessageFile.photoLimit else { throw ChatFailure.fileTooLarge }
        let preview = try await link.imageURI(photo.data, limit: Self.previewCharacters)
        try Task.checkCancellation()
        let source = try await link.storeFile(
            photo.data, name: FileName.photo(isPNG: photo.format == .png))
        return StagedFile(
            source: source, kind: .photo(preview: preview), size: Int64(photo.data.count))
    }

    public func stageFile(at url: URL, name: String) async throws -> StagedFile {
        let (source, size) = try await link.storeFile(
            from: url, name: name, limit: MessageFile.sizeLimit)
        return StagedFile(source: source, kind: .file, size: size)
    }

    public func reserveCapture(name: String) async throws -> URL {
        try await link.reserveCapture(name: name)
    }

    public func removeCapture(_ file: URL) async { await link.removeCapture(file) }

    public func stageVoice(at file: URL, seconds: Int) async throws -> StagedFile {
        try await stage(file, name: FileName.voice()) { .voice(seconds: seconds) }
    }

    public func stageVideo(at file: URL, _ clip: VideoClip) async throws -> StagedFile {
        try await stage(file, name: FileName.video()) { [link] in
            let preview = try await link.imageURI(clip.frame, limit: Self.previewCharacters)
            return .video(preview: preview, seconds: clip.seconds)
        }
    }

    private func stage(
        _ file: URL, name: String, _ kind: @Sendable () async throws -> StagedFile.Kind
    ) async throws -> StagedFile {
        let result: Result<StagedFile, any Error>
        do {
            let kind = try await kind()
            let (source, size) = try await link.storeFile(
                from: file, name: name, limit: MessageFile.sizeLimit)
            result = .success(StagedFile(source: source, kind: kind, size: size))
        } catch {
            result = .failure(error)
        }
        await link.removeCapture(file)
        return try result.get()
    }

    public func discard(_ file: StagedFile) async { await link.removeFile(file.source) }

    public func receive(_ file: Int64, approvesServers: Bool) async throws -> ChatEntry {
        let command = WireCommand.receiveFile(file, approvesServers: approvesServers)
        guard let entry = try await ask(command, ItemReply.self).entry else {
            throw ChatFailure.fileGone
        }
        return entry
    }

    public func cancel(_ file: Int64) async throws -> ChatEntry? {
        try await ask(.cancelFile(file), ItemReply.self).entry
    }

    public func contents(of source: FileSource) async throws -> Data {
        try await link.readFile(source)
    }

    public func export(_ source: FileSource, name: String) async throws -> URL {
        try await link.exportFile(source, name: name)
    }

    public func removeExport(_ file: URL) async { await link.removeExport(file) }
    public func removeExports(keepsCaptures: Bool) async {
        await link.removeExports(keepsCaptures: keepsCaptures)
    }

    public func hasFiles(_ sources: [FileSource]) async throws -> Bool {
        try await link.hasFiles(sources)
    }

    public func fileUsage() async throws -> FileUsage { try await link.fileUsage() }
    public func removeAllFiles() async throws { try await link.removeAllFiles() }
}
