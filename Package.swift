// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MobileControl",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .executable(name: "mobile-control", targets: ["MobileControlCLI"]),
        .library(name: "MobileControlKit", targets: ["MobileControlKit"]),
        .library(name: "MobileVision", targets: ["MobileVision"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2")
    ],
    targets: [
        // The plan, command, result and wire types the CLI and the runner share.
        .target(name: "MobileControlKit"),
        // Screenshot OCR and element candidates with Apple Vision.
        .target(name: "MobileVision", dependencies: ["MobileControlKit"]),
        // The session, its runner process and the commands it sends.
        .target(name: "MobileControlCore", dependencies: ["MobileControlKit", "MobileVision"]),
        .executableTarget(
            name: "MobileControlCLI",
            dependencies: [
                "MobileControlCore", "MobileControlKit", "MobileVision",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]),
        .testTarget(name: "MobileControlKitTests", dependencies: ["MobileControlKit"], exclude: ["Fixtures"]),
        .testTarget(
            name: "MobileControlCoreTests", dependencies: ["MobileControlCore", "MobileControlKit", "MobileVision"],
            exclude: ["Fixtures"]),
        .testTarget(name: "MobileControlCLITests", dependencies: ["MobileControlCLI", "MobileControlKit"]),
        .testTarget(name: "MobileVisionTests", dependencies: ["MobileVision", "MobileControlKit"]),
    ]
)
