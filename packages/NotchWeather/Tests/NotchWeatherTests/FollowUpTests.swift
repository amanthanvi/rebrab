//
//  FollowUpTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
@testable import NotchWeather
import Testing

@MainActor
@Suite("The council's follow-ups: the ear while blocked, the wake mark's carriers, pruned reports and spaced searches")
struct FollowUpTests {
    private func settle() async {
        for _ in 0 ..< 10 { await Task.yield() }
    }

    private func ears(_ recorder: Recorder) -> [Activity] {
        recorder.published.filter { $0.id.key == WeatherActivity.conditions }
    }

    @Test("A flip while the network switch is off publishes no ear, and neither does one to a revoked My location")
    func noEarWhileBlocked() async {
        let source = StubSource()
        let recorder = Recorder()
        recorder.permission = .granted
        let located = WeatherPlace(name: "Current location", coordinate: oslo.coordinate, isCurrentLocation: true, setAt: now0)
        let controller = recorder.controller(source: source, settings: settings(away: located))
        controller.start()
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        await eventually { source.forecasts.count == 2 }
        await eventually { controller.status == .ready }
        // The switch goes off: the ear is cleared, and a flip back to a place with a cached report brings none.
        source.available = false
        controller.networkSwitchMayHaveChanged()
        let before = ears(recorder).count
        controller.show(.home)
        #expect(ears(recorder).count == before, "switch off: no ear")
        #expect(controller.status == .networkOff)
        // The switch comes back and Location is revoked: Away is My location.
        source.available = true
        recorder.permission = .denied
        recorder.clock = now0.addingTimeInterval(130)
        controller.show(.away)
        #expect(controller.status == .locationOff)
        #expect(ears(recorder).count == before, "Location off: no ear")
    }

    @Test("A stopped module publishes no ear for a place change")
    func noEarWhenStopped() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        await eventually { source.forecasts.count == 2 }
        await eventually { controller.status == .ready }
        controller.stop()
        let before = ears(recorder).count
        recorder.clock = now0.addingTimeInterval(130)
        controller.show(.home)
        #expect(ears(recorder).count == before, "a flip to a place with a cached report, after stop, shows nothing")
        #expect(source.forecasts.count == 2, "and reads nothing")
    }

    @Test("Pressing Refresh while a wake's read is held keeps the wake's mark")
    func refreshKeepsTheMark() async {
        let source = StubSource()
        source.failure = .unreachable
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .failed(.unreachable) }
        recorder.clock = now0.addingTimeInterval(20)
        controller.didWake()
        recorder.clock = now0.addingTimeInterval(30)
        controller.refreshByRequest()
        await settle()
        #expect(source.forecasts.count == 1, "both are held by the minute")
        recorder.clock = now0.addingTimeInterval(61)
        timer.fire()
        await eventually { source.forecasts.count == 2 }
        await eventually { timer.isSet }
        #expect(timer.delays.last == WeatherController.wakeRetry, "\(timer.delays)")
    }

    @Test("A wake's mark survives the timer that only ends a stale ear")
    func earOnlyRearmKeepsTheMark() async {
        let source = StubSource()
        // The report is 7180 s old when it arrives: 20 s from stale.
        source.report = Fixtures.report(now: now0.addingTimeInterval(-7180), hours: [.partlyCloudy])
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(10)
        controller.didWake()
        await settle()
        #expect(source.forecasts.count == 1, "held by the minute")
        #expect((timer.delays.last ?? .infinity) <= 10, "the timer is the ear-only one, short: \(timer.delays)")
        source.failure = .unreachable
        recorder.clock = now0.addingTimeInterval(21)
        timer.fire()
        await settle()
        #expect(recorder.ended.contains(WeatherActivity.conditions), "the ear is over")
        #expect(source.forecasts.count == 1, "and nothing was asked for")
        recorder.clock = now0.addingTimeInterval(61)
        timer.fire()
        await eventually { source.forecasts.count == 2 }
        await eventually { timer.isSet }
        #expect(timer.delays.last == WeatherController.wakeRetry, "\(timer.delays)")
    }

    @Test("Filling a slot forgets every cached report no slot holds; the same city in both slots and the same city again keep theirs")
    func reportsPruned() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        await eventually { source.forecasts.count == 2 }
        await eventually { controller.status == .ready }
        #expect(controller.reports.keys.contains(zurich.id))
        let bern = WeatherPlace(name: "Bern", detail: "Switzerland", coordinate: WeatherCoordinate(latitude: 46.95, longitude: 7.45)!)
        // Clearing keeps the report for a moment; choosing the same city again shows it.
        controller.clearPlace(in: .home)
        #expect(controller.reports.keys.contains(zurich.id), "a cleared slot keeps its report")
        controller.choose(zurich, for: .home)
        #expect(controller.reports.keys.contains(zurich.id), "the same city again keeps it")
        // The same city in both slots: replacing Home leaves Away's report.
        controller.choose(oslo, for: .home)
        #expect(controller.reports.keys.contains(oslo.id), "held by both slots")
        #expect(!controller.reports.keys.contains(zurich.id), "Zurich is in no slot now")
        // Clearing Home then choosing Bern forgets what no slot holds, a "My location" report included.
        controller.clearPlace(in: .home)
        controller.choose(bern, for: .home)
        #expect(Set(controller.reports.keys).isSubset(of: [oslo.id, bern.id]))
    }

    @Test("Searches go at least a second apart, and a newer one replaces the one waiting")
    func searchSpacing() async {
        let source = StubSource()
        source.places = [zurich]
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.search("Zur")
        await eventually { source.searches == ["Zur"] }
        #expect(recorder.waits.isEmpty, "the first search waits for nothing")
        controller.search("Zuri")
        await eventually { recorder.waits.count == 1 }
        #expect(recorder.waits == [WeatherController.searchSpacing], "the next one inside the second waits out the rest")
        await eventually { source.searches.count == 2 }
        #expect(source.searches == ["Zur", "Zuri"])
    }

    @Test("A clock set back never makes a search wait longer than the spacing")
    func searchSpacingClockBack() async {
        let source = StubSource()
        source.places = [zurich]
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.search("Zur")
        await eventually { source.searches == ["Zur"] }
        recorder.clock = now0.addingTimeInterval(-3600)
        controller.search("Zuri")
        await eventually { recorder.waits.count == 1 }
        #expect(recorder.waits.allSatisfy { $0 <= WeatherController.searchSpacing }, "\(recorder.waits)")
    }
}
