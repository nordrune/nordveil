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
    /// `master` keeps its slot in every posture and while it is hidden, so neither folding nor hiding
    /// resets its scroll position.
    struct AdaptiveSplitView<Master: View, Detail: View>: View {
        @Environment(\.layoutMetrics) private var metrics
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Binding var split: SplitState
        @ViewBuilder let master: Master
        @ViewBuilder let detail: Detail
        /// Where the divider is while a finger is on it. Only this view follows it.
        @State private var dragged: SplitState?
        @GestureState private var isDragging = false

        var body: some View {
            SplitLayout(
                leading: shown.width(in: metrics.width), list: shown.listWidth(in: metrics.width)
            ) {
                master
                    .opacity(hidesMaster ? 0 : 1)
                    .allowsHitTesting(!hidesMaster)
                    .accessibilityHidden(hidesMaster)
                if metrics.allowsSplit {
                    detail
                    handle
                }
            }
            // Also when the system took the touch away, or the handle went with the posture.
            .onChange(of: isDragging) { _, isOn in
                if !isOn, dragged != nil { withAnimation(settling) { dragged = nil } }
            }
            .onChange(of: metrics.allowsSplit) { dragged = nil }
        }

        private var shown: SplitState { dragged ?? split }
        private var hidesMaster: Bool { metrics.allowsSplit && shown.isCollapsed }

        /// The line between the panes, or the strip at the edge that brings the list back.
        private var handle: some View {
            Rectangle()
                .fill(isDragging ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
                .frame(width: SplitLayout.divider)
                .opacity(shown.isCollapsed ? 0 : 1)
                .frame(width: shown.isCollapsed ? SplitLayout.edge : SplitLayout.handle)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(drag)
                .sensoryFeedback(.selection, trigger: shown.isCollapsed)
                .accessibilityElement()
                .accessibilityLabel("Chat list width")
                .accessibilityValue(
                    shown.isCollapsed ? "Hidden" : "\(Int(shown.width(in: metrics.width))) points"
                )
                .accessibilityAdjustableAction { direction in
                    split = split.stepped(wider: direction == .increment, in: metrics.width)
                }
                .accessibilityIdentifier("shell.divider")
        }

        /// Global, because the handle moves along with the finger.
        private var drag: some Gesture {
            DragGesture(minimumDistance: Space.xs, coordinateSpace: .global)
                .updating($isDragging) { _, isOn, _ in isOn = true }
                .onChanged { value in
                    let next = split.dragged(by: value.translation.width, in: metrics.width)
                    guard next != shown else { return }
                    let snaps = next.isCollapsed != shown.isCollapsed
                    withAnimation(snaps ? settling : nil) { dragged = next }
                }
                .onEnded { value in
                    withAnimation(settling) {
                        split = split.dragged(by: value.translation.width, in: metrics.width)
                        dragged = nil
                    }
                }
        }

        private var settling: Animation? { reduceMotion ? nil : .snappy }
    }

    /// Hides and shows the chat list. Only for the split posture.
    struct SplitToggle: ToolbarContent {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let model: ShellModel

        var body: some ToolbarContent {
            ToolbarItem(placement: Self.placement) {
                Button(
                    model.split.isCollapsed ? "Show chats" : "Hide chats",
                    systemImage: "sidebar.leading"
                ) {
                    withAnimation(reduceMotion ? nil : .snappy) {
                        model.split = model.split.toggled()
                    }
                }
                .accessibilityIdentifier("thread.sidebar")
            }
        }

        private static var placement: ToolbarItemPlacement {
            #if os(iOS)
                .topBarLeading
            #else
                .navigation
            #endif
        }
    }

    /// `list` is the width of the list, and `leading` how much of it shows. A hidden list slides out as
    /// it is, so its rows never get squeezed.
    private struct SplitLayout: Layout {
        static let divider: CGFloat = 1
        /// Wide enough for a finger, and inside the margins of both panes.
        static let handle = Space.xl
        /// While the list is hidden. Ends where the buttons of the top bar begin.
        static let edge = Space.lg

        var leading: CGFloat
        var list: CGFloat

        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(leading, list) }
            set { (leading, list) = (newValue.first, newValue.second) }
        }

        func sizeThatFits(
            proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
        ) -> CGSize {
            proposal.replacingUnspecifiedDimensions()
        }

        func placeSubviews(
            in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
        ) {
            func place(_ index: Int, x: CGFloat, width: CGFloat) {
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + x, y: bounds.minY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: max(0, width), height: bounds.height)
                )
            }
            guard subviews.count == 3 else {
                if !subviews.isEmpty { place(0, x: 0, width: bounds.width) }
                return
            }
            let start = leading + min(leading, Self.divider)
            place(0, x: leading - list, width: list)
            place(1, x: start, width: bounds.width - start)
            place(
                2, x: max(0, leading - (Self.handle - Self.divider) / 2), width: Self.handle)
        }
    }
#endif
