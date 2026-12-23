// swift-tools-version:5.9
// The watch app's shared code: the live/watch/*.json models and client
// (DwpFeed, Foundation only, so `swift test` runs anywhere) and the small
// SwiftUI pieces the app and the complications both draw (DwpUI).
import PackageDescription

let package = Package(
    name: "DwpFeed",
    platforms: [.watchOS(.v10), .iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DwpFeed", targets: ["DwpFeed"]),
        .library(name: "DwpUI", targets: ["DwpUI"]),
    ],
    targets: [
        .target(name: "DwpFeed", resources: [.copy("Resources/beaches.json"), .copy("Resources/islands.json")]),
        .target(name: "DwpUI", dependencies: ["DwpFeed"]),
        .testTarget(name: "DwpFeedTests", dependencies: ["DwpFeed"],
                    resources: [.copy("Fixtures")]),
    ]
)
