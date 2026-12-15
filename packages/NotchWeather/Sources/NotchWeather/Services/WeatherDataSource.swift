//
//  WeatherDataSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Where Weather's data comes from: Open-Meteo through Rebrab's network gate in the app, a stand-in in tests, and a fixture
/// in a Debug build started with `-RebrabWeatherFixture`.
@MainActor
protocol WeatherDataSource: Sendable {
    /// Whether a request may go out now. False while Rebrab's network switch for Weather is off.
    var isAvailable: Bool { get }
    func forecast(for coordinate: WeatherCoordinate, now: Date) async throws -> WeatherReport
    func search(_ query: String) async throws -> [WeatherPlace]
}
