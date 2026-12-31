// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// A photo or a file card inside a bubble. One tap gets it, stops it, or opens it.
    struct AttachmentView: View {
        let model: ShellModel
        let message: Message
        let attachment: Message.Attachment

        var body: some View {
            if case .voice(let seconds) = attachment, message.isPlayable,
                let source = message.file?.source
            {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    VoiceRow(model: model, source: source, seconds: seconds)
                    if let file = message.file, file.transfer != .done {
                        Text(file.detail).font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("attachment.\(message.id)")
            } else {
                card
            }
        }

        private var card: some View {
            Button {
                Task { await model.open(message) }
            } label: {
                if message.preview != nil || model.picture(for: message.id) != nil {
                    PhotoTile(model: model, message: message, attachment: attachment)
                } else {
                    FileCard(attachment: attachment, file: message.file)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint(hint)
            .accessibilityIdentifier("attachment.\(message.id)")
            .task(id: message.file?.source) { await model.loadPicture(for: message) }
        }

        private var label: String {
            [attachment.label, model.isBlurred(message) ? "blurred" : nil, message.file?.detail]
                .compactMap(\.self).joined(separator: ", ")
        }

        private var hint: String {
            if model.isBlurred(message) { return "Uncovers it" }
            guard let file = message.file else { return "" }
            if file.source != nil { return "Opens it" }
            if file.canReceive {
                if case .voice = attachment { return "Downloads and plays it" }
                return "Downloads it"
            }
            return file.canCancel ? "Cancels it" : ""
        }
    }

    private struct PhotoTile: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let model: ShellModel
        let message: Message
        let attachment: Message.Attachment

        var body: some View {
            Color.clear
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: PhotoSize.bubbleWidth, maxHeight: PhotoSize.bubbleHeight)
                .overlay {
                    if let picture = model.picture(for: message.id) {
                        PictureImage(picture: picture)
                            .scaledToFill()
                            .blur(radius: isBlurred ? CGFloat(model.privacy.blurRadius) : 0)
                    }
                }
                .clipShape(.rect(cornerRadius: Radius.field))
                .animation(reduceMotion ? nil : .easeOut, value: isBlurred)
                .overlay { badge }
                .overlay(alignment: .bottomLeading) {
                    if let file = message.file, file.transfer != .done { note(file.detail) }
                }
                .overlay(alignment: .topTrailing) {
                    if case .video(let seconds) = attachment, seconds > 0 {
                        note(Message.Attachment.time(seconds))
                    }
                }
                .contentShape(.rect)
        }

        private var isBlurred: Bool { model.isBlurred(message) }

        private func note(_ text: String) -> some View {
            Text(text)
                .font(.caption2.monospacedDigit())
                .padding(.horizontal, Space.sm)
                .padding(.vertical, Space.xxs)
                .scrimSurface(in: .capsule)
                .padding(Space.sm)
        }

        private var aspect: CGFloat {
            min(2, max(0.5, message.preview.flatMap(ImagePicture.aspect) ?? 1))
        }

        @ViewBuilder
        private var badge: some View {
            if isBlurred {
                Image(systemName: "eye")
                    .fixedSymbol()
                    .frame(width: Space.control, height: Space.control)
                    .scrimSurface(in: .circle)
            } else if let file = message.file, file.source == nil {
                TransferSymbol(file: file, idle: attachment.symbol)
                    .scrimSurface(in: .circle)
            } else if case .video = attachment {
                Image(systemName: "play.fill")
                    .fixedSymbol()
                    .frame(width: Space.control, height: Space.control)
                    .scrimSurface(in: .circle)
            }
        }
    }

    private struct FileCard: View {
        let attachment: Message.Attachment
        let file: MessageFile?

        var body: some View {
            HStack(spacing: Space.md) {
                if let file {
                    TransferSymbol(file: file, idle: attachment.symbol)
                        .background(.quaternary, in: .circle)
                } else {
                    Image(systemName: attachment.symbol)
                }
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(attachment.label).growingLineLimit(2).truncationMode(.middle)
                    if let file {
                        Text(file.detail).font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, Space.xxs)
            .contentShape(.rect)
        }
    }

    /// What a tap does now, with a ring for the progress.
    private struct TransferSymbol: View {
        let file: MessageFile
        let idle: String

        var body: some View {
            Image(systemName: symbol)
                .font(.callout.weight(.semibold))
                .fixedSymbol()
                .frame(width: Space.control, height: Space.control)
                .overlay {
                    if let progress = file.progress {
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(.tint, lineWidth: Space.xxs)
                            .rotationEffect(.degrees(-90))
                            .animation(.linear, value: progress)
                    }
                }
        }

        private var symbol: String {
            if file.source != nil { return idle }
            return switch file.transfer {
            case .offered: file.isRefused ? "nosign" : "arrow.down"
            case .waiting, .moving: "xmark"
            case .done: idle
            case .cancelled, .failed: "exclamationmark"
            }
        }
    }

    /// Lines of small items that break where the width ends.
    struct WrappingRow: Layout {
        let isTrailing: Bool

        func sizeThatFits(
            proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
        ) -> CGSize {
            lines(subviews, in: proposal.width).size
        }

        func placeSubviews(
            in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
        ) {
            let lines = lines(subviews, in: bounds.width)
            for (subview, frame) in zip(subviews, lines.frames) {
                subview.place(
                    at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                    proposal: ProposedViewSize(frame.size))
            }
        }

        private func lines(_ subviews: Subviews, in width: CGFloat?) -> WrappedLines {
            WrappedLines(
                sizes: subviews.map {
                    let ideal = $0.sizeThatFits(.unspecified)
                    guard let limit = width, ideal.width > limit else { return ideal }
                    let wrapped = $0.sizeThatFits(ProposedViewSize(width: limit, height: nil))
                    return CGSize(width: min(wrapped.width, limit), height: wrapped.height)
                },
                width: width ?? .infinity, spacing: Space.xs, isTrailing: isTrailing)
        }
    }

    /// Reactions under a bubble. They are content, so they have no glass.
    struct ReactionBar: View {
        let message: Message
        /// Empty where the user cannot react.
        let choices: [String]
        let toggle: (String) -> Void

        var body: some View {
            WrappingRow(isTrailing: message.isOutgoing) {
                ForEach(message.reactions) { reaction in
                    Button {
                        toggle(reaction.emoji)
                    } label: {
                        HStack(spacing: Space.xs) {
                            Text(Reaction.label(reaction.emoji))
                            if reaction.count > 1 {
                                Text(reaction.count, format: .number).monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                        .padding(.horizontal, Space.sm)
                        .padding(.vertical, Space.xs)
                        .background(
                            reaction.isMine
                                ? AnyShapeStyle(.tint.opacity(GlassTint.bubble))
                                : AnyShapeStyle(.quaternary),
                            in: .capsule
                        )
                        .choiceBorder(reaction.isMine, in: .capsule)
                        .touchTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(!choices.contains(reaction.emoji))
                    .accessibilityLabel("\(Reaction.label(reaction.emoji)), \(reaction.count)")
                    .accessibilityAddTraits(reaction.isMine ? .isSelected : [])
                    .accessibilityIdentifier("reaction.\(message.id).\(reaction.emoji)")
                }
            }
        }
    }
#endif
