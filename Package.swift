// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AgyUsageViewer",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AgyUsageCore",
            targets: ["AgyUsageCore"]
        )
    ],
    targets: [
        .target(
            name: "AgyUsageCore",
            path: "Sources/AgyUsageCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "AgyUsageCoreTests",
            dependencies: ["AgyUsageCore"],
            path: "Tests/AgyUsageCoreTests"
        )
    ]
)
