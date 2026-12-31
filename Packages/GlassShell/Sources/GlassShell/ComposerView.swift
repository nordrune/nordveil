// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import PhotosUI
    import SwiftUI
    import UniformTypeIdentifiers

    /// What sits below a thread: the composer, or what has to happen before one can write.
    struct ThreadFooter: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        let conversation: Conversation
        let availableHeight: CGFloat

        private static let verticalPadding = Space.sm

        var body: some View {
            content
                .frame(maxWidth: metrics.readableWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, metrics.gutter)
                .padding(.vertical, Self.verticalPadding)
        }

        @ViewBuilder
        private var content: some View {
            if let actions = model.pickedActions {
                SelectionBar(model: model, actions: actions)
            } else if model.search == nil {
                status
            }
        }

        @ViewBuilder
        private var status: some View {
            switch conversation.status {
            case .ready:
                ComposerView(
                    model: model, conversation: conversation,
                    availableHeight: availableHeight - Self.verticalPadding * 2)
            case .request:
                VStack(spacing: Space.sm) {
                    note(conversation.summary)
                    RequestButtons(model: model, conversation: conversation)
                }
            case .prepared:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.md) { connectButtons }
                    VStack(spacing: Space.sm) { connectButtons }
                }
                .wrappingButtonShape()
            case .unsentInvite:
                Button {
                    model.accept(conversation)
                } label: {
                    WrappingTitle(title: "Send invitation")
                }
                .controlSize(.large)
                .shellGlassButton(prominent: true)
                .wrappingButtonShape()
                .disabled(model.busy.contains(conversation.id))
                .accessibilityIdentifier("thread.sendInvite")
            case .connecting: note("Connecting. You can write once they are online.")
            case .readOnly:
                note(
                    "You can read this \(conversation.isChannel ? "channel" : "group") but not write."
                )
            case .closed(let reason): note(reason)
            case .invite: EmptyView()
            }
        }

        @ViewBuilder
        private var connectButtons: some View {
            connect("Connect", incognito: false, id: "thread.connect")
            connect("Connect incognito", incognito: true, id: "thread.connectIncognito")
        }

        private func connect(_ title: String, incognito: Bool, id: String) -> some View {
            Button {
                model.accept(conversation, incognito: incognito)
            } label: {
                WrappingTitle(title: title)
            }
            .controlSize(.large)
            .shellGlassButton(prominent: incognito == model.incognitoByDefault)
            .disabled(model.busy.contains(conversation.id))
            .accessibilityIdentifier(id)
        }

        private func note(_ text: String) -> some View {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    /// Replaces the composer while messages are picked.
    private struct SelectionBar: View {
        let model: ShellModel
        let actions: PickedActions
        @State private var isDeleting = false

        var body: some View {
            HStack(spacing: Space.sm) {
                button("Cancel selection", "xmark", id: "selection.cancel") { model.endPicking() }
                Text("\(actions.count) selected")
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("selection.count")
                button("Copy", "doc.on.doc", id: "selection.copy") {
                    guard let text = actions.copyText else { return }
                    Clipboard.copy(text)
                    model.endPicking()
                }
                .disabled(!actions.canCopy)
                button("Forward", "arrowshape.turn.up.forward", id: "selection.forward") {
                    model.forwardPicked()
                }
                .disabled(!actions.canForward)
                button("Delete", "trash", id: "selection.delete") { isDeleting = true }
                    .foregroundStyle(.red)
                    .disabled(actions.count == 0)
            }
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.xs)
            .shellGlassSurface(in: .capsule)
            // A dialog and no menu, because a menu over glass loses touches.
            .question(
                actions.count == 1 ? "Delete this message?" : "Delete \(actions.count) messages?",
                isPresented: $isDeleting, model: model
            ) {
                Button("Delete for me", role: .destructive) {
                    model.deletePicked(forEveryone: false)
                }
                if actions.canDeleteForEveryone {
                    Button("Delete for everyone", role: .destructive) {
                        model.deletePicked(forEveryone: true)
                    }
                }
            }
        }

        private func button(
            _ title: String, _ symbol: String, id: String, action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                Label(title, systemImage: symbol)
                    .labelStyle(.iconOnly)
                    .font(.headline)
                    .frame(width: Space.touch, height: Space.touch)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .barButton()
            .accessibilityIdentifier(id)
        }
    }

    /// Owns the text while typing, so a keystroke redraws this bar and never the message list.
    private struct ComposerView: View {
        @Environment(\.layoutMetrics) private var metrics
        @Environment(\.dynamicTypeSize) private var textSize
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.scenePhase) private var scenePhase
        let model: ShellModel
        let conversation: Conversation
        let availableHeight: CGFloat
        @State private var barSize = CGSize.zero
        @State private var text: String
        @State private var selection = NSRange(location: 0, length: 0)
        @State private var editor = ComposerEditor()
        @State private var isSaving = false
        @State private var isPickingPhoto = false
        @State private var isPickingFile = false
        @State private var picked: [PhotosPickerItem] = []
        @State private var isFocused = false
        /// Of the quote or the voice message over the text.
        @State private var noteHeight: CGFloat = 0
        #if os(iOS)
            @Environment(RecentMedia.self) private var recents
        #endif

        init(model: ShellModel, conversation: Conversation, availableHeight: CGFloat) {
            self.model = model
            self.conversation = conversation
            self.availableHeight = availableHeight
            // A search hides the composer, so an edit that ends it is there before the composer is.
            _text = State(
                initialValue: model.editTarget?.editText ?? model.drafts[conversation.id] ?? "")
        }

        private var panel: MediaPanel? { model.mediaPanel.current }

        private var waitingText: String {
            model.editTarget?.editText ?? model.drafts[conversation.id] ?? ""
        }

        /// The model has every keystroke before the next event, which can be that the app is left. The
        /// draft waits while the field holds an old message.
        private var typedText: Binding<String> {
            Binding {
                text
            } set: { next in
                text = next
                if model.editTarget == nil { model.drafts[conversation.id] = next }
            }
        }

        private var query: MentionQuery? {
            guard isFocused, model.recording == nil else { return nil }
            return model.mentionQuery(in: text, selection: selection)
        }

        private func mention(_ member: GroupMember, for query: MentionQuery) {
            guard let edit = model.mention(member, for: query, in: text), !editor.apply(edit),
                let next = edit.applied(to: text)
            else { return }
            typedText.wrappedValue = next
        }

        /// What the bar leaves, less the space below the picker and the same above it.
        private var pickerRoom: CGFloat { availableHeight - barSize.height - Space.sm * 2 }

        var body: some View {
            let query = self.query
            let members = query.map { model.members(for: $0) } ?? []
            // It would take the camera away in the middle of a video.
            let showsPicker =
                !members.isEmpty && pickerRoom >= Space.touch && !model.isFilming
            let layout = MediaPanelLayout(
                width: barSize.width, room: pickerRoom, fullHeight: metrics.fullHeight)
            // What covers the camera must not leave it on behind it.
            let isCovered = model.sheet != nil || isPickingFile || isPickingPhoto
            let shownPanel =
                showsPicker || layout.height == nil || (panel == .camera && isCovered)
                ? nil : panel
            return pickers {
                VStack(spacing: Space.sm) {
                    // Neither is in the glass of the composer, which would melt into it.
                    if let query, showsPicker {
                        MentionPicker(
                            model: model, members: members, mentioned: model.mentioned(in: text),
                            maxHeight: pickerRoom
                        ) {
                            mention($0, for: query)
                        }
                        .transition(pickerTransition)
                    }
                    if let shownPanel { mediaPanel(shownPanel, layout) }
                    bar
                        .onGeometryChange(for: CGSize.self) {
                            $0.size
                        } action: {
                            barSize = $0
                        }
                }
                .animation(reduceMotion ? nil : .snappy, value: showsPicker)
                .animation(reduceMotion ? nil : .snappy, value: shownPanel == nil)
            }
            // Also at first, because the panel can be older than this view.
            .onChange(of: allowsPanel, initial: true) { _, isAllowed in
                if !isAllowed { closePanel(restoresFocus: false) }
            }
            .task(id: panel != nil && layout.height == nil && !isFocused) {
                if panel != nil, layout.height == nil, !isFocused { await replacePanel() }
            }
            // Someone may have joined since the chat was opened.
            .task(id: query == nil) {
                if query != nil { await model.loadThreadMembers() }
            }
            .onAppear {
                if model.editTarget != nil { isFocused = true }
            }
            .onChange(of: model.editTarget?.id) { _, target in
                text = waitingText
                if target != nil { isFocused = true }
            }
            .onChange(of: model.draftResets) { text = waitingText }
            // A search hides the composer, so a reply that ends it is there before the composer is.
            .onChange(of: model.wantsReplyFocus, initial: true) { _, wantsFocus in
                guard wantsFocus else { return }
                model.wantsReplyFocus = false
                isFocused = true
            }
        }

        private func pickers(@ViewBuilder _ content: () -> some View) -> some View {
            content()
                .photosPicker(
                    isPresented: $isPickingPhoto, selection: $picked,
                    maxSelectionCount: max(1, model.attachmentRoom - markedCount),
                    selectionBehavior: .ordered, matching: .any(of: [.images, .videos]),
                    // Anything else makes the system convert it first, and quality is lost twice.
                    preferredItemEncoding: .current
                )
                .onChange(of: picked) { _, items in
                    guard !items.isEmpty else { return }
                    picked = []
                    // What was marked in the panel came first.
                    attachMarked()
                    model.attach(items.map(MediaPick.picked))
                    closePanel()
                }
                .fileImporter(
                    isPresented: $isPickingFile, allowedContentTypes: [.item],
                    allowsMultipleSelection: true
                ) { result in
                    guard case .success(let files) = result else { return }
                    model.attach(files.map(MediaPick.file))
                }
        }

        // MARK: Panel

        @ViewBuilder
        private func mediaPanel(_ panel: MediaPanel, _ layout: MediaPanelLayout) -> some View {
            #if os(iOS)
                MediaPanelView(
                    model: model, recents: recents, panel: panel, layout: layout,
                    width: barSize.width, actions: panelActions
                )
                .onAppear { model.mediaPanel.show() }
                .transition(pickerTransition)
            #endif
        }

        private var allowsPanel: Bool {
            conversation.canSendFiles && model.editTarget == nil && model.recording == nil
                && scenePhase != .background && model.calls?.isInCall != true
        }

        /// The keyboard makes room for it.
        private func open(_ next: MediaPanel) {
            if next == .camera { model.stopPlayback() }
            #if os(iOS)
                // Nothing stays marked where nobody sees it.
                if (panel == .photos) != (next == .photos) { recents.clearSelection() }
                if next == .photos, PhotoLibrary.access.needsSystemPicker {
                    // The picker would cover the keyboard as soon as it is back.
                    closePanel(restoresFocus: false)
                    isPickingPhoto = true
                    return
                }
                model.mediaPanel.open(next, isFocused: isFocused)
                isFocused = false
            #else
                isPickingPhoto = true
            #endif
        }

        private func closePanel(restoresFocus: Bool = true) {
            guard panel != nil else { return }
            let returnsFocus = model.mediaPanel.returnsFocus
            model.mediaPanel.close()
            #if os(iOS)
                recents.clearSelection()
            #endif
            if restoresFocus, returnsFocus { isFocused = true }
        }

        /// There is no room for it, also without the keyboard, which needs a moment to go.
        private func replacePanel() async {
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            guard let missed = panel else { return }
            let wasShown = model.mediaPanel.wasShown
            closePanel(restoresFocus: false)
            guard !wasShown else { return }
            switch missed {
            case .photos: isPickingPhoto = true
            case .camera: model.sheet = .camera
            }
        }

        private var markedCount: Int {
            #if os(iOS)
                panel == .photos ? recents.selection.count : 0
            #else
                0
            #endif
        }

        private func attachMarked() {
            #if os(iOS)
                // The grid still takes taps while it fades out.
                guard panel == .photos else { return }
                let picks = recents.takeSelection()
                if !picks.isEmpty { model.attach(picks) }
            #endif
        }

        #if os(iOS)
            private var panelActions: MediaPanelView.Actions {
                MediaPanelView.Actions(
                    close: { closePanel() },
                    add: {
                        attachMarked()
                        closePanel()
                    },
                    openPhotos: { open(.photos) },
                    openSystemPicker: {
                        if PhotoLibrary.access.needsSystemPicker {
                            closePanel(restoresFocus: false)
                        }
                        isPickingPhoto = true
                    },
                    openFullCamera: {
                        closePanel(restoresFocus: false)
                        model.sheet = .camera
                    })
            }
        #endif

        private var pickerTransition: AnyTransition {
            reduceMotion
                ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom))
        }

        private var bar: some View {
            HStack(alignment: .bottom, spacing: Space.sm) {
                // Outside the container: the interactive glass in it takes the touches of a menu
                // that opens above it.
                if conversation.canSendFiles, model.editTarget == nil, model.recording == nil {
                    attachMenu
                }
                GlassEffectContainer(spacing: Space.sm) {
                    HStack(alignment: .bottom, spacing: Space.sm) {
                        if let recording = model.recording {
                            recordingBar(recording)
                        } else {
                            fields
                        }
                        if offersMicrophone { microphone } else { sendButton }
                    }
                }
            }
        }

        private var fieldLayout: ComposerLayout {
            #if os(iOS)
                let line = UIFont.preferredFont(forTextStyle: .body).lineHeight.rounded(.up)
            #else
                let line = ComposerLayout.line
            #endif
            return ComposerLayout(
                room: availableHeight, above: hasNote ? noteHeight : 0, line: line,
                hasChips: hasChips, posture: metrics.posture,
                isLargeText: textSize.isAccessibilitySize)
        }

        private var hasVoice: Bool {
            !model.voiceParts.isEmpty || model.attachments.first?.isVoice == true
        }

        private var hasChips: Bool { !hasVoice && !model.attachments.isEmpty }

        private var hasNote: Bool {
            hasVoice || model.editTarget != nil || model.replyTarget != nil
        }

        /// Its lines are stacked at accessibility sizes, where the ends of a capsule would cut them.
        @ViewBuilder
        private func recordingBar(_ recording: VoiceRecording) -> some View {
            let bar = RecordingBar(model: model, recording: recording)
            if textSize.isAccessibilitySize {
                bar.shellGlassSurface(in: .rect(cornerRadius: Radius.panel))
            } else {
                bar.shellGlassSurface(in: .capsule)
            }
        }

        private var fields: some View {
            let layout = fieldLayout
            return VStack(alignment: .leading, spacing: Space.sm) {
                if hasNote {
                    note.onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        noteHeight = $0
                    }
                }
                if hasChips { AttachmentStrip(model: model, side: layout.chipSide) }
                ComposerField(
                    model: model, text: typedText, isFocused: $isFocused, selection: $selection,
                    editor: editor, maxLines: layout.maxLines)
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, ComposerLayout.padding)
            .shellGlassSurface(in: .rect(cornerRadius: Radius.panel), interactive: true)
            // The keyboard could push the camera away in the middle of a video.
            .allowsHitTesting(!model.isFilming)
        }

        private var note: some View {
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
                if !model.voiceParts.isEmpty {
                    LongRecording(model: model)
                } else if hasVoice {
                    StagedVoice(model: model)
                }
            }
        }

        private var sendButton: some View {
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
            .barButton()
            .disabled(
                isEmpty || isSaving || model.recording == .starting || model.isFilming
            )
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("composer.send")
        }

        /// In the place of the send button, like in upstream's apps, while there is nothing to send.
        private var offersMicrophone: Bool {
            isEmpty && model.recording == nil && model.editTarget == nil
        }

        private var microphone: some View {
            Button("Record a voice message", systemImage: "mic") {
                isFocused = false
                Task { await model.startRecording() }
            }
            .labelStyle(.iconOnly)
            .font(.headline)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .shellGlassButton()
            .barButton()
            .disabled(!conversation.canSendVoice || model.isFilming)
            .accessibilityHint(
                conversation.canSendVoice ? "" : "The settings of this chat do not allow it"
            )
            .accessibilityIdentifier("composer.voice")
        }

        private var attachMenu: some View {
            Menu("Attach", systemImage: "plus") {
                #if os(iOS)
                    Button("Camera", systemImage: "camera") { open(.camera) }
                        .accessibilityIdentifier("composer.camera")
                #endif
                Button("Photos", systemImage: "photo.on.rectangle") { open(.photos) }
                    .accessibilityIdentifier("composer.photo")
                Button("Files", systemImage: "paperclip") {
                    // What is marked in the photos waits, but the camera must not.
                    if panel == .camera { closePanel(restoresFocus: false) }
                    isPickingFile = true
                }
                .accessibilityIdentifier("composer.file")
            }
            // It opens upwards, which would turn the order around.
            .menuOrder(.fixed)
            .labelStyle(.iconOnly)
            .font(.headline)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .shellGlassButton()
            .barButton()
            .disabled(model.attachmentRoom == 0 || model.isFilming)
            .accessibilityIdentifier("composer.attach")
        }

        private func author(of message: Message) -> String? {
            message.isOutgoing ? "You" : message.sender ?? conversation.name
        }

        private func banner(
            _ message: Message, title: String?, cancel: String, action: @escaping () -> Void
        ) -> some View {
            HStack(alignment: .top, spacing: Space.sm) {
                QuoteBar(sender: title, text: message.plainText ?? message.summary)
                    .privacySensitive()
                Spacer(minLength: Space.sm)
                CancelButton(title: cancel, action: action)
            }
        }

        private var isEmpty: Bool {
            guard text.allSatisfy(\.isWhitespace), model.recording == nil else { return false }
            // A caption can be taken away, and a message cannot.
            if let target = model.editTarget { return target.attachment == nil }
            return model.attachments.isEmpty && markedCount == 0
        }

        /// A message leaves at once, and `OutgoingRow` shows how far it is. An edit stays until the
        /// core has taken it, and its end brings the draft back.
        private func send() {
            guard model.editTarget != nil else {
                // What is marked shows its number already, so it is part of the message.
                attachMarked()
                if model.submit(text) != nil {
                    text = ""
                    closePanel(restoresFocus: false)
                }
                return
            }
            let edited = text
            isSaving = true
            Task {
                _ = await model.saveEdit(edited)
                isSaving = false
            }
        }
    }

    extension MediaPick {
        /// From the system's picker. A live photo has both, and goes as a photo.
        static func picked(_ item: PhotosPickerItem) -> MediaPick {
            let kinds = item.supportedContentTypes
            guard kinds.contains(where: { $0.conforms(to: .movie) }),
                !kinds.contains(where: { $0.conforms(to: .image) })
            else { return .photo { try await PhotoReader.read(item) } }
            return .video { file in
                guard let movie = try await item.loadTransferable(type: PickedMovie.self) else {
                    throw ChatFailure.unreadableFile
                }
                defer { Captures.remove(movie.file) }
                return try await VideoReader.convert(movie.file, into: file)
            }
        }
    }

    struct CancelButton: View {
        let title: String
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                Label(title, systemImage: "xmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .touchTarget()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("composer.cancel")
        }
    }
#endif
