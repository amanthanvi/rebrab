//
//  WidgetWeather.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The editor accepts decimal degrees with a comma or a period. Only rounded coordinates
/// leave the editor, whether for storage or for the service.
struct WeatherPlace: Codable, Equatable, Sendable {
    var latitude = ""
    var longitude = ""

    var rounded: WeatherPlace? {
        guard let north = Self.coordinate(latitude, limit: 90),
              let east = Self.coordinate(longitude, limit: 180) else { return nil }
        return WeatherPlace(latitude: north, longitude: east)
    }

    private static func coordinate(_ text: String, limit: Double) -> String? {
        let decimal = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(decimal), abs(value) <= limit else { return nil }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    func encode(to encoder: Encoder) throws {
        let place = rounded ?? WeatherPlace()
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(place.latitude, forKey: .latitude)
        try fields.encode(place.longitude, forKey: .longitude)
    }
}

struct WeatherSettings: Codable, Equatable, Sendable {
    var place = WeatherPlace()
    var fahrenheit = false
    var symbol = true
    var temperature = true
    var feelsLike = false
    var humidity = false
    var uv = false
    var precipitation = false

    static let interval: TimeInterval = 30 * 60

    /// A single observation supplies all the switches. Changing the units or fields
    /// reuses the last observation without asking the provider again.
    var address: String? {
        guard let rounded = place.rounded, symbol || temperature || feelsLike || humidity || uv || precipitation else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.open-meteo.com"
        parts.path = "/v1/forecast"
        parts.queryItems = [
            URLQueryItem(name: "latitude", value: rounded.latitude),
            URLQueryItem(name: "longitude", value: rounded.longitude),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day,relative_humidity_2m,precipitation,uv_index"),
        ]
        return parts.string
    }
}

/// An in-memory Open-Meteo observation. Validate each measurement independently so that
/// missing UV or an unrecognized condition doesn't discard the temperature.
struct WeatherReading: Decodable, Equatable, Sendable {
    private let temperature: Double?
    private let apparent: Double?
    private let code: Int?
    private let day: Int?
    private let humidity: Double?
    private let precipitation: Double?
    private let uv: Double?

    private enum CodingKeys: String, CodingKey {
        case temperature = "temperature_2m"
        case apparent = "apparent_temperature"
        case code = "weather_code"
        case day = "is_day"
        case humidity = "relative_humidity_2m"
        case precipitation
        case uv = "uv_index"
    }

    static func decode(_ data: Data) -> WeatherReading? {
        struct Report: Decodable {
            let current: WeatherReading
        }
        return try? JSONDecoder().decode(Report.self, from: data).current
    }

    func value(for settings: WeatherSettings) -> FlowValue {
        var values: [FlowValue] = []
        if settings.symbol, let symbol { values.append(.text(symbol)) }
        if settings.temperature, let temperature, abs(temperature) <= 150 {
            values.append(Self.degrees(temperature, fahrenheit: settings.fahrenheit))
        }
        if settings.feelsLike, let apparent, abs(apparent) <= 150 {
            let degrees = Self.degrees(apparent, fahrenheit: settings.fahrenheit)
            values.append(.text(String(localized: "Feels \(degrees.displayText)")))
        }
        if settings.humidity, let humidity, (0 ... 100).contains(humidity) {
            values.append(.number(humidity / 100, .fraction))
        }
        if settings.uv, let uv, (0 ... 100).contains(uv) {
            values.append(.number(uv, .uvIndex))
        }
        if settings.precipitation, let precipitation, (0 ... 10000).contains(precipitation) {
            values.append(.number(precipitation, .millimeters))
        }
        if values.count > 1 { return .text(values.map(\.displayText).joined(separator: " ")) }
        return values.first ?? .none
    }

    private static func degrees(_ celsius: Double, fahrenheit: Bool) -> FlowValue {
        fahrenheit ? .number(celsius * 1.8 + 32, .fahrenheit) : .number(celsius, .celsius)
    }

    /// The current WMO code, as reported by Open-Meteo.
    private var symbol: String? {
        switch code {
        case 0: day == 0 ? "🌙" : "☀️"
        case 1, 2: day == 0 ? "☁️" : "🌤️"
        case 3: "☁️"
        case 45, 48: "🌫️"
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82: "🌧️"
        case 71, 73, 75, 77, 85, 86: "🌨️"
        case 95, 96, 99: "⛈️"
        default: nil
        }
    }
}
