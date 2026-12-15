// swift-tools-version: 6.4

import PackageDescription

/// The notch suite's pure core: activities, the arbiter, the activity store, the
/// Island's geometry and state machine, and safe-mode bookkeeping. See ADR 0016 §2 and §7.
///
/// `NotchCore` imports no AppKit or SwiftUI and holds no app state: the shell and the app
/// glue supply every input. `NotchCoreUI` adds the NotchModule interface every module
/// implements, whose views need SwiftUI, and re-exports `NotchCore`.
/// `NotchModuleTestSupport` is for module packages' tests only; the app never links it.
let package = Package(
    name: "NotchCore",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(name: "NotchCore", targets: ["NotchCore"]),
        .library(name: "NotchCoreUI", targets: ["NotchCoreUI"]),
        .library(name: "NotchModuleTestSupport", targets: ["NotchModuleTestSupport"]),
    ],
    targets: [
        .target(
            name: "NotchCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "NotchCoreUI",
            dependencies: ["NotchCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "NotchModuleTestSupport",
            dependencies: ["NotchCoreUI"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "NotchCoreTests",
            dependencies: ["NotchCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "NotchCoreUITests",
            dependencies: ["NotchCoreUI", "NotchModuleTestSupport"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
