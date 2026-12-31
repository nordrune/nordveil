// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// What floats over the composer while something is being chosen or taken.
public enum MediaPanel: Hashable, Sendable {
    case photos
    case camera
}

/// The panel of the open chat. `ShellModel` has it, because unfolding iPhone Duo makes a new composer.
public struct MediaPanelState: Equatable, Sendable {
    public private(set) var current: MediaPanel?
    /// Since it was opened. Until then, the whole screen can take its place.
    public private(set) var wasShown = false
    /// The keyboard was there before the panel.
    public private(set) var returnsFocus = false

    public init() {}

    /// Another panel in the place of an open one leaves the rest as it was.
    public mutating func open(_ next: MediaPanel, isFocused: Bool) {
        if current == nil { (returnsFocus, wasShown) = (isFocused, false) }
        current = next
    }

    public mutating func show() {
        if current != nil, !wasShown { wasShown = true }
    }

    public mutating func close() { self = MediaPanelState() }
}

/// How much of the photo library iOS lets this app read.
public enum LibraryAccess: Equatable, Sendable {
    case unasked
    case full
    /// Only what the user picked for this app.
    case limited
    case none

    /// Without access the system's own picker still works, because it runs outside the app.
    public var needsSystemPicker: Bool { self == .none }
}

public enum LibraryFailure: LocalizedError {
    case unreachable

    public var errorDescription: String? {
        "Your photo library did not hand this over. If it is in iCloud, check your connection."
    }
}

/// A photo or video of the library, without its content.
public struct RecentItem: Identifiable, Equatable, Sendable {
    public let id: String
    /// Nil for a photo.
    public let seconds: Int?
    public let date: Date?

    public init(id: String, seconds: Int?, date: Date?) {
        self.id = id
        self.seconds = seconds
        self.date = date
    }

    public var isVideo: Bool { seconds != nil }

    public var kind: Message.Attachment { seconds.map { .video(seconds: $0) } ?? .photo }
}

/// What is marked in the grid, in the order it was tapped, which is also the order it is sent.
public struct MediaSelection: Equatable, Sendable {
    /// The most the composer holds.
    public static let limit = 10

    public private(set) var ids: [RecentItem.ID] = []

    public init() {}

    public var count: Int { ids.count }
    public var isEmpty: Bool { ids.isEmpty }

    /// Counts from one. Nil for what is not marked.
    public func place(of id: RecentItem.ID) -> Int? { ids.firstIndex(of: id).map { $0 + 1 } }

    /// What can still be marked when the composer takes `room` more.
    public func remaining(in room: Int) -> Int { max(0, room - ids.count) }

    /// Marks it, or takes the mark back. False when there is no room for another one.
    @discardableResult
    public mutating func toggle(_ id: RecentItem.ID, room: Int) -> Bool {
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
            return true
        }
        guard remaining(in: room) > 0 else { return false }
        ids.append(id)
        return true
    }

    /// Drops what is not in the library any more, or not shared with the app.
    public mutating func keep(_ known: Set<RecentItem.ID>) {
        ids.removeAll { !known.contains($0) }
    }

    public mutating func clear() { ids = [] }
}

/// The size of the panel in the room that the composer leaves.
public struct MediaPanelLayout: Equatable, Sendable {
    /// One row of buttons, and enough of a picture over it.
    public static let minimumHeight: CGFloat = Space.touch * 3
    /// As high as a photo of the camera is, when it is held upright.
    static let aspect: CGFloat = 4 / 3
    /// The chat stays in sight over the panel.
    static let share: CGFloat = 0.6

    /// Nil when there is too little room.
    public let height: CGFloat?
    public let columns: Int

    public init(width: CGFloat, room: CGFloat, fullHeight: CGFloat) {
        guard width > 0, room >= Self.minimumHeight else {
            (height, columns) = (nil, 3)
            return
        }
        let wanted = max(Self.minimumHeight, min(width * Self.aspect, fullHeight * Self.share))
        let height = min(wanted, room).rounded(.down)
        self.height = height
        // Three columns in a low and wide panel would leave less than two rows.
        columns = height < width * 0.6 ? 5 : 3
    }

    /// Side of one square of the grid.
    public func side(width: CGFloat, spacing: CGFloat) -> CGFloat {
        max(1, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }
}

/// Which pictures of the grid are made ahead of the scrolling. It moves in steps, so that not every
/// new row asks for another one.
public enum MediaWindow {
    static let step = 15
    static let reach = 45

    public static func around(_ index: Int, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let middle = min(max(index, 0), count - 1) / step * step
        return max(0, middle - reach)..<min(count, middle + step + reach)
    }
}
