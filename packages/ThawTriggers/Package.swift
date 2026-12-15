// swift-tools-version: 6.4

import PackageDescription

/// The Triggers module: watches battery, power, Wi-Fi, place, time, dates, displays, apps, Focus and scripts,
/// and shows items, opens the hidden section or switches profile, through rebrab:// links.
/// TriggersCore holds what can be tested without a window.
let package = Package(
    name: "ThawTriggers",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .executable(name: "ThawTriggers", targets: ["ThawTriggers"]),
    ],
    dependencies: [
        .package(path: "../ThawModuleKit"),
        .package(url: "https://github.com/thaw-app/ThawUI", exact: "1.5.3"),
    ],
    targets: [
        .target(
            name: "TriggersCore",
            dependencies: [.product(name: "ThawModuleKit", package: "ThawModuleKit")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "ThawTriggers",
            dependencies: [
                "TriggersCore",
                .product(name: "ThawModuleKit", package: "ThawModuleKit"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "TriggersUITests",
            dependencies: [
                "ThawTriggers",
                "TriggersCore",
                .product(name: "ThawModuleTestSupport", package: "ThawModuleKit"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "TriggersCoreTests",
            dependencies: ["TriggersCore", .product(name: "ThawModuleTestSupport", package: "ThawModuleKit")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
