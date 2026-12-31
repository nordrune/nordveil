// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One attachment in the composer, from the moment it was chosen until its message is submitted.
public struct StagedItem: Identifiable, Sendable {
    enum Stage: Sendable {
        /// Being read and encrypted.
        case preparing(StagingJob)
        /// Encrypted and ready to send.
        case ready(StagedFile)
    }

    /// The most the composer holds.
    public static let limit = 10

    public let id: Int
    var stage: Stage
    /// What the picker showed, until there is a better one.
    var placeholder: (any DecodedPicture)?
    var decoded: (any DecodedPicture)?
    /// The original, for sending the photo in the other size. Nil for anything else.
    var photo: PhotoSource?
    var isFullSize = false

    var job: StagingJob? { if case .preparing(let job) = stage { job } else { nil } }
    public var file: StagedFile? { if case .ready(let file) = stage { file } else { nil } }
    public var isPreparing: Bool { job != nil }
    public var picture: (any DecodedPicture)? { decoded ?? placeholder }

    public var kind: Message.Attachment {
        switch stage {
        case .preparing(let job): job.kind
        case .ready(let file): file.attachment
        }
    }

    public var isVoice: Bool { if case .voice = kind { true } else { false } }

    /// Nil while there is nothing to look at. A photo opens while it is still being encrypted, and a
    /// video only afterwards, because its viewer plays the encrypted file.
    public var preview: DraftPreview? {
        guard picture != nil else { return nil }
        if photo != nil { return .photo }
        return switch file?.kind {
        case .photo: .photo
        case .video: .video
        case .voice, .file, nil: nil
        }
    }
}

/// Something to put into the composer, before anything of it was read.
public struct MediaPick: Sendable {
    public typealias Read = @Sendable () async throws -> Data
    public typealias Convert = @Sendable (URL) async throws -> VideoClip
    public typealias CleanUp = @Sendable () async -> Void

    enum Source: Sendable {
        case photo(Read)
        case video(seconds: Int, Convert, CleanUp)
        case file(URL)
    }

    let source: Source
    let placeholder: (any DecodedPicture)?

    /// `read` gets the original from the picker or the camera.
    public static func photo(
        placeholder: (any DecodedPicture)? = nil, _ read: @escaping Read
    ) -> MediaPick {
        MediaPick(source: .photo(read), placeholder: placeholder)
    }

    /// `convert` writes a video without location and camera data into the file it gets. It can be
    /// asked again after a failure, so only `cleanUp` deletes the original.
    public static func video(
        placeholder: (any DecodedPicture)? = nil, seconds: Int = 0,
        _ convert: @escaping Convert, cleanUp: @escaping CleanUp = {}
    ) -> MediaPick {
        MediaPick(source: .video(seconds: seconds, convert, cleanUp), placeholder: placeholder)
    }

    public static func file(_ url: URL) -> MediaPick {
        MediaPick(source: .file(url), placeholder: nil)
    }
}

/// Lets a few attachments be prepared at once, and the others wait in order. Ten videos that are
/// encoded together would take more memory than iOS gives.
@MainActor
final class StagingLane {
    private let limit: Int
    private var running = 0
    private var lastID = 0
    private var waiting: [(id: Int, turn: CheckedContinuation<Void, any Error>)] = []

    init(limit: Int = 2) { self.limit = limit }

    func run<Value: Sendable>(_ work: () async throws -> Value) async throws -> Value {
        try await enter()
        defer { leave() }
        try Task.checkCancellation()
        return try await work()
    }

    private func enter() async throws {
        try Task.checkCancellation()
        guard running >= limit else {
            running += 1
            return
        }
        lastID += 1
        let id = lastID
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (turn: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    turn.resume(throwing: CancellationError())
                } else {
                    waiting.append((id, turn))
                }
            }
        } onCancel: {
            Task { @MainActor in self.giveUp(id) }
        }
    }

    /// The next one takes the place, so `running` stays as it is.
    private func leave() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().turn.resume() }
    }

    private func giveUp(_ id: Int) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(throwing: CancellationError())
    }
}
