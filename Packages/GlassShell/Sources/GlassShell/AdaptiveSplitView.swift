// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    extension EnvironmentValues {
        @Entry public var layoutMetrics = LayoutMetrics.initial
        /// The chat list has only the width of its avatars.
        @Entry var isListRail = false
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
    ///
    /// Both panes take their final size at once, and only the edge between them moves: the list lies
    /// over the thread and is uncovered up to there. A pane that changed its size with each frame of
    /// the animation would lay out its bars and all of its rows every time. So nothing here may use
    /// `withAnimation`, which reaches into the panes.
    struct AdaptiveSplitView<Master: View, Detail: View>: View {
        @Environment(\.layoutMetrics) private var metrics
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.layoutDirection) private var layoutDirection
        let model: ShellModel
        @ViewBuilder let master: Master
        @ViewBuilder let detail: Detail
        /// Where the divider is while a finger is on it. Only this view follows it.
        @State private var dragged: SplitState?
        /// The edge stays under the finger, and glides only when the list snaps.
        @State private var followsFinger = false
        @State private var settledMetrics: LayoutMetrics?
        @GestureState private var isDragging = false

        var body: some View {
            let list = shown.listWidth(in: metrics.width)
            let edge = shown.width(in: metrics.width)
            SplitLayout(list: list, edge: edge) {
                master
                    .environment(\.isListRail, metrics.allowsSplit && shown.isRail)
                    .background(alignment: .leading) { backing }
                    .animation(gliding) { $0.clipShape(LeadingPart(width: uncovered(edge))) }
                    .allowsHitTesting(!hidesMaster)
                    .accessibilityHidden(hidesMaster)
                    .zIndex(1)
                if metrics.allowsSplit {
                    detail
                    handle
                        .animation(gliding) { $0.offset(x: SplitLayout.handleStart(at: edge)) }
                        .zIndex(2)
                }
            }
            // Also when the system took the touch away, or the handle went with the posture.
            .onChange(of: isDragging) { _, isOn in
                if !isOn { release() }
            }
            .onChange(of: metrics, initial: true) { _, next in
                settledMetrics = next
            }
            .onChange(of: metrics.allowsSplit) { _, allowsSplit in
                release()
                if allowsSplit, model.split.mode == .rail { model.showAllChats() }
            }
        }

        private var shown: SplitState { dragged ?? model.split }
        private var hidesMaster: Bool { metrics.allowsSplit && shown.isCollapsed }
        private var gliding: Animation? {
            reduceMotion || followsFinger || settledMetrics != metrics ? nil : .snappy
        }

        /// A hidden list must not show in the safe area beside it either.
        private func uncovered(_ edge: CGFloat) -> CGFloat {
            guard metrics.allowsSplit else { return LeadingPart.everything }
            return shown.isCollapsed ? -metrics.leadingInset : edge
        }

        /// Covers the thread until the edge has passed, also where the list is narrower already. A clip
        /// hides it but would still leave it the touches.
        private var backing: some View {
            CanvasFill()
                .frame(width: SplitState.range.upperBound)
                .allowsHitTesting(false)
        }

        /// The line between the panes, or the strip at the edge that brings the list back.
        private var handle: some View {
            Rectangle()
                .fill(line)
                .frame(width: SplitLayout.divider)
                .animation(gliding) { $0.opacity(shown.isCollapsed ? 0 : 1) }
                .frame(width: shown.isCollapsed ? SplitLayout.strip : SplitLayout.handle)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(drag)
                .sensoryFeedback(.selection, trigger: shown.mode)
                .accessibilityElement()
                .accessibilityLabel("Chat list width")
                .accessibilityValue(value)
                .accessibilityAdjustableAction { direction in
                    model.split = model.split.stepped(
                        wider: direction == .increment, in: metrics.width)
                }
                .accessibilityIdentifier("shell.divider")
        }

        private var line: AnyShapeStyle {
            if isDragging { return AnyShapeStyle(.tint) }
            return contrast == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.separator)
        }

        private var value: String {
            switch shown.mode {
            case .collapsed: "Hidden"
            case .rail: "Avatars only"
            case .expanded: "\(Int(shown.width(in: metrics.width)).formatted()) points"
            }
        }

        /// Away from the edge the list is at. The panes mirror with the language, and a finger does not.
        private func outward(_ translation: CGSize) -> CGFloat {
            layoutDirection == .rightToLeft ? -translation.width : translation.width
        }

        /// Global, because the handle moves along with the finger.
        private var drag: some Gesture {
            DragGesture(minimumDistance: Space.xs, coordinateSpace: .global)
                .updating($isDragging) { _, isOn, _ in isOn = true }
                .onChanged { value in
                    let next = model.split.dragged(
                        by: outward(value.translation), in: metrics.width)
                    guard next != shown else { return }
                    followsFinger = next.mode == shown.mode
                    dragged = next
                }
                .onEnded { value in
                    model.split = model.split.dragged(
                        by: outward(value.translation), in: metrics.width)
                    release()
                }
        }

        private func release() {
            followsFinger = false
            dragged = nil
        }
    }

    /// Hides and shows the chat list. Only for the split posture.
    struct SplitToggle: ToolbarContent {
        let model: ShellModel

        var body: some ToolbarContent {
            ToolbarItem(placement: Self.placement) { SplitButton(model: model) }
        }

        private static var placement: ToolbarItemPlacement {
            #if os(iOS)
                .topBarLeading
            #else
                .navigation
            #endif
        }
    }

    /// Reads the split by itself, so the thread and its bar do not depend on it. The label never
    /// changes, because a new one makes the bar lay out all of its items again.
    private struct SplitButton: View {
        let model: ShellModel

        var body: some View {
            Button("Chat list", systemImage: "sidebar.leading") {
                model.split = model.split.toggled()
            }
            .accessibilityValue(model.split.isCollapsed ? "Hidden" : "Shown")
            .accessibilityIdentifier("thread.sidebar")
        }
    }

    /// Everything up to `width`. It reaches beyond the other sides, because the bars of a pane do too.
    private struct LeadingPart: Shape {
        /// Farther than any window reaches.
        static let everything: CGFloat = 10_000

        var width: CGFloat

        var animatableData: CGFloat {
            get { width }
            set { width = newValue }
        }

        func path(in rect: CGRect) -> Path {
            Path(
                CGRect(
                    x: rect.minX - Self.everything, y: rect.minY - Self.everything,
                    width: Self.everything + width, height: rect.height + 2 * Self.everything))
        }
    }

    /// The list at the leading edge, and the thread in what is left beside `edge`. Neither value is
    /// animated.
    private struct SplitLayout: Layout {
        static let divider: CGFloat = 1
        /// Wide enough for a finger, and inside the margins of both panes.
        static let handle = Space.xl
        /// While the list is hidden. Ends where the buttons of the top bar begin.
        static let strip = Space.lg

        let list: CGFloat
        let edge: CGFloat

        static func handleStart(at edge: CGFloat) -> CGFloat {
            max(0, edge - (handle - divider) / 2)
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
            let start = edge + min(edge, Self.divider)
            place(0, x: 0, width: list)
            place(1, x: start, width: bounds.width - start)
            place(2, x: 0, width: Self.handle)
        }
    }
#endif
