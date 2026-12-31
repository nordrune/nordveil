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
        /// The caret, or what is selected. Follows the text view, and `editor` moves it.
        @Binding var selection: NSRange
        let editor: ComposerEditor
        let maxLines: Int

        private static let prompt = "Message"

        #if os(iOS)
            var body: some View {
                ComposerInput(
                    model: model, text: $text, isFocused: $isFocused, selection: $selection,
                    editor: editor, maxLines: maxLines, label: Self.prompt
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

    /// Changes the text where the user works, so that the caret stays there and Undo takes it back.
    @MainActor
    final class ComposerEditor {
        #if os(iOS)
            fileprivate weak var view: ComposerTextView?
        #endif

        /// False when there is no text view.
        func apply(_ edit: TextEdit) -> Bool {
            #if os(iOS)
                view?.apply(edit) == true
            #else
                false
            #endif
        }
    }

    #if os(iOS)
        private struct ComposerInput: UIViewRepresentable {
            let model: ShellModel
            @Binding var text: String
            @Binding var isFocused: Bool
            @Binding var selection: NSRange
            let editor: ComposerEditor
            let maxLines: Int
            let label: String

            func makeCoordinator() -> Coordinator { Coordinator(self) }

            func makeUIView(context: Context) -> ComposerTextView {
                let view = ComposerTextView()
                view.model = model
                view.text = text
                view.font = .preferredFont(forTextStyle: .body)
                view.adjustsFontForContentSizeCategory = true
                // The core only reads a quoted mention between straight quotes.
                view.smartQuotesType = .no
                view.textColor = .label
                view.backgroundColor = .clear
                view.textContainerInset = .zero
                view.textContainer.lineFragmentPadding = 0
                view.contentInsetAdjustmentBehavior = .never
                // The status bar scrolls the messages, which only works with one candidate.
                view.scrollsToTop = false
                view.accessibilityLabel = label
                view.accessibilityIdentifier = "composer.text"
                // Last, because the lines above move the caret while SwiftUI updates.
                view.delegate = context.coordinator
                editor.view = view
                context.coordinator.reportSelection(of: view)
                return view
            }

            func updateUIView(_ view: ComposerTextView, context: Context) {
                context.coordinator.input = self
                view.model = model
                editor.view = view
                if view.text != text {
                    view.delegate = nil
                    view.replaceAll(with: text)
                    view.delegate = context.coordinator
                    context.coordinator.reportSelection(of: view)
                }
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

                /// Comes before `textViewDidChange`. Both have to agree, or SwiftUI would put the old
                /// text back.
                func textViewDidChangeSelection(_ view: UITextView) {
                    guard let next = (view as? ComposerTextView)?.selectedUnits else { return }
                    if input.text != view.text { input.text = view.text }
                    if input.selection != next { input.selection = next }
                }

                /// Not at once, because SwiftUI is updating.
                func reportSelection(of view: UITextView) {
                    Task { [weak self, weak view] in
                        if let self, let view { textViewDidChangeSelection(view) }
                    }
                }

                /// Formats beside Cut, Copy, and Paste.
                func textView(
                    _ view: UITextView, editMenuForTextInRanges ranges: [NSValue],
                    suggestedActions: [UIMenuElement]
                ) -> UIMenu? {
                    guard let first = ranges.first?.rangeValue, view.isEditable,
                        let view = view as? ComposerTextView
                    else { return nil }
                    // Text in two directions is selected in pieces.
                    let range = ranges.reduce(first) { NSUnionRange($0, $1.rangeValue) }
                    guard range.length > 0 else { return nil }
                    let format = UIMenu(
                        title: "Format", image: UIImage(systemName: "textformat"),
                        children: MarkdownStyle.allCases.map { action($0, view, range) })
                    let edit = suggestedActions.firstIndex {
                        ($0 as? UIMenu)?.identifier == .standardEdit
                    }
                    var actions = suggestedActions
                    actions.insert(format, at: edit.map { $0 + 1 } ?? actions.count)
                    return UIMenu(children: actions)
                }

                private func action(
                    _ style: MarkdownStyle, _ view: ComposerTextView, _ range: NSRange
                ) -> UIAction {
                    let text = view.text ?? ""
                    let edit = style.toggle(in: text, selection: range)
                    return UIAction(
                        title: style.title, image: UIImage(systemName: style.symbol),
                        identifier: UIAction.Identifier("composer.format.\(style)"),
                        attributes: edit == nil ? .disabled : [],
                        state: style.isOn(in: text, selection: range) ? .on : .off
                    ) { [weak view] _ in
                        if let edit { _ = view?.apply(edit) }
                    }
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

            /// The caret, or what is selected, the way `TextEdit` counts.
            var selectedUnits: NSRange? {
                selectedTextRange.map {
                    NSRange(
                        location: offset(from: beginningOfDocument, to: $0.start),
                        length: offset(from: $0.start, to: $0.end))
                }
            }

            private func textRange(_ range: NSRange) -> UITextRange? {
                guard let start = position(from: beginningOfDocument, offset: range.location),
                    let end = position(from: start, offset: range.length)
                else { return nil }
                return textRange(from: start, to: end)
            }

            /// The way of the keyboard, which keeps the steps for Undo.
            func apply(_ edit: TextEdit) -> Bool {
                guard let range = textRange(edit.range) else { return false }
                replace(range, withText: edit.replacement)
                selectedTextRange = textRange(edit.selection)
                delegate?.textViewDidChange?(self)
                return true
            }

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
