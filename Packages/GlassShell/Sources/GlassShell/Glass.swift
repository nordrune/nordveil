// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    extension View {
        /// Glass button for floating controls. Never put it on a content row or over other glass.
        @ViewBuilder
        public func shellGlassButton(prominent: Bool = false) -> some View {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        }

        /// Clear glass behind a floating bar.
        public func shellGlassSurface(
            in shape: some InsettableShape, interactive: Bool = false
        ) -> some View {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        }

        /// One choice in a floating row. Group the row in one `GlassEffectContainer`.
        public func shellGlassPill(isSelected: Bool) -> some View {
            glassEffect(
                isSelected
                    ? .regular.tint(.accentColor.opacity(GlassTint.selected)).interactive()
                    : .regular.interactive(),
                in: .capsule)
        }

        /// Lets content dissolve under the top controls instead of meeting an opaque bar.
        public func shellSoftTopEdge() -> some View {
            scrollEdgeEffectStyle(.soft, for: .top)
        }
    }
#endif
