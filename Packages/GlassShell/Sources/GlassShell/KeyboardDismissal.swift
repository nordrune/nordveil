// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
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
        /// A tap anywhere in this view puts the keyboard away, unless it gave the keyboard to the
        /// composer. Whatever was tapped still gets the tap.
        @ViewBuilder
        func tapHidesKeyboard(_ model: ShellModel) -> some View {
            #if os(iOS)
                gesture(KeyboardTap(model: model))
            #else
                self
            #endif
        }
    }

    #if os(iOS)
        /// A `TapGesture` would compete with the links and buttons in the messages. This one only
        /// watches, so it never takes a touch from them.
        private struct KeyboardTap: UIGestureRecognizerRepresentable {
            let model: ShellModel

            func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
                Coordinator(model)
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
                guard tap.state == .ended else { return }
                let claims = context.coordinator.claimsAtTouch
                // The link under the finger can get the same tap after this.
                DispatchQueue.main.async {
                    if model.replyFocusClaims == claims { hideKeyboard() }
                }
            }

            final class Coordinator: NSObject, UIGestureRecognizerDelegate {
                private let model: ShellModel
                private(set) var claimsAtTouch = 0

                init(_ model: ShellModel) { self.model = model }

                func gestureRecognizer(
                    _ recognizer: UIGestureRecognizer,
                    shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
                ) -> Bool { true }

                /// The slider of a voice message is a control of UIKit, and moving it is no tap.
                func gestureRecognizer(
                    _ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch
                ) -> Bool {
                    claimsAtTouch = model.replyFocusClaims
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
