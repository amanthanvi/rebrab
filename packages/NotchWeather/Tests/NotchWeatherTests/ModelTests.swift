//
//  ModelTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchWeather
import Testing

@Suite("Coordinates are rounded to 2 decimals before anything uses them")
struct CoordinateTests {
    @Test("Rounding happens in the initializer, to the nearest hundredth")
    func rounds() throws {
        let coordinate = try #require(WeatherCoordinate(latitude: 47.376888, longitude: 8.541694))
        #expect(coordinate.latitude == 47.38)
        #expect(coordinate.longitude == 8.54)
        let south = try #require(WeatherCoordinate(latitude: -33.8688, longitude: 151.2093))
        #expect(south.latitude == -33.87)
        #expect(south.longitude == 151.21)
    }

    @Test("A request prints exactly two decimals, and a tiny negative reads as 0.00, not -0.00")
    func queryText() throws {
        #expect(try #require(WeatherCoordinate(latitude: 47, longitude: 8)).latitudeQuery == "47.00")
        let nearZero = try #require(WeatherCoordinate(latitude: -0.001, longitude: -0.004))
        #expect(nearZero.latitudeQuery == "0.00")
        #expect(nearZero.longitudeQuery == "0.00")
    }

    @Test("A position that isn't on Earth is refused", arguments: [
        (Double.nan, 0.0), (0.0, Double.infinity), (91.0, 0.0), (-90.5, 10.0), (0.0, 180.5), (0.0, -181.0),
    ])
    func refuses(latitude: Double, longitude: Double) {
        #expect(WeatherCoordinate(latitude: latitude, longitude: longitude) == nil)
    }

    @Test("A stored place with a finer position is read back rounded")
    func decodingRounds() throws {
        let json = #"{"name":"Zurich","detail":"","coordinate":{"latitude":47.376888,"longitude":8.541694},"isCurrentLocation":false}"#
        let place = try JSONDecoder().decode(WeatherPlace.self, from: Data(json.utf8))
        #expect(place.coordinate.latitude == 47.38)
        #expect(place.coordinate.longitude == 8.54)
        let encoded = String(decoding: try JSONEncoder().encode(place), as: UTF8.self)
        #expect(!encoded.contains("47.376888"))
    }

    @Test("A stored place that isn't on Earth fails to decode")
    func decodingRefuses() {
        let json = #"{"name":"X","detail":"","coordinate":{"latitude":123,"longitude":8},"isCurrentLocation":false}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(WeatherPlace.self, from: Data(json.utf8)) }
    }
}

@Suite("Weather codes")
struct WeatherCodeTests {
    @Test("Every code has a title and a symbol, and the precipitation groups are as documented")
    func table() {
        for code in WeatherCode.allCases {
            #expect(!code.title.isEmpty)
            #expect(!code.symbol(isDay: true).isEmpty)
            #expect(!code.symbol(isDay: false).isEmpty)
        }
        #expect(WeatherCode.slightRain.precipitation == .category(.rain))
        #expect(WeatherCode.violentRainShowers.precipitation == .category(.rain))
        #expect(WeatherCode.heavySnow.precipitation == .category(.snow))
        #expect(WeatherCode.lightFreezingRain.precipitation == .category(.ice))
        #expect(WeatherCode.rimeFog.precipitation == .category(.ice))
        #expect(WeatherCode.thunderstormHeavyHail.precipitation == .category(.ice))
        #expect(WeatherCode.clearSky.precipitation == .none)
        #expect(WeatherCode.fog.precipitation == .none)
    }

    @Test("A missing or unlisted code is unknown, never dry; a plain thunderstorm counts as rain")
    func unknownIsNotDry() {
        #expect(WeatherCode.thunderstorm.precipitation == .category(.rain))
        let missing: WeatherCode? = nil
        #expect(missing.precipitation == .unknown)
        #expect(WeatherCode(rawValue: 12345) == nil)
        #expect(missing.title == "Unknown")
    }
}

@Suite("The moon's phase")
struct MoonPhaseTests {
    @Test("The reference new moon is new, and half a month later it is full")
    func newAndFull() {
        let new = MoonPhase(at: MoonPhase.referenceNewMoon)
        #expect(new.name == .newMoon)
        #expect(new.illumination < 0.001)
        let full = MoonPhase(at: MoonPhase.referenceNewMoon.addingTimeInterval(MoonPhase.synodicMonth / 2 * 86400))
        #expect(full.name == .fullMoon)
        #expect(full.illumination > 0.999)
    }

    @Test("A real full moon (2026-11-24) and a real new moon (2026-12-09) read as such")
    func realDates() {
        // 2026-11-24 14:53 UTC and 2026-12-09 23:52 UTC. The mean month is within a day of the true one.
        #expect(MoonPhase(at: Date(timeIntervalSince1970: 1_795_618_380)).illumination > 0.97)
        #expect(MoonPhase(at: Date(timeIntervalSince1970: 1_796_860_320)).illumination < 0.05)
    }

    @Test("The quarters are half lit and waxing comes before waning")
    func quarters() {
        let month = MoonPhase.synodicMonth * 86400
        let first = MoonPhase(at: MoonPhase.referenceNewMoon.addingTimeInterval(month / 4))
        let last = MoonPhase(at: MoonPhase.referenceNewMoon.addingTimeInterval(month * 3 / 4))
        #expect(first.name == .firstQuarter)
        #expect(abs(first.illumination - 0.5) < 0.01)
        #expect(last.name == .lastQuarter)
        #expect(MoonPhase(at: MoonPhase.referenceNewMoon.addingTimeInterval(month / 8)).name == .waxingCrescent)
        #expect(MoonPhase(at: MoonPhase.referenceNewMoon.addingTimeInterval(month * 5 / 8)).name == .waningGibbous)
    }

