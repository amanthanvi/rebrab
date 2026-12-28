//
//  Support.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
@testable import NotchWeather

/// A fixed "now": 2026-11-25 12:30 UTC.
let now0 = Date(timeIntervalSince1970: 1_795_609_800)
/// The hour that holds now0.
let hour0 = Date(timeIntervalSince1970: 1_795_608_000)

let zurich = WeatherPlace(name: "Zurich", detail: "Zurich, Switzerland", coordinate: WeatherCoordinate(latitude: 47.38, longitude: 8.54)!)
let oslo = WeatherPlace(name: "Oslo", detail: "Norway", coordinate: WeatherCoordinate(latitude: 59.91, longitude: 10.75)!)

enum Fixtures {
    /// A report whose hours, starting with the one that holds now0, have these codes.
    static func report(now: Date = now0, current: WeatherCode? = .partlyCloudy, chance: Int? = 80, hours: [WeatherCode?]) -> WeatherReport {
        let start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
        return WeatherReport(
            fetchedAt: now,
            utcOffset: 3600,
            timeZoneIdentifier: nil,
            current: .init(
                time: now, temperature: 9.4, apparentTemperature: 7.1, humidity: 81, code: current, isDay: true,
                windSpeed: 14, windDirection: 250, pressure: 1011.2, cloudCover: 60, uvIndex: 1.2
            ),
            hourly: hours.enumerated().map { index, code in
                // An hour with precipitation in it is a likely one (80%) unless a test says otherwise.
                .init(time: start.addingTimeInterval(TimeInterval(index) * 3600), temperature: 9, code: code, precipitationChance: code.precipitation == .none ? 10 : chance)
            },
            daily: []
        )
    }

    /// An Open-Meteo forecast answer, as `timeformat=unixtime` returns it.
    static let forecastJSON = """
    {
      "latitude": 47.375, "longitude": 8.5, "utc_offset_seconds": 3600, "timezone": "Europe/Zurich",
      "current": {
        "time": 1795609800, "interval": 900, "temperature_2m": 9.4, "relative_humidity_2m": 81, "apparent_temperature": 7.1,
        "is_day": 1, "weather_code": 3, "cloud_cover": 100, "pressure_msl": 1011.2, "wind_speed_10m": 14.2,
        "wind_direction_10m": 250, "uv_index": 1.2
      },
      "hourly": {
        "time": [1795608000, 1795611600, 1795615200],
        "temperature_2m": [9.0, 9.5, null],
        "weather_code": [3, 61, 12345],
        "precipitation_probability": [10, 70, null]
      },
      "daily": {
        "time": [1795564800, 1795651200],
        "weather_code": [61, 3],
        "temperature_2m_max": [10.1, 8.4], "temperature_2m_min": [4.2, null],
        "precipitation_probability_max": [80, 20],
        "sunrise": [1795589160, 1795675620], "sunset": [1795620720, 1795706880],
        "uv_index_max": [1.5, 1.3]
      }
    }
    """

    static let geocodingJSON = """
    {"results": [
      {"id": 2657896, "name": "Zürich", "latitude": 47.36667, "longitude": 8.55, "country": "Switzerland", "admin1": "Zurich"},
      {"name": "Zurich", "latitude": 43.3002, "longitude": -81.5, "country": "Canada", "admin1": "Ontario"},
      {"name": "", "latitude": 1, "longitude": 1},
      {"name": "Nowhere", "latitude": 91, "longitude": 0}
    ], "generationtime_ms": 0.9}
    """
}

/// Records what a module or controller does with the outside, and answers from what a test sets.
@MainActor
final class StubSource: WeatherDataSource {
    var available = true
    var report: WeatherReport? = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy])
    var failure: WeatherFailure?
    /// An error that isn't a WeatherFailure, such as the cancellation a session reports.
    var rawError: (any Error)?
    var places: [WeatherPlace] = []
    /// While set, a forecast waits for `release()`, so a test can act in the middle of a request.
    var holds = false
    var holdsSearches = false
    private(set) var forecasts: [WeatherCoordinate] = []
    private(set) var searches: [String] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var isAvailable: Bool { available }

    func forecast(for coordinate: WeatherCoordinate, now _: Date) async throws -> WeatherReport {
        forecasts.append(coordinate)
        if holds { await withCheckedContinuation { waiting.append($0) } }
        try Task.checkCancellation()
        if let rawError { throw rawError }
        if let failure { throw failure }
        return report ?? Fixtures.report(hours: [])
    }

    func search(_ query: String) async throws -> [WeatherPlace] {
        searches.append(query)
        if holdsSearches { await withCheckedContinuation { waiting.append($0) } }
        if let failure { throw failure }
        return places
    }

    func release() {
        let continuations = waiting
        waiting = []
        for continuation in continuations { continuation.resume() }
    }
}

