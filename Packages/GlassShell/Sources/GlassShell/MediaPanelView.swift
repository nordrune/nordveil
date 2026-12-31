// SPDX-License-Identifier: AGPL-3.0-only
#if os(iOS)
    import GlassCore
    import SwiftUI

    /// The photos or the camera over the composer. The card itself has no glass, because the controls
    /// that float over its pictures do.
    struct MediaPanelView: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let model: ShellModel
        let recents: RecentMedia
        let panel: MediaPanel
        let layout: MediaPanelLayout
        let width: CGFloat
        let actions: Actions

        struct Actions {
            let close: () -> Void
            let add: () -> Void
            let openPhotos: () -> Void
            let openSystemPicker: () -> Void
            let openFullCamera: () -> Void
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
            ZStack {
                switch panel {
                case .photos:
                    RecentGrid(
                        model: model, recents: recents, layout: layout, width: width,
                        actions: actions
                    )
                    .transition(.opacity)
                case .camera:
                    InlineCamera(model: model, actions: actions).transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .smooth, value: panel)
            .frame(maxWidth: .infinity)
            .frame(height: layout.height)
            .clipShape(shape)
            .raisedSurface(in: shape, hasEdge: true)
            .accessibilityElement(children: .contain)
            .accessibilityAction(.escape, actions.close)
        }
    }

    /// The row of buttons at the bottom of the panel.
    struct PanelControls<Content: View>: View {
        @ViewBuilder let content: Content

        var body: some View {
            HStack(spacing: Space.sm) { content }
                .padding(.horizontal, Space.lg)
                .padding(.bottom, Space.md)
        }

        /// What the row covers of the content below it.
        static var height: CGFloat { Space.touch + Space.md * 2 }
    }

    struct PanelBackButton: View {
        let action: () -> Void

        var body: some View {
            CameraButton(title: "Back", symbol: "chevron.backward", action: action)
                .barButton()
                .accessibilityIdentifier("composer.panelBack")
        }
    }

    /// Says why there is nothing to see. A low panel has it side by side, and it scrolls where the text
    /// is too large for that.
    struct PanelNotice<Actions: View>: View {
        let title: String
        let symbol: String
        var detail: String?
        @ViewBuilder let actions: Actions

        var body: some View {
            ViewThatFits(in: .vertical) {
                tall.padding(.bottom, PanelControls<EmptyView>.height)
                low.padding(.bottom, PanelControls<EmptyView>.height)
                ScrollView { low }
                    .scrollBounceBehavior(.basedOnSize)
                    .contentMargins(.bottom, PanelControls<EmptyView>.height, for: .scrollContent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        private var tall: some View {
            VStack(spacing: Space.sm) {
                icon.font(.title)
                words
                actions
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(Space.lg)
        }

        private var low: some View {
            FittingStack {
                HStack(spacing: Space.md) {
                    icon.font(.title3).fixedSymbol()
                    VStack(alignment: .leading, spacing: Space.xxs) { words }
                }
                actions
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.sm)
        }

        private var icon: some View {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
        }

        @ViewBuilder
        private var words: some View {
            Text(title).font(.headline)
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// The newest photos and videos. A tap marks one, and nothing leaves the grid before Add.
    private struct RecentGrid: View {
        @Environment(\.displayScale) private var displayScale
        let model: ShellModel
        let recents: RecentMedia
        let layout: MediaPanelLayout
        let width: CGFloat
        let actions: MediaPanelView.Actions

        private static let spacing = Space.xxs

        var body: some View {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) { controls }
                .task {
                    await recents.follow()
                    if !Task.isCancelled, recents.access.needsSystemPicker {
                        actions.openSystemPicker()
                    }
                }
                .sensoryFeedback(.selection, trigger: recents.selection.ids)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Recent photos and videos")
                .accessibilityIdentifier("composer.inlinePhotos")
        }

        @ViewBuilder
        private var content: some View {
            if let items = recents.items {
                if items.isEmpty {
                    PanelNotice(
                        title: "No photos to show", symbol: "photo.on.rectangle",
                        detail: recents.access == .limited
                            ? "This app sees only the photos you choose for it." : nil
                    ) {
                        if recents.access == .limited {
                            Button("Choose photos") { recents.shareMore() }
                                .rowButton(prominent: false)
                                .accessibilityIdentifier("composer.shareMorePhotos")
                        }
                    }
                } else {
                    grid(items)
                }
            } else {
                ProgressView()
            }
        }

        private func grid(_ items: [RecentItem]) -> some View {
            let column = GridItem(.flexible(), spacing: Self.spacing)
            let pixels = (layout.side(width: width, spacing: Self.spacing) * displayScale)
                .rounded(.up)
            return ScrollView {
                LazyVGrid(
                    columns: Array(repeating: column, count: layout.columns), spacing: Self.spacing
                ) {
                    if recents.access == .limited { shareMore }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        RecentTile(
                            recents: recents, item: item, room: model.attachmentRoom,
                            pixels: pixels
                        )
                        .onAppear { recents.preheat(around: index, pixels: pixels) }
                        .accessibilityIdentifier("recent.\(index)")
                    }
                }
            }
            .contentMargins(.bottom, PanelControls<EmptyView>.height, for: .scrollContent)
            .privacySensitive()
        }

        private var shareMore: some View {
            Button {
                recents.shareMore()
            } label: {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .background(.quaternary)
                    .overlay {
                        Image(systemName: "photo.badge.plus").font(.title2).fixedSymbol()
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose more photos for this app")
            .accessibilityIdentifier("composer.shareMorePhotos")
        }

        private var controls: some View {
            PanelControls {
                PanelBackButton(action: actions.close)
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    choices(hasTitle: true)
                    choices(hasTitle: false)
                }
            }
        }

        private func choices(hasTitle: Bool) -> some View {
            GlassEffectContainer(spacing: Space.xs) {
                HStack(spacing: Space.sm) {
                    allPhotos(hasTitle: hasTitle)
                    if !recents.selection.isEmpty {
                        Button(action: actions.add) {
                            Text("Add (\(recents.selection.count))")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .barButton()
                        .accessibilityLabel("Add \(recents.selection.count) to the message")
                        .accessibilityIdentifier("composer.addSelected")
                    }
                }
            }
        }

        private func allPhotos(hasTitle: Bool) -> some View {
            Button(action: actions.openSystemPicker) {
                Group {
                    if hasTitle {
                        Text("All Photos").lineLimit(1).fixedSize()
                    } else {
                        Image(systemName: "photo.stack")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, Space.lg)
                .frame(minHeight: Space.touch)
                .scrimSurface(in: .capsule)
                .shellGlassSurface(in: .capsule, interactive: true)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .barButton()
            .disabled(recents.selection.remaining(in: model.attachmentRoom) == 0)
            .accessibilityLabel("All Photos")
            .accessibilityHint("Opens your whole library")
            .accessibilityIdentifier("composer.allPhotos")
        }
    }

    private struct RecentTile: View {
        let recents: RecentMedia
        let item: RecentItem
        let room: Int
        let pixels: CGFloat
        @State private var picture: ImagePicture?

        var body: some View {
            let place = recents.selection.place(of: item.id)
            let isOpen = place != nil || recents.selection.remaining(in: room) > 0
            Button {
                recents.toggle(item, picture: picture, room: room)
            } label: {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .background(.quaternary)
                    .overlay {
                        if let picture { PictureImage(picture: picture).scaledToFill() }
                    }
                    .clipped()
                    .overlay {
                        if place != nil {
                            Rectangle().strokeBorder(.tint, lineWidth: Space.xs)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        SelectionBadge(place: place).padding(Space.sm)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let seconds = item.seconds {
                            DurationPill(seconds: seconds).padding(Space.sm)
                        }
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .opacity(isOpen ? 1 : 0.4)
            .disabled(!isOpen)
            .task(id: pixels) {
                for await image in await recents.thumbnails(of: item, pixels: pixels) {
                    if let next = await ImagePicture.ready(image) { picture = next }
                }
            }
            .accessibilityLabel(label)
            .accessibilityValue(place.map { "Number \($0)" } ?? "")
            .accessibilityAddTraits(place == nil ? [] : .isSelected)
        }

        private var label: String {
            [
                item.kind.label,
                item.date?.formatted(date: .abbreviated, time: .shortened),
            ]
            .compactMap(\.self).joined(separator: ", ")
        }
    }

    /// An empty ring, or the place in the message.
    private struct SelectionBadge: View {
        let place: Int?

        var body: some View {
            ZStack {
                if let place {
                    Circle().fill(.tint)
                    Text(place, format: .number)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, Space.xs)
                        .foregroundStyle(.onTint)
                } else {
                    Circle().fill(.scrim).opacity(0.5)
                }
                Circle().strokeBorder(.white, lineWidth: Stroke.ring)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(width: Space.xl, height: Space.xl)
            .accessibilityHidden(true)
        }
    }
#endif
