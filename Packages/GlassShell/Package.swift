// swift-tools-version: 6.0
// SPDX-License-Identifier: AGPL-3.0-only
import PackageDescription

let package = Package(
    name: "GlassShell",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [
        .library(name: "GlassShell", targets: ["GlassCore", "GlassShell"]),
        // For the share extension, which has no use for the views.
        .library(name: "GlassCore", targets: ["GlassCore"]),
    ],
    targets: [
        .target(name: "GlassCore", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "GlassShell",
            dependencies: ["GlassCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "GlassCoreTests",
            dependencies: ["GlassCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
