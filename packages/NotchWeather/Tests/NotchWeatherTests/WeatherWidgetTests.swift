//
//  WeatherWidgetTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchWeather
import Testing

@MainActor
@Suite("The weather tray widget")
struct WeatherWidgetTests {
    @Test("The line under the temperature: the place, then today's high and low where known")
    func detail() {
        var report = Fixtures.report(hours: [.clearSky])
        #expect(WeatherWidget.detail(report, place: nil, unit: .celsius) == nil, "nothing to say")
        #expect(WeatherWidget.detail(report, place: "Zürich", unit: .celsius) == "Zürich")
        report.daily = [WeatherReport.Day(date: now0, code: .clearSky, high: 21.4, low: 9.6, precipitationChance: nil, sunrise: nil, sunset: nil, uvIndexMax: nil)]
        let line = WeatherWidget.detail(report, place: "Zürich", unit: .celsius)
        #expect(line == "Zürich · H \(WeatherText.temperature(21.4, unit: .celsius))  L \(WeatherText.temperature(9.6, unit: .celsius))")
        report.daily[0].low = nil
        #expect(WeatherWidget.detail(report, place: "", unit: .celsius) == nil, "no half range, and an empty place is no place")
    }
}
