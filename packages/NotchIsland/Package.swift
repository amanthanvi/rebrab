// swift-tools-version: 6.4

import PackageDescription

/// The Island shell (ADR 0016 §1): the notch-rect tracking window, the Island panel that
/// is ordered out whenever nothing shows, and the views that host each module's content.
/// It draws and reports; NotchCore decides and the app glue in Thaw/Notch supplies inputs.
let package = Package(
    name: "NotchIsland",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(name: "NotchIsland", targets: ["NotchIsland"]),
    ],
    dependencies: [
        .package(path: "../NotchCore"),
        .package(url: "https://github.com/thaw-app/ThawUI", exact: "2.2.1"),
    ],
    targets: [
        .target(
            name: "NotchIsland",
            dependencies: [
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "NotchIslandTests",
            dependencies: [
                "NotchIsland",
                .product(name: "NotchModuleTestSupport", package: "NotchCore"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
