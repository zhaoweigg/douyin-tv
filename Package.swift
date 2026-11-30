// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DouyinFeed",
    platforms: [.macOS(.v13), .tvOS(.v18)],
    products: [.library(name: "DouyinFeed", targets: ["DouyinFeed"])],
    targets: [
        .target(name: "DouyinFeed", path: "DouyinTV/Core"),
        .testTarget(name: "DouyinFeedTests", dependencies: ["DouyinFeed"], path: "Tests/DouyinFeedTests")
    ]
)
