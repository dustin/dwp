// swift-tools-version:5.9
// The watch app's shared code: the live/watch/*.json models and client
// (DwpFeed, Foundation only, so `swift test` runs anywhere) and the small
// SwiftUI pieces the app and the complications both draw (DwpUI).
import PackageDescription

// DwpUI is SwiftUI, which Linux doesn't have: there (the Linux CI's
// `swift test`, dwp #176) the package is DwpFeed and its tests alone.
#if os(Linux)
let ui: [Target] = []
let uiProducts: [Product] = []
#else
let ui: [Target] = [.target(name: "DwpUI", dependencies: ["DwpFeed"])]
let uiProducts: [Product] = [.library(name: "DwpUI", targets: ["DwpUI"])]
#endif

let package = Package(
    name: "DwpFeed",
    platforms: [.watchOS(.v10), .iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DwpFeed", targets: ["DwpFeed"]),
    ] + uiProducts,
    targets: [
        .target(name: "DwpFeed", resources: [.copy("Resources/beaches.json"), .copy("Resources/islands.json")]),
        .testTarget(name: "DwpFeedTests", dependencies: ["DwpFeed"],
                    resources: [.copy("Fixtures")]),
    ] + ui
)
