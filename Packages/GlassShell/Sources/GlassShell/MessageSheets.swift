// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    #if os(iOS)
        import QuickLook
        import UniformTypeIdentifiers
    #endif

    struct MessageInfoSheet: View {
        let model: ShellModel
        let messageID: Message.ID

        var body: some View {
            NavigationStack {
                ScreenList(title: "Message") {
                    if let info = model.content.message {
                        sections(info)
                        DatabaseIDSection(model: model, title: "Message ID", id: messageID)
                    }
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
                if let isPrivate = info.message.isPrivatelyRouted {
                    LabeledContent("Route", value: isPrivate ? "Private routing" : "Direct")
                }
                if let timer = info.message.timer {
                    LabeledContent("Disappears after", value: MessageTimer.label(timer))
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

    /// Picks one or several chats. What failed stays picked for another try.
    struct ForwardSheet: View {
        let model: ShellModel
        let messageIDs: [Message.ID]
        @State private var query = ""
        /// In the order they were tapped, which is also the order they are sent to.
        @State private var picked: [Conversation.ID] = []

        var body: some View {
            NavigationStack {
                List(targets) { chat in
                    let state = model.content.forward?.state(of: chat.id)
                    let isPicked = picked.contains(chat.id)
                    Button {
                        if isPicked {
                            picked.removeAll { $0 == chat.id }
                        } else {
                            picked.append(chat.id)
                        }
                    } label: {
                        ChatTargetLabel(model: model, chat: chat, note: state?.label) {
                            ForwardMark(state: state, isPicked: isPicked)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(state?.isSent == true)
                    .listRowBackground(Color.clear)
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
                    .accessibilityIdentifier("forward.\(chat.id)")
                }
                .canvasList()
                .shellSoftTopEdge()
                .disabled(model.isWorking)
                .overlay { if targets.isEmpty { ContentUnavailableView.search } }
                // Always there, so the first pick does not move the rows under the finger.
                .safeAreaBar(edge: .top) { selection }
                .searchable(text: $query, prompt: "Search")
                // The system puts the search at the bottom, so sending stays at the top.
                .searchPresentationToolbarBehavior(.avoidHidingContent)
                .inlineTitle("Forward to")
                .toolbar {
                    SheetCloseButton()
                    sendButton
                }
                .privacySensitive()
            }
        }

        private var selection: some View {
            HStack(spacing: Space.xs) {
                Text(chosen.isEmpty ? "None selected" : "\(chosen.count) selected")
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .foregroundStyle(chosen.isEmpty ? .secondary : .primary)
                    .accessibilityIdentifier("forward.count")
                if !chosen.isEmpty {
                    CancelButton(title: "Clear selection") { picked = [] }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: Space.touch)
            .padding(.horizontal, Space.lg)
            .disabled(model.isWorking)
        }

        private var sendButton: some ToolbarContent {
            ToolbarItem(placement: .confirmationAction) {
                if model.isWorking {
                    ProgressView().accessibilityLabel("Forwarding")
                } else {
                    Button(action: forward) {
                        Text("Forward").lineLimit(1).fixedSize()
                    }
                    .shellGlassButton(prominent: true)
                    .barButton()
                    .disabled(chosen.isEmpty)
                    .accessibilityIdentifier("forward.send")
                }
            }
        }

        private func forward() {
            Task {
                await model.forward(messageIDs, to: chosen)
                if let run = model.content.forward { picked = run.failed }
            }
        }

        /// Also those that a search hides, but none that has closed meanwhile.
        private var chosen: [Conversation] {
            let open = model.forwardTargets
            return picked.compactMap { id in open.first { $0.id == id } }
        }

        private var targets: [Conversation] {
            ChatList.sections(
                model.forwardTargets, matching: query,
                searchesMessages: model.privacy.showsPreviews
            ).chats
        }
    }

    extension ForwardRun.State {
        fileprivate var isSent: Bool { if case .sent = self { true } else { false } }

        fileprivate var label: String? {
            switch self {
            case .waiting: "Waiting"
            case .sending: "Sending"
            case .sent: "Sent"
            case .failed(let reason): reason
            }
        }
    }

    private struct ForwardMark: View {
        let state: ForwardRun.State?
        let isPicked: Bool

        var body: some View {
            switch state {
            case .sending: ProgressView()
            case .sent: StatusSymbol(mark: .good)
            case .failed where !isPicked: StatusSymbol(mark: .failed)
            case .waiting, .failed, nil:
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
            }
        }
    }

    /// A chat that something can be sent to.
    struct ChatTargetLabel<Mark: View>: View {
        let model: ShellModel
        let chat: Conversation
        var note: String?
        @ViewBuilder let mark: Mark

        var body: some View {
            HStack(spacing: Space.md) {
                Avatar(model: model, conversation: chat)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(chat.name).growingLineLimit(1)
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: Space.sm)
                mark
            }
            .contentShape(.rect)
        }
    }

    /// The system's share sheet for the file of a message, as a child of our sheet, so the privacy
    /// cover stays above it and the decrypted copy goes with it.
    struct ShareScreen: View {
        let model: ShellModel
        let messageID: Message.ID

        var body: some View {
            ZStack {
                CanvasFill()
                #if os(iOS)
                    if let item {
                        ActivityView(item: item) { model.sheet = nil }.ignoresSafeArea()
                    }
                #endif
            }
            .loading("Could not open the file", isReady: isReady) {
                await model.loadShared(messageID)
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(.canvas)
        }

        private var isReady: Bool { model.content.photo != nil || model.content.file != nil }

        #if os(iOS)
            private var item: ActivityView.Item? {
                if let photo = model.content.photo, let data = photo.data {
                    .photo(data, name: photo.name)
                } else {
                    model.content.file.map(ActivityView.Item.file)
                }
            }
        #endif
    }

    struct PhotoScreen: View {
        let model: ShellModel
        var isDraft = false
        let load: () async -> Void
        @State private var zoom: CGFloat = 1
        @State private var offset = CGSize.zero
        @GestureState private var pinch: CGFloat = 1
        @GestureState private var isPinching = false
        @GestureState private var drag = CGSize.zero
        @GestureState(resetTransaction: Transaction(animation: .snappy))
        private var pull: CGFloat = 0
        /// Holds the photo where it was let go while the screen closes.
        @State private var closingPull: CGFloat?
        @State private var lastPinch = Date.distantPast
        @Environment(\.dismiss) private var dismiss
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        private static let maxZoom: CGFloat = 5

        var body: some View {
            NavigationStack {
                ZStack {
                    Color.black.ignoresSafeArea()
                    if let photo = model.content.photo {
                        PictureImage(picture: photo.picture)
                            .scaledToFit()
                            .scaleEffect(zoom * pinch)
                            .offset(
                                x: offset.width + drag.width,
                                y: offset.height + drag.height + (closingPull ?? pull)
                            )
                            .transaction { if reduceMotion { $0.animation = nil } }
                            // The black around the photo takes the gestures as well.
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(.rect)
                            .gesture(magnify)
                            .simultaneousGesture(move, isEnabled: zoom > 1)
                            .simultaneousGesture(pullDown, isEnabled: zoom == 1)
                            .onTapGesture(count: 2) {
                                withAnimation { set(zoom: zoom > 1 ? 1 : 2) }
                            }
                            // Follows the fingers, so left stays left in every language.
                            .environment(\.layoutDirection, .leftToRight)
                            .accessibilityLabel("Photo")
                            .accessibilityAddTraits(.isImage)
                            .accessibilityIdentifier("photo.image")
                    }
                }
                .toolbar {
                    SheetCloseButton()
                    if isDraft { DraftRemoveButton(model: model) }
                    if !isDraft, let photo = model.content.photo, let data = photo.data {
                        ToolbarItem(placement: .primaryAction) {
                            ShareLink(
                                item: SharedPhoto(data: data, name: photo.name),
                                preview: SharePreview(photo.name)
                            )
                            .accessibilityIdentifier("photo.share")
                        }
                    }
                }
                .loading("Could not open the photo", isReady: model.content.photo != nil) {
                    await load()
                }
                .privacySensitive()
            }
        }

        private var magnify: some Gesture {
            MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .updating($isPinching) { _, state, _ in state = true }
                .onChanged { lastPinch = $0.time }
                .onEnded {
                    lastPinch = $0.time
                    set(zoom: zoom * $0.magnification)
                }
        }

        private var pullDown: some Gesture {
            DragGesture()
                .updating($pull) { value, state, _ in state = swipe(value).offset }
                .onEnded {
                    let end = swipe($0)
                    guard end.closes else { return }
                    closingPull = end.offset
                    dismiss()
                }
        }

        private func swipe(_ value: DragGesture.Value) -> PhotoSwipe {
            PhotoSwipe(
                translation: value.translation, predicted: value.predictedEndTranslation,
                sincePinch: isPinching ? 0 : value.time.timeIntervalSince(lastPinch))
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
        var isDraft = false
        let load: () async -> Void

        var body: some View {
            NavigationStack {
                ZStack {
                    CanvasFill()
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
                    if isDraft { DraftRemoveButton(model: model) }
                    if !isDraft, let file = model.content.file {
                        ToolbarItem(placement: .primaryAction) {
                            ShareLink(item: file).accessibilityIdentifier("file.share")
                        }
                    }
                }
                .loading("Could not open the file", isReady: model.content.file != nil) {
                    await load()
                }
                .privacySensitive()
            }
        }
    }

    #if os(iOS)
        private struct ActivityView: UIViewControllerRepresentable {
            enum Item {
                case photo(Data, name: String)
                case file(URL)
            }

            let item: Item
            let finish: @MainActor () -> Void

            func makeUIViewController(context: Context) -> UIActivityViewController {
                let controller =
                    switch item {
                    case .file(let url):
                        UIActivityViewController(activityItems: [url], applicationActivities: nil)
                    case .photo(let data, let name):
                        UIActivityViewController(
                            activityItemsConfiguration: Self.configuration(data, name: name))
                    }
                controller.completionWithItemsHandler = { [finish] _, _, _, _ in finish() }
                return controller
            }

            func updateUIViewController(
                _ controller: UIActivityViewController, context: Context
            ) {}

            private static func configuration(
                _ data: Data, name: String
            ) -> UIActivityItemsConfiguration {
                let configuration = UIActivityItemsConfiguration(
                    itemProviders: [provider(data, name: name)])
                configuration.metadataProvider = { $0 == .title ? name : nil }
                return configuration
            }

            /// Hands the photo over from memory, without a file of ours.
            private static func provider(_ data: Data, name: String) -> NSItemProvider {
                let provider = NSItemProvider()
                provider.suggestedName = name
                provider.registerDataRepresentation(
                    for: data.starts(with: [0x89]) ? .png : .jpeg, visibility: .all
                ) { completion in
                    completion(data, nil)
                    return nil
                }
                return provider
            }
        }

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
