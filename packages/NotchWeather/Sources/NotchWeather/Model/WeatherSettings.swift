//
//  WeatherSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// The settings Weather keeps, in the module's own defaults. Each key is written only when that setting changes.
public enum WeatherSetting: String, CaseIterable, Sendable {
    case unit
    case home
    case away
    case activeSlot
    case showsFeelsLike
    case showsHumidity
    case showsPrecipitationChance
    case showsUV
    case showsWind
    case showsPressure
    case showsCloudCover
    case showsMoon
    case showsSun
    case alertsRain
    case alertsSnow
    case alertsIce
    case postsForecastNotifications
    /// How long an alert shows as a banner, in seconds (NS-SURF-026).
    case alertBannerSeconds
}

public struct WeatherSettings: Equatable, Sendable {
    public var unit: WeatherUnit = .systemDefault()
    public var home: WeatherPlace?
    public var away: WeatherPlace?
    public var activeSlot: WeatherSlot = .home
    public var showsFeelsLike = true
    public var showsHumidity = true
    public var showsPrecipitationChance = true
    public var showsUV = true
    public var showsWind = true
    public var showsPressure = false
    public var showsCloudCover = false
    public var showsMoon = true
    public var showsSun = true
    public var alertsRain = true
    public var alertsSnow = true
    public var alertsIce = true
    public var postsForecastNotifications = false
    public var alertBannerSeconds = WeatherSettings.defaultAlertBannerSeconds

    /// Bartender's length for the weather banner.
    public static let defaultAlertBannerSeconds: TimeInterval = 20

    public init() {}

    /// The place the weather is read for now.
    public var activePlace: WeatherPlace? {
        place(in: activeSlot)
    }

    public func place(in slot: WeatherSlot) -> WeatherPlace? {
        slot == .home ? home : away
    }

    public mutating func setPlace(_ place: WeatherPlace?, in slot: WeatherSlot) {
        if slot == .home { home = place } else { away = place }
    }

    public var alertPolicy: WeatherAlertPolicy {
        WeatherAlertPolicy(rain: alertsRain, snow: alertsSnow, ice: alertsIce)
    }

    /// The on-off settings, each by its key and the property it holds.
    static var toggles: [(setting: WeatherSetting, path: WritableKeyPath<WeatherSettings, Bool>)] {
        [
        (.showsFeelsLike, \.showsFeelsLike), (.showsHumidity, \.showsHumidity), (.showsPrecipitationChance, \.showsPrecipitationChance),
        (.showsUV, \.showsUV), (.showsWind, \.showsWind), (.showsPressure, \.showsPressure), (.showsCloudCover, \.showsCloudCover),
        (.showsMoon, \.showsMoon), (.showsSun, \.showsSun), (.alertsRain, \.alertsRain), (.alertsSnow, \.alertsSnow), (.alertsIce, \.alertsIce),
        (.postsForecastNotifications, \.postsForecastNotifications),
        ]
    }

    @MainActor
    public init(reading defaults: NotchDefaults) {
        if let raw = defaults.string(forKey: WeatherSetting.unit.rawValue), let unit = WeatherUnit(rawValue: raw) { self.unit = unit }
        home = Self.place(defaults.data(forKey: WeatherSetting.home.rawValue))
        away = Self.place(defaults.data(forKey: WeatherSetting.away.rawValue))
        if let raw = defaults.string(forKey: WeatherSetting.activeSlot.rawValue), let slot = WeatherSlot(rawValue: raw) { activeSlot = slot }
        for (setting, path) in Self.toggles {
            self[keyPath: path] = defaults.bool(forKey: setting.rawValue, default: self[keyPath: path])
        }
        alertBannerSeconds = NotchBannerDuration.valid(
            defaults.object(forKey: WeatherSetting.alertBannerSeconds.rawValue),
            fallback: Self.defaultAlertBannerSeconds
        )
    }

    /// A stored place, read back through the rounding initializer, so even a file edited by hand can't hold a finer position.
    private static func place(_ data: Data?) -> WeatherPlace? {
        data.flatMap { try? JSONDecoder().decode(WeatherPlace.self, from: $0) }
    }

    /// Writes one setting.
    @MainActor
    public func save(_ setting: WeatherSetting, to defaults: NotchDefaults) {
        let key = setting.rawValue
        if let toggle = Self.toggles.first(where: { $0.setting == setting }) {
            defaults.set(self[keyPath: toggle.path], forKey: key)
            return
        }
        switch setting {
        case .unit: defaults.set(unit.rawValue, forKey: key)
        case .home: savePlace(home, key: key, to: defaults)
        case .away: savePlace(away, key: key, to: defaults)
        case .activeSlot: defaults.set(activeSlot.rawValue, forKey: key)
        case .alertBannerSeconds: defaults.set(alertBannerSeconds, forKey: key)
        default: break
        }
    }

    @MainActor
    private func savePlace(_ place: WeatherPlace?, key: String, to defaults: NotchDefaults) {
        if let place, let data = try? JSONEncoder().encode(place) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
