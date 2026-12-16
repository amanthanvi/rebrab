//
//  WeatherReport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Celsius or Fahrenheit (NS-WX-006). The unit also picks the wind speed (km/h or mph) and the pressure (hPa or inHg) the
/// module shows, so one choice reads in one system.
public enum WeatherUnit: String, CaseIterable, Codable, Sendable, Identifiable {
    case celsius
    case fahrenheit

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .celsius: String(localized: "Celsius")
        case .fahrenheit: String(localized: "Fahrenheit")
        }
    }

    /// The default follows the Mac's measurement system: Fahrenheit for the US system only.
    public static func systemDefault(locale: Locale = .current) -> WeatherUnit {
        locale.measurementSystem == .us ? .fahrenheit : .celsius
    }

    var windSymbol: String { self == .celsius ? "km/h" : "mph" }

    /// A temperature as the unit shows it, from Celsius, which is what the forecast is kept in.
    func temperature(fromCelsius value: Double) -> Double {
        self == .celsius ? value : value * 9 / 5 + 32
    }

    /// A wind speed as the unit shows it, from kilometres an hour.
    func windSpeed(fromKilometresPerHour value: Double) -> Double {
        self == .celsius ? value : value * 0.621371
    }

    func pressureText(hectopascals: Double) -> String {
        switch self {
        case .celsius: "\(WeatherText.whole(hectopascals)) hPa"
        case .fahrenheit: String(format: "%.2f inHg", locale: Locale.current, hectopascals * 0.02953)
        }
    }
}

/// What Open-Meteo reported for one place: now, the next hours and the next days. Every optional is a value the response left
/// out or sent as null. Built only by `OpenMeteoParser`.
public struct WeatherReport: Equatable, Sendable {
    public struct Current: Equatable, Sendable {
        public var time: Date
        public var temperature: Double
        public var apparentTemperature: Double?
        public var humidity: Int?
        public var code: WeatherCode?
        public var isDay: Bool
        public var windSpeed: Double?
        public var windDirection: Double?
        public var pressure: Double?
        public var cloudCover: Int?
        public var uvIndex: Double?
    }

    public struct Hour: Equatable, Sendable, Identifiable {
        public var time: Date
        public var temperature: Double?
        public var code: WeatherCode?
        public var precipitationChance: Int?
        public var id: Date { time }
    }

    public struct Day: Equatable, Sendable, Identifiable {
        public var date: Date
        public var code: WeatherCode?
        public var high: Double?
        public var low: Double?
        public var precipitationChance: Int?
        public var sunrise: Date?
        public var sunset: Date?
        public var uvIndexMax: Double?
        public var id: Date { date }
    }

    public var fetchedAt: Date
    /// The place's offset from UTC at the time of the report, the fallback when the answer names no time zone.
    public var utcOffset: TimeInterval
    /// The place's time zone, by the identifier the answer gives (Europe/Zurich), so a clock change inside the forecast is right.
    public var timeZoneIdentifier: String?
    public var current: Current
    public var hourly: [Hour]
    public var daily: [Day]

    /// The place's own time zone, for a day boundary or a clock time there: the identifier's, else the fixed offset.
    public var timeZone: TimeZone {
        timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: Int(utcOffset)) ?? .gmt
    }

    /// The hour that holds the moment. With `forecast_hours=48` the entries start at the current hour; an answer that starts at
    /// midnight of the place's day (the API's default) is handled too, so the first entry is never taken for now's.
    public func hour(holding moment: Date) -> Hour? {
        hourly.first { $0.time <= moment && moment < $0.time.addingTimeInterval(3600) }
    }

    /// Whether it is day at the moment in the place: by the day's sunrise and sunset when the answer has them, else by the
    /// current reading when the moment is now, else by the hour of the day (6 to 18).
    public func isDay(at moment: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if let day = daily.first(where: { calendar.isDate($0.date, inSameDayAs: moment) }),
           let sunrise = day.sunrise, let sunset = day.sunset {
            return sunrise <= moment && moment < sunset
        }
        if abs(moment.timeIntervalSince(current.time)) < 1800 { return current.isDay }
        let hour = calendar.component(.hour, from: moment)
        return (6 ..< 18).contains(hour)
    }
}

/// Why a report or a search failed, in words a person can use. None carries a coordinate, a query or a response body.
public enum WeatherFailure: Error, Equatable, Sendable {
    /// Rebrab's network switch for Weather is off.
    case networkOff
    /// The request didn't complete: no connection, a timeout, or the gate refused it.
    case unreachable
    /// The server answered with an error status.
    case server(Int)
    /// The answer was larger than a forecast can be.
    case tooLarge
    /// The answer wasn't a forecast this module understands.
    case malformed
}
