// swift-tools-version: 6.4

import PackageDescription

/// The Calendar module: upcoming events and Join links from EventKit (ADR 0016 §3).
let package = Package(
    name: "NotchCalendar",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(name: "NotchCalendar", targets: ["NotchCalendar"]),
    ],
    dependencies: [
        .package(path: "../NotchCore"),
        .package(url: "https://github.com/thaw-app/ThawUI", exact: "2.2.1"),
    ],
    targets: [
        .target(
            name: "NotchCalendar",
            dependencies: [
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "NotchCalendarTests",
            dependencies: [
                "NotchCalendar",
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "NotchModuleTestSupport", package: "NotchCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
