// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import PhotosUI
    import SwiftUI
    import UniformTypeIdentifiers

    #if canImport(UIKit)
        import UIKit
    #endif

    enum Clipboard {
        /// Stays on this device, so Universal Clipboard never hands a message or link to another one.
        @MainActor
        static func copy(_ text: String) {
            #if canImport(UIKit)
                UIPasteboard.general.setItems(
                    [[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
            #else
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            #endif
        }

        /// Stays on this device and is gone after a minute.
        @MainActor
        static func copySecret(_ text: String) {
            #if canImport(UIKit)
                UIPasteboard.general.setItems(
                    [[UTType.utf8PlainText.identifier: text]],
                    options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(60)])
            #else
                copy(text)
            #endif
        }
    }

    extension View {
        /// No capitals and no corrections, for links and names.
        @ViewBuilder
        func verbatimInput() -> some View {
            #if os(iOS)
                autocorrectionDisabled().textInputAutocapitalization(.never)
            #else
                autocorrectionDisabled()
            #endif
        }

        @ViewBuilder
        func inlineTitle(_ title: String) -> some View {
            #if os(iOS)
                navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            #else
                navigationTitle(title)
            #endif
        }

        @ViewBuilder
        func contextMenuShape(_ shape: some Shape) -> some View {
            #if os(iOS)
                contentShape(.contextMenuPreview, shape)
            #else
                self
            #endif
        }

        func canvasList() -> some View {
            listStyle(.plain).scrollContentBackground(.hidden).background(.canvas)
        }

        /// For content rows, where glass does not belong.
        @ViewBuilder
        func rowButton(prominent: Bool) -> some View {
            if prominent {
                buttonStyle(.borderedProminent)
            } else {
                buttonStyle(.bordered)
            }
        }

        /// A question that goes away with the content, because dialogs sit above the privacy cover.
        func question(
            _ title: String, isPresented: Binding<Bool>, model: ShellModel,
            @ViewBuilder actions: () -> some View
        ) -> some View {
            confirmationDialog(
                title,
                isPresented: Binding {
                    isPresented.wrappedValue && model.gate.showsContent
                } set: { shown in
                    isPresented.wrappedValue = shown
                },
                titleVisibility: .visible, actions: actions
            )
            .onChange(of: model.gate.showsContent) { _, shown in
                if !shown { isPresented.wrappedValue = false }
            }
        }
    }

    /// Something that cannot be taken back, asked in two different ways.
    struct TwoStepQuestion {
        let warning: String
        let action: String
        let confirmation: String
        let finalAction: String
    }

    extension View {
        func twoStepQuestion(
            _ question: TwoStepQuestion, isPresented: Binding<Bool>, model: ShellModel,
            perform: @escaping () -> Void
        ) -> some View {
            modifier(
                TwoSteps(
                    question: question, isPresented: isPresented, model: model, perform: perform))
        }
    }

    private struct TwoSteps: ViewModifier {
        let question: TwoStepQuestion
        @Binding var isPresented: Bool
        let model: ShellModel
        let perform: () -> Void
        @State private var isConfirming = false

        func body(content: Content) -> some View {
            content
                .question(question.warning, isPresented: $isPresented, model: model) {
                    Button(question.action, role: .destructive) { isConfirming = true }
                }
                .alert(
                    question.confirmation,
                    isPresented: Binding {
                        isConfirming && model.gate.showsContent
                    } set: {
                        isConfirming = $0
                    }
                ) {
                    Button(question.finalAction, role: .destructive, action: perform)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This cannot be undone.")
                }
                .onChange(of: model.gate.showsContent) { _, shown in
                    if !shown { isConfirming = false }
                }
        }
    }

    /// One settings or info screen: sections on the canvas.
    struct ScreenList<Content: View>: View {
        let title: String
        @ViewBuilder let content: Content

        var body: some View {
            List {
                Group { content }.listRowBackground(Color.clear)
            }
            #if os(iOS)
                // Headers scroll away with their rows. In a plain list they stick and cover them.
                .listStyle(.grouped)
            #endif
            .scrollContentBackground(.hidden)
            .background(.canvas)
            .shellSoftTopEdge()
            .inlineTitle(title)
        }
    }

    extension View {
        /// Loads on appearance. Until there is something to show, a spinner covers the screen, or a way
        /// to try again when the load came back with nothing. The alert has said why.
        func loading(
            _ failure: String, isReady: Bool, _ load: @escaping () async -> Void
        ) -> some View {
            modifier(Loading(failure: failure, isReady: isReady, load: load))
        }
    }

    private struct Loading: ViewModifier {
        let failure: String
        let isReady: Bool
        let load: () async -> Void
        @State private var attempt = 0
        @State private var isLoading = true

        func body(content: Content) -> some View {
            content
                .overlay {
                    if !isReady {
                        if isLoading {
                            ProgressView()
                        } else {
                            ContentUnavailableView {
                                Label(failure, systemImage: "exclamationmark.triangle")
                            } actions: {
                                Button("Try again") { attempt += 1 }
                                    .shellGlassButton()
                                    .accessibilityIdentifier("screen.retry")
                            }
                        }
                    }
                }
                .task(id: attempt) {
                    isLoading = true
                    await load()
                    isLoading = false
                }
        }
    }

    /// Fits the toolbar: a spinner while the model works, otherwise a check mark.
    struct SaveButton: ToolbarContent {
        let model: ShellModel
        var title = "Save"
        let isEnabled: Bool
        let save: () -> Void

        var body: some ToolbarContent {
            ToolbarItem(placement: .confirmationAction) {
                if model.isWorking {
                    ProgressView()
                } else {
                    Button(title, systemImage: "checkmark", action: save)
                        .disabled(!isEnabled)
                        .accessibilityIdentifier("screen.save")
                }
            }
        }
    }

    /// Edits the names of a profile or group, and shows a refusal beside the fields.
    struct NamesForm: View {
        @Environment(\.dismiss) private var dismiss
        let title: String
        /// Saves on its own, apart from the names.
        let picture: PictureEditor?
        let nameLabel: String
        let bioLabel: String?
        let hasFullName: Bool
        let original: ProfileNames
        let save: (ProfileNames) async throws -> Void
        @State private var names: ProfileNames
        @State private var problem: String?
        @State private var isSaving = false

        init(
            title: String, picture: PictureEditor? = nil, nameLabel: String = "Display name",
            bioLabel: String? = "Short bio",
            hasFullName: Bool = true, original: ProfileNames = ProfileNames(displayName: ""),
            save: @escaping (ProfileNames) async throws -> Void
        ) {
            self.title = title
            self.picture = picture
            self.nameLabel = nameLabel
            self.bioLabel = bioLabel
            self.hasFullName = hasFullName
            self.original = original
            self.save = save
            _names = State(initialValue: original)
        }

        var body: some View {
            ScreenList(title: title) {
                if let picture { picture.disabled(isSaving) }
                Section {
                    TextField(nameLabel, text: $names.displayName)
                        .accessibilityIdentifier("names.displayName")
                    if hasFullName {
                        TextField("Full name (optional)", text: $names.fullName)
                            .accessibilityIdentifier("names.fullName")
                    }
                    if let bioLabel {
                        TextField("\(bioLabel) (optional)", text: $names.bio, axis: .vertical)
                            .lineLimit(1...4)
                            .accessibilityIdentifier("names.bio")
                    }
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(.red)
                            .accessibilityIdentifier("names.problem")
                    }
                }
                .autocorrectionDisabled()
                .privacySensitive()
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save", systemImage: "checkmark", action: submit)
                            .disabled(
                                !names.isValid || names.trimmed == original
                                    || picture?.model.isWorking == true
                            )
                            .accessibilityIdentifier("screen.save")
                    }
                }
            }
        }

        private func submit() {
            isSaving = true
            problem = nil
            Task {
                do {
                    try await save(names.trimmed)
                    dismiss()
                } catch is CancellationError {
                } catch {
                    problem = ShellModel.describe(error)
                }
                isSaving = false
            }
        }
    }

    /// A round picture. Without one, the drawing that the user chose or a symbol.
    struct Avatar: View {
        let model: ShellModel
        let name: String
        let image: ProfileImage?
        let standIn: AvatarStandIn
        /// Tells a group from a person where a drawing could be either.
        var mark: String?
        var size = Space.control
        @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

        private var side: CGFloat { AvatarSize.scaled(size, by: textScale) }

        var body: some View {
            Group {
                if let image, let picture = model.avatar(for: image) {
                    Color.clear.overlay { PictureImage(picture: picture).scaledToFill() }
                } else {
                    switch standIn {
                    case .symbol(let symbol):
                        Image(systemName: symbol)
                            .font(.system(size: side * GeneratedAvatar.letters))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.quaternary)
                    case .drawing(let seed):
                        // Letters while a photo loads, so no face appears for a moment.
                        GeneratedAvatar(
                            style: image == nil ? model.appearance.fallback : .initials,
                            seed: seed, name: name, size: side)
                    }
                }
            }
            .frame(width: side, height: side)
            .clipShape(.circle)
            .overlay(alignment: .bottomTrailing) {
                if image == nil, let mark, size >= Space.control { AvatarMark(symbol: mark) }
            }
            .accessibilityHidden(true)
            .privacySensitive()
            .task(id: image) {
                if let image { await model.loadAvatar(image) }
            }
        }
    }

    extension Avatar {
        init(model: ShellModel, conversation: Conversation, size: CGFloat = Space.control) {
            var mark: String?
            if case .group = conversation.ref {
                mark = conversation.isChannel ? Symbols.channel : Symbols.group
            }
            self.init(
                model: model, name: conversation.name, image: conversation.image,
                standIn: conversation.avatarStandIn, mark: mark, size: size)
        }

        init(model: ShellModel, peer: CallPeer, size: CGFloat = Space.control) {
            self.init(
                model: model, name: peer.name, image: peer.image,
                standIn: .drawing(AvatarSeed(peer)), size: size)
        }
    }

    private struct AvatarMark: View {
        let symbol: String

        var body: some View {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.secondary)
                .padding(Space.xxs)
                .frame(width: Space.lg, height: Space.lg)
                .background(.canvas, in: .circle)
                .offset(x: Space.xxs, y: Space.xxs)
        }
    }

    /// Picks or removes the picture of the active profile or of the group in the open sheet.
    struct PictureEditor: View {
        enum Subject {
            case profile
            case group(Int64)
        }

        let model: ShellModel
        let subject: Subject
        @State private var item: PhotosPickerItem?

        var body: some View {
            Section {
                ReflowingStack(spacing: Space.lg) {
                    Avatar(
                        model: model, name: name, image: image, standIn: .drawing(seed),
                        mark: mark, size: AvatarSize.info)
                    VStack(alignment: .leading, spacing: Space.sm) {
                        PhotosPicker(
                            image == nil ? "Choose a picture" : "Change picture", selection: $item,
                            matching: .images, preferredItemEncoding: .compatible
                        )
                        .rowButton(prominent: false)
                        .accessibilityIdentifier("picture.choose")
                        if image != nil {
                            Button("Remove", role: .destructive) { save(nil) }
                                .rowButton(prominent: false)
                                .accessibilityIdentifier("picture.remove")
                        }
                    }
                    .buttonBorderShape(.capsule)
                    if model.isWorking { ProgressView() }
                }
                .disabled(model.isWorking)
            }
            .onChange(of: item) { _, picked in
                guard let picked else { return }
                item = nil
                save { try await PhotoReader.readSquare(picked) }
            }
        }

        private func save(_ read: (@Sendable () async throws -> Data)?) {
            Task {
                switch subject {
                case .profile: await model.setImage(read)
                case .group(let id): await model.setImage(read, group: id)
                }
            }
        }

        private var name: String {
            switch subject {
            case .profile: model.profile?.displayName ?? ""
            case .group: model.content.group?.names.displayName ?? ""
            }
        }

        private var image: ProfileImage? {
            switch subject {
            case .profile: model.profile?.image
            case .group: model.content.group?.image
            }
        }

        private var seed: AvatarSeed {
            switch subject {
            case .profile: model.profile.map { AvatarSeed($0) } ?? AvatarSeed(name)
            case .group(let id): AvatarSeed(.group(id))
            }
        }

        private var mark: String? {
            guard case .group = subject else { return nil }
            return model.content.group?.access.usesRelays == true ? Symbols.channel : Symbols.group
        }
    }

    /// The picture and the two quick actions on top of an info sheet.
    struct InfoHeader: View {
        let model: ShellModel
        let chat: Conversation
        let settings: ChatSettings

        var body: some View {
            Section {
                VStack(spacing: Space.md) {
                    Avatar(model: model, conversation: chat, size: AvatarSize.info)
                    FittingStack {
                        Button("Search", systemImage: "magnifyingglass") {
                            model.beginSearch(in: chat)
                        }
                        .accessibilityIdentifier("info.search")
                        Button(
                            isMuted ? "Unmute" : "Mute",
                            systemImage: isMuted ? "bell" : "bell.slash"
                        ) {
                            var changed = settings
                            changed.alerts = isMuted ? .all : .none
                            Task { await model.set(changed, for: chat) }
                        }
                        .disabled(model.isWorking)
                        .accessibilityIdentifier("info.mute")
                    }
                    .rowButton(prominent: false)
                    .buttonBorderShape(.capsule)
                }
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
            }
        }

        private var isMuted: Bool { settings.alerts == .none }
    }

    /// How long messages stay on this device. Asks first when that deletes some at once.
    struct RetentionPicker: View {
        private struct Choice: Hashable {
            /// Nil follows the profile.
            let seconds: Int?
        }

        let model: ShellModel
        let current: Int?
        /// One chat can follow the profile. The profile itself has nothing to follow.
        let isForChat: Bool
        let save: (Int?) async -> Void
        @State private var asked: Choice?

        var body: some View {
            Picker("Delete messages after", selection: selection) {
                if isForChat { Text("Default").tag(Choice(seconds: nil)) }
                ForEach(Retention.choices(including: current), id: \.self) {
                    Text(Retention.label($0)).tag(Choice(seconds: $0))
                }
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("retention")
            .question(title, isPresented: isAsking, model: model) {
                Button("Delete older messages", role: .destructive) {
                    guard let asked else { return }
                    Task { await save(asked.seconds) }
                }
            }
        }

        private var selection: Binding<Choice> {
            Binding {
                Choice(seconds: current)
            } set: { next in
                if Retention.deletesNow(from: current, to: next.seconds) {
                    asked = next
                } else {
                    Task { await save(next.seconds) }
                }
            }
        }

        private var isAsking: Binding<Bool> {
            Binding {
                asked != nil
            } set: { shown in
                if !shown { asked = nil }
            }
        }

        private var title: String {
            let place = isForChat ? "in this chat" : "in every chat without its own setting"
            guard let seconds = asked?.seconds else {
                return "Messages \(place) that are older than your default are deleted from this "
                    + "device now."
            }
            return "Messages \(place) that are older than \(Retention.label(seconds)) are deleted "
                + "from this device now."
        }
    }

    /// The dots at the end of a row, with room for a finger.
    struct MoreLabel: View {
        let title: String

        var body: some View {
            Label(title, systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .frame(minWidth: Space.touch, minHeight: Space.touch)
                .contentShape(.rect)
        }
    }

    struct SheetCloseButton: ToolbarContent {
        @Environment(\.dismiss) private var dismiss

        var body: some ToolbarContent {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .accessibilityIdentifier("sheet.close")
            }
        }
    }

    /// Takes the place of the share button while the photo or video is still a draft.
    struct DraftRemoveButton: ToolbarContent {
        let model: ShellModel

        var body: some ToolbarContent {
            ToolbarItem(placement: .primaryAction) {
                Button("Remove attachment", systemImage: "trash", role: .destructive) {
                    model.discardAttachment()
                }
                .accessibilityIdentifier("draft.remove")
            }
        }
    }

    /// Checklist of contacts, shared by the new group and invite screens.
    struct ContactPicker: View {
        let model: ShellModel
        let contacts: [Conversation]
        @Binding var picked: Set<Conversation.ID>

        var body: some View {
            ForEach(contacts) { contact in
                let isPicked = picked.contains(contact.id)
                Button {
                    if isPicked { picked.remove(contact.id) } else { picked.insert(contact.id) }
                } label: {
                    HStack(spacing: Space.md) {
                        Avatar(model: model, conversation: contact)
                        Text(contact.name).privacySensitive()
                        Spacer(minLength: Space.sm)
                        Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(
                                isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .accessibilityAddTraits(isPicked ? .isSelected : [])
                .accessibilityIdentifier("contact.\(contact.id)")
            }
        }
    }
#endif
