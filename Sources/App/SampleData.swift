// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore

/// Layout fixtures for Debug builds. Phase 1 replaces this with a `CoreSession` source.
enum SampleData {
    @Sendable static func load() async -> [Conversation] {
        #if DEBUG
            [
                Conversation(
                    id: "sample-1",
                    name: "Sample contact",
                    messages: [
                        Message(id: "1", text: "This is layout sample data.", isOutgoing: false),
                        Message(id: "2", text: "Nothing here was sent.", isOutgoing: true),
                    ],
                    unread: 1
                ),
                Conversation(
                    id: "sample-2",
                    name: "Sample group",
                    messages: [Message(id: "1", text: "Fold and rotate me.", isOutgoing: false)]
                ),
            ]
        #else
            []
        #endif
    }
}