@MainActor
final class StubLocation: WeatherLocationSource {
    var coordinate: WeatherCoordinate?
    private(set) var reads = 0
    var holdsReads = false
    private var pending: [CheckedContinuation<WeatherCoordinate?, Never>] = []

    func currentCoordinate() async -> WeatherCoordinate? {
        reads += 1
        if holdsReads { return await withCheckedContinuation { pending.append($0) } }
        return coordinate
    }

    func releaseReads() {
        holdsReads = false
        let reads = pending
        pending = []
        for read in reads { read.resume(returning: coordinate) }
    }
}

/// A timer that runs when the test says so.
@MainActor
final class ManualTimer {
    private(set) var delays: [TimeInterval] = []
    private var action: (@MainActor () -> Void)?
    private(set) var cancels = 0

    var isSet: Bool { action != nil }

    func set(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        delays.append(delay)
        self.action = action
        return { [weak self] in
            MainActor.assumeIsolated {
                self?.cancels += 1
                self?.action = nil
            }
        }
    }

    func fire() {
        let action = action
        self.action = nil
        action?()
    }
}

@MainActor
final class Recorder {
    var published: [Activity] = []
    var ended: [String] = []
    var permission: NotchPermissionStatus = .notAsked
    var requestResult = true
    var permissionAfterRequest: NotchPermissionStatus?
    /// While set, a permission request waits for `releasePermission()`, so a test can act in the middle of one.
    var holdsPermission = false
    private var permissionWaiting: CheckedContinuation<Void, Never>?
    private(set) var requests: [NotchPermission] = []
    var clock = now0
    /// How far the wall clock has been changed, as macOS or a person corrects it. Time itself doesn't move.
    private var clockChange: TimeInterval = 0
    private let origin = ContinuousClock.now
    /// The seconds that have passed since `now0`, whatever the wall clock says.
    var elapsed: TimeInterval {
        get { clock.timeIntervalSince(now0) - clockChange }
        set { clock = now0.addingTimeInterval(newValue + clockChange) }
    }

    func changeClock(by seconds: TimeInterval) {
        clock += seconds
        clockChange += seconds
    }

    /// The waits a search asked for (they end at once, so no test sleeps).
    private(set) var waits: [TimeInterval] = []
    private var routeHandlers: [UUID: @MainActor (Bool) -> Void] = [:]
    /// How many times the controller began to listen for the Mac's network.
    private(set) var routeWatchesBegun = 0

    /// How many of those are still listening.
    var routeWatches: Int { routeHandlers.count }

    func networkReturned() {
        for handler in routeHandlers.values { handler(true) }
    }

    func networkLost() {
        for handler in routeHandlers.values { handler(false) }
    }

    func releasePermission() {
        permissionWaiting?.resume()
        permissionWaiting = nil
    }

    var isWaitingForPermission: Bool { permissionWaiting != nil }

    func controller(
        source: StubSource,
        location: StubLocation = StubLocation(),
        timer: ManualTimer = ManualTimer(),
        settings: WeatherSettings = withHome(),
        saved: @escaping @MainActor (WeatherSetting) -> Void = { _ in /* Not checked. */ }
    ) -> WeatherController {
        let services = WeatherServices(
            source: source,
            location: { location },
            permissionStatus: { [self] _ in permission },
            requestPermission: { [self] permission in
                requests.append(permission)
                if holdsPermission { await withCheckedContinuation { permissionWaiting = $0 } }
                // What macOS reports afterwards: allowed, or declined.
                self.permission = permissionAfterRequest ?? (requestResult ? .granted : .denied)
                return requestResult
            },
            publish: { [self] in published.append($0) },
            end: { [self] in ended.append($0) },
            activityID: { ActivityID(module: "weather", key: $0) },
            clock: { [self] in clock },
            instant: { [self] in origin.advanced(by: .seconds(elapsed)) },
            observeNetworkRoute: { [self] handler in
                let id = UUID()
                routeHandlers[id] = handler
                routeWatchesBegun += 1
                return { MainActor.assumeIsolated { self.routeHandlers[id] = nil } }
            },
            fireAfter: { delay, action in timer.set(delay, action) },
            wait: { [self] in waits.append($0) },
            log: { _, _ in /* Not checked. */ }
        )
        return WeatherController(services: services, settings: settings) { _, setting in saved(setting) }
    }
}

func withHome() -> WeatherSettings {
    settings()
}

func settings(home: WeatherPlace? = zurich, away: WeatherPlace? = nil, unit: WeatherUnit = .celsius) -> WeatherSettings {
    var settings = WeatherSettings()
    settings.home = home
    settings.away = away
    settings.unit = unit
    return settings
}

/// Waits (briefly) for a condition that a task will make true.
@MainActor
func eventually(_ condition: () -> Bool) async {
    for _ in 0 ..< 400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
}
