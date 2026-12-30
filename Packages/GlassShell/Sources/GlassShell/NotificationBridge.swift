// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(UserNotifications)
    import GlassCore
    import UserNotifications

    /// Hands already-decrypted alerts to iOS, limited to what the preview mode allows.
    public struct NotificationBridge: Sendable {
        public init() {}

        @Sendable
        public func requestPermission() async -> Bool {
            (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
        }

        /// Returns at once, because the app may have no time left to wait.
        public func post(_ alerts: [MessageAlert]) {
            for alert in alerts {
                let content = UNMutableNotificationContent()
                content.title = alert.content.title
                content.body = alert.content.body
                content.threadIdentifier = alert.id
                content.sound = .default
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
            }
        }

        /// Someone who opens the app has seen them.
        public func removeAll() {
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        }
    }
#endif
