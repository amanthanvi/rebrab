//
//  OpenMeteoClient.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// Weather's requests to Open-Meteo. Our own client; the request shape follows Open-Meteo's published documentation. It
/// reaches the network only through the gate Rebrab gives the module, which checks the network switch and the declared hosts
/// on every request, and it makes no request at all while the gate is nil.
///
/// The values come back in metric units and are converted on this Mac, so a change of unit makes no request. Every request is an https GET with `User-Agent: Rebrab` and no cookies, cache or credentials. A request carries a rounded
/// position (forecast) or the city name that was typed (search), and nothing else (docs/NETWORK.md).
@MainActor
struct OpenMeteoClient: WeatherDataSource {
    nonisolated static let forecastHost = "api.open-meteo.com"
    nonisolated static let geocodingHost = "geocoding-api.open-meteo.com"
    /// The hosts the module declares to Rebrab's network gate.
    nonisolated static let hosts = [forecastHost, geocodingHost]
    /// The largest answer that is read. A ten-day forecast is a few tens of kilobytes.
    nonisolated static let maximumResponseBytes = 512 * 1024
    /// How long one request may take, whatever the connection does.
    nonisolated static let defaultTimeout: Duration = .seconds(10)
    /// The longest city name that is sent.
    nonisolated static let maximumQueryLength = 80

    /// The module's gate, or nil while Rebrab's network access for Weather is off. Read for every request.
    var gate: @MainActor () -> NotchNetworkGate?
    var timeout: Duration = OpenMeteoClient.defaultTimeout

    /// Whether Rebrab's switch lets Weather reach the network now.
    var isAvailable: Bool { gate() != nil }

    // MARK: Requests

    /// The forecast request for a place. The position is already rounded to 2 decimals, and is printed with exactly 2.
    nonisolated static func forecastRequest(for coordinate: WeatherCoordinate) -> URLRequest? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = forecastHost
        components.path = "/v1/forecast"
        components.queryItems = [
            URLQueryItem(name: "latitude", value: coordinate.latitudeQuery),
            URLQueryItem(name: "longitude", value: coordinate.longitudeQuery),
            URLQueryItem(
                name: "current",
                value: "temperature_2m,relative_humidity_2m,apparent_temperature,is_day,weather_code,cloud_cover,pressure_msl,wind_speed_10m,wind_direction_10m,uv_index"
            ),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code,precipitation_probability"),
            URLQueryItem(
                name: "daily",
                value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset,uv_index_max"
            ),
            URLQueryItem(name: "forecast_days", value: "10"),
            URLQueryItem(name: "forecast_hours", value: "48"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "timeformat", value: "unixtime"),
        ]
        return request(components.url)
    }

    /// The city search request. The name is what the person typed, trimmed and bounded; an empty one makes no request.
    nonisolated static func searchRequest(for query: String) -> URLRequest? {
        let name = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maximumQueryLength))
        guard !name.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = geocodingHost
        components.path = "/v1/search"
        components.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "count", value: "8"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "format", value: "json"),
        ]
        return request(components.url)
    }

    private nonisolated static func request(_ url: URL?) -> URLRequest? {
        guard let url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("Rebrab", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    // MARK: Fetching

    func forecast(for coordinate: WeatherCoordinate, now: Date) async throws -> WeatherReport {
        guard let request = Self.forecastRequest(for: coordinate) else { throw WeatherFailure.malformed }
        return try OpenMeteoParser.forecast(from: try await fetch(request), fetchedAt: now)
    }

    func search(_ query: String) async throws -> [WeatherPlace] {
        guard let request = Self.searchRequest(for: query) else { return [] }
        return try OpenMeteoParser.places(from: try await fetch(request))
    }

    /// One request through the gate: refused while it is nil, bounded in time and in size, and checked for an https answer
    /// with a success status.
    func fetch(_ request: URLRequest) async throws -> Data {
        guard let gate = gate() else { throw WeatherFailure.networkOff }
        let timeout = timeout
        let (data, response) = try await Self.withTimeout(timeout) {
            do {
                return try await gate.data(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                // A request the session cancelled because its task was: not a failure of the network.
                throw CancellationError()
            } catch {
                throw WeatherFailure.unreachable
            }
        }
        guard let http = response as? HTTPURLResponse else { throw WeatherFailure.malformed }
        guard (200 ..< 300).contains(http.statusCode) else { throw WeatherFailure.server(http.statusCode) }
        guard data.count <= Self.maximumResponseBytes else { throw WeatherFailure.tooLarge }
        return data
    }

    /// Runs the work and gives up on it, with `.unreachable`, once the time is up.
    nonisolated static func withTimeout<T: Sendable>(_ timeout: Duration, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw WeatherFailure.unreachable
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw WeatherFailure.unreachable }
            return first
        }
    }
}
