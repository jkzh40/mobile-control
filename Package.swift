// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MobileControl",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "mobile-control", targets: ["MobileControlCLI"]),
        .library(
            name: "MobileVision",
            targets: ["MobileVision"]
        ),
        .library(
            name: "MobileControlProtocol",
            targets: ["MobileControlProtocol"]
        ),
    ],
    dependencies: [
        .package(
            url: "https://github.com/apple/swift-argument-parser",
            from: "1.8.2"
        )
    ],
    targets: [
        .target(
            name: "MobileVision"
        ),
        .target(
            name: "MobileControlProtocol"
        ),
        .executableTarget(
            name: "MobileControlCLI",
            dependencies: [
                "MobileVision",
                "MobileControlProtocol",
                .product(
                    name: "ArgumentParser",
                    package: "swift-argument-parser"
                ),
            ]
        ),
        .testTarget(
            name: "MobileControlCLITests",
            dependencies: ["MobileControlCLI", "MobileControlProtocol"]
        ),
        .testTarget(
            name: "MobileVisionTests",
            dependencies: ["MobileVision"]
        ),
    ]
)
