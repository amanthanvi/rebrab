//
//  RoundTwoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
@testable import NotchWeather
import Testing

@MainActor
@Suite("Round two of the council: the banner's label, spacing, a wake, the stale ear and shared cities")
struct RoundTwoTests {
    private let zurichZone = TimeZone(identifier: "Europe/Zurich") ?? .gmt
    private let newYorkZone = TimeZone(identifier: "America/New_York") ?? .gmt

    @Test("The banner's own line carries the place's time label when the place keeps another time than the Mac")
    func bannerLine() {
        let alert = WeatherAlert(category: .rain, expectedAt: now0, code: .slightRain)
        let abroad = WeatherText.alertTime(alert, in: zurichZone, macZone: newYorkZone)
        #expect(abroad.hasPrefix("From about "))
        #expect(abroad.contains("(place time)"))
        #expect(!WeatherText.alertTime(alert, in: zurichZone, macZone: zurichZone).contains("(place time)"))
    }

    @Test("Refresh while a request is loading lets it finish")
    func refreshDuringLoad() async {
        let source = StubSource()
        source.holds = true
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        await eventually { source.forecasts.count == 1 }
        // Inside the minute, with the first request still loading: nothing is cancelled.
        controller.refreshByRequest()
        source.holds = false
        source.release()
        await eventually { controller.status == .ready }
        #expect(source.forecasts.count == 1)
        #expect(controller.report != nil, "the load that was running arrived")
    }

    @Test("Clearing the place, or flipping to a revoked My location, within the minute shows the state at once")
    func nothingToRequest() async {
        let source = StubSource()
        let recorder = Recorder()
        let located = WeatherPlace(name: "Current location", coordinate: oslo.coordinate, isCurrentLocation: true, setAt: now0)
        recorder.permission = .granted
        let controller = recorder.controller(source: source, settings: settings(away: located))
        controller.start()
        await eventually { controller.status == .ready }
        recorder.permission = .denied
        controller.show(.away)
        #expect(controller.status == .locationOff, "no wait for the minute")
        #expect(source.forecasts.count == 1)
        let ears = recorder.published.filter { $0.id.key == WeatherActivity.conditions }.count
        controller.show(.home)
        #expect(controller.status == .ready, "Home's own cached report, not the last place's state")
        #expect(recorder.published.filter { $0.id.key == WeatherActivity.conditions }.count == ears + 1, "and its ear is back")
        controller.clearPlace(in: .home)
        #expect(controller.status == .needsPlace)
    }

    @Test("A clock set back never makes Refresh wait longer than the spacing")
    func clockSetBack() async {
        let source = StubSource()
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(-3600)
        controller.refreshByRequest()
        #expect(timer.delays.last.map { $0 <= WeatherController.manualRefreshSpacing } == true, "\(timer.delays)")
    }

    @Test("A read that fails right after a wake is tried again within a minute, before the backoff applies")
    func wakeRetry() async {
        let source = StubSource()
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .ready }
        source.failure = .unreachable
        recorder.clock = now0.addingTimeInterval(15 * 60)
        controller.didWake()
        await eventually { controller.status == .failed(.unreachable) }
        let retry = timer.delays.last ?? .infinity
        #expect(retry >= 20 && retry <= 60, "\(retry)")
        // That retry failing too starts the backoff from its floor.
        recorder.clock = now0.addingTimeInterval(16 * 60)
        timer.fire()
        await eventually { source.forecasts.count == 3 }
        await eventually { timer.isSet }
        #expect(timer.delays.last == WeatherController.retryFloor)
    }

    @Test("The timer that wakes for the stale ear only ends the ear: it sends no request")
    func staleTimerSendsNothing() async {
        let source = StubSource()
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .ready }
        source.failure = .unreachable
        // Failures lengthen the wait to the thirty-minute cap, which then reaches past the moment the report goes stale.
        for minutes in [30, 36, 47, 68, 98] {
            recorder.clock = now0.addingTimeInterval(TimeInterval(minutes) * 60)
            let before = source.forecasts.count
            timer.fire()
            await eventually { source.forecasts.count == before + 1 }
            await eventually { timer.isSet }
        }
        #expect(!recorder.ended.contains(WeatherActivity.conditions))
        let reads = source.forecasts.count
        for _ in 0 ..< 10 { await Task.yield() }
        let wait = timer.delays.last ?? 0
        #expect(wait < WeatherController.refreshInterval, "set short, to end the ear: \(wait)")
        recorder.clock = now0.addingTimeInterval(2 * 3600 + 1)
        timer.fire()
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(recorder.ended.contains(WeatherActivity.conditions), "the ear is over")
        #expect(source.forecasts.count == reads, "and nothing was asked for")
        #expect(timer.isSet, "the schedule goes on")
    }

    @Test("The same city in Home and Away keeps its alerts' memory when one slot is replaced")
    func sharedCity() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .moderateRain])
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(home: zurich, away: zurich))
        controller.start()
        await eventually { !controller.alerts.isEmpty }
        let banners = { recorder.published.filter { $0.id.key == WeatherActivity.alert }.count }
        #expect(banners() == 1)
        // Home becomes another city; Away still shows Zurich, whose rain was already said.
        recorder.clock = now0.addingTimeInterval(61)
        let bern = WeatherPlace(name: "Bern", detail: "Switzerland", coordinate: WeatherCoordinate(latitude: 46.95, longitude: 7.45)!)
        controller.choose(bern, for: .home)
        await eventually { source.forecasts.count == 2 }
        await eventually { banners() == 2 }
        recorder.clock = now0.addingTimeInterval(130)
        controller.show(.away)
        await eventually { source.forecasts.count == 3 }
        await eventually { controller.status == .ready }
        #expect(banners() == 2, "Zurich's rain isn't said again")
    }
}
