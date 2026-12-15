// swift-tools-version: 6.4

import PackageDescription

/// The Now Playing module: the current track and its controls in the notch (ADR 0016 §3).
let package = Package(
    name: "NotchNowPlaying",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(name: "NotchNowPlaying", targets: ["NotchNowPlaying"]),
    ],
    dependencies: [
        .package(path: "../NotchCore"),
        .package(url: "https://github.com/thaw-app/ThawUI", exact: "1.5.3"),
    ],
    targets: [
        .target(
            name: "NotchNowPlaying",
            dependencies: [
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "NotchNowPlayingTests",
            dependencies: [
                "NotchNowPlaying",
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "NotchModuleTestSupport", package: "NotchCore"),
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
