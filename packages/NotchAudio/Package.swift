// swift-tools-version: 6.4

import PackageDescription

/// The audio modules: output routing and volume, and the HUDs and AirPods (ADR 0016 §3).
let package = Package(
    name: "NotchAudio",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(name: "NotchAudio", targets: ["NotchAudio"]),
    ],
    dependencies: [
        .package(path: "../NotchCore"),
        .package(url: "https://github.com/thaw-app/ThawUI", exact: "2.2.1"),
    ],
    targets: [
        .target(name: "KeyboardLight"),
        .target(
            name: "NotchAudio",
            dependencies: [
                "KeyboardLight",
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "NotchAudioTests",
            dependencies: [
                "NotchAudio",
                "KeyboardLight",
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "NotchModuleTestSupport", package: "NotchCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
