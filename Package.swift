// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SoulseekCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "SoulseekCore",
            targets: ["SoulseekCore"]
        )
    ],
    targets: [
        .target(
            name: "SoulseekCore",
            path: "Sources/SoulseekCore"
        ),
        .testTarget(
            name: "SoulseekCoreTests",
            dependencies: ["SoulseekCore"],
            path: "Tests/SoulseekCoreTests"
        )
    ]
)
