// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QuotaBar",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "QuotaCore",
            targets: ["QuotaCore"]
        ),
        .executable(
            name: "QuotaBar",
            targets: ["QuotaBarApp"]
        )
    ],
    targets: [
        .target(
            name: "QuotaCore",
            path: "Sources/QuotaCore"
        ),
        .executableTarget(
            name: "QuotaBarApp",
            dependencies: ["QuotaCore"],
            path: "Sources/QuotaBarApp"
        ),
        .testTarget(
            name: "QuotaCoreTests",
            dependencies: ["QuotaCore"],
            path: "Tests/QuotaCoreTests"
        )
    ]
)
