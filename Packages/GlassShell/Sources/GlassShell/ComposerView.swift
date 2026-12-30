// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import PhotosUI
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
                ComposerView(model: model, conversation: conversation)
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
        let conversation: Conversation
        @State private var text: String
        @State private var isSending = false
        @State private var isPickingPhoto = false
        @State private var isPickingFile = false
        @State private var picked: PhotosPickerItem?
        @FocusState private var isFocused: Bool

        init(model: ShellModel, conversation: Conversation) {
            self.model = model
            self.conversation = conversation
            _text = State(initialValue: model.drafts[conversation.id] ?? "")
        }

        var body: some View {
            HStack(alignment: .bottom, spacing: Space.sm) {
                // Outside the container: the interactive glass in it takes the touches of a menu
                // that opens above it.
                if conversation.canSendFiles, model.editTarget == nil { attachMenu }
                GlassEffectContainer(spacing: Space.sm) {
                    HStack(alignment: .bottom, spacing: Space.sm) {
                        VStack(alignment: .leading, spacing: Space.sm) {
                            if let target = model.editTarget {
                                banner(target, title: "Edit message", cancel: "Cancel edit") {
                                    model.editTarget = nil
                                }
                            } else if let target = model.replyTarget {
                                banner(target, title: author(of: target), cancel: "Cancel reply") {
                                    model.replyTarget = nil
                                }
                            }
                            if model.attachment != nil || model.isStaging { staged }
                            TextField("Message", text: $text, axis: .vertical)
                                .lineLimit(1...6)
                                .textFieldStyle(.plain)
                                .focused($isFocused)
                                .accessibilityIdentifier("composer.text")
                        }
                        .padding(.horizontal, Space.lg)
                        .padding(.vertical, Space.md)
                        .shellGlassSurface(in: .rect(cornerRadius: Radius.panel), interactive: true)
                        Button(
                            model.editTarget == nil ? "Send" : "Save",
                            systemImage: model.editTarget == nil ? "arrow.up" : "checkmark",
                            action: send
                        )
                        .labelStyle(.iconOnly)
                        .font(.headline)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .disabled(isEmpty || isSending || model.isStaging)
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityIdentifier("composer.send")
                    }
                }
            }
            // The draft waits while the field holds an old message.
            .onChange(of: text) { _, next in
                if model.editTarget == nil { model.drafts[conversation.id] = next }
            }
            .onChange(of: model.editTarget?.id) { _, target in
                text = model.editTarget?.copyText ?? model.drafts[conversation.id] ?? ""
                if target != nil { isFocused = true }
            }
            .onChange(of: model.replyTarget?.id) { _, target in
                if target != nil { isFocused = true }
            }
            .photosPicker(
                isPresented: $isPickingPhoto, selection: $picked, matching: .images,
                preferredItemEncoding: .compatible
            )
            .onChange(of: picked) { _, item in
                guard let item else { return }
                picked = nil
                Task { await model.attachPhoto { try await PhotoReader.read(item) } }
            }
            .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.item]) { result in
                guard case .success(let url) = result else { return }
                Task { await model.attachFile(at: url) }
            }
        }

        private var attachMenu: some View {
            Menu("Attach", systemImage: "plus") {
                Button("Photo", systemImage: "photo") { isPickingPhoto = true }
                    .accessibilityIdentifier("composer.photo")
                Button("File", systemImage: "doc") { isPickingFile = true }
                    .accessibilityIdentifier("composer.file")
            }
            .labelStyle(.iconOnly)
            .font(.headline)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .shellGlassButton()
            .disabled(isSending || model.isStaging)
            .accessibilityIdentifier("composer.attach")
        }

        private var staged: some View {
            HStack(spacing: Space.sm) {
                if let picture = model.attachmentPicture {
                    PictureImage(picture: picture)
                        .scaledToFill()
                        .frame(width: PhotoSize.staged, height: PhotoSize.staged)
                        .clipShape(.rect(cornerRadius: Radius.field))
                }
                if let file = model.attachment {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(file.name).lineLimit(1).truncationMode(.middle)
                        Text(file.size, format: .byteCount(style: .file))
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Encrypting").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: Space.sm)
                CancelButton(title: "Remove attachment") { model.discardAttachment() }
                    .disabled(isSending)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer.attachment")
        }

        private func author(of message: Message) -> String? {
            message.isOutgoing ? "You" : message.sender ?? conversation.name
        }

        private func banner(
            _ message: Message, title: String?, cancel: String, action: @escaping () -> Void
        ) -> some View {
            HStack(alignment: .top, spacing: Space.sm) {
                QuoteBar(sender: title, text: message.copyText ?? message.summary)
                Spacer(minLength: Space.sm)
                CancelButton(title: cancel, action: action)
            }
        }

        private var isEmpty: Bool {
            text.allSatisfy(\.isWhitespace) && (model.attachment == nil || model.editTarget != nil)
        }

        private func send() {
            let sending = text
            let isEdit = model.editTarget != nil
            isSending = true
            Task {
                // Ending an edit brings the draft back, so only a new message empties the field.
                if await model.send(sending), !isEdit, text == sending { text = "" }
                isSending = false
            }
        }
    }

    private struct CancelButton: View {
        let title: String
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                Label(title, systemImage: "xmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .contentShape(.rect.inset(by: -Space.md))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("composer.cancel")
        }
    }
#endif
