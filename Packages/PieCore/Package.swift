// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PieCore",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(
            name: "PieCore",
            targets: ["PieCore"]
        ),
    ],
    targets: [
        .target(
            name: "PieCore",
            path: "Sources/PieCore",
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "PieCoreTests",
            dependencies: ["PieCore"],
            path: "Tests/PieCoreTests"
        ),
    ]
)
