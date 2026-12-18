// swift-tools-version: 5.9
// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

import PackageDescription

let package = Package(
    name: "ChronosJarvis",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "ChronosJarvisCore",
            targets: ["ChronosJarvisCore"]
        ),
        .executable(
            name: "chronos-jarvis-daemon",
            targets: ["ChronosJarvisDaemon"]
        ),
        .executable(
            name: "chronos-jarvis-menubar",
            targets: ["ChronosJarvisMenuBar"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/AtomGradient/chronos-kit.git", from: "0.6.17"),
    ],
    targets: [
        .target(
            name: "ChronosJarvisCore",
            dependencies: [
                .product(name: "ChronosKit", package: "chronos-kit"),
                .product(name: "ChronosLearnKit", package: "chronos-kit"),
                .product(name: "ChronosInferKit", package: "chronos-kit"),
            ],
            path: "Sources/ChronosJarvisCore"
        ),
        .executableTarget(
            name: "ChronosJarvisDaemon",
            dependencies: ["ChronosJarvisCore"],
            path: "Sources/ChronosJarvisDaemon"
        ),
        .executableTarget(
            name: "ChronosJarvisMenuBar",
            dependencies: [],
            path: "Sources/ChronosJarvisMenuBar",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("Cocoa"),
                .linkedFramework("Carbon"),
                .linkedFramework("QuartzCore"),
            ]
        ),
        .testTarget(
            name: "ChronosJarvisCoreTests",
            dependencies: ["ChronosJarvisCore"],
            path: "Tests/ChronosJarvisCoreTests"
        ),
    ]
)
