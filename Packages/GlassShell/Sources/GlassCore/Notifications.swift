// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// How new messages reach the user while the app is closed.
public enum DeliveryMode: String, CaseIterable, Sendable {
    /// Only while the app is open.
    case off
    /// iOS wakes the app when it chooses, at best every 20 minutes or so.
    case periodic
    /// Needs a push server that signs for this app's own bundle ID.
    case instant

    /// Upstream's push servers sign only for upstream's app, so `instant` stays hidden without one.
    public static func available(hasOwnPushServer: Bool) -> [DeliveryMode] {
        hasOwnPushServer ? allCases : [.off, .periodic]
    }
}

public enum PreviewMode: String, CaseIterable, Sendable {
    case hidden
    case contact
    case message
}

/// Text that may leave the app's own memory for the system notification store.
public struct AlertContent: Equatable, Sendable {
    public let title: String
    public let body: String

    public init(sender: String, text: String, preview: PreviewMode) {
        title = preview == .hidden ? "New message" : sender
        body = preview == .message ? text : ""
    }
}
