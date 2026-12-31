// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// A message that is sent and not in the core yet. It looks like the bubble it turns into.
    struct OutgoingRow: View {
        let model: ShellModel
        let message: OutgoingMessage

        var body: some View {
            VStack(alignment: .trailing, spacing: Space.xs) {
                bubble
                if let failure = message.failure { problem(failure) }
            }
            .padding(.leading, Space.xl)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .task(id: message.hasPreview) { await model.loadPicture(for: message) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("outgoing.\(message.id)")
        }

        private var bubble: some View {
            VStack(alignment: .leading, spacing: Space.xs) {
                if let quote = message.quote { QuoteBar(sender: quote.sender, text: quote.text) }
                if let picture = message.picture {
                    PictureImage(picture: picture)
                        .scaledToFit()
                        .frame(maxWidth: PhotoSize.bubbleWidth, maxHeight: PhotoSize.bubbleHeight)
                        .clipShape(.rect(cornerRadius: Radius.field))
                } else if let attachment = message.attachment {
                    Label(attachment.label, systemImage: attachment.symbol)
                        .growingLineLimit(2)
                        .truncationMode(.middle)
                }
                if !message.text.isEmpty { Text(message.text) }
                status.font(.caption2).foregroundStyle(.detail)
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)
            .bubbleSurface(isOutgoing: true)
            .contextMenuShape(.rect(cornerRadius: Radius.card))
            .contextMenu {
                if !message.text.isEmpty {
                    Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(message.text) }
                }
                if message.canRetry { retry }
                if message.canRemove { remove }
            }
            .accessibilityElement(children: .combine)
        }

        @ViewBuilder
        private var status: some View {
            if message.failure != nil {
                Label {
                    Text("Not sent")
                } icon: {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                }
            } else {
                Label(message.isPreparing ? "Preparing" : "Sending", systemImage: "clock")
            }
        }

        private func problem(_ failure: String) -> some View {
            VStack(alignment: .trailing, spacing: Space.xs) {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                FittingStack(spacing: Space.sm) {
                    remove
                    if message.canRetry { retry }
                }
                .labelStyle(.titleOnly)
                .buttonStyle(.bordered)
            }
        }

        private var retry: some View {
            Button("Try again", systemImage: "arrow.clockwise") { model.retry(message.id) }
                .accessibilityIdentifier("outgoing.retry")
        }

        private var remove: some View {
            Button("Remove", systemImage: "trash", role: .destructive) {
                model.removeOutgoing(message.id)
            }
            .accessibilityIdentifier("outgoing.remove")
        }
    }
#endif
