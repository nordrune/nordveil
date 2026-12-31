// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    #if os(iOS)
        import UIKit
    #endif

    /// The text of the composer. On iOS it is a text view of UIKit, because the field of SwiftUI
    /// offers to paste nothing but text.
    struct ComposerField: View {
        let model: ShellModel
        @Binding var text: String
        @Binding var isFocused: Bool
        let maxLines: Int

        private static let prompt = "Message"

        #if os(iOS)
            var body: some View {
                ComposerInput(
                    model: model, text: $text, isFocused: $isFocused, maxLines: maxLines,
                    label: Self.prompt
                )
                .privacySensitive()
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(Self.prompt)
                            .lineLimit(1)
                            .foregroundStyle(Color(uiColor: .placeholderText))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        #else
            @FocusState private var hasFocus: Bool

            var body: some View {
                TextField(Self.prompt, text: $text, axis: .vertical)
                    .lineLimit(1...maxLines)
                    .textFieldStyle(.plain)
                    .focused($hasFocus)
                    .onChange(of: isFocused, initial: true) { _, next in hasFocus = next }
                    .onChange(of: hasFocus) { _, next in isFocused = next }
                    .accessibilityIdentifier("composer.text")
            }
        #endif
    }

    #if os(iOS)
        private struct ComposerInput: UIViewRepresentable {
            let model: ShellModel
            @Binding var text: String
            @Binding var isFocused: Bool
            let maxLines: Int
            let label: String

            func makeCoordinator() -> Coordinator { Coordinator(self) }

            func makeUIView(context: Context) -> ComposerTextView {
                let view = ComposerTextView()
                view.model = model
                view.delegate = context.coordinator
                view.text = text
                view.font = .preferredFont(forTextStyle: .body)
                view.adjustsFontForContentSizeCategory = true
                view.textColor = .label
                view.backgroundColor = .clear
                view.textContainerInset = .zero
                view.textContainer.lineFragmentPadding = 0
                view.contentInsetAdjustmentBehavior = .never
                // The status bar scrolls the messages, which only works with one candidate.
                view.scrollsToTop = false
                view.accessibilityLabel = label
                view.accessibilityIdentifier = "composer.text"
                return view
            }

            func updateUIView(_ view: ComposerTextView, context: Context) {
                context.coordinator.input = self
                view.model = model
                if view.text != text { view.replaceAll(with: text) }
                view.wantsFocus = isFocused
                view.settleFocus()
            }

            static func dismantleUIView(_ view: ComposerTextView, coordinator: Coordinator) {
                view.delegate = nil
            }

            /// As high as its text, up to `maxLines`. More text scrolls.
            func sizeThatFits(
                _ proposal: ProposedViewSize, uiView view: ComposerTextView, context: Context
            ) -> CGSize? {
                guard let width = proposal.width, width.isFinite else { return nil }
                let line = view.font?.lineHeight ?? 0
                let whole = CGSize(width: width, height: .greatestFiniteMagnitude)
                let height = width > 0 ? view.sizeThatFits(whole).height : line
                let limit = line * CGFloat(maxLines)
                return CGSize(width: width, height: min(max(height, line), limit).rounded(.up))
            }

            final class Coordinator: NSObject, UITextViewDelegate {
                var input: ComposerInput

                init(_ input: ComposerInput) { self.input = input }

                func textViewDidChange(_ view: UITextView) {
                    input.text = view.text
                    view.invalidateIntrinsicContentSize()
                }

                func textViewDidBeginEditing(_ view: UITextView) { focusChanged(view, true) }

                func textViewDidEndEditing(_ view: UITextView) { focusChanged(view, false) }

                private func focusChanged(_ view: UITextView, _ isFocused: Bool) {
                    (view as? ComposerTextView)?.wantsFocus = isFocused
                    if input.isFocused != isFocused { input.isFocused = isFocused }
                }
            }
        }

        private final class ComposerTextView: UITextView {
            weak var model: ShellModel?
            var wantsFocus = false

            // MARK: Pasting

            /// Asks for the types alone. Anything more would tell the user about a paste that has
            /// not happened.
            private var offer: PasteChoice? {
                let items = UIPasteboard.general.types(forItemSet: nil) ?? []
                return PasteRule.choice(
                    items.map { $0.map(PasteType.known) }, canAttach: model?.canAttach == true)
            }

            override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
                guard action == #selector(UIResponderStandardEditActions.paste(_:)) else {
                    return super.canPerformAction(action, withSender: sender)
                }
                return isEditable && offer != nil
            }

            override func paste(_ sender: Any?) {
                switch offer {
                case .attachment(let source): attach(source)
                case .text: pasteText(sender)
                case nil: break
                }
            }

            private func pasteText(_ sender: Any?) {
                let board = UIPasteboard.general
                if !board.hasStrings, board.hasURLs {
                    if let link = board.urls?.first(where: { !$0.isFileURL }) {
                        insertText(link.absoluteString)
                    }
                } else {
                    super.paste(sender)
                }
            }

            private func attach(_ source: PasteSource) {
                let providers = UIPasteboard.general.itemProviders
                guard let model, providers.indices.contains(source.item) else { return }
                let provider = providers[source.item]
                let name = PasteRule.fileName(provider.suggestedName, type: source.type)
                let kind: Message.Attachment =
                    switch source.kind {
                    case .image: .photo
                    case .video: .video(seconds: 0)
                    case .file, .link: .file(name: name)
                    }
                let reading = PasteReader.read(source, from: provider)
                Task.immediate {
                    await model.attachPaste(kind, reading) {
                        try await VideoReader.convert($0, into: $1)
                    }
                }
            }

            // MARK: Text and focus

            /// For a text the user did not type here, so there is nothing to undo.
            func replaceAll(with text: String) {
                self.text = text
                undoManager?.removeAllActions()
                invalidateIntrinsicContentSize()
            }

            /// Not at once, because a change of the focus moves the keyboard and the layout, and this
            /// is called while SwiftUI updates.
            func settleFocus() {
                guard window != nil, wantsFocus != isFirstResponder else { return }
                Task { [weak self] in
                    guard let self, window != nil, wantsFocus != isFirstResponder else { return }
                    if wantsFocus { _ = becomeFirstResponder() } else { _ = resignFirstResponder() }
                }
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                settleFocus()
            }

            /// UIKit scrolls to a new line before SwiftUI makes room for it.
            override func layoutSubviews() {
                super.layoutSubviews()
                if contentSize.height <= bounds.height + 1, contentOffset != .zero {
                    contentOffset = .zero
                }
            }
        }
    #endif
#endif
