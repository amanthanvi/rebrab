//
//  WeatherCode.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The kinds of precipitation a forecast-based alert is about. They are not official warnings.
public enum WeatherAlertCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case rain
    case snow
    case ice

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rain: String(localized: "Rain")
        case .snow: String(localized: "Snow")
        case .ice: String(localized: "Icy conditions")
        }
    }
}

/// What a weather code says about precipitation. Unknown never counts as dry.
public enum WeatherPrecipitation: Equatable, Sendable {
    case unknown
    case none
    case category(WeatherAlertCategory)
}

/// The WMO weather codes Open-Meteo reports (https://open-meteo.com/en/docs). A code outside this list is not one of these,
/// and reads as unknown weather, never as a dry one.
public enum WeatherCode: Int, CaseIterable, Sendable {
    case clearSky = 0
    case mainlyClear = 1
    case partlyCloudy = 2
    case overcast = 3
    case fog = 45
    case rimeFog = 48
    case lightDrizzle = 51
    case moderateDrizzle = 53
    case denseDrizzle = 55
    case lightFreezingDrizzle = 56
    case denseFreezingDrizzle = 57
    case slightRain = 61
    case moderateRain = 63
    case heavyRain = 65
    case lightFreezingRain = 66
    case heavyFreezingRain = 67
    case slightSnow = 71
    case moderateSnow = 73
    case heavySnow = 75
    case snowGrains = 77
    case slightRainShowers = 80
    case moderateRainShowers = 81
    case violentRainShowers = 82
    case slightSnowShowers = 85
    case heavySnowShowers = 86
    case thunderstorm = 95
    case thunderstormSlightHail = 96
    case thunderstormHeavyHail = 99

    /// Ice covers freezing precipitation, rime fog and hail (which an alert calls hail, not ice). A plain thunderstorm doesn't
    /// say which kind of precipitation it brings; it is counted as rain, the likeliest.
    public var precipitation: WeatherPrecipitation {
        switch self {
        case .clearSky, .mainlyClear, .partlyCloudy, .overcast, .fog:
            .none
        case .lightDrizzle, .moderateDrizzle, .denseDrizzle, .slightRain, .moderateRain, .heavyRain,
             .slightRainShowers, .moderateRainShowers, .violentRainShowers:
            .category(.rain)
        case .slightSnow, .moderateSnow, .heavySnow, .snowGrains, .slightSnowShowers, .heavySnowShowers:
            .category(.snow)
        case .rimeFog, .lightFreezingDrizzle, .denseFreezingDrizzle, .lightFreezingRain, .heavyFreezingRain,
             .thunderstormSlightHail, .thunderstormHeavyHail:
            .category(.ice)
        case .thunderstorm:
            .category(.rain)
        }
    }

    /// Whether this is hail, which an alert names as such.
    public var isHail: Bool {
        self == .thunderstormSlightHail || self == .thunderstormHeavyHail
    }

    public var title: String {
        switch self {
        case .clearSky: String(localized: "Weather.ClearSky", defaultValue: "Clear")
        case .mainlyClear: String(localized: "Mostly clear")
        case .partlyCloudy: String(localized: "Partly cloudy")
        case .overcast: String(localized: "Overcast")
        case .fog: String(localized: "Fog")
        case .rimeFog: String(localized: "Freezing fog")
        case .lightDrizzle: String(localized: "Light drizzle")
        case .moderateDrizzle: String(localized: "Drizzle")
        case .denseDrizzle: String(localized: "Heavy drizzle")
        case .lightFreezingDrizzle: String(localized: "Light freezing drizzle")
        case .denseFreezingDrizzle: String(localized: "Freezing drizzle")
        case .slightRain: String(localized: "Light rain")
        case .moderateRain: String(localized: "Rain")
        case .heavyRain: String(localized: "Heavy rain")
        case .lightFreezingRain: String(localized: "Light freezing rain")
        case .heavyFreezingRain: String(localized: "Freezing rain")
        case .slightSnow: String(localized: "Light snow")
        case .moderateSnow: String(localized: "Snow")
        case .heavySnow: String(localized: "Heavy snow")
        case .snowGrains: String(localized: "Snow grains")
        case .slightRainShowers: String(localized: "Light showers")
        case .moderateRainShowers: String(localized: "Showers")
        case .violentRainShowers: String(localized: "Heavy showers")
        case .slightSnowShowers: String(localized: "Light snow showers")
        case .heavySnowShowers: String(localized: "Heavy snow showers")
        case .thunderstorm: String(localized: "Thunderstorm")
        case .thunderstormSlightHail: String(localized: "Thunderstorm with hail")
        case .thunderstormHeavyHail: String(localized: "Thunderstorm with heavy hail")
        }
    }

    /// An SF Symbol for the code, by day or by night.
    public func symbol(isDay: Bool) -> String {
        switch self {
        case .clearSky, .mainlyClear, .partlyCloudy: skySymbol(isDay: isDay)
        case .overcast: "cloud.fill"
        case .fog, .rimeFog: "cloud.fog.fill"
        case .lightDrizzle, .moderateDrizzle, .denseDrizzle: "cloud.drizzle.fill"
        case .lightFreezingDrizzle, .denseFreezingDrizzle, .lightFreezingRain, .heavyFreezingRain: "cloud.sleet.fill"
        case .slightRain, .moderateRain, .slightRainShowers, .moderateRainShowers: "cloud.rain.fill"
        case .heavyRain, .violentRainShowers: "cloud.heavyrain.fill"
        case .slightSnow, .moderateSnow, .heavySnow, .snowGrains, .slightSnowShowers, .heavySnowShowers: "cloud.snow.fill"
        case .thunderstorm: "cloud.bolt.fill"
        case .thunderstormSlightHail, .thunderstormHeavyHail: "cloud.bolt.rain.fill"
        }
    }

    private func skySymbol(isDay: Bool) -> String {
        switch (self, isDay) {
        case (.clearSky, true), (.mainlyClear, true): "sun.max.fill"
        case (.clearSky, false): "moon.stars.fill"
        case (.mainlyClear, false): "moon.fill"
        case (_, true): "cloud.sun.fill"
        case (_, false): "cloud.moon.fill"
        }
    }
}

extension WeatherCode? {
    /// A missing or unknown code is unknown weather: not dry, and not a category.
    var precipitation: WeatherPrecipitation {
        self?.precipitation ?? .unknown
    }

    var title: String {
        self?.title ?? String(localized: "Unknown")
    }

    func symbol(isDay: Bool) -> String {
        self?.symbol(isDay: isDay) ?? "questionmark.circle"
    }
}
