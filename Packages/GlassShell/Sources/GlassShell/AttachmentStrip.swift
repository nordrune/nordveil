// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// How long a video is, over its picture.
    struct DurationPill: View {
        let seconds: Int

        var body: some View {
            Text(Message.Attachment.time(seconds))
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, Space.sm)
                .padding(.vertical, Space.xxs)
                .scrimSurface(in: .capsule)
        }
    }

    /// What goes with the next message, in the order it is sent.
    struct AttachmentStrip: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let model: ShellModel
        let side: CGFloat
        @State private var position = ScrollPosition(edge: .trailing)
        /// Until a finger moves the strip.
        @State private var followsNewest = true

        var body: some View {
            let ids = model.attachments.map(\.id)
            HStack(spacing: Space.sm) {
                ScrollView(.horizontal) {
                    HStack(spacing: Space.sm) {
                        ForEach(model.attachments) { item in
                            StagedChip(model: model, item: item, side: side)
                                .transition(chipTransition)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .defaultScrollAnchor(.trailing, for: .initialOffset)
                .defaultScrollAnchor(followsNewest ? .trailing : nil, for: .sizeChanges)
                .scrollPosition($position)
                .onScrollPhaseChange { _, phase, context in
                    if phase == .interacting {
                        followsNewest = false
                    } else if phase == .idle, !followsNewest {
                        let end =
                            context.geometry.contentSize.width
                            + context.geometry.contentInsets.trailing
                        if end - context.geometry.bounds.maxX < Space.xl {
                            followsNewest = true
                        }
                    }
                }
                .onChange(of: ids) { old, new in
                    guard new.count > old.count else { return }
                    followsNewest = true
                    scrollToEnd(animated: true)
                }
                // The newest one is at the end, which has its place only after the layout. The HD
                // switch and rotations change the width without adding a chip.
                .onScrollGeometryChange(for: [CGFloat].self) { geometry in
                    [geometry.contentSize.width, geometry.containerSize.width]
                } action: { old, new in
                    guard followsNewest else { return }
                    let contentChanged =
                        old.count == 2 && new.count == 2 && new[0] != old[0] && old[1] == new[1]
                    scrollToEnd(animated: contentChanged)
                }
                .clipShape(.rect(cornerRadius: Radius.card))
                if model.canChooseSize {
                    FullSizeToggle(model: model)
                        .dynamicTypeSize(
                            ...(side < PhotoSize.stagedLow
                                ? DynamicTypeSize.accessibility1 : .accessibility5))
                }
            }
            .animation(reduceMotion ? nil : .snappy, value: ids)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Attachments")
            .accessibilityIdentifier("composer.attachment")
        }

        private func scrollToEnd(animated: Bool) {
            if animated, !reduceMotion {
                withAnimation(.snappy) { position.scrollTo(edge: .trailing) }
            } else {
                position.scrollTo(edge: .trailing)
            }
        }

        private var chipTransition: AnyTransition {
            reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8))
        }
    }

    private struct StagedChip: View {
        @Environment(\.dynamicTypeSize) private var textSize
        let model: ShellModel
        let item: StagedItem
        let side: CGFloat

        /// Too low for more than one thing under the button that removes it.
        private var isTight: Bool { side < PhotoSize.stagedLow }
        /// A tight one stays as wide, so there is still something beside that button to tap.
        private var width: CGFloat { max(side, PhotoSize.stagedLow) }

        var body: some View {
            content
                .overlay(alignment: .topTrailing) { remove }
                .accessibilityElement(children: .contain)
        }

        @ViewBuilder
        private var content: some View {
            if item.preview != nil {
                Button {
                    model.openDraft(item.id)
                } label: {
                    tile
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.kind.label)
                .accessibilityValue(item.isPreparing ? "Preparing" : "")
                .accessibilityHint("Opens it")
                .accessibilityIdentifier("composer.preview")
            } else {
                tile
                    .accessibilityElement()
                    .accessibilityLabel(item.kind.label)
                    .accessibilityValue(item.isPreparing ? "Preparing" : "")
            }
        }

        @ViewBuilder
        private var tile: some View {
            if case .file(let name) = item.kind { card(name) } else { picture }
        }

        /// The picture is larger than its frame, so without its own shape it would take the touches
        /// of the buttons beside it.
        private var picture: some View {
            Color.clear
                .frame(width: width, height: side)
                .background(.quaternary)
                .overlay {
                    if let picture = item.picture {
                        PictureImage(picture: picture).scaledToFill()
                    }
                }
                .overlay(alignment: isTight ? .bottomLeading : .center) {
                    status.padding(isTight ? Space.xs : 0)
                }
                .overlay(alignment: .bottomLeading) {
                    if !isTight, case .video(let seconds) = item.kind, seconds > 0 {
                        DurationPill(seconds: seconds).padding(Space.xs)
                    }
                }
                .clipShape(.rect(cornerRadius: Radius.card))
                .contentShape(.rect)
                .privacySensitive()
        }

        @ViewBuilder
        private var status: some View {
            let inset = isTight ? Space.xs : Space.sm
            if item.isPreparing {
                ProgressView()
                    .controlSize(.small)
                    .padding(inset)
                    .scrimSurface(in: .circle)
            } else if case .video = item.kind {
                Image(systemName: "play.fill")
                    .font(.caption)
                    .fixedSymbol()
                    .padding(inset)
                    .scrimSurface(in: .circle)
            }
        }

        /// The name has room beside the button that removes it. A low card has room for two lines of
        /// larger text, and the name is worth more than the size.
        private func card(_ name: String) -> some View {
            let isLow = side <= PhotoSize.stagedLow
            return VStack(alignment: .leading, spacing: Space.xxs) {
                if item.isPreparing {
                    ProgressView().controlSize(.small)
                } else if !isTight {
                    Image(systemName: item.kind.symbol).foregroundStyle(.secondary)
                }
                if !isTight { Spacer(minLength: 0) }
                if !isTight || !item.isPreparing {
                    Text(name).lineLimit(1).truncationMode(.middle)
                }
                if !isTight, let size = item.file?.size, !isLow || textSize < .xxLarge {
                    Text(size, format: .byteCount(style: .file))
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .dynamicTypeSize(...(isLow ? DynamicTypeSize.xxxLarge : .accessibility1))
            .padding(Space.sm)
            .padding(.trailing, isTight ? Space.xl : 0)
            .frame(width: width * 1.5, height: side, alignment: .leading)
            .background(.quaternary, in: .rect(cornerRadius: Radius.card))
            .privacySensitive()
        }

        private var remove: some View {
            Button {
                model.discardAttachment(item.id)
            } label: {
                Label("Remove attachment", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(.caption.weight(.bold))
                    .fixedSymbol()
                    .frame(width: Space.xl, height: Space.xl)
                    .scrimSurface(in: .circle)
                    .touchTarget()
            }
            .buttonStyle(.plain)
            .padding(Space.xs)
            .accessibilityValue(item.kind.label)
            .accessibilityIdentifier("composer.cancel")
        }
    }

    /// A voice message that waits alone, where it can be played before it is sent.
    struct StagedVoice: View {
        let model: ShellModel

        var body: some View {
            HStack(spacing: Space.sm) {
                if let file = model.attachment, case .voice(let seconds) = file.kind {
                    VoiceRow(model: model, source: file.source, seconds: seconds)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Preparing").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: Space.sm)
                CancelButton(title: "Remove attachment") { model.discardAttachment() }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer.attachment")
        }
    }

    /// Lies on the glass of the composer, so it has none itself.
    private struct FullSizeToggle: View {
        let model: ShellModel

        var body: some View {
            Button {
                model.setFullSize(!model.isFullSize)
            } label: {
                Text("HD")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(
                        model.isFullSize ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
                    )
                    .padding(.horizontal, Space.sm)
                    .padding(.vertical, Space.xs)
                    .background(
                        model.isFullSize
                            ? AnyShapeStyle(.tint.opacity(GlassTint.bubble))
                            : AnyShapeStyle(.quaternary),
                        in: .capsule
                    )
                    .choiceBorder(model.isFullSize, in: .capsule)
                    .touchTarget()
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: model.isFullSize)
            .accessibilityLabel("Full size")
            .accessibilityValue(model.isFullSize ? "On" : "Off")
            .accessibilityHint(
                "Sends the photos in high quality, without their place and camera data"
            )
            .accessibilityAddTraits(.isToggle)
            .accessibilityIdentifier("composer.hdToggle")
        }
    }
#endif
