// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A video that is ready to be encrypted.
public struct VideoClip: Equatable, Sendable {
    /// The first picture, encoded.
    public let frame: Data
    public let seconds: Int

    public init(frame: Data, seconds: Int) {
        self.frame = frame
        self.seconds = seconds
    }
}

/// What a recorder tells and asks while it records.
@MainActor
public struct RecorderEvents {
    /// Asks shortly before the limit where to go on. Nil ends the recording at the limit.
    public let nextFile: () async -> URL?
    /// The file is full, with this many seconds, and the recorder already writes into the next one.
    public let movedOn: (Double) -> Void
    /// The recording stopped without `finish` or `cancel`: at the limit, or because of a phone call.
    public let ended: () -> Void
}

/// The microphone. The app passes it in, because this package has no audio.
@MainActor
public protocol VoiceRecorder: AnyObject {
    /// Asks for permission first. `limit` is the length of one file in seconds.
    func start(into file: URL, limit: Int, events: RecorderEvents) async throws
    /// Returns the length of the last file in seconds.
    func finish() -> Double
    /// Also ends a `start` that still waits, which then throws `CancellationError`.
    func cancel()
}

/// Plays one sound from memory.
@MainActor
public protocol VoicePlayer: AnyObject {
    /// Throws when these bytes are no sound. `paused` is called when it ends, or when the system
    /// takes the speaker away.
    func open(_ sound: Data, paused: @escaping @MainActor (_ isAtEnd: Bool) -> Void) throws
    func play() async throws
    func pause()
    func close()
    var duration: Double { get }
    var position: Double { get set }
    /// How fast it plays, at the same pitch. Stays for the next sound.
    var rate: Double { get set }
}

public enum VoiceSpeed: Double, CaseIterable, Sendable {
    case normal = 1
    case faster = 1.5
    case double = 2
    case fastest = 2.5

    /// The one after the fastest is the normal one.
    var next: VoiceSpeed {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    public var label: String { label(locale: .current) }

    func label(locale: Locale) -> String {
        "\(rawValue.formatted(.number.precision(.fractionLength(0...1)).locale(locale)))x"
    }
}

public struct VoiceTools {
    let recorder: any VoiceRecorder
    let player: any VoicePlayer

    public init(recorder: any VoiceRecorder, player: any VoicePlayer) {
        self.recorder = recorder
        self.player = player
    }
}

public enum VoiceRecording: Equatable, Sendable {
    /// Waits for the permission and the microphone.
    case starting
    case active(since: Date)

    /// Upstream's limit for one message in seconds. A longer recording becomes several messages.
    public static let limit = 300
    /// Half an hour, so a recording that someone forgot ends at some point.
    public static let maximumParts = 6
    /// Anything shorter was a slip of the finger.
    static let minimum = 0.5
}

/// What the recording bar says at one moment.
public struct RecordingClock: Equatable, Sendable {
    public enum Stage: Sendable {
        case running
        /// The limit is near.
        case closing
        case ending
    }

    /// Counts from one.
    let part: Int
    /// Seconds of this part.
    let elapsed: Int

    public init(since start: Date, now: Date, part: Int) {
        self.part = part
        // A tick of the clock can come a hair before the full second.
        let seconds = Int((now.timeIntervalSince(start) + 0.1).rounded(.down))
        elapsed = min(VoiceRecording.limit, max(0, seconds))
    }

    private var left: Int { VoiceRecording.limit - elapsed }

    public var stage: Stage { left > 30 ? .running : left > 10 ? .closing : .ending }

    public var title: String {
        let time = Message.Attachment.time(elapsed)
        return part > 1 ? "Part \(part.formatted()) · \(time)" : time
    }

    /// Counts down to what happens at the limit.
    public var notice: String? {
        guard stage != .running else { return nil }
        let time = Message.Attachment.time(left)
        return part < VoiceRecording.maximumParts
            ? "Part \((part + 1).formatted()) in \(time)" : "\(time) left"
    }
}

/// A piece of a long recording that is over. The last piece is the attachment of the composer.
public struct VoicePart: Sendable {
    public let seconds: Int
    /// Nil once the file is ready.
    var job: StagingJob?
    public internal(set) var file: StagedFile?
}

/// The voice message in the player. There is only one at a time.
public struct VoicePlayback: Equatable, Sendable {
    /// Name of its encrypted file, which is unique on this device.
    let name: String
    public internal(set) var isPlaying: Bool
    /// Seconds.
    public let duration: Double
}

public enum VoiceFailure: LocalizedError {
    case microphoneOff
    case notAvailable

    public var errorDescription: String? {
        switch self {
        case .microphoneOff:
            "The microphone is off for this app. You can turn it on in the Settings of this iPhone."
        case .notAvailable: "The microphone is not available right now."
        }
    }
}
