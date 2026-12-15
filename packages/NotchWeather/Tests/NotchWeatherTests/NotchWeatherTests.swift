//
//  NotchWeatherTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import NotchModuleTestSupport
@testable import NotchWeather
import Testing

@MainActor
@Suite("WeatherModule")
struct WeatherModuleTests {
    private func module(source: StubSource = StubSource(), location: StubLocation = StubLocation()) -> WeatherModule {
        WeatherModule(source: { _ in source }, location: { location })
    }

    @Test func declaresItsIDAndPermissions() {
        let module = WeatherModule()
        #expect(module.id.rawValue == "weather")
        #expect(module.permissions == [.location])
    }

    @Test func declaresItsStaticMetadata() {
        #expect(WeatherModule.moduleID.rawValue == "weather")
        #expect(WeatherModule().id == WeatherModule.moduleID)
        #expect(WeatherModule.networkHosts == ["api.open-meteo.com", "geocoding-api.open-meteo.com"])
        #expect(WeatherModule.acknowledgement?.text.contains("Open-Meteo") == true)
        #expect(WeatherModule.acknowledgement?.text.contains("CC BY 4.0") == true)
        #expect(WeatherModule.acknowledgement?.url?.host == "open-meteo.com")
        #expect(!WeatherModule.acceptsDrops)
    }

    @Test("Creating the module, and its pages, reads nothing, requests nothing and asks for nothing until it starts")
    func inertUntilStarted() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        let source = StubSource()
        let location = StubLocation()
        let module = module(source: source, location: location)
        #expect(module.trayPage == nil)
        #expect(module.trayWidgets.isEmpty)
        #expect(module.previewView(for: ActivityID(module: "weather", key: "conditions")) == nil, "nothing before it runs")
        #expect(module.settingsView() == nil)
        #expect(recorder.permissionRequests.isEmpty)
        #expect(source.forecasts.isEmpty)
        #expect(location.reads == 0)
    }

    @Test("Started with no place, it publishes nothing, requests nothing and doesn't read the network gate")
    func startWithNoPlace() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        let source = StubSource()
        let module = module(source: source)
        try module.start(context: recorder.context)
        #expect(recorder.published.isEmpty)
        #expect(recorder.ended.isEmpty)
        #expect(recorder.permissionRequests.isEmpty)
        #expect(source.forecasts.isEmpty)
        #expect(module.trayPage != nil)
        #expect(module.previewView(for: ActivityID(module: "weather", key: "conditions")) != nil, "the hover preview of its ear")
        #expect(module.previewView(for: ActivityID(module: "weather", key: "alert")) == nil, "a banner has none")
        #expect(module.previewView(for: ActivityID(module: "other", key: "conditions")) == nil)
        #expect(module.trayWidgets.map(\.key) == [WeatherModule.weatherWidget])
        #expect(WeatherModule.weatherWidget == "weather", "stored in the user's choice, so never renamed")
        #expect(module.settingsView() != nil)
        module.stop()
        #expect(module.trayPage == nil)
        #expect(module.trayWidgets.isEmpty)
    }

    @Test("With a stored place and the network switch off, start requests nothing: the real client reads a nil gate")
    func startWithSwitchOff() async throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        var config = WeatherSettings()
        config.home = zurich
        config.save(.home, to: recorder.context.defaults)
        // The real client, over a context whose network is off (nil), as Rebrab's switch off reads.
        let module = WeatherModule()
        try module.start(context: recorder.context)
        #expect(module.controller?.status == .networkOff)
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(recorder.published.isEmpty)
        #expect(recorder.permissionRequests.isEmpty, "a start never asks for Location")
        module.stop()
    }

    @Test("With the switch on, a stored place is read through the gate, and only to the two hosts")
    func startWithSwitchOn() async throws {
        final class Hits: @unchecked Sendable {
            private let lock = NSLock()
            private var hosts: [String] = []
            func add(_ host: String) { lock.lock(); hosts.append(host); lock.unlock() }
            var all: [String] { lock.lock(); defer { lock.unlock() }; return hosts }
        }
        let hits = Hits()
        let gate = NotchNetworkGate { request in
            hits.add(request.url?.host ?? "")
            let response = HTTPURLResponse(url: request.url ?? URL(fileURLWithPath: "/"), statusCode: 200, httpVersion: nil, headerFields: nil)
            return (Data(Fixtures.forecastJSON.utf8), response ?? URLResponse())
        }
        let recorder = try ContextRecorder(module: "weather", networkGate: gate)
        defer { recorder.tearDown() }
        var config = WeatherSettings()
        config.home = zurich
        config.save(.home, to: recorder.context.defaults)
        let module = WeatherModule()
        try module.start(context: recorder.context)
        for _ in 0 ..< 400 where module.controller?.status != .ready { try await Task.sleep(for: .milliseconds(5)) }
        #expect(module.controller?.status == .ready)
        #expect(hits.all == ["api.open-meteo.com"])
        #expect(recorder.published.contains { $0.id.key == WeatherActivity.conditions })
        module.stop()
        #expect(recorder.ended.contains { $0.key == WeatherActivity.conditions })
    }

    @Test func drawsOnlyItsOwnActivities() {
        let module = WeatherModule()
        #expect(module.compactView(for: ActivityID(module: "weather", key: "demo"), lane: .trailing) != nil)
        #expect(module.compactView(for: ActivityID(module: "otherModule", key: "demo"), lane: .trailing) == nil)
        #expect(module.compactView(for: ActivityID(module: "weather", key: "conditions"), lane: .trailing) == nil, "nothing to draw before it starts")
        #expect(module.bannerView(for: ActivityID(module: "weather", key: "alert")) == nil)
    }
}
