// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    extension View {
        /// Glass button for floating controls. Never put it on a content row or over other glass.
        @ViewBuilder
        public func shellGlassButton(prominent: Bool = false) -> some View {
            if #available(iOS 26, macOS 26, *) {
                if prominent {
                    buttonStyle(.glassProminent)
                } else {
                    buttonStyle(.glass)
                }
            } else if prominent {
                buttonStyle(.borderedProminent)
            } else {
                buttonStyle(.bordered)
            }
        }

        /// Clear glass behind a floating bar, with a bordered dark fallback before iOS 26.
        @ViewBuilder
        public func shellGlassSurface(in shape: some InsettableShape) -> some View {
            if #available(iOS 26, macOS 26, *) {
                glassEffect(.regular, in: shape)
            } else {
                background(Color(white: GlassTint.selected), in: shape)
                    .overlay(shape.strokeBorder(.separator))
            }
        }

        /// Lets content dissolve under the top controls instead of meeting an opaque bar.
        @ViewBuilder
        public func shellSoftTopEdge() -> some View {
            if #available(iOS 26, macOS 26, *) {
                scrollEdgeEffectStyle(.soft, for: .top)
            } else {
                self
            }
        }
    }
#endif
