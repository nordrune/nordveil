// SPDX-License-Identifier: AGPL-3.0-only

/// Turns a name into the same drawing on every launch and device, which `Hasher` does not. It only
/// spreads bits (FNV-1a) and protects nothing.
public struct AvatarSeed: Hashable, Sendable {
    let bits: UInt64

    public init(_ text: String) {
        bits = text.utf8.reduce(0xCBF2_9CE4_8422_2325) {
            ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3
        }
    }

    /// A number from zero up to `count`. Each trait has a slot of its own, so they vary apart.
    public func pick(_ slot: Int, of count: Int) -> Int {
        var value = bits &+ UInt64(slot + 1) &* 0x9E37_79B9_7F4A_7C15
        value = (value ^ value >> 30) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ value >> 27) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ value >> 31) % UInt64(count))
    }

    /// Five rows of five, the right side a mirror of the left. Six to ten of the fifteen cells in the
    /// left part are filled, so it is never close to empty or full.
    public var identicon: [[Bool]] {
        let order = (0..<15).sorted {
            (pick(100 + $0, of: 1 << 30), $0) < (pick(100 + $1, of: 1 << 30), $1)
        }
        let filled = Set(order.prefix(6 + pick(99, of: 5)))
        return (0..<5).map { row in [0, 1, 2, 1, 0].map { filled.contains(row * 3 + $0) } }
    }

    public enum FacePixel: Sendable {
        case empty, hair, skin, eye, blush, mouth
    }

    /// Eight rows of eight, the right side a mirror of the left.
    public var face: [[FacePixel]] {
        let tops: [[FacePixel]] = [
            [.empty, .hair, .empty, .empty], [.empty, .empty, .hair, .hair],
            [.empty, .empty, .empty, .hair], [.empty, .hair, .hair, .empty],
        ]
        let fringes: [[FacePixel]] = [
            [.hair, .hair, .hair, .hair], [.hair, .hair, .hair, .skin],
            [.hair, .hair, .skin, .skin], [.hair, .skin, .hair, .hair],
        ]
        let isLong = pick(12, of: 2) == 1
        let side: FacePixel = isLong ? .hair : .skin
        let isOpen = pick(13, of: 2) == 1
        let rows: [[FacePixel]] = [
            tops[pick(10, of: tops.count)],
            [.empty, .hair, .hair, .hair],
            fringes[pick(11, of: fringes.count)],
            [side, .skin, .skin, .skin],
            [side, .skin, .eye, .skin],
            [side, .blush, .skin, isOpen ? .mouth : .skin],
            [isLong ? .hair : .empty, .skin, .skin, .mouth],
            [.empty, .empty, .skin, .skin],
        ]
        return rows.map { $0 + $0.reversed() }
    }
}

extension AvatarSeed {
    /// The core's own address of a chat stays when its name changes.
    public init(_ ref: ConversationRef) { self.init(ref.id) }

    /// A contact in a call looks the same as in the list.
    public init(_ peer: CallPeer) { self.init(.contact(peer.contactID)) }

    public init(_ profile: ChatProfile) { self.init("profile \(profile.userID)") }

    /// The random ID of a member is the same on every message of theirs.
    public init(memberID: String?, name: String) { self.init(memberID ?? name) }
}

/// What a chat shows in the place of a photo.
public enum AvatarStandIn: Equatable, Sendable {
    /// A link or the notes, which are nobody.
    case symbol(String)
    /// Drawn from the seed in the style the user chose.
    case drawing(AvatarSeed)

    /// First letters of the first two words.
    public static func initials(of name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
            .map(String.init).joined().uppercased()
    }
}

extension Conversation {
    public var avatarStandIn: AvatarStandIn {
        switch ref {
        case .pending: .symbol("link")
        case .notes: .symbol("note.text")
        case .contact, .group, .request: .drawing(AvatarSeed(ref))
        }
    }

    /// Unread messages where only a small mark fits.
    public var unreadMark: String? {
        guard unread > 0 else { return nil }
        return unread > 99 ? "99+" : String(unread)
    }
}
