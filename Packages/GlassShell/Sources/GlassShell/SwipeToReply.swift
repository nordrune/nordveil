// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    #if os(iOS)
        import UIKit
    #endif

    /// A message row that can be pulled to the left to answer it. Only this view follows the finger.
    struct SwipeToReply<Content: View>: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let isEnabled: Bool
        let reply: () -> Void
        @ViewBuilder let content: Content
        @State private var swipe = ReplySwipe()

        var body: some View {
            content
                .offset(x: -swipe.offset)
                .background(alignment: .trailing) { if swipe.progress > 0 { mark } }
                .contentShape(.rect)
                .sensoryFeedback(.impact(weight: .medium), trigger: swipe.isArmed) { _, isArmed in
                    isArmed
                }
                #if os(iOS)
                    .gesture(
                        ReplyPan(
                            swipe: $swipe, isEnabled: isEnabled, settling: settling, reply: reply))
                #endif
        }

        private var mark: some View {
            Image(systemName: "arrowshape.turn.up.left")
                .font(.callout.weight(.semibold))
                .foregroundStyle(swipe.isArmed ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: Space.control, height: Space.control)
                .background(
                    swipe.isArmed
                        ? AnyShapeStyle(.tint.opacity(GlassTint.bubble))
                        : AnyShapeStyle(.quaternary),
                    in: .circle
                )
                .scaleEffect(0.5 + swipe.progress / 2, anchor: .trailing)
                .opacity(swipe.progress)
                .animation(settling, value: swipe.isArmed)
                .accessibilityHidden(true)
        }

        private var settling: Animation? { reduceMotion ? nil : .snappy }
    }

    #if os(iOS)
        /// A `DragGesture` cannot turn a finger down, so in a scroll view it holds up the scrolling.
        /// This one fails at once for everything that is not a pull to the left.
        private struct ReplyPan: UIGestureRecognizerRepresentable {
            @Binding var swipe: ReplySwipe
            let isEnabled: Bool
            let settling: Animation?
            let reply: () -> Void

            func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
                Coordinator()
            }

            func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
                let pan = UIPanGestureRecognizer()
                pan.maximumNumberOfTouches = 1
                pan.delegate = context.coordinator
                pan.isEnabled = isEnabled
                return pan
            }

            func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
                if pan.isEnabled != isEnabled { pan.isEnabled = isEnabled }
            }

            func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
                switch pan.state {
                case .began, .changed:
                    if let translation = context.converter.localTranslation {
                        swipe.move(to: translation.x)
                    }
                case .ended:
                    if withAnimation(settling, { swipe.release() }) { reply() }
                default:
                    withAnimation(settling) { swipe.cancel() }
                }
            }

            final class Coordinator: NSObject, UIGestureRecognizerDelegate {
                func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
                    guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
                    return ReplySwipe.begins(velocity: pan.velocity(in: pan.view))
                }

                /// The position of a playing voice message is dragged sideways too.
                func gestureRecognizer(
                    _ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch
                ) -> Bool {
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
