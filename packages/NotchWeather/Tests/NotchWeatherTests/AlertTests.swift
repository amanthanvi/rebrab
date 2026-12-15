//
//  AlertTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchWeather
import Testing

@Suite("Forecast-based alerts")
struct AlertTests {
    private let policy = WeatherAlertPolicy()
    private let dry: WeatherCode = .partlyCloudy

    private func evaluate(_ engine: inout WeatherAlertEngine, current: WeatherCode? = .partlyCloudy, at now: Date = now0, hours: [WeatherCode?], policy: WeatherAlertPolicy = WeatherAlertPolicy()) -> [WeatherAlert] {
        engine.evaluate(Fixtures.report(now: now, current: current, hours: hours), now: now, policy: policy)
    }

    @Test("Rain that starts within three hours alerts, with its first hour")
    func rainExpected() throws {
        var engine = WeatherAlertEngine()
        let alerts = evaluate(&engine, hours: [dry, dry, .moderateRain, .moderateRain])
        let alert = try #require(alerts.first)
        #expect(alerts.count == 1)
        #expect(alert.category == .rain)
        #expect(alert.expectedAt == hour0.addingTimeInterval(7200))
        #expect(alert.title == "Rain expected")
        #expect(WeatherAlert.basis.contains("Forecast-based"))
    }

    @Test("Snow and icy conditions alert as their own categories")
    func snowAndIce() {
        var engine = WeatherAlertEngine()
        #expect(evaluate(&engine, hours: [dry, .slightSnow]).map(\.category) == [.snow])
        var other = WeatherAlertEngine()
        #expect(evaluate(&other, hours: [dry, .lightFreezingRain]).map(\.category) == [.ice])
    }

    @Test("Rain that is already falling is not an alert, and neither is rain beyond the look-ahead")
    func notExpected() {
        var engine = WeatherAlertEngine()
        #expect(evaluate(&engine, current: .moderateRain, hours: [.moderateRain, .moderateRain]).isEmpty)
        var raining = WeatherAlertEngine()
        #expect(evaluate(&raining, hours: [.slightRain, dry]).isEmpty, "the hour that holds now has it")
        var far = WeatherAlertEngine()
        #expect(evaluate(&far, hours: [dry, dry, dry, dry, dry, .heavyRain]).isEmpty)
    }

    @Test("A long spell of rain alerts once, and again only after a dry reading")
    func oneAlertPerEpisode() {
        var engine = WeatherAlertEngine()
        #expect(evaluate(&engine, hours: [dry, .moderateRain]).count == 1)
        #expect(evaluate(&engine, at: now0.addingTimeInterval(1800), hours: [dry, .moderateRain]).isEmpty, "the same forecast, read again")
        #expect(evaluate(&engine, current: .moderateRain, at: now0.addingTimeInterval(3 * 3600), hours: [.moderateRain, .moderateRain]).isEmpty)
        // A dry reading rearms it, and the cooldown has passed.
        let dryAt = now0.addingTimeInterval(8 * 3600)
        #expect(evaluate(&engine, at: dryAt, hours: [dry, dry, dry]).isEmpty)
        #expect(evaluate(&engine, at: dryAt.addingTimeInterval(3600), hours: [dry, .moderateRain]).count == 1)
    }

    @Test("An unknown hour never rearms a category, so a gap in the data can't repeat an alert")
    func unknownDoesNotRearm() {
        var engine = WeatherAlertEngine()
        #expect(evaluate(&engine, hours: [dry, .moderateRain]).count == 1)
        let later = now0.addingTimeInterval(4 * 3600)
        // Not dry: an hour with no known code, and a plain thunderstorm, which is rain now, so the episode goes on.
        #expect(evaluate(&engine, at: later, hours: [nil, .thunderstorm]).isEmpty)
        #expect(evaluate(&engine, at: later.addingTimeInterval(3600), hours: [dry, .moderateRain]).isEmpty, "still the same episode")
    }

    @Test("A category alerts at most once per cooldown, even after a dry reading")
    func cooldown() {
        var engine = WeatherAlertEngine()
        #expect(evaluate(&engine, hours: [dry, .moderateRain]).count == 1)
        let soon = now0.addingTimeInterval(1800)
        #expect(evaluate(&engine, at: soon, hours: [dry, dry]).isEmpty)
        #expect(evaluate(&engine, at: soon.addingTimeInterval(600), hours: [dry, .moderateRain]).isEmpty, "inside the two-hour cooldown")
        let later = now0.addingTimeInterval(WeatherAlertEngine.cooldown + 3600)
        #expect(evaluate(&engine, at: later, hours: [dry, dry]).isEmpty)
        #expect(evaluate(&engine, at: later.addingTimeInterval(600), hours: [dry, .moderateRain]).count == 1)
    }

    @Test("A switched-off category raises nothing, and the others still do")
    func policySwitches() {
        var engine = WeatherAlertEngine()
        let off = WeatherAlertPolicy(rain: false)
        #expect(evaluate(&engine, hours: [dry, .moderateRain, .slightSnow], policy: off).map(\.category) == [.snow])
        // Switching it on later alerts for rain that is still coming, since it never alerted.
        #expect(evaluate(&engine, hours: [dry, .moderateRain, .slightSnow], policy: WeatherAlertPolicy()).isEmpty == false)
    }

    @Test("A different place starts over")
    func reset() {
        var engine = WeatherAlertEngine()
        #expect(evaluate(&engine, hours: [dry, .moderateRain]).count == 1)
        engine.reset()
        #expect(evaluate(&engine, hours: [dry, .moderateRain]).count == 1)
    }

    @Test("Several categories in one reading each alert once")
    func several() {
        var engine = WeatherAlertEngine()
        let alerts = evaluate(&engine, hours: [dry, .moderateRain, .slightSnow])
        #expect(Set(alerts.map(\.category)) == [.rain, .snow])
    }
}
