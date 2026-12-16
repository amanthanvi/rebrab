//
//  WeatherWidgetTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import NotchCoreUI
import SwiftUI
@testable import NotchWeather
import Testing

@MainActor
@Suite("The weather tray widget")
struct WeatherWidgetTests {
    @Test("The first click opens only the built-in Weather app, even before a forecast")
    func firstClick() throws {
        let recorder = Recorder()
        var opened: [URL] = []
        let widget = WeatherWidget(controller: recorder.controller(source: StubSource()), style: .init(), open: { opened.append($0) })
        let host = NSHostingView(rootView: widget)
        host.frame = NSRect(x: 0, y: 0, width: 310, height: 110)
        host.layoutSubtreeIfNeeded()
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: host.frame.size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let button = try #require(host.hitTest(NSPoint(x: 155, y: 55)) as? NSButton)
        #expect(button.acceptsFirstMouse(for: nil))
        #expect(opened.isEmpty)
        button.performClick(nil)
        #expect(opened.map(\.path) == ["/System/Applications/Weather.app"])
        #expect(recorder.requests.isEmpty)
    }

    @Test("A passive preview or a widget without controls cannot launch Weather")
    func passiveWidget() {
        let recorder = Recorder()
        let style = NotchTrayWidgetStyle(showsControls: false)
        let widget = WeatherWidget(controller: recorder.controller(source: StubSource()), style: style, open: { _ in Issue.record("Unexpected launch") })
        let host = NSHostingView(rootView: widget)
        host.frame = NSRect(x: 0, y: 0, width: 310, height: 110)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: host.frame.size), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        #expect(!(host.hitTest(NSPoint(x: 155, y: 55)) is NSButton))
        #expect(recorder.requests.isEmpty)
    }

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
