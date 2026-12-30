// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI
    import UniformTypeIdentifiers

    #if canImport(UIKit)
        import UIKit
    #endif

    enum Clipboard {
        @MainActor
        static func copy(_ text: String) {
            #if canImport(UIKit)
                UIPasteboard.general.string = text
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

        func oledList() -> some View {
            listStyle(.plain).scrollContentBackground(.hidden).background(.black)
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

    /// One settings or info screen: sections on black.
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
            .background(.black)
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
        let nameLabel: String
        let bioLabel: String?
        let hasFullName: Bool
        let original: ProfileNames
        let save: (ProfileNames) async throws -> Void
        @State private var names: ProfileNames
        @State private var problem: String?
        @State private var isSaving = false

        init(
            title: String, nameLabel: String = "Display name", bioLabel: String? = "Short bio",
            hasFullName: Bool = true, original: ProfileNames = ProfileNames(displayName: ""),
            save: @escaping (ProfileNames) async throws -> Void
        ) {
            self.title = title
            self.nameLabel = nameLabel
            self.bioLabel = bioLabel
            self.hasFullName = hasFullName
            self.original = original
            self.save = save
            _names = State(initialValue: original)
        }

        var body: some View {
            ScreenList(title: title) {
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
                            .disabled(!names.isValid || names.trimmed == original)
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

    /// First letters on a quiet disc. Groups get a symbol instead.
    struct Avatar: View {
        let conversation: Conversation

        var body: some View {
            Circle()
                .fill(.quaternary)
                .frame(width: Space.control, height: Space.control)
                .overlay {
                    if let symbol {
                        Image(systemName: symbol)
                    } else {
                        Text(initials).font(.callout.weight(.semibold))
                    }
                }
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }

        private var symbol: String? {
            switch conversation.ref {
            case .group: "person.2.fill"
            case .pending: "link"
            case .notes: "note.text"
            case .contact, .request: nil
            }
        }

        private var initials: String {
            conversation.name.split(separator: " ").prefix(2).compactMap(\.first)
                .map(String.init).joined().uppercased()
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

    /// Checklist of contacts, shared by the new group and invite screens.
    struct ContactPicker: View {
        let contacts: [Conversation]
        @Binding var picked: Set<Conversation.ID>

        var body: some View {
            ForEach(contacts) { contact in
                let isPicked = picked.contains(contact.id)
                Button {
                    if isPicked { picked.remove(contact.id) } else { picked.insert(contact.id) }
                } label: {
                    HStack(spacing: Space.md) {
                        Avatar(conversation: contact)
                        Text(contact.name)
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
