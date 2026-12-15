// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "RebrabCtlProtocol",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RebrabCtlProtocol", targets: ["RebrabCtlProtocol"]),
    ],
    targets: [
        .target(name: "RebrabCtlProtocol"),
        .testTarget(name: "RebrabCtlProtocolTests", dependencies: ["RebrabCtlProtocol"]),
    ]
)
