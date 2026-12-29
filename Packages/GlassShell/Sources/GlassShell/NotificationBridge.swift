// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(UserNotifications)
    import GlassCore
    import UserNotifications

    /// Hands already-decrypted alerts to iOS, limited to what the preview mode allows.
    public struct NotificationBridge: Sendable {
        public init() {}

        public func requestPermission() async throws -> Bool {
            try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
        }

        public func post(_ alert: AlertContent, id: String, thread: String) async throws {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.threadIdentifier = thread
            content.sound = .default
            try await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: id, content: content, trigger: nil)
            )
        }
    }
#endif
