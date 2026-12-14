// swift-tools-version:6.0
// SPDX-License-Identifier: MIT

// EeperKit: the parts of the Apple TV app that are not UI. It also builds for macOS, so the
// API client and the local HLS relay are tested with `swift test` on a Mac, without a tvOS
// simulator.
import PackageDescription

let package = Package(
    name: "EeperKit",
    platforms: [.tvOS(.v17), .iOS(.v17), .macOS(.v14)],
    products: [.library(name: "EeperKit", targets: ["EeperKit"])],
    targets: [
        .target(name: "EeperKit"),
        .testTarget(name: "EeperKitTests", dependencies: ["EeperKit"]),
    ],
    swiftLanguageModes: [.v5]
)
