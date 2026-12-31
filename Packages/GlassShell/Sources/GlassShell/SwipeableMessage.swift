// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    #if os(iOS)
        import UIKit
    #endif

    /// A message row that can be pulled one way to answer it, and the other way to react to it. Only
    /// this view follows the finger.
    struct SwipeableMessage<Content: View>: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.layoutDirection) private var layoutDirection
        let ways: MessageSwipeWays
        /// What a pull to react toggles.
        let emoji: String?
        let perform: (MessageSwipeAction) -> Void
        @ViewBuilder let content: Content
        @State private var swipe = MessageSwipe()

        var body: some View {
            content
                .environment(\.layoutDirection, layoutDirection)
                .offset(x: swipe.offset)
                .background(alignment: swipe.isMarkOnTheLeft ? .leading : .trailing) {
                    if let action = swipe.action, swipe.progress > 0 { mark(action) }
                }
                .contentShape(.rect)
                .sensoryFeedback(.impact(weight: .medium), trigger: swipe.isArmed) { _, isArmed in
                    isArmed
                }
                #if os(iOS)
                    .gesture(
                        MessagePan(
                            swipe: $swipe, ways: ways,
                            isRightToLeft: layoutDirection == .rightToLeft, settling: settling,
                            perform: perform))
                #endif
                // The message follows the finger, so left stays left in every language.
                .environment(\.layoutDirection, .leftToRight)
        }

        @ViewBuilder
        private func symbol(_ action: MessageSwipeAction) -> some View {
            if action == .react, let emoji {
                Text(Reaction.label(emoji))
            } else {
                Image(systemName: "arrowshape.turn.up.left")
            }
        }

        private func mark(_ action: MessageSwipeAction) -> some View {
            symbol(action)
                .font(.callout.weight(.semibold))
                .fixedSymbol()
                .foregroundStyle(swipe.isArmed ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: Space.control, height: Space.control)
                .background(
                    swipe.isArmed
                        ? AnyShapeStyle(.tint.opacity(GlassTint.bubble))
                        : AnyShapeStyle(.quaternary),
                    in: .circle
                )
                .scaleEffect(
                    0.5 + swipe.progress / 2,
                    anchor: swipe.isMarkOnTheLeft ? .leading : .trailing
                )
                .opacity(swipe.progress)
                .animation(settling, value: swipe.isArmed)
                .accessibilityHidden(true)
        }

        private var settling: Animation? { reduceMotion ? nil : .snappy }
    }

    #if os(iOS)
        /// A `DragGesture` cannot turn a finger down, so in a scroll view it holds up the scrolling.
        /// This one fails at once for everything that is not a pull in one of its directions.
        private struct MessagePan: UIGestureRecognizerRepresentable {
            @Binding var swipe: MessageSwipe
            let ways: MessageSwipeWays
            let isRightToLeft: Bool
            let settling: Animation?
            let perform: (MessageSwipeAction) -> Void

            func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
                Coordinator(ways: ways, isRightToLeft: isRightToLeft)
            }

            func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
                let pan = UIPanGestureRecognizer()
                pan.maximumNumberOfTouches = 1
                pan.delegate = context.coordinator
                pan.isEnabled = !ways.isEmpty
                return pan
            }

            func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
                context.coordinator.ways = ways
                context.coordinator.isRightToLeft = isRightToLeft
                if pan.isEnabled == ways.isEmpty { pan.isEnabled = !ways.isEmpty }
            }

            func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
                switch pan.state {
                case .began, .changed:
                    if pan.state == .began, let action = context.coordinator.action {
                        swipe.begin(action, ways)
                    }
                    if let translation = context.converter.localTranslation {
                        swipe.move(to: translation.x)
                    }
                case .ended:
                    if let action = withAnimation(settling, { swipe.release() }) {
                        perform(action)
                    }
                default:
                    withAnimation(settling) { swipe.cancel() }
                }
            }

            final class Coordinator: NSObject, UIGestureRecognizerDelegate {
                var ways: MessageSwipeWays
                var isRightToLeft: Bool
                /// What this touch can do where it came down.
                private var allowed: Set<MessageSwipeAction> = []
                private(set) var action: MessageSwipeAction?

                init(ways: MessageSwipeWays, isRightToLeft: Bool) {
                    self.ways = ways
                    self.isRightToLeft = isRightToLeft
                }

                func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
                    guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
                    action = ways.action(velocity: pan.velocity(in: pan.view), among: allowed)
                    return action != nil
                }

                /// The system goes back from anywhere in a thread, so on a message it has to wait.
                /// Its recognizer is told by identity and not by class, because it may be a screen
                /// edge pan too, and the one for the real edge must not wait.
                func gestureRecognizer(
                    _ recognizer: UIGestureRecognizer,
                    shouldBeRequiredToFailBy other: UIGestureRecognizer
                ) -> Bool {
                    guard ways.sharesBack(allowed, isRightToLeft: isRightToLeft) else {
                        return false
                    }
                    var responder: UIResponder? = other.view
                    while let current = responder {
                        if let navigation = current as? UINavigationController {
                            return navigation.interactiveContentPopGestureRecognizer === other
                        }
                        responder = current.next
                    }
                    return false
                }

                /// The position of a playing voice message is dragged sideways too.
                func gestureRecognizer(
                    _ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch
                ) -> Bool {
                    let x = touch.location(in: nil).x
                    allowed = ways.actions(
                        touchAt: x, in: touch.window?.bounds.width ?? 0,
                        isRightToLeft: isRightToLeft)
                    guard !allowed.isEmpty else { return false }
                    var view = touch.view
                    while let current = view {
                        if let slider = current as? UISlider, slider.isEnabled { return false }
                        view = current.superview
                    }
                    return true
                }
            }
        }
    #endif
#endif
