//
//  ClientTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
@testable import NotchWeather
import Testing

/// A gate that answers as the test set it up and counts what was asked of it.
private final class RecordingGate: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    var status = 200
    var body = Data("{}".utf8)
    var error: (any Error)?
    var delay: Duration?

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    private func record(_ request: URLRequest) {
        lock.lock()
        recorded.append(request)
        lock.unlock()
    }

    /// Settings are read when the gate is made, so a test sets them first.
    var gate: NotchNetworkGate {
        let status = status, body = body, error = error, delay = delay
        return NotchNetworkGate { [self] request in
            record(request)
            if let delay { try await Task.sleep(for: delay) }
            if let error { throw error }
            let response = HTTPURLResponse(url: request.url ?? URL(fileURLWithPath: "/"), statusCode: status, httpVersion: nil, headerFields: nil)
            return (body, response ?? URLResponse())
        }
    }
}

@MainActor
@Suite("Requests carry a rounded position, a minimal header set and nothing else")
struct RequestTests {
    private let zurichCoordinate = WeatherCoordinate(latitude: 47.376888, longitude: 8.541694)!

    @Test("The forecast request is an https GET to the forecast host, with the position at exactly two decimals")
    func forecast() throws {
        let request = try #require(OpenMeteoClient.forecastRequest(for: zurichCoordinate))
        let url = try #require(request.url)
        #expect(url.scheme == "https")
        #expect(url.host == "api.open-meteo.com")
        #expect(url.path == "/v1/forecast")
        #expect(request.httpMethod == "GET")
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["latitude"] == "47.38")
        #expect(items["longitude"] == "8.54")
        #expect(items["timeformat"] == "unixtime")
        #expect(items["timezone"] == "auto")
        #expect(items["forecast_days"] == "10")
        #expect(items["forecast_hours"] == "48")
        #expect(items["current"]?.contains("pressure_msl") == true, "sea-level pressure, as weather apps show it")
        #expect(items["current"]?.contains("surface_pressure") == false)
        #expect(items["temperature_unit"] == nil, "metric is what comes back, and units are converted on this Mac")
        #expect(items["wind_speed_unit"] == nil)
        #expect(!url.absoluteString.contains("47.376"), "no finer position is ever in a request")
        #expect(!url.absoluteString.contains("8.5416"))
        #expect(url.user == nil && url.password == nil && url.port == nil)
    }

    @Test("A request names Rebrab and nothing about this Mac, keeps no cookies, and ignores any cache")
    func headers() throws {
        let request = try #require(OpenMeteoClient.forecastRequest(for: zurichCoordinate))
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Rebrab")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(Set((request.allHTTPHeaderFields ?? [:]).keys) == ["User-Agent", "Accept"])
        #expect(!request.httpShouldHandleCookies)
        #expect(request.httpBody == nil)
        #expect(request.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
        #expect(request.timeoutInterval <= 10)
    }

    @Test("The search request is an https GET to the geocoding host with the typed name, trimmed and bounded")
    func search() throws {
        let request = try #require(OpenMeteoClient.searchRequest(for: "  Zurich  "))
        let url = try #require(request.url)
        #expect(url.scheme == "https")
        #expect(url.host == "geocoding-api.open-meteo.com")
        #expect(url.path == "/v1/search")
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["name"] == "Zurich")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Rebrab")
        let long = try #require(OpenMeteoClient.searchRequest(for: String(repeating: "a", count: 500)))
        let name = URLComponents(url: try #require(long.url), resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "name" }?.value
        #expect(name?.count == OpenMeteoClient.maximumQueryLength)
    }

    @Test("A name with URL syntax in it stays one value of the one query")
    func searchEscapes() throws {
        let request = try #require(OpenMeteoClient.searchRequest(for: "a&latitude=1#x?y=2 z"))
        let url = try #require(request.url)
        #expect(url.host == "geocoding-api.open-meteo.com")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.filter { $0.name == "latitude" }.isEmpty)
        #expect(items.first { $0.name == "name" }?.value == "a&latitude=1#x?y=2 z")
    }

    @Test("An empty or blank name makes no request")
    func emptySearch() {
        #expect(OpenMeteoClient.searchRequest(for: "") == nil)
        #expect(OpenMeteoClient.searchRequest(for: "   \n ") == nil)
    }

    @Test("The two hosts are the only ones the module declares")
    func hosts() {
        #expect(WeatherModule.networkHosts == ["api.open-meteo.com", "geocoding-api.open-meteo.com"])
    }
}

