// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The privacy part of the core's `AppSettings`. It applies to all profiles, and the core keeps it
/// in its encrypted database.
public struct PrivacyOptions: Equatable, Sendable {
    /// Radii of upstream's apps. Another app may have saved a different one.
    public static let blurChoices = [0, 12, 24, 48]

    /// The last message of each chat in the list.
    public var showsPreviews = true
    public var cleansLinks = false
    /// Small photos, videos, and voice messages download on their own. Upstream's app has this on.
    public var acceptsPhotos = false
    /// Unsent text waits when the user opens another chat.
    public var keepsDrafts = true
    /// Points. Zero is off.
    public var blurRadius = 0

    public init() {}

    init(settings: JSONValue) {
        showsPreviews = settings["privacyShowChatPreviews", default: showsPreviews]
        cleansLinks = settings["privacySanitizeLinks", default: cleansLinks]
        acceptsPhotos = settings["privacyAcceptImages", default: acceptsPhotos]
        keepsDrafts = settings["privacySaveLastDraft", default: keepsDrafts]
        blurRadius = max(0, settings["privacyMediaBlurRadius", default: blurRadius])
    }

    func apply(to settings: inout JSONValue) {
        settings["privacyShowChatPreviews"] = .bool(showsPreviews)
        settings["privacySanitizeLinks"] = .bool(cleansLinks)
        settings["privacyAcceptImages"] = .bool(acceptsPhotos)
        settings["privacySaveLastDraft"] = .bool(keepsDrafts)
        settings["privacyMediaBlurRadius"] = .integer(Int64(blurRadius))
    }

    /// Where the core's own default differs from ours.
    static let defaults: [String: JSONValue] = [
        "privacyAcceptImages": .bool(PrivacyOptions().acceptsPhotos)
    ]

    public static func blurChoices(including current: Int) -> [Int] {
        blurChoices.contains(current) ? blurChoices : (blurChoices + [current]).sorted()
    }

    public static func blurLabel(_ radius: Int) -> String {
        switch radius {
        case 0: "Off"
        case 12: "Soft"
        case 24: "Medium"
        case 48: "Strong"
        default: "\(radius)"
        }
    }

    /// Text on its way out of the app: into a message, the clipboard, or the share sheet.
    public func outgoing(_ text: String) -> String {
        cleansLinks ? LinkCleaner.clean(text) : text
    }

    /// Upstream's limits: twice the size its apps give a photo, and more for a video.
    static let photoLimit: Int64 = 522_240
    static let videoLimit: Int64 = 1_047_552

    /// Whether to download this without a tap.
    func accepts(_ message: Message) -> Bool {
        guard acceptsPhotos, !message.isDeleted, let file = message.file, file.canReceive else {
            return false
        }
        return switch message.attachment {
        case .photo, .voice: file.size <= Self.photoLimit
        case .video: file.size <= Self.videoLimit
        case .file, nil: false
        }
    }
}

/// How long messages stay on this device, in seconds. Zero keeps them.
public enum Retention {
    public static let never = 0
    static let year = 31_536_000
    public static let choices = [never, 86_400, 604_800, 2_592_000, 7_776_000, year]

    public static func choices(including current: Int?) -> [Int] {
        guard let current, !choices.contains(current) else { return choices }
        return (choices + [current]).sorted()
    }

    public static func label(_ seconds: Int) -> String {
        switch seconds {
        case never: "Never"
        case year: "1 year"
        default: MessageTimer.label(seconds)
        }
    }

    /// The core deletes old messages at once when the time gets shorter. Nil follows the profile,
    /// which may be shorter as well.
    public static func deletesNow(from old: Int?, to new: Int?) -> Bool {
        guard new != old else { return false }
        guard let new else { return true }
        guard new != never, let old, old != never else { return new != never }
        return new < old
    }
}
