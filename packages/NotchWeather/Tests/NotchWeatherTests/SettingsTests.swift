//
//  SettingsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import NotchModuleTestSupport
@testable import NotchWeather
import Testing

@MainActor
@Suite("Settings are kept in the module's own defaults, and a stored place stays rounded")
struct SettingsTests {
    @Test("Every setting round-trips through the defaults, one key at a time")
    func roundTrip() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        var written = WeatherSettings()
        written.unit = .fahrenheit
        written.home = zurich
        written.away = oslo
        written.activeSlot = .away
        written.showsFeelsLike = false
        written.showsPressure = true
        written.showsCloudCover = true
        written.showsMoon = false
        written.alertsIce = false
        written.postsForecastNotifications = true
        written.alertBannerSeconds = 5
        for setting in WeatherSetting.allCases { written.save(setting, to: recorder.context.defaults) }
        let read = WeatherSettings(reading: recorder.context.defaults)
        #expect(read == written)
        #expect(read.activePlace == oslo)
        #expect(!read.alertPolicy.ice && read.alertPolicy.rain)
    }

    @Test("Nothing stored reads as the defaults, with no place")
    func defaults() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        let read = WeatherSettings(reading: recorder.context.defaults)
        #expect(read.home == nil && read.away == nil)
        #expect(read.activePlace == nil)
        #expect(!read.postsForecastNotifications)
        #expect(!WeatherModule.profileKeys.contains(WeatherSetting.postsForecastNotifications.rawValue))
        #expect(read.showsFeelsLike && read.showsHumidity && read.showsWind && !read.showsPressure)
        #expect(read.alertPolicy == WeatherAlertPolicy())
    }

    @Test("A place stored with a finer position, as if edited by hand, reads back rounded, and one off the Earth reads as none")
    func storedPlaceIsRounded() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        let fine = #"{"name":"Zurich","detail":"","coordinate":{"latitude":47.376888,"longitude":8.541694},"isCurrentLocation":false}"#
        recorder.context.defaults.set(Data(fine.utf8), forKey: WeatherSetting.home.rawValue)
        let bad = #"{"name":"X","detail":"","coordinate":{"latitude":400,"longitude":8},"isCurrentLocation":false}"#
        recorder.context.defaults.set(Data(bad.utf8), forKey: WeatherSetting.away.rawValue)
        let read = WeatherSettings(reading: recorder.context.defaults)
        #expect(read.home?.coordinate.latitude == 47.38)
        #expect(read.home?.coordinate.longitude == 8.54)
        #expect(read.away == nil)
    }

    @Test("Clearing a place removes its key")
    func clearing() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        var settings = WeatherSettings()
        settings.home = zurich
        settings.save(.home, to: recorder.context.defaults)
        #expect(recorder.context.defaults.data(forKey: WeatherSetting.home.rawValue) != nil)
        settings.home = nil
        settings.save(.home, to: recorder.context.defaults)
        #expect(recorder.context.defaults.data(forKey: WeatherSetting.home.rawValue) == nil)
    }

    @Test("The unit follows the Mac's measurement system until chosen")
    func unitDefault() {
        #expect(WeatherUnit.systemDefault(locale: Locale(identifier: "en_US")) == .fahrenheit)
        #expect(WeatherUnit.systemDefault(locale: Locale(identifier: "de_CH")) == .celsius)
        #expect(WeatherUnit.celsius.windSymbol == "km/h" && WeatherUnit.fahrenheit.windSymbol == "mph")
        #expect(WeatherUnit.celsius.pressureText(hectopascals: 1011.2) == "1011 hPa")
        #expect(WeatherUnit.fahrenheit.pressureText(hectopascals: 1013.25) == "29.92 inHg")
    }
}

