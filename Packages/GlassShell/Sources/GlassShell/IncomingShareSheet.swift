// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// Asks which chat gets what another app has shared. It waits in the composer there, so nothing
    /// leaves with this tap.
    struct IncomingShareSheet: View {
        let model: ShellModel
        @State private var query = ""

        var body: some View {
            NavigationStack {
                List {
                    if let share = model.content.share?.share {
                        Section { summary(share) }
                            .listRowBackground(Color.clear)
                        ForEach(targets) { chat in
                            Button {
                                deliver(to: chat)
                            } label: {
                                ChatTargetLabel(model: model, chat: chat) {}
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("share.\(chat.id)")
                        }
                    }
                }
                .canvasList()
                .shellSoftTopEdge()
                .disabled(model.isWorking)
                .overlay {
                    if model.isWorking || model.content.share == nil {
                        ProgressView()
                    } else if targets.isEmpty {
                        if query.isEmpty {
                            ContentUnavailableView(
                                "No chat can take this", systemImage: "bubble",
                                description: Text("Connect to someone first, then share it again."))
                        } else {
                            ContentUnavailableView.search
                        }
                    }
                }
                .searchable(text: $query, prompt: "Search")
                .inlineTitle("Share to")
                .toolbar { SheetCloseButton() }
                .privacySensitive()
            }
            .presentationBackground(.canvas)
        }

        private func summary(_ share: PendingShare) -> some View {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(share.summary).font(.headline)
                if let text = share.text {
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .growingLineLimit(2)
                }
                if share.skipped > 0 {
                    Label(
                        "\(share.skipped) left out. You can share \(PendingShare.limit) attachments "
                            + "at a time, and only ones this app can read.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .accessibilityIdentifier("share.skipped")
                }
                if share.needsFiles {
                    Text("Chats that do not allow files are not listed.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }

        private var targets: [Conversation] {
            ChatList.sections(
                model.shareTargets, matching: query,
                searchesMessages: model.privacy.showsPreviews
            ).chats
        }

        private func deliver(to chat: Conversation) {
            #if os(iOS)
                Task {
                    await model.deliverShare(to: chat) {
                        try await PasteReader.content(ofShared: $0, kind: $1)
                    } convert: {
                        try await VideoReader.convert($0, into: $1)
                    }
                }
            #endif
        }
    }
#endif
