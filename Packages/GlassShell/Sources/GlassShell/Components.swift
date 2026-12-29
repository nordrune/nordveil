// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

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
