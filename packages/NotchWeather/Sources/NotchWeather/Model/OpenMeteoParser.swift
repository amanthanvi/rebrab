//
//  OpenMeteoParser.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Reads Open-Meteo's forecast and geocoding answers. Pure: the bytes in, a value or a failure out, so each reading is tested
/// from fixture JSON. The request asks for `timeformat=unixtime`, so every time is an unambiguous instant.
enum OpenMeteoParser {
    /// How much of the hourly forecast is kept: the next two days are all an alert or the strip needs.
    static let hourlyLimit = 48
    /// The days kept (the request asks for 10) and the cities listed from a search.
    static let dailyLimit = 16
    static let placeLimit = 8

    // MARK: Forecast

    /// The report in a forecast answer. Fails with `.malformed` unless it has a current temperature and time.
    static func forecast(from data: Data, fetchedAt: Date) throws -> WeatherReport {
        guard let dto = try? JSONDecoder().decode(ForecastDTO.self, from: data),
              let current = dto.current, let time = instant(current.time), let temperature = finite(current.temperature_2m)
        else { throw WeatherFailure.malformed }
        let offset = dto.utc_offset_seconds.flatMap { $0.isFinite && abs($0) <= 86400 ? $0 : nil } ?? 0
        let now = Date(timeIntervalSince1970: time)
        return WeatherReport(
            fetchedAt: fetchedAt,
            utcOffset: offset,
            timeZoneIdentifier: dto.timezone.flatMap { TimeZone(identifier: $0) != nil ? $0 : nil },
            current: .init(
                time: now,
                temperature: temperature,
                apparentTemperature: finite(current.apparent_temperature),
                humidity: percent(current.relative_humidity_2m),
                code: current.weather_code.flatMap(WeatherCode.init(rawValue:)),
                isDay: current.is_day != 0,
                windSpeed: finite(current.wind_speed_10m),
                windDirection: finite(current.wind_direction_10m),
                pressure: finite(current.pressure_msl),
                cloudCover: percent(current.cloud_cover),
                uvIndex: finite(current.uv_index)
            ),
            hourly: hours(dto.hourly),
            daily: days(dto.daily)
        )
    }

    private static func hours(_ hourly: ForecastDTO.Hourly?) -> [WeatherReport.Hour] {
        guard let hourly, let times = hourly.time else { return [] }
        var result: [WeatherReport.Hour] = []
        for (index, time) in times.enumerated() {
            guard let time = instant(time) else { continue }
            result.append(.init(
                time: Date(timeIntervalSince1970: time),
                temperature: finite(value(hourly.temperature_2m, index)),
                code: value(hourly.weather_code, index).flatMap(WeatherCode.init(rawValue:)),
                precipitationChance: percent(value(hourly.precipitation_probability, index))
            ))
        }
        return Array(result.sorted { $0.time < $1.time }.prefix(hourlyLimit))
    }

    private static func days(_ daily: ForecastDTO.Daily?) -> [WeatherReport.Day] {
        guard let daily, let times = daily.time else { return [] }
        var result: [WeatherReport.Day] = []
        for (index, time) in times.prefix(dailyLimit).enumerated() {
            guard let time = instant(time) else { continue }
            result.append(.init(
                date: Date(timeIntervalSince1970: time),
                code: value(daily.weather_code, index).flatMap(WeatherCode.init(rawValue:)),
                high: finite(value(daily.temperature_2m_max, index)),
                low: finite(value(daily.temperature_2m_min, index)),
                precipitationChance: percent(value(daily.precipitation_probability_max, index)),
                sunrise: instant(value(daily.sunrise, index)).map(Date.init(timeIntervalSince1970:)),
                sunset: instant(value(daily.sunset, index)).map(Date.init(timeIntervalSince1970:)),
                uvIndexMax: finite(value(daily.uv_index_max, index))
            ))
        }
        return result.sorted { $0.date < $1.date }
    }

    // MARK: Geocoding

    /// The places in a geocoding answer, with their positions rounded. An answer with no `results` is no match, not an error.
    static func places(from data: Data) throws -> [WeatherPlace] {
        guard let dto = try? JSONDecoder().decode(GeocodingDTO.self, from: data) else { throw WeatherFailure.malformed }
        let places: [WeatherPlace] = (dto.results ?? []).compactMap { result in
            guard let name = result.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let latitude = result.latitude, let longitude = result.longitude,
                  let coordinate = WeatherCoordinate(latitude: latitude, longitude: longitude)
            else { return nil }
            let detail = [result.admin1, result.country]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            return WeatherPlace(name: name, detail: detail, coordinate: coordinate)
        }
        return Array(places.prefix(placeLimit))
    }

    // MARK: Helpers

    private static func value<T>(_ array: [T?]?, _ index: Int) -> T? {
        guard let array, array.indices.contains(index) else { return nil }
        return array[index] ?? nil
    }

    /// The largest magnitude a measurement can have and be believed (temperatures, speeds, pressures and indexes are all far
    /// below it). A larger one is dropped, so nothing downstream can turn it into an out-of-range integer.
    static let largestMeasurement = 10_000.0
    /// The times believed: 1970 up to the year 2200.
    static let timeRange = 0.0 ... 7_258_118_400.0

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite, abs(value) <= largestMeasurement else { return nil }
        return value
    }

    /// An instant in the believed range, else nil.
    private static func instant(_ value: Double?) -> Double? {
        guard let value, value.isFinite, timeRange.contains(value) else { return nil }
        return value
    }

    private static func percent(_ value: Double?) -> Int? {
        guard let value = finite(value) else { return nil }
        return Int(min(max(value, 0), 100).rounded())
    }
}

// MARK: - What Open-Meteo sends

private struct ForecastDTO: Decodable {
    struct Current: Decodable {
        var time: Double?
        var temperature_2m: Double?
        var apparent_temperature: Double?
        var relative_humidity_2m: Double?
        var weather_code: Int?
        var is_day: Int?
        var wind_speed_10m: Double?
        var wind_direction_10m: Double?
        var pressure_msl: Double?
        var cloud_cover: Double?
        var uv_index: Double?
    }

    struct Hourly: Decodable {
        var time: [Double?]?
        var temperature_2m: [Double?]?
        var weather_code: [Int?]?
        var precipitation_probability: [Double?]?
    }

    struct Daily: Decodable {
        var time: [Double?]?
        var weather_code: [Int?]?
        var temperature_2m_max: [Double?]?
        var temperature_2m_min: [Double?]?
        var precipitation_probability_max: [Double?]?
        var sunrise: [Double?]?
        var sunset: [Double?]?
        var uv_index_max: [Double?]?
    }

    var utc_offset_seconds: Double?
    var timezone: String?
    var current: Current?
    var hourly: Hourly?
    var daily: Daily?
}

private struct GeocodingDTO: Decodable {
    struct Result: Decodable {
        var name: String?
        var latitude: Double?
        var longitude: Double?
        var admin1: String?
        var country: String?
    }

    var results: [Result]?
}