@Suite("What is stored keeps its spelling")
struct StoredSpellingTests {
    @Test("The raw values of the stored enums and the settings keys are pinned: renaming a case must not change what is on disk")
    func pinned() {
        #expect(WeatherSetting.allCases.map(\.rawValue) == [
            "unit", "home", "away", "activeSlot", "showsFeelsLike", "showsHumidity", "showsPrecipitationChance", "showsUV", "showsWind",
            "showsPressure", "showsCloudCover", "showsMoon", "showsSun", "alertsRain", "alertsSnow", "alertsIce",
            "postsForecastNotifications", "alertBannerSeconds",
        ])
        #expect(WeatherUnit.allCases.map(\.rawValue) == ["celsius", "fahrenheit"])
        #expect(WeatherSlot.allCases.map(\.rawValue) == ["home", "away"])
        #expect(WeatherAlertCategory.allCases.map(\.rawValue) == ["rain", "snow", "ice"])
    }
}

@Suite("How values are written, and what a bad value does")
struct TextTests {
    @Test("Temperatures round to whole degrees, and a value no real measurement has shows as 0 instead of trapping")
    func whole() {
        #expect(WeatherText.temperature(9.4, unit: .celsius) == "9°")
        #expect(WeatherText.temperature(-0.4, unit: .celsius) == "0°")
        #expect(WeatherText.temperature(21.5, unit: .celsius) == "22°")
        #expect(WeatherText.temperature(.infinity, unit: .celsius) == "0°")
        #expect(WeatherText.temperature(.nan, unit: .celsius) == "0°")
        #expect(WeatherText.temperature(1e300, unit: .celsius) == "0°")
        #expect(WeatherText.uv(1e300) == "0 (Low)")
    }

    @Test("Wind has a unit and a compass name; the UV index has a level")
    func windAndUV() throws {
        let report = try OpenMeteoParser.forecast(from: Data(Fixtures.forecastJSON.utf8), fetchedAt: now0)
        #expect(WeatherText.wind(report.current, unit: .celsius) == "14 km/h W")
        #expect(WeatherText.wind(report.current, unit: .fahrenheit) == "9 mph W")
        #expect(WeatherText.compass(0) == "N" && WeatherText.compass(359) == "N" && WeatherText.compass(90) == "E" && WeatherText.compass(-90) == "W")
        #expect(WeatherText.uv(1.2) == "1 (Low)" && WeatherText.uv(7) == "7 (High)" && WeatherText.uv(12) == "12 (Extreme)")
    }

    @Test("Values from a server too large to be real, and times outside any real range, are dropped by the parser")
    func parserBounds() throws {
        let json = #"{"utc_offset_seconds": 0, "current": {"time": 1795609800, "temperature_2m": 1e300, "relative_humidity_2m": 50}}"#
        #expect(throws: WeatherFailure.malformed) { try OpenMeteoParser.forecast(from: Data(json.utf8), fetchedAt: now0) }
        let huge = #"{"current": {"time": 1795609800, "temperature_2m": 5, "wind_speed_10m": 1e30, "pressure_msl": -1e30}, "hourly": {"time": [1e300, 1795609800], "temperature_2m": [1, 2]}, "daily": {"time": [1e300], "sunrise": [1e300]}}"#
        let report = try OpenMeteoParser.forecast(from: Data(huge.utf8), fetchedAt: now0)
        #expect(report.current.windSpeed == nil)
        #expect(report.current.pressure == nil)
        #expect(report.hourly.count == 1, "the impossible time is dropped")
        #expect(report.daily.isEmpty)
        let farFuture = #"{"current": {"time": 1e12, "temperature_2m": 5}}"#
        #expect(throws: WeatherFailure.malformed) { try OpenMeteoParser.forecast(from: Data(farFuture.utf8), fetchedAt: now0) }
        // An alert's id never traps on a time that is out of range.
        let alert = WeatherAlert(category: .rain, expectedAt: Date(timeIntervalSince1970: 1e300), code: .slightRain)
        #expect(!alert.id.isEmpty)
    }
}
