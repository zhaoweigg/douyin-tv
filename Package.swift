// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DouyinFeed",
    platforms: [.macOS(.v13), .tvOS(.v18)],
    products: [
        .library(name: "DouyinFeed", targets: ["DouyinFeed"]),
        .library(name: "CompanionCore", targets: ["CompanionCore"]),
    ],
    targets: [
        .target(name: "DouyinFeed", path: "DouyinTV/Core"),
        .target(name: "CompanionCore", dependencies: ["DouyinFeed"], path: "Companion/Core"),
        .testTarget(name: "DouyinFeedTests", dependencies: ["DouyinFeed"], path: "Tests/DouyinFeedTests"),
        .testTarget(name: "CompanionCoreTests", dependencies: ["CompanionCore"], path: "Tests/CompanionCoreTests"),
    ]
)
