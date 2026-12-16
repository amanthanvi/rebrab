// swift-tools-version: 6.4

import PackageDescription

/// The Agents module: coding agent session status from Rebrab's own hooks (ADR 0016 §3b).
///
/// `rebrab-agent-hook` is the helper the agents' hooks run; it never links NotchCore or ThawUI.
let package = Package(
    name: "NotchAgents",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(name: "NotchAgents", targets: ["NotchAgents"]),
        .executable(name: "rebrab-agent-hook", targets: ["RebrabAgentHook"]),
    ],
    dependencies: [
        .package(path: "../NotchCore"),
        .package(url: "https://github.com/thaw-app/ThawUI", exact: "1.5.3"),
    ],
    targets: [
        .target(name: "AgentHookProtocol", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(
            name: "NotchAgents",
            dependencies: [
                "AgentHookProtocol",
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "RebrabAgentHook",
            dependencies: ["AgentHookProtocol"],
            swiftSettings: [.swiftLanguageMode(.v6)],
            // Agents launch the embedded helper directly. Xcode puts its shared protocol in Contents/Frameworks.
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(
            name: "NotchAgentsTests",
            dependencies: [
                "AgentHookProtocol",
                "NotchAgents",
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "NotchModuleTestSupport", package: "NotchCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
