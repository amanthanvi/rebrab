// swift-tools-version: 6.4

import PackageDescription

let strict: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "MenuBarControl",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "MenuBarControlCore", targets: ["MenuBarControlCore"]),
        .library(name: "MenuBarControl", targets: ["MenuBarControl"]),
        .executable(name: "rebrabctl-mechanism", targets: ["rebrabctl-mechanism"]),
    ],
    targets: [
        // Pure logic: identity, position planner, trackedApplications codec, journal, item resolution.
        // No AppKit, no private API, no live system access.
        .target(name: "MenuBarControlCore", swiftSettings: strict),
        // System adapters: container preferences, grants, AX reader, assessment mode, ⌘-drag.
        .target(name: "MenuBarControl", dependencies: ["MenuBarControlCore"], swiftSettings: strict),
        .executableTarget(
            name: "rebrabctl-mechanism",
            dependencies: ["MenuBarControl", "MenuBarControlCore"],
            swiftSettings: strict,
            linkerSettings: [
                // Embed an Info.plist so the bare binary has a bundle identity for its security-scoped bookmarks.
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", "Support/Info.plist"]),
            ]
        ),
        .testTarget(
            name: "MenuBarControlCoreTests",
            dependencies: ["MenuBarControlCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "MenuBarControlTests",
            dependencies: ["MenuBarControl", "MenuBarControlCore"],
            swiftSettings: strict
        ),
    ]
)
