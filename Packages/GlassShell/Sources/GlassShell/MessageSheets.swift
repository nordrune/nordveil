// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    #if os(iOS)
        import QuickLook
    #endif

    struct MessageInfoSheet: View {
        let model: ShellModel
        let messageID: Message.ID

        var body: some View {
            NavigationStack {
                ScreenList(title: "Message") {
                    if let info = model.content.message { sections(info) }
                }
                .toolbar { SheetCloseButton() }
                .loading("Could not read the message", isReady: model.content.message != nil) {
                    await model.loadMessageInfo(messageID)
                }
                .privacySensitive()
            }
        }

        @ViewBuilder
        private func sections(_ info: MessageInfo) -> some View {
            Section {
                time("Sent", info.message.sentAt)
                if let received = info.receivedAt { time("Received", received) }
                if info.versions.count > 1, let last = info.versions.first {
                    time("Edited", last.date)
                }
                if let delivery = info.message.delivery {
                    LabeledContent("Status", value: delivery.label)
                }
                if let file = info.message.file { LabeledContent("File", value: file.detail) }
            }
            if !info.recipients.isEmpty {
                Section {
                    ForEach(info.recipients) { LabeledContent($0.name, value: $0.state) }
                } header: {
                    Text("Delivery")
                } footer: {
                    Text("Delivered means it reached their device. Nobody reports reading.")
                }
            }
            if !info.reactors.isEmpty {
                Section("Reactions") {
                    ForEach(info.reactors) { reactors in
                        LabeledContent(Reaction.label(reactors.emoji)) {
                            Text(reactors.names.formatted())
                        }
                    }
                }
            }
            if info.versions.count > 1 {
                Section("Versions") {
                    ForEach(info.versions) { version in
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(version.text)
                            Text(version.date, format: Self.format)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }

        private static let format = Date.FormatStyle(date: .abbreviated, time: .standard)

        private func time(_ title: String, _ date: Date) -> some View {
            LabeledContent(title) { Text(date, format: Self.format) }
        }
    }

    struct ForwardSheet: View {
        let model: ShellModel
        let messageID: Message.ID
        @State private var query = ""

        var body: some View {
            NavigationStack {
                List(targets) { chat in
                    Button {
                        Task { await model.forward(messageID, to: chat) }
                    } label: {
                        HStack(spacing: Space.md) {
                            Avatar(conversation: chat)
                            Text(chat.name).lineLimit(1)
                            Spacer(minLength: Space.sm)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("forward.\(chat.id)")
                }
                .oledList()
                .shellSoftTopEdge()
                .disabled(model.isWorking)
                .overlay {
                    if model.isWorking {
                        ProgressView()
                    } else if targets.isEmpty {
                        ContentUnavailableView.search
                    }
                }
                .searchable(text: $query, prompt: "Search")
                .inlineTitle("Forward to")
                .toolbar { SheetCloseButton() }
                .privacySensitive()
            }
        }

        private var targets: [Conversation] {
            ChatList.sections(model.forwardTargets, matching: query).chats
        }
    }

    struct PhotoScreen: View {
        let model: ShellModel
        let messageID: Message.ID
        @State private var zoom: CGFloat = 1
        @State private var offset = CGSize.zero
        @GestureState private var pinch: CGFloat = 1
        @GestureState private var drag = CGSize.zero
        private static let maxZoom: CGFloat = 5

        var body: some View {
            NavigationStack {
                ZStack {
                    Color.black.ignoresSafeArea()
                    if let photo = model.content.photo {
                        PictureImage(picture: photo.picture)
                            .scaledToFit()
                            .scaleEffect(zoom * pinch)
                            .offset(x: offset.width + drag.width, y: offset.height + drag.height)
                            .gesture(magnify)
                            .simultaneousGesture(move, isEnabled: zoom > 1)
                            .onTapGesture(count: 2) {
                                withAnimation { set(zoom: zoom > 1 ? 1 : 2) }
                            }
                            .accessibilityLabel("Photo")
                            .accessibilityAddTraits(.isImage)
                            .accessibilityIdentifier("photo.image")
                    }
                }
                .toolbar {
                    SheetCloseButton()
                    if let photo = model.content.photo {
                        ToolbarItem(placement: .primaryAction) {
                            ShareLink(
                                item: SharedPhoto(data: photo.data, name: photo.name),
                                preview: SharePreview(photo.name)
                            )
                            .accessibilityIdentifier("photo.share")
                        }
                    }
                }
                .loading("Could not open the photo", isReady: model.content.photo != nil) {
                    await model.loadPhoto(messageID)
                }
                .privacySensitive()
            }
        }

        private var magnify: some Gesture {
            MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { set(zoom: zoom * $0.magnification) }
        }

        private var move: some Gesture {
            DragGesture()
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded {
                    offset.width += $0.translation.width
                    offset.height += $0.translation.height
                }
        }

        private func set(zoom next: CGFloat) {
            zoom = min(Self.maxZoom, max(1, next))
            if zoom == 1 { offset = .zero }
        }
    }

    /// Shows a decrypted copy that lives as long as this sheet.
    struct FileScreen: View {
        let model: ShellModel
        let messageID: Message.ID

        var body: some View {
            NavigationStack {
                ZStack {
                    Color.black.ignoresSafeArea()
                    if let file = model.content.file {
                        if FileName.hasSafePreview(file.lastPathComponent) {
                            #if os(iOS)
                                FilePreview(file: file).ignoresSafeArea(edges: .bottom)
                            #endif
                        } else {
                            ContentUnavailableView(
                                "No preview", systemImage: "doc",
                                description: Text("Share the file to open it in another app."))
                        }
                    }
                }
                .inlineTitle(model.content.file?.lastPathComponent ?? "File")
                .toolbar {
                    SheetCloseButton()
                    if let file = model.content.file {
                        ToolbarItem(placement: .primaryAction) {
                            ShareLink(item: file).accessibilityIdentifier("file.share")
                        }
                    }
                }
                .loading("Could not open the file", isReady: model.content.file != nil) {
                    await model.loadFile(messageID)
                }
                .privacySensitive()
            }
        }
    }

    #if os(iOS)
        /// The system's viewer as a child of our sheet, so the privacy cover stays above it.
        private struct FilePreview: UIViewControllerRepresentable {
            let file: URL

            final class Coordinator: NSObject, QLPreviewControllerDataSource {
                let file: URL
                init(file: URL) { self.file = file }

                func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
                func previewController(
                    _ controller: QLPreviewController, previewItemAt index: Int
                ) -> any QLPreviewItem { file as NSURL }
            }

            func makeCoordinator() -> Coordinator { Coordinator(file: file) }

            func makeUIViewController(context: Context) -> QLPreviewController {
                let controller = QLPreviewController()
                controller.dataSource = context.coordinator
                return controller
            }

            func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
        }
    #endif
#endif
