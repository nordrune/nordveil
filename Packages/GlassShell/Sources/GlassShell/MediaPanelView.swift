// SPDX-License-Identifier: AGPL-3.0-only
#if os(iOS)
    import GlassCore
    import SwiftUI

    /// The camera over the composer. The card itself has no glass, because the controls that float over
    /// its picture do.
    struct MediaPanelView: View {
        let model: ShellModel
        let layout: MediaPanelLayout
        let actions: Actions

        struct Actions {
            let close: () -> Void
            let openPhotos: () -> Void
            let openFullCamera: () -> Void
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
            InlineCamera(model: model, actions: actions)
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
#endif
