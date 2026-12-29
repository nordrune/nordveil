// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    extension EnvironmentValues {
        @Entry public var layoutMetrics = LayoutMetrics.initial
    }

    extension View {
        /// Measures this container and reports its metrics. Apply once at the root.
        func onLayoutMetricsChange(_ action: @escaping (LayoutMetrics) -> Void) -> some View {
            frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: LayoutMetrics.self) { proxy in
                    LayoutMetrics(
                        width: proxy.size.width,
                        fullHeight: proxy.size.height + proxy.safeAreaInsets.top
                            + proxy.safeAreaInsets.bottom,
                        leadingInset: proxy.safeAreaInsets.leading,
                        trailingInset: proxy.safeAreaInsets.trailing
                    )
                } action: { metrics in
                    if metrics.width > 0, metrics.fullHeight > 0 { action(metrics) }
                }
        }
    }

    /// List beside detail in the split posture, list alone elsewhere.
    ///
    /// `master` keeps its slot in every posture, so folding never resets its scroll position.
    struct AdaptiveSplitView<Master: View, Detail: View>: View {
        @Environment(\.layoutMetrics) private var metrics
        @ViewBuilder let master: Master
        @ViewBuilder let detail: Detail

        var body: some View {
            SplitLayout {
                master
                if metrics.allowsSplit {
                    Rectangle().fill(.separator).accessibilityHidden(true)
                    detail
                }
            }
        }
    }

    private struct SplitLayout: Layout {
        private static let divider: CGFloat = 1

        func sizeThatFits(
            proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
        ) -> CGSize {
            proposal.replacingUnspecifiedDimensions()
        }

        func placeSubviews(
            in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
        ) {
            let leading = SplitRule.leadingWidth(in: bounds.width)
            let widths =
                subviews.count == 3
                ? [leading, Self.divider, max(0, bounds.width - leading - Self.divider)]
                : [bounds.width]
            var x = bounds.minX
            for (subview, width) in zip(subviews, widths) {
                subview.place(
                    at: CGPoint(x: x, y: bounds.minY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: width, height: bounds.height)
                )
                x += width
            }
        }
    }
#endif
