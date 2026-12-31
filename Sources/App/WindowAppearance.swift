// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore
import SwiftUI

/// Sets the appearance on the window, so sheets and system dialogs follow it. SwiftUI does not
/// reliably clear an earlier `preferredColorScheme` when the next one is nil.
struct WindowAppearance: UIViewRepresentable {
    let mode: AppearanceMode

    static func apply(_ mode: AppearanceMode) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.follow(mode.interfaceStyle) }
        }
    }

    func makeUIView(context: Context) -> Hook {
        let view = Hook()
        view.isUserInteractionEnabled = false
        view.style = mode.interfaceStyle
        return view
    }

    func updateUIView(_ view: Hook, context: Context) { view.style = mode.interfaceStyle }

    /// Knows the window before its first frame.
    final class Hook: UIView {
        var style = UIUserInterfaceStyle.unspecified {
            didSet { window?.follow(style) }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.follow(style)
        }
    }
}

extension UIWindow {
    fileprivate func follow(_ style: UIUserInterfaceStyle) {
        if overrideUserInterfaceStyle != style { overrideUserInterfaceStyle = style }
    }
}

extension AppearanceMode {
    fileprivate var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}
