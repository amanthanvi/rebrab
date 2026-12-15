// swift-tools-version: 6.4

import PackageDescription

/// The Shelf module: a drop shelf for files in the notch (ADR 0016 §3).
let package = Package(
    name: "NotchShelf",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(name: "NotchShelf", targets: ["NotchShelf"]),
    ],
    dependencies: [
        .package(path: "../NotchCore"),
        .package(url: "https://github.com/thaw-app/ThawUI", exact: "1.5.3"),
    ],
    targets: [
        .target(
            name: "NotchShelf",
            dependencies: [
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "NotchShelfTests",
            dependencies: [
                "NotchShelf",
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "NotchModuleTestSupport", package: "NotchCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
