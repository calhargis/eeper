// swift-tools-version:6.0
// SPDX-License-Identifier: MIT

// EeperKit: the parts of the Apple apps that are not UI. It also builds for macOS, so the
// API client, the local HLS relay and the session model are tested with `swift test` on a
// Mac, without a simulator.
//
// EeperUI: the small SwiftUI pieces the apps share: the eeper colors, the status badge, the
// full-screen notice and the safety footer. It has no dependency on EeperKit.
import PackageDescription

let package = Package(
    name: "EeperKit",
    platforms: [.tvOS(.v17), .iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "EeperKit", targets: ["EeperKit"]),
        .library(name: "EeperUI", targets: ["EeperUI"]),
    ],
    targets: [
        .target(name: "EeperKit"),
        .target(name: "EeperUI"),
        .testTarget(name: "EeperKitTests", dependencies: ["EeperKit"]),
        .testTarget(name: "EeperUITests", dependencies: ["EeperUI"]),
    ],
    swiftLanguageModes: [.v5]
)
