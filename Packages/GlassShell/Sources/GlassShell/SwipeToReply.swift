// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    #if os(iOS)
        import UIKit
    #endif

    /// A message row that can be pulled sideways to answer it. Only this view follows the finger.
    struct SwipeToReply<Content: View>: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.layoutDirection) private var layoutDirection
        let isEnabled: Bool
        let direction: ReplySwipeDirection
        let reply: () -> Void
        @ViewBuilder let content: Content
        @State private var swipe = ReplySwipe()

        var body: some View {
            content
                .environment(\.layoutDirection, layoutDirection)
                .offset(x: swipe.offset * direction.sign)
                .background(alignment: direction == .leftToRight ? .leading : .trailing) {
                    if swipe.progress > 0 { mark }
                }
                .contentShape(.rect)
                .sensoryFeedback(.impact(weight: .medium), trigger: swipe.isArmed) { _, isArmed in
                    isArmed
                }
                #if os(iOS)
                    .gesture(
                        ReplyPan(
                            swipe: $swipe, isEnabled: isEnabled, direction: direction,
                            isRightToLeft: layoutDirection == .rightToLeft, settling: settling,
                            reply: reply))
                #endif
                // The message follows the finger, so left stays left in every language.
                .environment(\.layoutDirection, .leftToRight)
        }

        private var mark: some View {
            Image(systemName: "arrowshape.turn.up.left")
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
                    anchor: direction == .leftToRight ? .leading : .trailing
                )
                .opacity(swipe.progress)
                .animation(settling, value: swipe.isArmed)
                .accessibilityHidden(true)
        }

        private var settling: Animation? { reduceMotion ? nil : .snappy }
    }

    #if os(iOS)
        /// A `DragGesture` cannot turn a finger down, so in a scroll view it holds up the scrolling.
        /// This one fails at once for everything that is not a pull in its direction.
        private struct ReplyPan: UIGestureRecognizerRepresentable {
            @Binding var swipe: ReplySwipe
            let isEnabled: Bool
            let direction: ReplySwipeDirection
            let isRightToLeft: Bool
            let settling: Animation?
            let reply: () -> Void

            func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
                Coordinator(direction: direction, isRightToLeft: isRightToLeft)
            }

            func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
                let pan = UIPanGestureRecognizer()
                pan.maximumNumberOfTouches = 1
                pan.delegate = context.coordinator
                pan.isEnabled = isEnabled
                return pan
            }

            func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
                context.coordinator.direction = direction
                context.coordinator.isRightToLeft = isRightToLeft
                if pan.isEnabled != isEnabled { pan.isEnabled = isEnabled }
            }

            func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
                switch pan.state {
                case .began, .changed:
                    if let translation = context.converter.localTranslation {
                        swipe.move(to: translation.x, direction: direction)
                    }
                case .ended:
                    if withAnimation(settling, { swipe.release() }) { reply() }
                default:
                    withAnimation(settling) { swipe.cancel() }
                }
            }

            final class Coordinator: NSObject, UIGestureRecognizerDelegate {
                var direction: ReplySwipeDirection
                var isRightToLeft: Bool

                init(direction: ReplySwipeDirection, isRightToLeft: Bool) {
                    self.direction = direction
                    self.isRightToLeft = isRightToLeft
                }

                func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
                    guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
                    return ReplySwipe.begins(
                        velocity: pan.velocity(in: pan.view), direction: direction)
                }

                /// The system goes back from anywhere in a thread, so on a message it has to wait.
                /// Its recognizer is told by identity and not by class, because it may be a screen
                /// edge pan too, and the one for the real edge must not wait.
                func gestureRecognizer(
                    _ recognizer: UIGestureRecognizer,
                    shouldBeRequiredToFailBy other: UIGestureRecognizer
                ) -> Bool {
                    guard ReplySwipe.sharesBack(direction, isRightToLeft: isRightToLeft) else {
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
                    guard
                        ReplySwipe.accepts(
                            touchAt: x, in: touch.window?.bounds.width ?? 0, direction: direction,
                            isRightToLeft: isRightToLeft)
                    else { return false }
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
