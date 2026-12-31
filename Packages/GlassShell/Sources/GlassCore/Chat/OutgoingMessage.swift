// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// An attachment on its way into the core's folder. The composer or a submitted message owns it.
@MainActor
final class StagingJob {
    typealias Work = @MainActor (StagingJob) async throws -> StagedFile

    let kind: Message.Attachment
    /// The source is still there after a failure.
    let canRepeat: Bool
    /// The choice when the message was submitted, for a photo that was still being read.
    var isFullSize = false
    private let work: Work
    private let cleanUp: @Sendable () async -> Void
    private var attempt: Task<StagedFile, any Error>?
    private var disposal: Task<Void, Never>?

    /// `cleanUp` deletes the source once nobody needs it.
    init(
        _ kind: Message.Attachment, canRepeat: Bool = true,
        cleanUp: @escaping @Sendable () async -> Void = {}, work: @escaping Work
    ) {
        self.kind = kind
        self.canRepeat = canRepeat
        self.cleanUp = cleanUp
        self.work = work
    }

    /// Everyone who asks shares one attempt, until `repeatWork`.
    func result() async -> Result<StagedFile, any Error> { await run().result }

    private func run() -> Task<StagedFile, any Error> {
        if let attempt { return attempt }
        let next = Task {
            let file = try await work(self)
            await cleanUp()
            return file
        }
        attempt = next
        return next
    }

    /// Before anyone waits for the result, so that several jobs begin in order.
    func start() { _ = run() }

    func repeatWork() { attempt = nil }

    /// Stops the work, and deletes its source and what it has made.
    func dispose(in backend: any ChatBackend) {
        guard disposal == nil else { return }
        attempt?.cancel()
        disposal = Task { [attempt] in
            if case .success(let late) = await attempt?.result { await backend.discard(late) }
            await cleanUp()
        }
    }

    /// Returns at once when nobody has given it up.
    func disposed() async { await disposal?.value }
}

/// A message the user has sent and the core has not taken yet. It stays in memory through a purge,
/// because the user is done with it.
public struct OutgoingMessage: Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        /// Its attachment is not ready, or an earlier message of the chat goes first.
        case queued
        /// The core has it and has not answered.
        case sending
        /// Needs the app on the screen again.
        case parked
        case failed(String)
    }

    public let id: Int
    public let chat: Conversation.ID
    public let text: String
    /// Whom the text names.
    let mentions: Mentions.Names
    public let quote: Message.Quote?
    public let attachment: Message.Attachment?
    public internal(set) var state = State.queued
    /// Goes with a purge.
    public internal(set) var picture: (any DecodedPicture)?

    let ref: ConversationRef
    let asGroup: Bool
    /// The profile that sends it.
    let owner: Int64?
    /// What it was in the composer. Nil without an attachment.
    let stagedID: StagedItem.ID?
    /// Nil once the file is ready.
    var job: StagingJob?
    var file: StagedFile?

    /// Whether a purge can be made up for with a new picture.
    public var hasPreview: Bool { file?.preview != nil }

    public var isPreparing: Bool { job != nil }

    public var failure: String? { if case .failed(let reason) = state { reason } else { nil } }

    public var canRetry: Bool { failure != nil && job?.canRepeat != false }

    /// What the core has may be sent, so it cannot be taken back here.
    public var canRemove: Bool { state != .sending }
}

extension StagedFile {
    var attachment: Message.Attachment {
        switch kind {
        case .photo: .photo
        case .video(_, let seconds): .video(seconds: seconds)
        case .voice(let seconds): .voice(seconds: seconds)
        case .file: .file(name: name)
        }
    }
}
