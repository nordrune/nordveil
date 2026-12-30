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
                // A row of its own, so it never covers the notes above it.
                if model.stage == .ready, model.gap == .noChats {
                    noChats
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .oledList()
            .safeAreaBar(edge: .top) { if showsFilters { FilterBar(filter: $model.filter) } }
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
                    guard let removal else { return }
                    if removal.ref.isNotes {
                        Task { await model.clear(removal) }
                    } else {
                        model.remove(removal)
                    }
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
            .listRowSeparator(
                chat.id == model.sections.chats.first?.id ? .hidden : .automatic, edges: .top
            )
            .swipeActions(edge: .leading) { unreadButton(chat).tint(.accentColor) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                removeButton(chat)
                muteButton(chat).tint(.gray)
            }
            .contextMenu {
                unreadButton(chat)
                muteButton(chat)
                removeButton(chat)
            }
            .accessibilityIdentifier("shell.conversation.\(chat.id)")
        }

        @ViewBuilder
        private func unreadButton(_ chat: Conversation) -> some View {
            if chat.ref.hasMessages {
                Button(
                    chat.isUnread ? "Mark read" : "Mark unread",
                    systemImage: chat.isUnread ? "message" : "message.badge"
                ) { model.toggleUnread(chat) }
                .accessibilityIdentifier("chat.unread.\(chat.id)")
            }
        }

        @ViewBuilder
        private func muteButton(_ chat: Conversation) -> some View {
            if chat.settings != nil {
                Button(
                    chat.isMuted ? "Unmute" : "Mute",
                    systemImage: chat.isMuted ? "bell" : "bell.slash"
                ) { model.toggleMute(chat) }
                .accessibilityIdentifier("chat.mute.\(chat.id)")
            }
        }

        private func removeButton(_ chat: Conversation) -> some View {
            Button(
                chat.ref.isNotes ? "Clear" : "Delete", systemImage: "trash", role: .destructive
            ) { removalID = chat.id }
        }

        /// Notes are always there, so they do not count. A filter in use keeps its way back.
        private var showsFilters: Bool {
            model.filter != .all || model.conversations.contains { !$0.ref.isNotes }
        }

        @ViewBuilder
        private var noChats: some View {
            if model.isCoreLinked {
                ContentUnavailableView {
                    Label("No chats yet", systemImage: "bubble")
                } actions: {
                    Button("Connect") { model.sheet = .connect }
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                }
            } else {
                ContentUnavailableView(
                    "Core not linked", systemImage: "shippingbox",
                    description: Text("Run make core, then make gen."))
            }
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
            case .ready:
                switch model.gap {
                case .noMatch: ContentUnavailableView.search
                case .nothing(let filter):
                    ContentUnavailableView(filter.emptyTitle, systemImage: "bubble")
                case .noChats, nil: EmptyView()
                }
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
            case .notes: "Delete all notes? There is no other copy."
            }
        }

        private var removalAction: String {
            removal?.group?.mustLeaveBeforeDelete == true ? "Leave and delete" : "Delete"
        }
    }

    private struct FilterBar: View {
        @Environment(\.layoutMetrics) private var metrics
        @Binding var filter: ChatList.Filter

        var body: some View {
            GlassEffectContainer(spacing: Space.sm) {
                ScrollView(.horizontal) {
                    HStack(spacing: Space.sm) {
                        ForEach(ChatList.Filter.allCases, id: \.self) { choice in
                            Button {
                                filter = choice
                            } label: {
                                Text(choice.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(
                                        filter == choice
                                            ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)
                                    )
                                    .lineLimit(1)
                                    .padding(.horizontal, Space.md)
                                    .padding(.vertical, Space.sm)
                                    .shellGlassPill(isSelected: filter == choice)
                                    .padding(.vertical, Space.xs)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(filter == choice ? .isSelected : [])
                            .accessibilityIdentifier("filter.\(choice)")
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                // List rows start this much further in than the gutter.
                .contentMargins(.horizontal, metrics.gutter + Space.xs, for: .scrollContent)
            }
            .sensoryFeedback(.selection, trigger: filter)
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
                        } else if conversation.isMarkedUnread {
                            Circle().fill(.tint)
                                .frame(width: Space.md, height: Space.md)
                                .accessibilityLabel("Marked unread")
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
            .foregroundStyle(.secondary)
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
