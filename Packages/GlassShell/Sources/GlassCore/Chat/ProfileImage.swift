// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The picture of a person or group as the core stores it, a data URI. Lists compare and look up
/// many of these while they scroll, so the hash is made once.
public struct ProfileImage: Hashable, Sendable {
    /// Upstream's apps use the same limit. A profile has to fit into one message.
    static let characters: Int32 = 12_500
    /// Longest side that is decoded, which fills the largest circle on a 3x screen.
    static let pixels = 320

    public let uri: String
    private let digest: Int

    /// Nil when there is no picture in it.
    public init?(_ uri: String?) {
        guard let uri, uri.hasPrefix("data:image/") else { return nil }
        self.uri = uri
        digest = uri.hashValue
    }

    public var data: Data? { DataURI.contents(of: uri) }

    public static func == (left: ProfileImage, right: ProfileImage) -> Bool {
        left.digest == right.digest && left.uri == right.uri
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(digest) }

    /// Changes only the picture of a profile or group profile.
    static func set(_ image: ProfileImage?, in profile: inout JSONValue) {
        profile["image"] = image.map { .string($0.uri) }
    }
}

/// Decoded profile pictures. The oldest go first when there are too many.
struct AvatarShelf {
    static let limit = 120
    private(set) var pictures: [ProfileImage: any DecodedPicture] = [:]
    private var order: [ProfileImage] = []

    mutating func add(_ picture: any DecodedPicture, for image: ProfileImage) {
        guard pictures.updateValue(picture, forKey: image) == nil else { return }
        order.append(image)
        if order.count > Self.limit { pictures[order.removeFirst()] = nil }
    }
}
