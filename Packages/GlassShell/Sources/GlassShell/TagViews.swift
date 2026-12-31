// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// Edits the tags. For one chat, it also picks the ones that chat has.
    struct TagsSheet: View {
        let model: ShellModel
        let chatID: Conversation.ID?
        /// Only the ID, so no name outlives a purge.
        @State private var deletionID: ChatTag.ID?

        var body: some View {
            NavigationStack {
                ScreenList(title: chat?.name ?? "Tags") {
                    Section {
                        ForEach(model.tags) { row($0) }
                            .onMove { source, target in
                                Task { await model.moveTags(from: source, to: target) }
                            }
                        NavigationLink {
                            TagForm(model: model, tag: nil, chat: chat)
                        } label: {
                            Label("New tag", systemImage: "plus")
                        }
                        .accessibilityIdentifier("tags.new")
                    } footer: {
                        Text(
                            chatID == nil
                                ? "Tags sort your chats above the list. Only you see them. Hold and "
                                    + "drag one to move it."
                                : "Only you see the tags of a chat.")
                    }
                    .disabled(model.isWorking)
                }
                .toolbar { SheetCloseButton() }
                .question(
                    "The chats stay. They only lose this tag.", isPresented: isDeleting,
                    model: model
                ) {
                    Button("Delete tag", role: .destructive) {
                        guard let id = deletionID else { return }
                        Task { await model.deleteTag(id) }
                    }
                }
            }
            .presentationBackground(.canvas)
        }

        @ViewBuilder
        private func row(_ tag: ChatTag) -> some View {
            HStack(spacing: Space.md) {
                if let chat {
                    let isOn = chat.tags.contains(tag.id)
                    Button {
                        Task { await model.toggleTag(tag.id, of: chat) }
                    } label: {
                        HStack(spacing: Space.md) {
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(
                                    isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                            TagLabel(tag: tag)
                            Spacer(minLength: Space.sm)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                } else {
                    NavigationLink {
                        TagForm(model: model, tag: tag, chat: nil)
                    } label: {
                        TagLabel(tag: tag)
                    }
                }
            }
            .privacySensitive()
            .accessibilityIdentifier("tag.\(tag.id)")
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Delete", systemImage: "trash", role: .destructive) { deletionID = tag.id }
            }
        }

        private var chat: Conversation? { model.conversations.first { $0.id == chatID } }

        private var isDeleting: Binding<Bool> {
            Binding {
                deletionID != nil
            } set: { shown in
                if !shown { deletionID = nil }
            }
        }
    }

    private struct TagLabel: View {
        let tag: ChatTag

        var body: some View {
            HStack(spacing: Space.md) {
                if let emoji = tag.emoji {
                    Text(emoji)
                } else {
                    Image(systemName: "tag").foregroundStyle(.secondary)
                }
                Text(tag.text).growingLineLimit(1)
            }
        }
    }

    private struct TagForm: View {
        @Environment(\.dismiss) private var dismiss
        let model: ShellModel
        let tag: ChatTag?
        /// Gets the new tag at once.
        let chat: Conversation?
        @State private var emoji: String
        @State private var text: String

        init(model: ShellModel, tag: ChatTag?, chat: Conversation?) {
            self.model = model
            self.tag = tag
            self.chat = chat
            _emoji = State(initialValue: tag?.emoji ?? "")
            _text = State(initialValue: tag?.text ?? "")
        }

        var body: some View {
            ScreenList(title: tag == nil ? "New tag" : "Edit tag") {
                Section {
                    TextField("Name", text: $text)
                        .accessibilityIdentifier("tag.name")
                    TextField("Emoji (optional)", text: $emoji)
                        .accessibilityIdentifier("tag.emoji")
                } footer: {
                    if !draft.text.isEmpty, !isValid {
                        Text("Another tag already has this name or emoji.").foregroundStyle(.red)
                    }
                }
                .autocorrectionDisabled()
                .privacySensitive()
            }
            // One emoji fits into the filter.
            .onChange(of: emoji) { _, next in
                if next.count > 1 { emoji = String(next.suffix(1)) }
            }
            .toolbar {
                SaveButton(model: model, isEnabled: isValid && draft != tag?.draft) {
                    Task {
                        if await model.save(draft, as: tag?.id, for: chat) { dismiss() }
                    }
                }
            }
        }

        private var draft: ChatTag.Draft { ChatTag.Draft(emoji: emoji, text: text).trimmed }
        private var isValid: Bool { draft.isValid(among: model.tags, editing: tag?.id) }
    }
#endif
