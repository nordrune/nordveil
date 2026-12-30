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

/// The microphone. The app passes it in, because this package has no audio.
@MainActor
public protocol VoiceRecorder: AnyObject {
    /// Asks for permission first. `ended` is called when the recording stops without `finish` or
    /// `cancel`: at the limit, or because of a phone call.
    func start(
        into file: URL, limit: Int, ended: @escaping @MainActor () -> Void
    ) async throws
    /// Returns the length in seconds.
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

    public var label: String { String(format: "%gx", rawValue) }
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

    /// Upstream's limit in seconds.
    public static let limit = 300
    /// Anything shorter was a slip of the finger.
    static let minimum = 0.5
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
