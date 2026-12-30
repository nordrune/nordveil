// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One finger on a photo that is not zoomed in. Pulling it down closes the viewer.
public struct PhotoSwipe: Equatable, Sendable {
    /// Points to pull. A flick may be shorter when it is heading twice as far.
    static let distance: CGFloat = 120
    /// The two fingers of a pinch never leave at the same time, and the last one is no swipe.
    static let pause: TimeInterval = 0.3

    let translation: CGSize
    let predicted: CGSize
    let sincePinch: TimeInterval

    /// `predicted` is where the finger would come to rest.
    public init(translation: CGSize, predicted: CGSize, sincePinch: TimeInterval = .infinity) {
        self.translation = translation
        self.predicted = predicted
        self.sincePinch = sincePinch
    }

    /// How far the photo follows the finger.
    public var offset: CGFloat { isDownward ? translation.height : 0 }

    public var closes: Bool {
        isDownward
            && (translation.height >= Self.distance || predicted.height >= Self.distance * 2)
    }

    private var isDownward: Bool {
        sincePinch >= Self.pause && translation.height > abs(translation.width)
    }
}
