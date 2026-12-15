// swift-tools-version: 6.4

import PackageDescription

/// The Weather module: Open-Meteo forecasts and forecast-based alerts (ADR 0016 §3).
let package = Package(
    name: "NotchWeather",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(name: "NotchWeather", targets: ["NotchWeather"]),
    ],
    dependencies: [
        .package(path: "../NotchCore"),
        .package(url: "https://github.com/thaw-app/ThawUI", exact: "1.5.3"),
    ],
    targets: [
        .target(
            name: "NotchWeather",
            dependencies: [
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "ThawUI", package: "ThawUI"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "NotchWeatherTests",
            dependencies: [
                "NotchWeather",
                .product(name: "NotchCoreUI", package: "NotchCore"),
                .product(name: "NotchModuleTestSupport", package: "NotchCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
