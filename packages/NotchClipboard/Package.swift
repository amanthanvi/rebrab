// swift-tools-version: 6.4

import PackageDescription

/// The Clipboard module: encrypted, opt-in clipboard history (ADR 0016 §3a).
let package = Package(
    name: "NotchClipboard",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(name: "NotchClipboard", targets: ["NotchClipboard"]),
    ],
    dependencies: [
        .package(path: "../NotchCore"),
        .package(url: "https://github.com/thaw-app/ThawUI", exact: "2.2.1"),
    ],
    targets: [
        .target(
            name: "NotchClipboard",
            dependencies: [
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "NotchClipboardTests",
            dependencies: [
                "NotchClipboard",
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "NotchModuleTestSupport", package: "NotchCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
