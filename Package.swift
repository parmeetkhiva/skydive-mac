// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SkydiveCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "SkydiveCore",
            targets: ["SkydiveCore"]
        )
    ],
    targets: [
        .target(
            name: "SkydiveCore",
            path: "Sources/SkydiveCore"
        ),
        .testTarget(
            name: "SkydiveCoreTests",
            dependencies: ["SkydiveCore"],
            path: "Tests/SkydiveCoreTests"
        )
    ]
)
