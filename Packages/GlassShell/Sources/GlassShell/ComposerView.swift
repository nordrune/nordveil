// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// What sits below a thread: the composer, or what has to happen before one can write.
    struct ThreadFooter: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        let conversation: Conversation

        var body: some View {
            content
                .frame(maxWidth: metrics.readableWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, metrics.gutter)
                .padding(.vertical, Space.sm)
        }

        @ViewBuilder
        private var content: some View {
            switch conversation.status {
            case .ready:
                ComposerView(model: model, conversationID: conversation.id)
            case .request:
                VStack(spacing: Space.sm) {
                    status(conversation.summary)
                    RequestButtons(model: model, conversation: conversation)
                }
            case .prepared:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.md) { connectButtons }
                    VStack(spacing: Space.sm) { connectButtons }
                }
            case .unsentInvite:
                Button("Send invitation") { model.accept(conversation) }
                    .controlSize(.large)
                    .shellGlassButton(prominent: true)
                    .disabled(model.busy.contains(conversation.id))
                    .accessibilityIdentifier("thread.sendInvite")
            case .connecting: status("Connecting. You can write once they are online.")
            case .readOnly: status("You can read this group but not write.")
            case .closed(let reason): status(reason)
            case .invite: EmptyView()
            }
        }

        @ViewBuilder
        private var connectButtons: some View {
            connect("Connect", incognito: false, id: "thread.connect")
            connect("Connect incognito", incognito: true, id: "thread.connectIncognito")
        }

        private func connect(_ title: String, incognito: Bool, id: String) -> some View {
            Button(title) { model.accept(conversation, incognito: incognito) }
                .controlSize(.large)
                .shellGlassButton(prominent: incognito == model.incognitoByDefault)
                .disabled(model.busy.contains(conversation.id))
                .accessibilityIdentifier(id)
        }

        private func status(_ text: String) -> some View {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    /// Owns the text while typing, so a keystroke redraws this bar and never the message list.
    private struct ComposerView: View {
        let model: ShellModel
        let conversationID: Conversation.ID
        @State private var text: String
        @State private var isSending = false
        @FocusState private var isFocused: Bool

        init(model: ShellModel, conversationID: Conversation.ID) {
            self.model = model
            self.conversationID = conversationID
            _text = State(initialValue: model.drafts[conversationID] ?? "")
        }

        var body: some View {
            GlassEffectContainer(spacing: Space.sm) {
                HStack(alignment: .bottom, spacing: Space.sm) {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        if let target = model.replyTarget { reply(to: target) }
                        TextField("Message", text: $text, axis: .vertical)
                            .lineLimit(1...6)
                            .textFieldStyle(.plain)
                            .focused($isFocused)
                            .accessibilityIdentifier("composer.text")
                    }
                    .padding(.horizontal, Space.lg)
                    .padding(.vertical, Space.md)
                    .shellGlassSurface(in: .rect(cornerRadius: Radius.panel), interactive: true)
                    Button("Send", systemImage: "arrow.up", action: send)
                        .labelStyle(.iconOnly)
                        .font(.headline)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .disabled(isEmpty || isSending)
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityIdentifier("composer.send")
                }
            }
            .onChange(of: text) { _, next in model.drafts[conversationID] = next }
            .onChange(of: model.replyTarget?.id) { _, target in
                if target != nil { isFocused = true }
            }
        }

        private func reply(to message: Message) -> some View {
            HStack(alignment: .top, spacing: Space.sm) {
                QuoteBar(
                    sender: message.isOutgoing ? "You" : message.sender ?? model.selected?.name,
                    text: message.copyText ?? message.summary)
                Spacer(minLength: Space.sm)
                Button("Cancel reply", systemImage: "xmark.circle.fill") {
                    model.replyTarget = nil
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("composer.cancelReply")
            }
        }

        private var isEmpty: Bool {
            text.allSatisfy(\.isWhitespace)
        }

        private func send() {
            let sending = text
            isSending = true
            Task {
                if await model.send(sending), text == sending { text = "" }
                isSending = false
            }
        }
    }
#endif
