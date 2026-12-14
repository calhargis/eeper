// swift-tools-version:6.0
// SPDX-License-Identifier: MIT

// EeperKit: the parts of the Apple apps that are not UI. It also builds for macOS, so the
// API client, the local HLS relay and the session model are tested with `swift test` on a
// Mac, without a simulator.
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
