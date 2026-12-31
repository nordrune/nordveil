// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct ThreadView: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        /// The list has to move when the composer over its end grows.
        @State private var footerHeight: CGFloat = 0
        /// Between the navigation bar and the keyboard.
        @State private var availableHeight: CGFloat = 0

        var body: some View {
            // Also without a chat, because the list has to come back from there.
            Group { content }
                .toolbar { if metrics.allowsSplit { SplitToggle(model: model) } }
        }

        @ViewBuilder
        private var content: some View {
            if let conversation = model.selected {
                Group {
                    if case .invite = conversation.status {
                        ScrollView {
                            InviteLinkView(model: model, conversation: conversation)
                                .padding(.horizontal, metrics.gutter)
                        }
                    } else {
                        MessageList(model: model, footerHeight: footerHeight)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.canvas)
                .safeAreaBar(edge: .top) {
                    if model.search != nil {
                        ThreadSearchBar(model: model)
                    } else {
                        EncryptionBanner(model: model, conversation: conversation)
                    }
                }
                .safeAreaBar(edge: .bottom) {
                    ThreadFooter(
                        model: model, conversation: conversation, availableHeight: availableHeight
                    )
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        footerHeight = $0
                    }
                }
                // With both bounds the frame takes the height it is offered, so a footer that is too
                // high cannot change what it is measured against.
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .bottom)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    availableHeight = $0
                }
                .shellSoftTopEdge()
                .inlineTitle(conversation.name)
                .toolbar {
                    ToolbarItem(placement: .principal) { title(conversation) }
                    if conversation.ref.hasMessages, model.search == nil {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Search", systemImage: "magnifyingglass") { model.beginSearch() }
                                .accessibilityIdentifier("thread.search")
                        }
                    }
                    if let calls = model.calls, calls.isEnabled, conversation.canCall,
                        conversation.canSend, conversation.callPeer != nil, model.search == nil
                    {
                        ToolbarItemGroup(placement: .primaryAction) {
                            Button("Voice call", systemImage: "phone") { model.startCall(.audio) }
                                .disabled(calls.isInCall)
                                .accessibilityIdentifier("thread.voiceCall")
                            Button("Video call", systemImage: "video") { model.startCall(.video) }
                                .disabled(calls.isInCall)
                                .accessibilityIdentifier("thread.videoCall")
                        }
                    }
                    if let info {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Info", systemImage: "info.circle") { model.sheet = info }
                                .accessibilityIdentifier("thread.info")
                        }
                    }
                }
                .id(conversation.id)
            } else if model.stage == .ready {
                ContentUnavailableView("Select a chat", systemImage: "bubble")
            } else {
                CanvasFill()
            }
        }

        private func title(_ conversation: Conversation) -> some View {
            HStack(spacing: Space.sm) {
                Avatar(model: model, conversation: conversation, size: AvatarSize.title)
                Text(conversation.name).font(.headline).lineLimit(1)
                if conversation.isVerified {
                    Image(systemName: "checkmark.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Verified")
                }
            }
            // The bar keeps its height, so the title cannot grow with the text.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .privacySensitive()
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityShowsLargeContentViewer { Text(conversation.name) }
        }

        private var info: ShellModel.Sheet? {
            guard let chat = model.selected, chat.pendingRequest == nil else { return nil }
            return switch chat.ref {
            case .contact(let id): .contact(id)
            case .group(let id): .group(id)
            case .pending, .request, .notes: nil
            }
        }
    }

    /// Offers to repair the encryption where the user notices that messages are missing.
    private struct EncryptionBanner: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        let conversation: Conversation

        var body: some View {
            if case .contact(let id) = conversation.ref, conversation.status == .ready {
                switch model.threadEncryption {
                case .needsSync: outOfStep(id)
                case .syncing: renewing
                case .fine, .unavailable, nil: EmptyView()
                }
            }
        }

        private func outOfStep(_ id: Int64) -> some View {
            ReflowingStack(spacing: Space.md) {
                Image(systemName: "lock.trianglebadge.exclamationmark")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("The encryption is out of step. New messages cannot be read.")
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Renew encryption") {
                    Task { await model.syncEncryption(contact: id, force: false) }
                }
                .buttonStyle(.borderless)
                .font(.footnote.weight(.semibold))
                .frame(minHeight: Space.touch)
                .disabled(model.isWorking)
                .accessibilityIdentifier("thread.renewEncryption")
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.xs)
            .shellGlassSurface(in: .rect(cornerRadius: Radius.panel))
            .frame(maxWidth: metrics.readableWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, metrics.gutter)
            .padding(.vertical, Space.xs)
        }

        private var renewing: some View {
            HStack(spacing: Space.sm) {
                ProgressView().controlSize(.mini)
                Text("Renewing encryption...").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)
            .shellGlassSurface(in: .capsule)
            .padding(.vertical, Space.xs)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("thread.renewingEncryption")
        }
    }

    /// Finds messages in the open chat. The chat stays below until something is typed.
    private struct ThreadSearchBar: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        @State private var text = ""
        @FocusState private var isFocused: Bool

        var body: some View {
            GlassEffectContainer(spacing: Space.sm) {
                HStack(spacing: Space.sm) {
                    HStack(spacing: Space.sm) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search in this chat", text: $text)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($isFocused)
                            .privacySensitive()
                            .accessibilityIdentifier("thread.searchField")
                        if !text.isEmpty {
                            CancelButton(title: "Clear search") { text = "" }
                        }
                    }
                    .padding(.horizontal, Space.lg)
                    .frame(minHeight: Space.touch)
                    .shellGlassSurface(in: .capsule, interactive: true)
                    Button("Done") { model.endSearch() }
                        .shellGlassButton()
                        .accessibilityIdentifier("thread.searchDone")
                }
            }
            .frame(maxWidth: metrics.readableWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, metrics.gutter)
            .padding(.vertical, Space.xs)
            .onAppear { isFocused = true }
            // Waits for a pause in the typing.
            .task(id: text) {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                await model.find(text)
            }
        }
    }

    private struct MessageList: View {
        @Environment(\.layoutMetrics) private var metrics
        @Bindable var model: ShellModel
        let footerHeight: CGFloat
        @State private var position = ScrollPosition(edge: .bottom)
        /// Whether the user left the list at its end. Only their own scrolling changes it, because
        /// the layout moves the end by itself when text or the composer grows.
        @State private var followsEnd = true

        var body: some View {
            ScrollView {
                LazyVStack(spacing: Space.xs) {
                    if model.shownThread?.isLoading == true {
                        ProgressView().padding(Space.md)
                    }
                    ForEach(model.shownThread?.rows ?? []) { row in
                        switch row {
                        case .day(let date): DayHeader(date: date)
                        case .settings(_, let lines): SettingsRow(lines: lines)
                        case .message(let message, let showsSender):
                            if message.isBubble, let picked = model.picked {
                                choice(message, picked.contains(message.id), showsSender)
                            } else if message.isBubble {
                                bubble(message, showsSender: showsSender)
                            } else if case .call(let record) = message.body {
                                CallRow(message: message, record: record)
                            } else {
                                Notice(text: message.summary)
                            }
                        }
                    }
                    ForEach(model.shownOutgoing) { OutgoingRow(model: model, message: $0) }
                }
                .frame(maxWidth: metrics.readableWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, metrics.gutter)
                .padding(.vertical, Space.sm)
            }
            // Each search starts at its newest message. A new ID would do that too, but it resets the
            // bars over the list, and with them the search field.
            .onChange(of: model.search?.text) {
                followsEnd = true
                keepEnd()
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition($position)
            .onScrollPhaseChange { _, phase, context in
                guard phase == .idle else { return }
                let end =
                    context.geometry.contentSize.height + context.geometry.contentInsets.bottom
                followsEnd = end - context.geometry.bounds.maxY < Space.xl
            }
            .onChange(of: footerHeight) { keepEnd() }
            .onChange(of: model.shownThread?.rows.last?.id) { keepEnd() }
            // Whoever sends something wants to see it.
            .onChange(of: model.shownOutgoing.last?.id) { _, id in
                if id != nil { followsEnd = true }
                keepEnd()
            }
            .onChange(of: model.shownThread?.isLoading) { keepEnd() }
            .overlay {
                if let search = model.search, !search.text.isEmpty, !search.results.isLoading,
                    search.results.messages.isEmpty
                {
                    ContentUnavailableView.search(text: search.text)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .tapHidesKeyboard(model)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.minY < geometry.containerSize.height
            } action: { _, isNearTop in
                if isNearTop { model.loadOlderShown() }
            }
            .privacySensitive()
            .question(approvalTitle, isPresented: asksForApproval, model: model) {
                if let approval = model.approval {
                    Button("Download anyway") {
                        Task { await model.receive(approval.message, approvesServers: true) }
                    }
                }
            }
        }

        /// The last message stays clear of the composer, whatever height that has.
        private func keepEnd() {
            if followsEnd { position.scrollTo(edge: .bottom) }
        }

        /// The whole row is one target while messages are picked.
        private func choice(
            _ message: Message, _ isPicked: Bool, _ showsSender: Bool
        ) -> some View {
            Button {
                model.togglePick(message)
            } label: {
                HStack(spacing: Space.sm) {
                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    if model.showsAvatar(of: message) {
                        SenderAvatar(model: model, message: message, isShown: showsSender)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                    MessageBubble(
                        model: model, message: message, chat: model.selected,
                        showsSender: showsSender, showsRouting: model.showsRouting
                    )
                    .equatable()
                    .allowsHitTesting(false)
                    .frame(
                        maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(message.summary)
            .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("pick.\(message.id)")
        }

        private var approvalTitle: String {
            "This file is on servers you do not use: \((model.approval?.hosts ?? []).formatted()). "
                + "They would see your IP address."
        }

        private var asksForApproval: Binding<Bool> {
            Binding {
                model.approval != nil
            } set: { shown in
                if !shown { model.approval = nil }
            }
        }

        private func bubble(_ message: Message, showsSender: Bool) -> some View {
            let actions = model.actions(for: message)
            let quick = actions?.quickReaction(model.reactionOptions)
            let ways = MessageSwipeWays(
                replyDirection: model.appearance.replySwipeDirection,
                canReply: actions?.canReply == true, canReact: quick != nil)
            return SwipeableMessage(ways: ways, emoji: quick) { action in
                switch action {
                case .reply: model.reply(to: message)
                case .react: if let quick { model.react(quick, to: message) }
                }
            } content: {
                HStack(alignment: .top, spacing: Space.sm) {
                    if model.showsAvatar(of: message) {
                        Button {
                            model.sheet = model.senderSheet(of: message)
                        } label: {
                            SenderAvatar(model: model, message: message, isShown: showsSender)
                                .touchTarget()
                        }
                        .buttonStyle(.plain)
                        .disabled(!showsSender)
                        // The name beside it does the same.
                        .accessibilityHidden(true)
                    }
                    spoken(message, actions, quick, showsSender: showsSender)
                }
            }
        }

        /// The bubble with the name over it and the reactions below.
        private func spoken(
            _ message: Message, _ actions: MessageActions?, _ quick: String?, showsSender: Bool
        ) -> some View {
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: Space.xs) {
                if showsSender, let sheet = model.senderSheet(of: message) {
                    // Outside the bubble, which reads as one element.
                    Button {
                        model.sheet = sheet
                    } label: {
                        SenderName(name: message.sender ?? "").touchTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows this member")
                    .accessibilityIdentifier("sender.\(message.id)")
                }
                MessageBubble(
                    model: model, message: message, chat: model.selected,
                    showsSender: showsSender && model.senderSheet(of: message) == nil,
                    showsRouting: model.showsRouting
                )
                .equatable()
                .contextMenu { if let actions { menu(message, actions) } }
                .accessibilityActions {
                    if let quick {
                        Button(message.quickReactionTitle(quick)) {
                            model.react(quick, to: message)
                        }
                    }
                }
                if !message.reactions.isEmpty, !message.isDeleted {
                    ReactionBar(message: message, choices: actions?.reactions ?? []) {
                        model.react($0, to: message)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
        }

        @ViewBuilder
        private func menu(_ message: Message, _ actions: MessageActions) -> some View {
            if !actions.reactions.isEmpty {
                ControlGroup {
                    ForEach(model.reactionOptions.ordered(actions.reactions), id: \.self) { emoji in
                        Button(Reaction.label(emoji)) { model.react(emoji, to: message) }
                            .menuActionDismissBehavior(.enabled)
                            .accessibilityIdentifier("react.\(emoji)")
                    }
                }
                .controlGroupStyle(.palette)
            }
            if actions.canReply {
                Button("Reply", systemImage: "arrowshape.turn.up.backward") {
                    model.reply(to: message)
                }
            }
            if actions.canEdit {
                Button("Edit", systemImage: "pencil") { model.beginEditing(message) }
            }
            let text = model.sharedText(of: message)
            if let text {
                Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(text) }
            }
            if actions.canShareFile {
                Button("Share", systemImage: "square.and.arrow.up") {
                    model.sheet = .share(message.id)
                }
                .accessibilityIdentifier("message.share")
            } else if let text {
                ShareLink(item: text).accessibilityIdentifier("message.share")
            }
            if actions.canForward {
                Button("Forward", systemImage: "arrowshape.turn.up.forward") {
                    model.sheet = .forward([message.id])
                }
            }
            Button("Select", systemImage: "checkmark.circle") { model.beginPicking(message) }
                .accessibilityIdentifier("message.select")
            Button("Info", systemImage: "info.circle") { model.sheet = .message(message.id) }
            if let file = message.file, file.canCancel {
                Button(
                    file.isOutgoing ? "Stop sending" : "Stop download", systemImage: "xmark",
                    role: .destructive
                ) {
                    Task { await model.cancelTransfer(message) }
                }
            }
            if actions.canDeleteForEveryone {
                Menu("Delete", systemImage: "trash") {
                    Button("Delete for me", role: .destructive) {
                        model.delete([message.id], forEveryone: false)
                    }
                    Button("Delete for everyone", role: .destructive) {
                        model.delete([message.id], forEveryone: true)
                    }
                }
            } else {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    model.delete([message.id], forEveryone: false)
                }
            }
        }
    }

    /// Keeps its width without a picture, so all bubbles of one sender start at the same line.
    private struct SenderAvatar: View {
        let model: ShellModel
        let message: Message
        let isShown: Bool

        var body: some View {
            if isShown {
                MemberAvatar(
                    model: model, name: message.sender ?? "", image: message.senderImage,
                    memberID: message.senderID, size: AvatarSize.title)
            } else {
                Color.clear.frame(width: AvatarSize.title, height: 0)
            }
        }
    }

    private struct SenderName: View {
        let name: String

        var body: some View {
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(.tint)
        }
    }

    private struct MessageBubble: View, Equatable {
        @Environment(\.dynamicTypeSize) private var textSize
        @Environment(\.accessibilityDifferentiateWithoutColor) private var needsShapes
        let model: ShellModel
        let message: Message
        let ownMemberID: String?
        let hasCommands: Bool
        let showsSender: Bool
        let showsRouting: Bool

        init(
            model: ShellModel, message: Message, chat: Conversation?, showsSender: Bool,
            showsRouting: Bool
        ) {
            self.model = model
            self.message = message
            ownMemberID = chat?.group?.memberID
            hasCommands = chat?.hasCommands == true && chat?.canSend == true
            self.showsSender = showsSender
            self.showsRouting = showsRouting
        }

        nonisolated static func == (left: MessageBubble, right: MessageBubble) -> Bool {
            left.message == right.message && left.showsSender == right.showsSender
                && left.showsRouting == right.showsRouting
                && left.ownMemberID == right.ownMemberID && left.hasCommands == right.hasCommands
        }

        var body: some View {
            VStack(alignment: .leading, spacing: Space.xxs) {
                if showsSender, let sender = message.sender {
                    SenderName(name: sender)
                }
                VStack(alignment: .leading, spacing: Space.xs) {
                    if message.isForwarded {
                        Label("Forwarded", systemImage: "arrowshape.turn.up.forward")
                            .font(.caption2)
                            .foregroundStyle(.detail)
                    }
                    if let quote = message.quote, !message.isDeleted {
                        QuoteBar(sender: quote.sender, text: quote.text)
                    }
                    content
                    footer
                }
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.sm)
                .bubbleSurface(isOutgoing: message.isOutgoing)
                .contextMenuShape(.rect(cornerRadius: Radius.card))
            }
            .padding(message.isOutgoing ? .leading : .trailing, Space.xl)
            // Merging would hide the button of an attachment, with its own label and hint.
            .accessibilityElement(
                children: message.attachment != nil && !message.isDeleted ? .contain : .combine
            )
            .accessibilityIdentifier("message.\(message.id)")
        }

        @ViewBuilder
        private var content: some View {
            if message.isDeleted {
                Text("Deleted message").italic().foregroundStyle(.detail)
            } else {
                switch message.body {
                case .attachment(let attachment, let caption):
                    AttachmentView(model: model, message: message, attachment: attachment)
                    if !caption.isEmpty { written(caption) }
                case .text(let text), .notice(let text), .setting(let text): written(text)
                case .call: Text(message.summary)
                }
            }
        }

        private func written(_ text: String) -> some View {
            MessageText(
                model: model, text: text, spans: message.spans, ownMemberID: ownMemberID,
                hasCommands: hasCommands)
        }

        private var footer: some View {
            Group {
                if textSize.isAccessibilitySize {
                    WrappingRow(isTrailing: false) { facts }
                } else {
                    HStack(spacing: Space.xs) { facts }
                }
            }
            .font(.caption2)
            .foregroundStyle(.detail)
        }

        @ViewBuilder
        private var facts: some View {
            if message.isEdited { Text("Edited") }
            if let timer = message.timer, !message.isDeleted {
                Image(systemName: "timer")
                    .accessibilityLabel("Disappears after \(MessageTimer.label(timer))")
            }
            Text(message.sentAt, format: .dateTime.hour().minute())
            if showsRouting, message.isPrivatelyRouted == true {
                Image(systemName: "arrow.forward")
                    .accessibilityLabel("Sent through private routing")
            }
            if let delivery = message.delivery { status(delivery) }
        }

        @ViewBuilder
        private func status(_ delivery: Message.Delivery) -> some View {
            let symbol = Image(systemName: delivery.symbol).accessibilityLabel(delivery.label)
            if delivery == .failed {
                HStack(spacing: Space.xs) {
                    symbol.foregroundStyle(.red)
                    if needsShapes { Text(delivery.label).accessibilityHidden(true) }
                }
            } else {
                symbol
            }
        }
    }

    extension Message.Delivery {
        fileprivate var symbol: String {
            switch self {
            case .sending: "clock"
            case .sent: "checkmark"
            case .delivered: "checkmark.circle"
            case .failed: "exclamationmark.circle"
            }
        }

        var label: String {
            switch self {
            case .sending: "Sending"
            case .sent: "Sent"
            case .delivered: "Delivered"
            case .failed: "Not delivered"
            }
        }
    }

    enum Links {
        private static let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue)

        static func attributed(_ text: String) -> AttributedString {
            var result = AttributedString(text)
            guard text.contains("."), let detector else { return result }
            let whole = NSRange(text.startIndex..., in: text)
            for match in detector.matches(in: text, range: whole) {
                guard let url = match.url, let range = Range(match.range, in: text),
                    let start = AttributedString.Index(range.lowerBound, within: result),
                    let end = AttributedString.Index(range.upperBound, within: result)
                else { continue }
                result[start..<end].link = url
                result[start..<end].underlineStyle = .single
            }
            return result
        }
    }

    struct QuoteBar: View {
        let sender: String?
        let text: String

        var body: some View {
            HStack(spacing: Space.sm) {
                Capsule().fill(.tint).frame(width: Space.xxs)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    if let sender { Text(sender).font(.caption.weight(.semibold)) }
                    Text(text).font(.caption).foregroundStyle(.detail).lineLimit(2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private struct DayHeader: View {
        let date: Date

        var body: some View {
            Notice(text: date.formatted(.dateTime.weekday().day().month().year()))
                .accessibilityAddTraits(.isHeader)
        }
    }

    private struct Notice: View {
        let text: String

        var body: some View {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, Space.xs)
        }
    }

    private struct SettingsRow: View {
        let lines: [String]
        @State private var isExpanded = false

        var body: some View {
            if lines.count == 1 {
                Notice(text: lines[0])
            } else {
                VStack(spacing: Space.xs) {
                    Button {
                        isExpanded.toggle()
                    } label: {
                        Text(isExpanded ? "Hide chat settings" : "\(lines.count) chat settings")
                            .touchTarget()
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    if isExpanded { Notice(text: lines.joined(separator: "\n")) }
                }
                .padding(.vertical, Space.xs)
            }
        }
    }
#endif
