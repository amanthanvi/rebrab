//
//  WidgetWeatherTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import WidgetsCore

@Suite("Weather in the menu bar")
struct WidgetWeatherTests {
    private let place = WeatherPlace(latitude: "51,501234", longitude: "-0.127811")
    private let response = Data(#"{"current":{"weather_code":0,"is_day":1,"temperature_2m":20,"apparent_temperature":19.1,"relative_humidity_2m":64,"uv_index":3.5,"precipitation":0.2}}"#.utf8)

    @Test("No place is assumed and a saved place and its request use rounded coordinates")
    func location() throws {
        #expect(WeatherSettings().address == nil)
        let settings = WeatherSettings(place: place)
        let widget = WidgetDefinition(title: "Conditions").addingNode(.weather(settings)).widget.addingNode(.text(TextSettings())).widget
        #expect(widget.refreshInterval == nil)
        #expect(WidgetValidator.issues(in: widget, among: []).isEmpty)
        let encoded = try WidgetLibrary(widgets: [widget]).encoded()
        let json = String(decoding: encoded, as: UTF8.self)
        #expect(!json.contains("501234") && !json.contains("127811"))
        let restored = try #require(WidgetLibrary.decode(encoded).widgets.first)
        guard case let .weather(saved)? = restored.nodes.first?.kind else {
            Issue.record("Weather step failed to decode")
            return
        }
        #expect(saved.place == WeatherPlace(latitude: "51.50", longitude: "-0.13"))
        let address = try #require(settings.address)
        #expect(saved.address == address)
        let parts = try #require(URLComponents(string: address))
        #expect(parts.scheme == "https" && parts.host == "api.open-meteo.com" && parts.path == "/v1/forecast")
        #expect(parts.queryItems?.map(\.name) == ["latitude", "longitude", "current"])
        #expect(parts.queryItems?.map(\.value).prefix(2) == ["51.50", "-0.13"])
    }

    @Test("Invalid or missing coordinates and no selected readings prevent requests")
    func invalid() {
        for value in ["", "nan", "infinity", "90.01", "-91", "1&extra=1", "1.2.3"] {
            let settings = WeatherSettings(place: WeatherPlace(latitude: value, longitude: "0"))
            #expect(settings.address == nil)
        }
        #expect(WeatherSettings(place: WeatherPlace(latitude: "0", longitude: "180.001")).address == nil)
        let settings = WeatherSettings(place: place, symbol: false, temperature: false)
        #expect(settings.address == nil)
        let widget = WidgetDefinition(title: "Conditions").addingNode(.weather(settings)).widget.addingNode(.text(TextSettings())).widget
        #expect(!WidgetValidator.issues(in: widget, among: []).isEmpty)
    }

    @Test("Chosen readings, in either temperature unit, feed text and menu outputs")
    func outputs() throws {
        let reading = try #require(WeatherReading.decode(response))
        let settings = WeatherSettings(place: place, fahrenheit: true, feelsLike: true, humidity: true, uv: true, precipitation: true)
        let widget = WidgetDefinition(title: "Conditions")
            .addingNode(.weather(settings)).widget
            .addingNode(.text(TextSettings())).widget
            .addingNode(.menu(MenuSettings(entries: [MenuEntry(title: "{value}")]))).widget
        let now = Date()
        let context = FlowContext(now: now, startedAt: now, readings: SourceReadings(), external: ["n1": .weather(reading)])
        let presentation = WidgetEvaluator.evaluate(widget, context: context).presentation
        let text = try #require(presentation.menu.first?.title)
        #expect(!text.isEmpty && text.contains("68°F") && text.contains("66°F"))
        #expect(text.contains("64%") && text.contains("3.5") && text.contains("0.2 mm"))
        #expect(presentation.parts == [.text(WidgetText.capped(text, to: WidgetText.titleLimit))])
        #expect(reading.value(for: WeatherSettings(place: place, symbol: false)).asNumber == 20)
        #expect(reading.value(for: WeatherSettings(place: place, symbol: false, temperature: false, humidity: true)) == .number(0.64, .fraction))
    }

    @Test("Condition symbols distinguish clear nights, cloud, fog, rain, snow and thunderstorms", arguments: [
        (0, 0, "🌙"), (0, 1, "☀️"), (2, 1, "🌤️"), (1, 0, "☁️"), (3, 1, "☁️"),
        (45, 0, "🌫️"), (61, 1, "🌧️"), (85, 1, "🌨️"), (96, 1, "⛈️"),
    ])
    func conditions(code: Int, day: Int, symbol: String) throws {
        let data = try JSONSerialization.data(withJSONObject: ["current": ["weather_code": code, "is_day": day]])
        let reading = try #require(WeatherReading.decode(data))
        #expect(reading.value(for: WeatherSettings(place: place, temperature: false)) == .text(symbol))
    }

    @Test("Unavailable data is never represented as known zeroes")
    func missing() throws {
        #expect(WeatherReading.decode(Data("bad".utf8)) == nil)
        #expect(WeatherReading.decode(Data(#"{"error":true}"#.utf8)) == nil)
        let reading = try #require(WeatherReading.decode(Data(#"{"current":{"weather_code":999,"temperature_2m":null,"relative_humidity_2m":1e90}}"#.utf8)))
        #expect(reading.value(for: WeatherSettings(place: place, humidity: true)) == .none)
    }

    @MainActor
    @Test("No request with access off, incomplete setup or no connected output")
    func disabled() {
        let linked = WidgetDefinition(title: "Conditions")
            .addingNode(.weather(WeatherSettings(place: place))).widget.addingNode(.text(TextSettings())).widget
        let off = ExternalSources(networkSwitch: { false })
        #expect(off.values(for: linked, now: Date()).isEmpty)
        #expect(off.startedReads == 0 && off.earliestDue == nil)
        let on = ExternalSources(networkSwitch: { true })
        #expect(on.values(for: linked.removingNode("n2"), now: Date()).isEmpty)
        let incomplete = WidgetDefinition(title: "W").addingNode(.weather(WeatherSettings())).widget.addingNode(.text(TextSettings())).widget
        #expect(on.values(for: incomplete, now: Date()).isEmpty)
        #expect(on.startedReads == 0 && on.earliestDue == nil)
    }
}
