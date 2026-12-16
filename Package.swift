// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Knot",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Knot", targets: ["Knot"]),
        .library(name: "GitKit", targets: ["GitKit"]),
        .library(name: "RepoKit", targets: ["RepoKit"]),
        .library(name: "PlatformKit", targets: ["PlatformKit"]),
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
    ],
    targets: [
        .target(
            name: "GitKit",
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .target(
            name: "RepoKit",
            dependencies: ["GitKit"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .target(
            name: "PlatformKit",
            dependencies: ["GitKit"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .target(name: "DesignSystem"),
        .executableTarget(
            name: "Knot",
            dependencies: ["GitKit", "RepoKit", "PlatformKit", "DesignSystem"]
        ),
        .executableTarget(
            name: "KnotSelfTests",
            dependencies: ["GitKit", "RepoKit", "PlatformKit"]
        ),
        .executableTarget(
            name: "KnotBenchmarks",
            dependencies: ["GitKit", "RepoKit"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
