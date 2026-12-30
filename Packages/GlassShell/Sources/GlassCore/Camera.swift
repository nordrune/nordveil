// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public enum CameraMode: CaseIterable, Sendable {
    case photo
    case video

    public var label: String { self == .photo ? "Photo" : "Video" }
}

public enum CameraFlash: CaseIterable, Sendable {
    case auto
    case on
    case off

    public var next: Self {
        switch self {
        case .auto: .on
        case .on: .off
        case .off: .auto
        }
    }

    public var label: String {
        switch self {
        case .auto: "Automatic"
        case .on: "On"
        case .off: "Off"
        }
    }

    public var symbol: String {
        switch self {
        case .auto: "bolt.badge.automatic"
        case .on: "bolt.fill"
        case .off: "bolt.slash"
        }
    }
}

/// The camera in use, with zoom as people read it: 1 is the main wide lens.
public struct CameraLens: Equatable, Sendable {
    /// Beyond this a picture is only enlarged.
    static let maximumZoom = 10.0

    public let isFront: Bool
    public let canFlip: Bool
    public let hasFlash: Bool
    /// The light that stays on for a video.
    public let hasTorch: Bool
    public let zoomRange: ClosedRange<Double>

    /// `factors` is what the device accepts, and `multiplier` leads from there to the shown zoom. It
    /// is 0.5 for a device that starts at its ultra wide lens.
    public init(
        isFront: Bool, canFlip: Bool, hasFlash: Bool, hasTorch: Bool,
        factors: ClosedRange<Double>, multiplier: Double
    ) {
        self.isFront = isFront
        self.canFlip = canFlip
        self.hasFlash = hasFlash
        self.hasTorch = hasTorch
        let lower = factors.lowerBound * multiplier
        zoomRange = lower...max(lower, min(factors.upperBound * multiplier, Self.maximumZoom))
    }

    public func zoom(_ value: Double) -> Double {
        min(max(value, zoomRange.lowerBound), zoomRange.upperBound)
    }

    public func hasLight(for mode: CameraMode) -> Bool { mode == .photo ? hasFlash : hasTorch }

    public static func label(_ zoom: Double, locale: Locale = .current) -> String {
        "\(zoom.formatted(.number.precision(.fractionLength(0...1)).locale(locale)))×"
    }
}

public enum CameraFailure: LocalizedError {
    case missing
    case photo
    case video
    case stopped

    public var errorDescription: String? {
        switch self {
        case .missing: "There is no camera this app can use."
        case .photo: "The photo was not taken. Try again."
        case .video: "The video was not recorded. Try again."
        case .stopped: "The camera stopped. Close it and open it again."
        }
    }
}

public enum VideoRecording {
    /// Seconds. The system's camera stops at the same length.
    public static let limit = 600
}
