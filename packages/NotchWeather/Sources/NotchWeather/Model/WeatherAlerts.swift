//
//  WeatherAlerts.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A forecast-based alert: a kind of precipitation the forecast has coming. Open-Meteo has no official warnings, so these
/// are said to be forecast-based wherever they are shown, and are not weather warnings.
public struct WeatherAlert: Equatable, Sendable, Identifiable {
    public var category: WeatherAlertCategory
    /// The first forecast hour with it.
    public var expectedAt: Date
    public var code: WeatherCode
    public var id: String { "\(category.rawValue)-\(Int(clamping: Int64(expectedAt.timeIntervalSince1970.clamped(to: OpenMeteoParser.timeRange))))" }

    public var title: String {
        if code.isHail { return String(localized: "Hail expected") }
        switch category {
        case .rain: return "Rain expected"
        case .snow: return "Snow expected"
        case .ice: return "Icy conditions expected"
        }
    }

    /// What the alert is, so no one takes it for an official warning.
    public static let basis = String(localized: "Forecast-based, not an official warning")
}

/// Which categories alert, and how far ahead the forecast is read.
public struct WeatherAlertPolicy: Equatable, Sendable {
    public var rain = true
    public var snow = true
    public var ice = true
    /// How many hours ahead of now count as "expected".
    public var lookAheadHours = 3
    /// The least chance of precipitation, in percent, for rain or snow to be expected. An hour whose chance is known and lower
    /// doesn't count; an hour with no chance given does, and ice has no floor.
    public static let probabilityFloor = 40

    public init(rain: Bool = true, snow: Bool = true, ice: Bool = true, lookAheadHours: Int = 3) {
        self.rain = rain
        self.snow = snow
        self.ice = ice
        self.lookAheadHours = lookAheadHours
    }

    func isEnabled(_ category: WeatherAlertCategory) -> Bool {
        switch category {
        case .rain: rain
        case .snow: snow
        case .ice: ice
        }
    }
}

/// Decides when a forecast raises an alert. Pure state: it reads no clock, makes no request and publishes nothing.
///
/// A category alerts when the forecast has it starting within the look-ahead and it isn't already happening. It then stays
/// quiet until the category has been out of the forecast window at a reading with every hour known, so a long spell of rain
/// alerts once, and a gap in knowledge (an unknown code) never rearms it. A category alerts at most once per cooldown.
public struct WeatherAlertEngine: Sendable {
    /// The least time between two alerts of one category.
    public static let cooldown: TimeInterval = 2 * 3600

    private var inEpisode: Set<WeatherAlertCategory> = []
    private var lastAlerted: [WeatherAlertCategory: Date] = [:]

    public init() {}

    /// Forgets every episode, for a different place: its weather has nothing to do with the last one's.
    public mutating func reset() {
        inEpisode = []
        lastAlerted = [:]
    }

    /// The alerts this reading raises, at most one per category.
    public mutating func evaluate(_ report: WeatherReport, now: Date, policy: WeatherAlertPolicy) -> [WeatherAlert] {
        let horizon = now.addingTimeInterval(TimeInterval(policy.lookAheadHours) * 3600)
        // The hour that holds now is the weather now; later hours up to the horizon are the weather expected.
        let window = report.hourly.filter { $0.time.addingTimeInterval(3600) > now && $0.time <= horizon }
        var alerts: [WeatherAlert] = []
        for category in WeatherAlertCategory.allCases {
            let state = Self.state(of: category, current: report.current.code, window: window, now: now)
            switch state {
            case .absent:
                inEpisode.remove(category)
            case .unknown:
                break
            case .happening:
                inEpisode.insert(category)
            case let .expected(at, code):
                guard policy.isEnabled(category), !inEpisode.contains(category) else { continue }
                inEpisode.insert(category)
                if let last = lastAlerted[category], now.timeIntervalSince(last) < Self.cooldown { continue }
                lastAlerted[category] = now
                alerts.append(WeatherAlert(category: category, expectedAt: at, code: code))
            }
        }
        return alerts
    }

    private enum State: Equatable {
        /// Out of the window, and every hour of it is known.
        case absent
        /// Not seen, but some hour's code isn't known, so it can't be called absent.
        case unknown
        /// Already under way now.
        case happening
        case expected(at: Date, code: WeatherCode)
    }

    private static func state(of category: WeatherAlertCategory, current: WeatherCode?, window: [WeatherReport.Hour], now: Date) -> State {
        if case .category(category) = current.precipitation { return .happening }
        var sawUnknown = current.precipitation == .unknown
        for hour in window.sorted(by: { $0.time < $1.time }) {
            switch hour.code.precipitation {
            case .category(category):
                guard let code = hour.code else { continue }
                // A forecast of rain or snow that is unlikely isn't one to alert on, and isn't unknown either.
                if category != .ice, let chance = hour.precipitationChance, chance < WeatherAlertPolicy.probabilityFloor { continue }
                // An hour that holds now, with it already in the forecast for that hour, is under way.
                return hour.time <= now ? .happening : .expected(at: hour.time, code: code)
            case .unknown:
                sawUnknown = true
            case .none, .category:
                break
            }
        }
        return sawUnknown ? .unknown : .absent
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        isFinite ? min(max(self, range.lowerBound), range.upperBound) : range.lowerBound
    }
}
