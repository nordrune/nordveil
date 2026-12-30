// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Call signalling as `src/Simplex/Chat/Call.hs` in the pinned core has it. The core encrypts and
// delivers all of it. Descriptions never print keys, addresses, or session data.

public enum CallMedia: String, Codable, Equatable, Sendable {
    case audio
    case video
}

/// `CallType`. This app always offers end-to-end encryption of the media.
public struct CallType: Codable, Equatable, Sendable {
    struct Capabilities: Codable, Equatable, Sendable {
        let encryption: Bool
    }

    public let media: CallMedia
    let capabilities: Capabilities

    public init(media: CallMedia, isEncrypted: Bool = true) {
        self.media = media
        capabilities = Capabilities(encryption: isEncrypted)
    }

    public var isEncrypted: Bool { capabilities.encryption }
}

/// The media key that the core derived for one call, in the core's own text form.
public struct CallKey: Decodable, Equatable, Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable
{
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public var description: String { "CallKey(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// `WebRTCSession`: an offer or answer and its first ICE candidates, each packed by `CallCodec`.
public struct CallSession: Codable, Equatable, Sendable, CustomStringConvertible,
    CustomReflectable
{
    let rtcSession: String
    let rtcIceCandidates: String

    init(rtcSession: String, rtcIceCandidates: String) {
        self.rtcSession = rtcSession
        self.rtcIceCandidates = rtcIceCandidates
    }

    public var description: String { "CallSession(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// `WebRTCExtraInfo`: later candidates, and the new session of an ICE restart.
public struct CallExtraInfo: Codable, Equatable, Sendable, CustomStringConvertible,
    CustomReflectable
{
    let rtcSession: String?
    let rtcIceCandidates: String

    init(rtcSession: String? = nil, rtcIceCandidates: String) {
        self.rtcSession = rtcSession
        self.rtcIceCandidates = rtcIceCandidates
    }

    public var description: String { "CallExtraInfo(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// `WebRTCCallOffer`.
public struct CallOffer: Codable, Equatable, Sendable {
    let callType: CallType
    let rtcSession: CallSession
}

/// `WebRTCCallStatus`. The core turns it into the line in the chat.
public enum CallStatus: String, Equatable, Sendable {
    case connecting
    case connected
    case disconnected
    case failed
}

/// What this app sends about a call. The core knows one call for each contact.
public enum CallCommand: Equatable, Sendable {
    case invite(CallType)
    /// Only on this side. The caller is not told, and keeps ringing.
    case reject
    case offer(CallOffer)
    case answer(CallSession)
    case extra(CallExtraInfo)
    case end
    case status(CallStatus)
}

/// The other side of a call, as the event or the chat list named it.
public struct CallPeer: Equatable, Sendable {
    public let contactID: Int64
    public let name: String
    public let image: ProfileImage?
    /// Their app can bring a lost connection back.
    public let canResume: Bool

    public init(
        contactID: Int64, name: String, image: ProfileImage? = nil, canResume: Bool = false
    ) {
        self.contactID = contactID
        self.name = name
        self.image = image
        self.canResume = canResume
    }
}

/// `RcvCallInvitation`.
public struct IncomingCall: Identifiable, Equatable, Sendable {
    /// How long a call rings, as in the core and in upstream's apps.
    public static let ringTime: TimeInterval = 180

    public let id: UUID
    public let peer: CallPeer
    public let media: CallMedia
    /// Nil when their app does not encrypt the media end to end.
    let key: CallKey?
    public let sentAt: Date

    init(id: UUID, peer: CallPeer, media: CallMedia, key: CallKey?, sentAt: Date) {
        self.id = id
        self.peer = peer
        self.media = media
        self.key = key
        self.sentAt = sentAt
    }

    public var isEncrypted: Bool { key != nil }

    /// Seconds left to ring. A clock that runs behind does not make it ring longer.
    func timeLeft(at now: Date) -> TimeInterval {
        min(Self.ringTime, sentAt.addingTimeInterval(Self.ringTime).timeIntervalSince(now))
    }
}

/// What the core reports about calls, for every profile.
public enum CallEvent: Equatable, Sendable {
    case invitation(IncomingCall)
    case offer(contact: Int64, CallSession, key: CallKey?)
    case answer(contact: Int64, CallSession)
    case extra(contact: Int64, CallExtraInfo)
    case ended(contact: Int64)
}

extension IncomingCall: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let contact: WireContact = try fields.value("contact")
        let type: CallType = try fields.value("callType")
        guard let peer = contact.conversation.callPeer else {
            throw ChatFailure.unreadableReply
        }
        self.init(
            id: UUID(uuidString: try fields.value("callUUID")) ?? UUID(), peer: peer,
            media: type.media, key: try fields.optional("sharedKey"),
            sentAt: try fields.date("callTs"))
    }
}

struct CallInvitationsReply: WireBody {
    static let tags: Set = ["callInvitations"]
    let calls: [IncomingCall]

    /// The owner of a call can have muted their profile. Those do not ring.
    private struct Entry: Decodable {
        let call: IncomingCall?

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: WireKey.self)
            let user = try fields.nestedContainer(keyedBy: WireKey.self, forKey: "user")
            call = user.isSilencedUser ? nil : try IncomingCall(from: decoder)
        }
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        calls = try fields.value("callInvitations", as: Lossy<Entry>.self).elements
            .compactMap(\.call)
    }
}

extension KeyedDecodingContainer<WireKey> {
    /// In a `User`: muted by the user, or hidden behind a password.
    var isSilencedUser: Bool {
        (try? optional("showNtfs", as: Bool.self)) == false || has("viewPwdHash")
    }
}

/// The state of a call in the chat, `CICallStatus` with its length.
public struct CallRecord: Equatable, Sendable {
    public enum Status: String, Decodable, Equatable, Sendable {
        case pending
        case missed
        case rejected
        case accepted
        case negotiated
        case progress
        case ended
        case error
    }

    public let status: Status
    public let seconds: Int

    public init(status: Status, seconds: Int = 0) {
        self.status = status
        self.seconds = seconds
    }

    public func label(isOutgoing: Bool) -> String {
        switch status {
        case .pending: isOutgoing ? "Calling" : "Incoming call"
        case .missed: isOutgoing ? "No answer" : "Missed call"
        case .rejected: "Declined call"
        case .accepted, .negotiated: "Connecting call"
        case .progress: "Call in progress"
        case .ended: seconds > 0 ? "Call, \(CallClock.text(seconds))" : "Call ended"
        case .error: "Call failed"
        }
    }

    public func symbol(isOutgoing: Bool) -> String {
        switch status {
        case .missed where !isOutgoing: "phone.arrow.down.left"
        case .rejected, .error, .missed: "phone.down"
        case .pending, .accepted, .negotiated, .progress, .ended:
            isOutgoing ? "phone.arrow.up.right" : "phone.arrow.down.left"
        }
    }

    /// Someone called and nobody took it.
    public func isMissed(isOutgoing: Bool) -> Bool { status == .missed && !isOutgoing }
}

public enum CallClock {
    /// `0:07`, `12:30`, or `1:02:30`.
    public static func text(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        return Duration.seconds(seconds).formatted(
            .time(pattern: seconds < 3_600 ? .minuteSecond : .hourMinuteSecond))
    }
}