@MainActor
@Suite("The client makes no request while the switch is off, and bounds what it makes")
struct ClientTests {
    private let coordinate = WeatherCoordinate(latitude: 47.38, longitude: 8.54)!

    private func client(_ gate: RecordingGate, switchOn: Bool = true, timeout: Duration = .seconds(5)) -> OpenMeteoClient {
        let made = gate.gate
        return OpenMeteoClient(gate: { switchOn ? made : nil }, timeout: timeout)
    }

    @Test("With the gate nil, which is how the network switch being off reads, nothing is requested, by any call")
    func switchOff() async {
        let gate = RecordingGate()
        let off = client(gate, switchOn: false)
        #expect(!off.isAvailable)
        await #expect(throws: WeatherFailure.networkOff) { try await off.forecast(for: coordinate, now: now0) }
        await #expect(throws: WeatherFailure.networkOff) { try await off.search("Zurich") }
        #expect(gate.requests.isEmpty)
    }

    @Test("A forecast goes through the gate and is parsed")
    func forecast() async throws {
        let gate = RecordingGate()
        gate.body = Data(Fixtures.forecastJSON.utf8)
        let report = try await client(gate).forecast(for: coordinate, now: now0)
        #expect(report.current.temperature == 9.4)
        #expect(gate.requests.count == 1)
        #expect(gate.requests.first?.url?.host == "api.open-meteo.com")
    }

    @Test("A search goes through the gate to the geocoding host")
    func search() async throws {
        let gate = RecordingGate()
        gate.body = Data(Fixtures.geocodingJSON.utf8)
        let places = try await client(gate).search("Zurich")
        #expect(places.count == 2)
        #expect(gate.requests.first?.url?.host == "geocoding-api.open-meteo.com")
    }

    @Test("An error status is a server failure, with its code and no body")
    func serverError() async {
        let gate = RecordingGate()
        gate.status = 503
        gate.body = Data(#"{"error":true,"reason":"secret detail"}"#.utf8)
        await #expect(throws: WeatherFailure.server(503)) { try await client(gate).forecast(for: coordinate, now: now0) }
    }

    @Test("An answer larger than a forecast can be is refused")
    func tooLarge() async {
        let gate = RecordingGate()
        gate.body = Data(count: OpenMeteoClient.maximumResponseBytes + 1)
        await #expect(throws: WeatherFailure.tooLarge) { try await client(gate).forecast(for: coordinate, now: now0) }
    }

    @Test("A transport error, and a gate that refuses, are unreachable, and the error's text isn't kept")
    func transport() async {
        struct Refusal: Error {}
        let gate = RecordingGate()
        gate.error = Refusal()
        await #expect(throws: WeatherFailure.unreachable) { try await client(gate).forecast(for: coordinate, now: now0) }
        await #expect(throws: WeatherFailure.unreachable) { try await client(gate).search("Zurich") }
    }

    @Test("A request that doesn't finish in time gives up")
    func timeout() async {
        let gate = RecordingGate()
        gate.delay = .seconds(30)
        let started = ContinuousClock.now
        await #expect(throws: WeatherFailure.unreachable) {
            try await client(gate, timeout: .milliseconds(60)).forecast(for: coordinate, now: now0)
        }
        #expect(started.duration(to: .now) < .seconds(5))
    }

    @Test("A cancellation the session reports is a cancellation, not a failure of the network")
    func cancelled() async {
        let gate = RecordingGate()
        gate.error = URLError(.cancelled)
        await #expect(throws: CancellationError.self) { try await client(gate).forecast(for: coordinate, now: now0) }
        await #expect(throws: CancellationError.self) { try await client(gate).search("Zurich") }
    }

    @Test("A body that isn't a forecast is malformed")
    func malformed() async {
        let gate = RecordingGate()
        gate.body = Data("<html></html>".utf8)
        await #expect(throws: WeatherFailure.malformed) { try await client(gate).forecast(for: coordinate, now: now0) }
    }
}
