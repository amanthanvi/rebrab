//
//  WeatherFixture.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

#if DEBUG
    import Foundation

    /// A Debug-only forecast with a chosen kind of precipitation coming in two hours, so a live check can see a
    /// forecast-based alert without waiting for weather. Started with `-RebrabWeatherFixture rain|snow|ice`. It makes no request
    /// and is not compiled into a Release build.
    @MainActor
    struct WeatherFixtureSource: WeatherDataSource {
        let category: WeatherAlertCategory

        init?(arguments: [String]) {
            guard let index = arguments.firstIndex(of: "-RebrabWeatherFixture"), index + 1 < arguments.count,
                  let category = WeatherAlertCategory(rawValue: arguments[index + 1])
            else { return nil }
            self.category = category
        }

        var isAvailable: Bool { true }

        func forecast(for _: WeatherCoordinate, now: Date) async throws -> WeatherReport {
            Self.report(expecting: category, now: now)
        }

        func search(_ query: String) async throws -> [WeatherPlace] {
            guard let coordinate = WeatherCoordinate(latitude: 47.3769, longitude: 8.5417), !query.isEmpty else { return [] }
            return [WeatherPlace(name: "Fixture City", detail: "Nowhere", coordinate: coordinate)]
        }

        static func report(expecting category: WeatherAlertCategory, now: Date) -> WeatherReport {
            let code: WeatherCode = switch category {
            case .rain: .moderateRain
            case .snow: .moderateSnow
            case .ice: .lightFreezingRain
            }
            let hourStart = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
            let hours = (0 ..< 24).map { offset in
                WeatherReport.Hour(
                    time: hourStart.addingTimeInterval(TimeInterval(offset) * 3600),
                    temperature: 8,
                    code: offset >= 2 ? code : .partlyCloudy,
                    precipitationChance: offset >= 2 ? 80 : 10
                )
            }
            return WeatherReport(
                fetchedAt: now,
                utcOffset: 0,
                timeZoneIdentifier: nil,
                current: .init(
                    time: now,
                    temperature: 8,
                    apparentTemperature: 6,
                    humidity: 70,
                    code: .partlyCloudy,
                    isDay: true,
                    windSpeed: 12,
                    windDirection: 220,
                    pressure: 1012,
                    cloudCover: 40,
                    uvIndex: 2
                ),
                hourly: hours,
                daily: []
            )
        }
    }
#endif