    @Test("A date before the reference still has a phase in range")
    func beforeReference() {
        let phase = MoonPhase(at: Date(timeIntervalSince1970: 0))
        #expect(phase.age >= 0 && phase.age < MoonPhase.synodicMonth)
        #expect((0 ... 1).contains(phase.illumination))
    }
}

@Suite("Reading Open-Meteo's answers")
struct ParserTests {
    @Test("A forecast answer gives the current conditions, the hours and the days")
    func forecast() throws {
        let report = try OpenMeteoParser.forecast(from: Data(Fixtures.forecastJSON.utf8), fetchedAt: now0)
        #expect(report.fetchedAt == now0)
        #expect(report.utcOffset == 3600)
        #expect(report.current.temperature == 9.4)
        #expect(report.current.apparentTemperature == 7.1)
        #expect(report.current.humidity == 81)
        #expect(report.current.code == .overcast)
        #expect(report.current.isDay)
        #expect(report.current.windSpeed == 14.2)
        #expect(report.current.pressure == 1011.2)
        #expect(report.current.cloudCover == 100)
        #expect(report.current.uvIndex == 1.2)
        #expect(report.current.time == now0)
        #expect(report.hourly.count == 3)
        #expect(report.hourly[1].code == .slightRain)
        #expect(report.hourly[1].precipitationChance == 70)
        #expect(report.daily.count == 2)
        #expect(report.daily[0].high == 10.1)
        #expect(report.daily[0].sunrise == Date(timeIntervalSince1970: 1_795_589_160))
        #expect(report.daily[0].sunset == Date(timeIntervalSince1970: 1_795_620_720))
        #expect(report.daily[1].uvIndexMax == 1.3)
    }

    @Test("A null, a missing value and a code outside the table become nil, never a wrong value")
    func gaps() throws {
        let report = try OpenMeteoParser.forecast(from: Data(Fixtures.forecastJSON.utf8), fetchedAt: now0)
        #expect(report.hourly[2].temperature == nil)
        #expect(report.hourly[2].code == nil, "code 12345 isn't one of Open-Meteo's")
        #expect(report.hourly[2].precipitationChance == nil)
        #expect(report.daily[1].low == nil)
    }

    @Test("An answer with no current temperature or time isn't a forecast")
    func malformed() {
        #expect(throws: WeatherFailure.malformed) { try OpenMeteoParser.forecast(from: Data("{}".utf8), fetchedAt: now0) }
        #expect(throws: WeatherFailure.malformed) { try OpenMeteoParser.forecast(from: Data("nope".utf8), fetchedAt: now0) }
        #expect(throws: WeatherFailure.malformed) { try OpenMeteoParser.forecast(from: Data(#"{"current":{"time":1}}"#.utf8), fetchedAt: now0) }
        #expect(throws: WeatherFailure.malformed) { try OpenMeteoParser.forecast(from: Data(#"{"current":{"temperature_2m":1}}"#.utf8), fetchedAt: now0) }
    }

    @Test("Percentages are clamped, and an offset that can't be a time zone is ignored")
    func clamps() throws {
        let json = #"{"utc_offset_seconds": 9999999, "current": {"time": 1795609800, "temperature_2m": 1, "relative_humidity_2m": 140, "cloud_cover": -5}}"#
        let report = try OpenMeteoParser.forecast(from: Data(json.utf8), fetchedAt: now0)
        #expect(report.current.humidity == 100)
        #expect(report.current.cloudCover == 0)
        #expect(report.utcOffset == 0)
    }

    @Test("Only the next 48 hours are kept")
    func hourlyLimit() throws {
        let times = (0 ..< 240).map { 1_795_608_000 + $0 * 3600 }.map(String.init).joined(separator: ",")
        let json = #"{"current": {"time": 1795609800, "temperature_2m": 1}, "hourly": {"time": [\#(times)]}}"#
        let report = try OpenMeteoParser.forecast(from: Data(json.utf8), fetchedAt: now0)
        #expect(report.hourly.count == OpenMeteoParser.hourlyLimit)
    }

    @Test("Geocoding results are rounded, named, and the unusable ones dropped")
    func places() throws {
        let places = try OpenMeteoParser.places(from: Data(Fixtures.geocodingJSON.utf8))
        #expect(places.count == 2, "an empty name and a latitude of 91 are dropped")
        #expect(places[0].name == "Zürich")
        #expect(places[0].detail == "Zurich, Switzerland")
        #expect(places[0].coordinate.latitude == 47.37)
        #expect(places[0].coordinate.longitude == 8.55)
        #expect(places[1].coordinate.longitude == -81.5)
        #expect(places[1].displayName == "Zurich, Ontario, Canada")
    }

    @Test("A search with no results is no match, and a body that isn't JSON is malformed")
    func noResults() throws {
        #expect(try OpenMeteoParser.places(from: Data(#"{"generationtime_ms": 0.2}"#.utf8)).isEmpty)
        #expect(throws: WeatherFailure.malformed) { try OpenMeteoParser.places(from: Data("<html>".utf8)) }
    }
}
