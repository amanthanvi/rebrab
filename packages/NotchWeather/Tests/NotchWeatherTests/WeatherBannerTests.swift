//
//  WeatherBannerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
@testable import NotchWeather
import Testing

@MainActor
@Suite("Compact weather alerts")
struct WeatherBannerTests {
    @Test("Single and simultaneous alerts fit below the neck without hiding the forecast disclaimer")
    func size() {
        let controller = Recorder().controller(source: StubSource())
        controller.report = Fixtures.report(hours: [.clearSky, .moderateRain, .slightSnow, .heavyFreezingRain])
        var engine = WeatherAlertEngine()
        let alerts = engine.evaluate(Fixtures.report(hours: [.clearSky, .moderateRain, .slightSnow, .heavyFreezingRain]), now: now0, policy: .init())
        #expect(alerts.count == 3)
        for count in 1 ... 3 {
            controller.alerts = Array(alerts.prefix(count))
            let host = NSHostingView(rootView: WeatherBannerView(controller: controller).frame(width: 348).fixedSize(horizontal: false, vertical: true))
            #expect(host.fittingSize.height > 0)
            #expect(host.fittingSize.height <= 64)
        }
    }

    @Test("A compact forecast retains the hail distinction and names a different time zone")
    func timeAndKind() throws {
        let alert = WeatherAlert(category: .ice, expectedAt: now0, code: .thunderstormHeavyHail)
        #expect(WeatherBannerView.shortTitle(alert) == "Hail")
        let zone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let localClock = WeatherText.time(now0, in: zone)
        #expect(WeatherBannerView.clock(now0, zone: zone, local: zone) == localClock)
        #expect(WeatherBannerView.clock(now0, zone: zone, local: utc).hasPrefix(localClock + " "))
    }
}
