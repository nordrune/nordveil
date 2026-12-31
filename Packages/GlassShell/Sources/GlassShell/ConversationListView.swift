// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct ConversationListView: View {
        @Environment(\.layoutMetrics) private var metrics
        @Environment(\.isListRail) private var isRail
        @Environment(\.accessibilityDifferentiateWithoutColor) private var needsShapes
        @Bindable var model: ShellModel
        @State private var isSearching = false
        /// Search was tapped where there is no field. It opens as soon as the full list is there.
        @State private var wantsSearch = false
        /// Only the ID, so no name outlives a purge.
        @State private var removalID: Conversation.ID?
        /// Outlives the first question, because the second one names the group and deletes it.
        @State private var ownedGroupDeletionID: Conversation.ID?
        @State private var isAskingOwnedGroup = false

        var body: some View {
            ZStack {
                // In its own slot so toggling search in the rail never recreates the list.
                if !isRail {
                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .searchable(
                            text: $model.query, isPresented: $isSearching,
                            prompt: "Search or paste a link")
                }
                List {
                    if model.queriedLink != nil, !isRail { linkRow }
                    if !model.sections.requests.isEmpty {
                        Section {
                            ForEach(model.sections.requests) { chat in
                                request(chat)
                            }
                        } header: {
                            if !isRail { StickyHeader(title: "Requests") }
                        }
                    }
                    ForEach(model.sections.chats) { chat in
                        row(chat)
                    }
                    // A row of its own, so it never covers the notes above it.
                    if model.stage == .ready, model.gap == .noChats, !isRail {
                        noChats
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
                .canvasList()
                .scrollIndicators(isRail ? .hidden : .automatic)
                .safeAreaBar(edge: .top) {
                    if isRail {
                        RailControls(model: model) {
                            wantsSearch = true
                            model.split = model.split.expanded()
                        }
                    } else if showsFilters {
                        FilterBar(model: model)
                    }
                }
                .shellSoftTopEdge()
                .refreshable { await model.refresh() }
                .overlay { placeholder }
            }
            .toolbar { toolbar }
            .inlineTitle("Chats")
            #if os(iOS)
                .toolbarVisibility(isRail ? .hidden : .automatic, for: .navigationBar, .bottomBar)
            #endif
            .onChange(of: isRail) { _, isRail in
                if isRail {
                    isSearching = false
                    wantsSearch = false
                }
            }
            .task(id: wantsSearch && !isRail) {
                guard wantsSearch, !isRail else { return }
                await Task.yield()
                guard !Task.isCancelled, !isRail else { return }
                wantsSearch = false
                isSearching = true
            }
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
            .twoStepQuestion(ownedGroupDeletion, isPresented: isDeletingOwnedGroup, model: model) {
                guard let chat = ownedGroupChat else { return }
                model.remove(chat)
            }
            .onChange(of: model.gate.showsContent) { _, shown in
                if !shown {
                    removalID = nil
                    ownedGroupDeletionID = nil
                }
            }
            .task(id: model.gate.showsContent) {
                while model.gate.showsContent, !Task.isCancelled {
                    await model.refreshSubscriptions()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }

        private var linkRow: some View {
            Button {
                Task { await model.openQueriedLink() }
            } label: {
                HStack(spacing: Space.md) {
                    Image(systemName: "link")
                        .fixedSymbol()
                        .frame(width: Space.control, height: Space.control)
                        .foregroundStyle(.tint)
                        .background(.tint.opacity(GlassTint.bubble), in: .circle)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text("Connect").font(.headline).foregroundStyle(.tint)
                        Text("Opens the link you pasted").font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: Space.sm)
                    Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("shell.connectLink")
        }

        private func row(_ chat: Conversation) -> some View {
            let isOpen = metrics.allowsSplit && model.selection == chat.id
            return Button {
                model.select(chat.id)
            } label: {
                if isRail {
                    railRow(chat)
                } else {
                    ConversationRow(
                        model: model,
                        conversation: chat,
                        draft: model.draftLines[chat.id],
                        hidesMessage: !model.privacy.showsPreviews && chat.summaryQuotesMessage,
                        hidesDraft: !model.privacy.showsPreviews,
                        isSelected: isOpen,
                        isBusy: model.busy.contains(chat.id)
                    )
                    .equatable()
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOpen ? .isSelected : [])
            .listRowBackground(
                Rectangle().fill(
                    needsShapes && isOpen && !isRail
                        ? AnyShapeStyle(.raised) : AnyShapeStyle(.clear))
            )
            .listRowSeparator(
                isRail || chat.id == model.sections.chats.first?.id ? .hidden : .automatic,
                edges: isRail ? .all : .top
            )
            // Too narrow to swipe there, and the menu has the same.
            .swipeActions(edge: .leading) {
                if !isRail { unreadButton(chat).tint(.accentColor) }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !isRail {
                    removeButton(chat)
                    muteButton(chat).tint(.gray)
                }
            }
            .contextMenu {
                if isRail {
                    Section(chat.name) { actions(chat) }
                } else {
                    actions(chat)
                }
            }
            .accessibilityIdentifier("shell.conversation.\(chat.id)")
        }

        @ViewBuilder
        private func actions(_ chat: Conversation) -> some View {
            unreadButton(chat)
            muteButton(chat)
            tagsButton(chat)
            removeButton(chat)
        }

        private func railRow(_ chat: Conversation) -> some View {
            RailRow(
                model: model, conversation: chat, isSelected: model.selection == chat.id,
                isBusy: model.busy.contains(chat.id)
            )
            .equatable()
        }

        /// In the rail the thread asks for the answer, because the buttons have no room here.
        @ViewBuilder
        private func request(_ chat: Conversation) -> some View {
            Group {
                if isRail {
                    Button {
                        model.select(chat.id)
                    } label: {
                        railRow(chat)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("shell.request.\(chat.id)")
                } else {
                    RequestRow(model: model, conversation: chat)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(isRail ? .hidden : .automatic)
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

        /// The core keeps tags for contacts and groups only.
        @ViewBuilder
        private func tagsButton(_ chat: Conversation) -> some View {
            switch chat.ref {
            case .contact, .group:
                Button("Tags", systemImage: "tag") { model.sheet = .tags(chat.id) }
                    .accessibilityIdentifier("chat.tags.\(chat.id)")
            case .pending, .request, .notes: EmptyView()
            }
        }

        private func removeButton(_ chat: Conversation) -> some View {
            Button(
                chat.ref.isNotes ? "Clear" : "Delete", systemImage: "trash", role: .destructive
            ) {
                if chat.group?.deletesForEveryone == true {
                    ownedGroupDeletionID = chat.id
                    isAskingOwnedGroup = true
                } else {
                    removalID = chat.id
                }
            }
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
                ConnectionButton(model: model).disabled(model.stage != .ready)
            }
            ToolbarItem(placement: .primaryAction) { NewMenu(model: model) }
        }

        @ViewBuilder
        private var placeholder: some View {
            if isRail { railPlaceholder } else { fullPlaceholder }
        }

        @ViewBuilder
        private var railPlaceholder: some View {
            switch model.stage {
            case .starting, .needsProfile, .moveUnconfirmed: ProgressView()
            case .failed:
                Button("Show what went wrong", systemImage: "exclamationmark.triangle") {
                    model.split = model.split.expanded()
                }
                .railButton()
                .accessibilityIdentifier("shell.failure")
            case .ready: EmptyView()
            }
        }

        @ViewBuilder
        private var fullPlaceholder: some View {
            switch model.stage {
            case .starting, .needsProfile, .moveUnconfirmed:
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

        private var ownedGroupChat: Conversation? {
            model.conversations.first { $0.id == ownedGroupDeletionID }
        }

        private var isDeletingOwnedGroup: Binding<Bool> {
            Binding {
                isAskingOwnedGroup && ownedGroupChat != nil
            } set: { shown in
                isAskingOwnedGroup = shown
            }
        }

        private var ownedGroupDeletion: TwoStepQuestion {
            let chat = ownedGroupChat
            let kind = chat?.isChannel == true ? "channel" : "group"
            let name = chat?.name ?? ""
            return TwoStepQuestion(
                warning:
                    "The \(kind) and its messages are deleted from this device, and the "
                    + "\(kind) ends for all members. That is so even if it has other owners.",
                action: "Delete \(kind)",
                confirmation: "Delete “\(name)” for everyone?",
                finalAction: "Delete for everyone")
        }
    }

    private struct NewMenu: View {
        let model: ShellModel

        var body: some View {
            Menu("New", systemImage: "plus") {
                Button("Connect", systemImage: "qrcode") { model.sheet = .connect }
                Button("New group", systemImage: "person.2") { model.sheet = .newGroup }
                Button("New public channel", systemImage: "megaphone") {
                    model.sheet = .newChannel
                }
            }
            .disabled(model.stage != .ready)
            .accessibilityIdentifier("shell.new")
        }
    }

    extension View {
        /// Round glass over the avatars.
        fileprivate func railButton() -> some View {
            labelStyle(.iconOnly)
                .font(.headline)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .shellGlassButton()
                .barButton()
        }
    }

    /// Takes the place of the bar, which has no room for two buttons side by side.
    private struct RailControls: View {
        let model: ShellModel
        let search: () -> Void

        var body: some View {
            VStack(spacing: Space.sm) {
                Button("Settings", systemImage: "gearshape") { model.sheet = .settings }
                    .railButton()
                    .accessibilityIdentifier("shell.settings")
                NewMenu(model: model).railButton()
                Button("Search", systemImage: "magnifyingglass", action: search)
                    .railButton()
                    .accessibilityIdentifier("shell.search")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.sm)
        }
    }

    /// Whether messages arrive, at a glance. Opens what the servers do.
    private struct ConnectionButton: View {
        let model: ShellModel

        var body: some View {
            Button {
                model.sheet = .servers
            } label: {
                Label(
                    "Servers",
                    systemImage: health?.antenna ?? Subscriptions.Health.connected.antenna
                )
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(health == .connected ? AnyShapeStyle(.tint) : style)
            }
            .accessibilityValue(health?.label ?? "")
            .accessibilityIdentifier("shell.servers")
        }

        private var health: Subscriptions.Health? { model.subscriptions?.health }
        private var style: AnyShapeStyle {
            health == .partial ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)
        }
    }

    private struct FilterBar: View {
        @Environment(\.layoutMetrics) private var metrics
        @Environment(\.accessibilityDifferentiateWithoutColor) private var needsShapes
        let model: ShellModel

        var body: some View {
            GlassEffectContainer(spacing: Space.sm) {
                ScrollView(.horizontal) {
                    HStack(spacing: Space.sm) {
                        ForEach(ChatList.Filter.fixed, id: \.self) { choice in
                            pill(choice).accessibilityIdentifier("filter.\(choice)")
                        }
                        ForEach(model.tags) { tag in
                            pill(.tag(tag.id))
                                .privacySensitive()
                                .accessibilityIdentifier("filter.tag.\(tag.id)")
                        }
                        Button {
                            model.sheet = .tags(nil)
                        } label: {
                            shape(isSelected: false) {
                                Label("Edit tags", systemImage: "tag").labelStyle(.iconOnly)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("filter.editTags")
                    }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                // List rows start this much further in than the gutter.
                .contentMargins(.horizontal, metrics.gutter + Space.xs, for: .scrollContent)
            }
            // A scroll view also draws beyond the safe area, which here is under the clock and the
            // buttons of the side rail.
            .clipped()
            .sensoryFeedback(.selection, trigger: model.filter)
        }

        private func pill(_ choice: ChatList.Filter) -> some View {
            let isSelected = model.filter == choice
            return Button {
                model.filter = choice
            } label: {
                shape(isSelected: isSelected) {
                    HStack(spacing: Space.xs) {
                        if isSelected, needsShapes { Image(systemName: "checkmark") }
                        Text(choice.title(among: model.tags))
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }

        private func shape(
            isSelected: Bool, @ViewBuilder content: () -> some View
        ) -> some View {
            content()
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.sm)
                .shellGlassPill(isSelected: isSelected)
                .padding(.vertical, Space.xs)
                .touchTarget()
        }
    }

    private struct ConversationRow: View, Equatable {
        let model: ShellModel
        let conversation: Conversation
        let draft: String?
        let hidesMessage: Bool
        let hidesDraft: Bool
        let isSelected: Bool
        let isBusy: Bool
        @Environment(\.dynamicTypeSize) private var textSize
        @ScaledMetric(relativeTo: .caption) private var dot: CGFloat = Space.md

        nonisolated static func == (left: ConversationRow, right: ConversationRow) -> Bool {
            left.conversation == right.conversation && left.draft == right.draft
                && left.hidesMessage == right.hidesMessage && left.hidesDraft == right.hidesDraft
                && left.isSelected == right.isSelected && left.isBusy == right.isBusy
        }

        var body: some View {
            HStack(alignment: isLarge ? .top : .center, spacing: Space.md) {
                Avatar(model: model, conversation: conversation)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    if isLarge {
                        name
                        HStack(spacing: Space.sm) {
                            marks
                            ActivityTime(date: conversation.lastActivity)
                            Spacer(minLength: 0)
                            badge
                        }
                        preview
                    } else {
                        HStack(alignment: .firstTextBaseline) {
                            name
                            marks
                            Spacer(minLength: Space.sm)
                            ActivityTime(date: conversation.lastActivity)
                        }
                        HStack(alignment: .firstTextBaseline) {
                            preview
                            Spacer(minLength: Space.sm)
                            badge
                        }
                    }
                }
            }
            .padding(.vertical, Space.xs)
            .contentShape(.rect)
            .privacySensitive()
        }

        /// The name has its line for itself then, so it stays readable.
        private var isLarge: Bool { textSize.isAccessibilitySize }

        private var name: some View {
            Text(conversation.name)
                .font(.headline)
                .growingLineLimit(1)
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }

        @ViewBuilder
        private var marks: some View {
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
        }

        private var preview: some View {
            Group {
                if let draft {
                    draftLine(draft)
                } else if hidesMessage {
                    HiddenLine()
                } else {
                    Text(conversation.summary)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .growingLineLimit(1)
        }

        @ViewBuilder
        private var badge: some View {
            if isBusy {
                ProgressView().controlSize(.small)
            } else if conversation.unread > 0 {
                Text(conversation.unread, format: .number)
                    .font(.caption.monospacedDigit().bold())
                    .padding(.horizontal, Space.sm)
                    .padding(.vertical, Space.xxs)
                    .background(.tint, in: .capsule)
                    .foregroundStyle(.onTint)
                    .accessibilityLabel("\(conversation.unread) unread")
            } else if conversation.isMarkedUnread {
                Circle().fill(.tint)
                    .frame(width: dot, height: dot)
                    .accessibilityLabel("Marked unread")
            }
        }

        private func draftLine(_ draft: String) -> Text {
            let label = Text("Draft:").foregroundStyle(.tint)
            return hidesDraft
                ? Text("Draft").foregroundStyle(.tint) : Text("\(label) \(Text(verbatim: draft))")
        }
    }

    /// A chat as its avatar. As high as the row of the full list, so the list stays where it was
    /// scrolled to when one takes the place of the other. Rows at accessibility sizes have no common
    /// height, so there it only keeps clear of the next avatar.
    private struct RailRow: View, Equatable {
        let model: ShellModel
        let conversation: Conversation
        let isSelected: Bool
        let isBusy: Bool
        @Environment(\.dynamicTypeSize) private var textSize

        nonisolated static func == (left: RailRow, right: RailRow) -> Bool {
            left.conversation == right.conversation && left.isSelected == right.isSelected
                && left.isBusy == right.isBusy
        }

        var body: some View {
            ZStack { if !textSize.isAccessibilitySize { lines } }
                .frame(
                    maxWidth: .infinity,
                    minHeight: textSize.isAccessibilitySize ? AvatarSize.rail : Space.control
                )
                .padding(.vertical, Space.xs)
                // Wider than what the margins of the row leave, so it must not take part in the layout.
                .overlay { avatar.fixedSize() }
                .contentShape(.rect.inset(by: -Space.md))
                .privacySensitive()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(conversation.name)
                .accessibilityValue(value)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        }

        /// The two lines of `ConversationRow`, for their height at any text size.
        private var lines: some View {
            VStack(spacing: Space.xxs) {
                Text(verbatim: " ").font(.headline)
                Text(verbatim: " ").font(.subheadline)
            }
            .hidden()
        }

        private var avatar: some View {
            Avatar(model: model, conversation: conversation, size: AvatarSize.rail)
                .overlay {
                    if isSelected {
                        Circle()
                            .inset(by: -Stroke.ring * 2)
                            .strokeBorder(.tint, lineWidth: Stroke.ring)
                    }
                }
                .overlay(alignment: .topTrailing) { badge.offset(x: Space.xs, y: -Space.xs) }
        }

        @ViewBuilder
        private var badge: some View {
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .padding(Space.xxs)
                    .background(.canvas, in: .circle)
            } else if conversation.pendingRequest != nil {
                Image(systemName: "plus")
                    .font(.caption2.bold())
                    .badgeCapsule()
            } else if let unread = conversation.unreadMark {
                Text(verbatim: unread)
                    .font(.caption2.monospacedDigit().bold())
                    .badgeCapsule()
            } else if conversation.isMarkedUnread {
                Circle().fill(.tint)
                    .frame(width: Space.md, height: Space.md)
                    .padding(Space.xxs)
                    .background(.canvas, in: .circle)
            }
        }

        private var value: String {
            if conversation.pendingRequest != nil { return conversation.summary }
            if conversation.unread > 0 { return "\(conversation.unread) unread" }
            return conversation.isMarkedUnread ? "Marked unread" : ""
        }
    }

    extension View {
        /// The canvas around it keeps it apart from the avatar below.
        fileprivate func badgeCapsule() -> some View {
            foregroundStyle(.onTint)
                .padding(.horizontal, Space.xs)
                .frame(minWidth: Space.lg, minHeight: Space.lg)
                .background(.tint, in: .capsule)
                .padding(Space.xxs)
                .background(.canvas, in: .capsule)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
    }

    /// Stands in for a message. It is always the same, so not even the length shows.
    private struct HiddenLine: View {
        var body: some View {
            Text(verbatim: "Message")
                .hidden()
                .overlay(alignment: .leading) {
                    HStack(spacing: Space.xs) {
                        Capsule().frame(width: Space.control * 2)
                        Capsule().frame(width: Space.control)
                    }
                    .frame(height: Space.sm)
                    .fixedSize()
                    .foregroundStyle(.quaternary)
                }
                .accessibilityElement()
                .accessibilityLabel("Message hidden")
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
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(.secondary)
        }
    }

    /// Stays at the top of a plain list, so the rows must not show through it.
    private struct StickyHeader: View {
        let title: String

        var body: some View {
            Text(title)
                .padding(.horizontal, Space.lg)
                .padding(.vertical, Space.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.canvas)
                .listRowInsets(EdgeInsets())
        }
    }

    private struct RequestRow: View {
        let model: ShellModel
        let conversation: Conversation

        var body: some View {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.md) {
                    Avatar(model: model, conversation: conversation)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(conversation.name).font(.headline).growingLineLimit(1)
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
            .wrappingButtonShape()
            .disabled(model.busy.contains(conversation.id))
        }

        @ViewBuilder
        private var buttons: some View {
            Button(role: .destructive) {
                model.remove(conversation)
            } label: {
                WrappingTitle(title: "Reject")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("request.reject.\(conversation.id)")
            Button {
                model.accept(conversation)
            } label: {
                WrappingTitle(title: isGroup ? "Join" : "Accept")
            }
            .rowButton(prominent: !prefersIncognito)
            .accessibilityIdentifier("request.accept.\(conversation.id)")
            if conversation.canChooseIdentity {
                Button {
                    model.accept(conversation, incognito: true)
                } label: {
                    WrappingTitle(title: "Accept incognito")
                }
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
