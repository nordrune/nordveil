// swift-tools-version: 6.0
// SPDX-License-Identifier: AGPL-3.0-only
import PackageDescription

let package = Package(
    name: "CoreBridge",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [.library(name: "CoreBridge", targets: ["CoreBridge"])],
    targets: [
        .target(name: "CoreBridge", swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(
            name: "CoreBridgeTests",
            dependencies: ["CoreBridge"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
