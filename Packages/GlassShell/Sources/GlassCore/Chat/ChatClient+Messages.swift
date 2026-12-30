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
        _ id: Int64, in ref: ConversationRef, text: String
    ) async throws -> ChatEntry? {
        try await ask(.updateMessage(ref, id: id, text: text), ItemReply.self).entry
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
        let source = try await link.storeFile(photo, name: FileName.photo(at: .now, isPNG: isPNG))
        return StagedFile(
            source: source, kind: .photo(preview: preview), size: Int64(photo.count))
    }

    public func stageFile(at url: URL) async throws -> StagedFile {
        let (source, size) = try await link.storeFile(from: url, limit: MessageFile.sizeLimit)
        return StagedFile(source: source, kind: .file, size: size)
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
    public func removeExports() async { await link.removeExports() }

    public func hasFiles(_ sources: [FileSource]) async throws -> Bool {
        try await link.hasFiles(sources)
    }

    public func fileUsage() async throws -> FileUsage { try await link.fileUsage() }
    public func removeAllFiles() async throws { try await link.removeAllFiles() }
}
