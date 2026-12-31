// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The camera over the composer of the open chat. `ShellModel` has it, because unfolding iPhone Duo
/// makes a new composer.
public struct MediaPanelState: Equatable, Sendable {
    public private(set) var isOpen = false
    /// Since it was opened. Until then, the whole screen can take its place.
    public private(set) var wasShown = false
    /// The keyboard was there before the panel.
    public private(set) var returnsFocus = false

    public init() {}

    /// Opening it again leaves the rest as it was.
    public mutating func open(isFocused: Bool) {
        guard !isOpen else { return }
        (isOpen, returnsFocus) = (true, isFocused)
    }

    public mutating func show() {
        if isOpen, !wasShown { wasShown = true }
    }

    public mutating func close() { self = MediaPanelState() }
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

    public init(width: CGFloat, room: CGFloat, fullHeight: CGFloat) {
        guard width > 0, room >= Self.minimumHeight else {
            height = nil
            return
        }
        let wanted = max(Self.minimumHeight, min(width * Self.aspect, fullHeight * Self.share))
        height = min(wanted, room).rounded(.down)
    }
}
