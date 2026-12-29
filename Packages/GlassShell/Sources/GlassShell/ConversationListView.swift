// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct ConversationListView: View {
        @Environment(\.layoutMetrics) private var metrics
        @Bindable var model: ShellModel
        /// Only the ID, so no name outlives a purge.
        @State private var removalID: Conversation.ID?

        var body: some View {
            List {
                if !model.sections.requests.isEmpty {
                    Section {
                        ForEach(model.sections.requests) { chat in
                            RequestRow(model: model, conversation: chat)
                                .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text("Requests")
                    }
                }
                ForEach(model.sections.chats) { chat in
                    row(chat)
                }
            }
            .oledList()
            .shellSoftTopEdge()
            .refreshable { await model.refresh() }
            .overlay { placeholder }
            .searchable(text: $model.query, prompt: "Search")
            .toolbar { toolbar }
            .inlineTitle("Chats")
            .confirmationDialog(
                removalTitle, isPresented: isRemoving, titleVisibility: .visible
            ) {
                Button(removalAction, role: .destructive) {
                    if let removal { model.remove(removal) }
                }
            }
            .onChange(of: model.gate.showsContent) { _, shown in
                if !shown { removalID = nil }
            }
        }

        private func row(_ chat: Conversation) -> some View {
            Button {
                model.select(chat.id)
            } label: {
                ConversationRow(
                    conversation: chat,
                    isSelected: metrics.allowsSplit && model.selection == chat.id,
                    isBusy: model.busy.contains(chat.id)
                )
                .equatable()
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden, edges: .top)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Delete", systemImage: "trash", role: .destructive) { removalID = chat.id }
            }
            .accessibilityIdentifier("shell.conversation.\(chat.id)")
        }

        @ToolbarContentBuilder
        private var toolbar: some ToolbarContent {
            ToolbarItem(placement: .cancellationAction) {
                Button("Settings", systemImage: "gearshape") { model.sheet = .settings }
                    .accessibilityIdentifier("shell.settings")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu("New", systemImage: "plus") {
                    Button("Connect", systemImage: "qrcode") { model.sheet = .connect }
                    Button("New group", systemImage: "person.2") { model.sheet = .newGroup }
                }
                .disabled(model.stage != .ready)
                .accessibilityIdentifier("shell.new")
            }
        }

        @ViewBuilder
        private var placeholder: some View {
            switch model.stage {
            case .starting, .needsProfile:
                ProgressView()
            case .failed(let reason):
                ContentUnavailableView {
                    Label("Could not open your chats", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(reason)
                } actions: {
                    Button("Try again") { model.retry() }
                        .shellGlassButton()
                        .accessibilityIdentifier("shell.retry")
                }
            case .ready where !model.isCoreLinked && model.conversations.isEmpty:
                ContentUnavailableView(
                    "Core not linked",
                    systemImage: "shippingbox",
                    description: Text("Run make core, then make gen.")
                )
            case .ready where model.conversations.isEmpty:
                ContentUnavailableView {
                    Label("No chats yet", systemImage: "bubble")
                } actions: {
                    Button("Connect") { model.sheet = .connect }
                        .shellGlassButton(prominent: true)
                }
            case .ready where model.sections.requests.isEmpty && model.sections.chats.isEmpty:
                ContentUnavailableView.search
            case .ready:
                EmptyView()
            }
        }

        private var removal: Conversation? {
            model.conversations.first { $0.id == removalID }
        }

        private var isRemoving: Binding<Bool> {
            Binding {
                removal != nil && model.gate.showsContent
            } set: { shown in
                if !shown { removalID = nil }
            }
        }

        private var removalTitle: String {
            guard let removal else { return "" }
            return switch removal.ref {
            case .group: "Delete \(removal.name) and its messages from this device?"
            case .pending: "Delete this link? It stops working."
            case .contact, .request: "Delete \(removal.name) and all messages?"
            }
        }

        private var removalAction: String {
            removal?.group?.mustLeaveBeforeDelete == true ? "Leave and delete" : "Delete"
        }
    }

    private struct ConversationRow: View, Equatable {
        let conversation: Conversation
        let isSelected: Bool
        let isBusy: Bool

        var body: some View {
            HStack(spacing: Space.md) {
                Avatar(conversation: conversation)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(conversation.name)
                            .font(.headline)
                            .lineLimit(1)
                            .foregroundStyle(
                                isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        if conversation.isIncognito {
                            Image(systemName: Symbols.incognito)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Incognito")
                        }
                        if conversation.isMuted {
                            Image(systemName: "bell.slash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Muted")
                        }
                        Spacer(minLength: Space.sm)
                        ActivityTime(date: conversation.lastActivity)
                    }
                    HStack(alignment: .firstTextBaseline) {
                        Text(conversation.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: Space.sm)
                        if isBusy {
                            ProgressView().controlSize(.small)
                        } else if conversation.unread > 0 {
                            Text(conversation.unread, format: .number)
                                .font(.caption.monospacedDigit().bold())
                                .padding(.horizontal, Space.sm)
                                .padding(.vertical, Space.xxs)
                                .background(.tint, in: .capsule)
                                .foregroundStyle(.black)
                                .accessibilityLabel("\(conversation.unread) unread")
                        }
                    }
                }
            }
            .padding(.vertical, Space.xs)
            .contentShape(.rect)
            .privacySensitive()
        }
    }

    private struct ActivityTime: View {
        let date: Date

        var body: some View {
            Group {
                if Calendar.current.isDateInToday(date) {
                    Text(date, format: .dateTime.hour().minute())
                } else {
                    Text(date, format: .dateTime.day().month(.abbreviated))
                }
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
    }

    private struct RequestRow: View {
        let model: ShellModel
        let conversation: Conversation

        var body: some View {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.md) {
                    Avatar(conversation: conversation)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(conversation.name).font(.headline).lineLimit(1)
                        Text(conversation.summary).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                RequestButtons(model: model, conversation: conversation)
            }
            .padding(.vertical, Space.xs)
            .privacySensitive()
        }
    }

    /// Plain bordered buttons, because these also sit on content rows where glass does not belong.
    struct RequestButtons: View {
        let model: ShellModel
        let conversation: Conversation

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.sm) { buttons }
                VStack(alignment: .leading, spacing: Space.sm) { buttons }
            }
            .buttonBorderShape(.capsule)
            .disabled(model.busy.contains(conversation.id))
        }

        @ViewBuilder
        private var buttons: some View {
            Button("Reject", role: .destructive) { model.remove(conversation) }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("request.reject.\(conversation.id)")
            Button(isGroup ? "Join" : "Accept") { model.accept(conversation) }
                .rowButton(prominent: !prefersIncognito)
                .accessibilityIdentifier("request.accept.\(conversation.id)")
            if conversation.canChooseIdentity {
                Button("Accept incognito") { model.accept(conversation, incognito: true) }
                    .rowButton(prominent: prefersIncognito)
                    .accessibilityIdentifier("request.acceptIncognito.\(conversation.id)")
            }
            if model.busy.contains(conversation.id) {
                ProgressView().controlSize(.small)
            }
        }

        private var isGroup: Bool { conversation.pendingRequest == .group }
        private var prefersIncognito: Bool {
            conversation.canChooseIdentity && model.incognitoByDefault
        }
    }
#endif
