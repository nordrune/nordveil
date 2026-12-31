// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import SwiftUI

    #if os(iOS)
        import UIKit
    #endif

    @MainActor
    func hideKeyboard() {
        #if os(iOS)
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    extension View {
        /// A tap anywhere in this view puts the keyboard away. Whatever was tapped still gets the tap.
        @ViewBuilder
        func tapHidesKeyboard() -> some View {
            #if os(iOS)
                gesture(KeyboardTap())
            #else
                self
            #endif
        }
    }

    #if os(iOS)
        /// A `TapGesture` would compete with the links and buttons in the messages. This one only
        /// watches, so it never takes a touch from them.
        private struct KeyboardTap: UIGestureRecognizerRepresentable {
            func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
                Coordinator()
            }

            func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
                let tap = UITapGestureRecognizer()
                tap.cancelsTouchesInView = false
                tap.delaysTouchesEnded = false
                tap.delegate = context.coordinator
                return tap
            }

            func handleUIGestureRecognizerAction(
                _ tap: UITapGestureRecognizer, context: Context
            ) {
                if tap.state == .ended { hideKeyboard() }
            }

            final class Coordinator: NSObject, UIGestureRecognizerDelegate {
                func gestureRecognizer(
                    _ recognizer: UIGestureRecognizer,
                    shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
                ) -> Bool { true }

                /// The slider of a voice message is a control of UIKit, and moving it is no tap.
                func gestureRecognizer(
                    _ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch
                ) -> Bool {
                    var view = touch.view
                    while let current = view {
                        if current is UIControl { return false }
                        view = current.superview
                    }
                    return true
                }
            }
        }
    #endif
#endif
