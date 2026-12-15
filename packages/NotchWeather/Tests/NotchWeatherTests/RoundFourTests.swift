//
//  RoundFourTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
@testable import NotchWeather
import Testing

@MainActor
@Suite("Round four of the council: a held wake read, the ear after a flip, and the caps on an answer")
struct RoundFourTests {
    private func settle() async {
        for _ in 0 ..< 10 { await Task.yield() }
    }

    private func ears(_ recorder: Recorder) -> Int {
        recorder.published.filter { $0.id.key == WeatherActivity.conditions }.count
    }

    @Test("A wake read held back by the minute keeps its quick retry")
    func heldWakeRead() async {
        let source = StubSource()
        source.failure = .unreachable
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .failed(.unreachable) }
        // The Mac wakes inside the minute of that failure: the read waits for the minute, marked as the wake's.
        recorder.clock = now0.addingTimeInterval(20)
        controller.didWake()
        await settle()
        #expect(source.forecasts.count == 1)
        #expect((timer.delays.last ?? .infinity) <= WeatherController.manualRefreshSpacing)
        recorder.clock = now0.addingTimeInterval(61)
        timer.fire()
        await eventually { source.forecasts.count == 2 }
        await eventually { timer.isSet }
        #expect(timer.delays.last == WeatherController.wakeRetry, "\(timer.delays)")
    }

    @Test("A wake with an old report inside the minute of the last request waits for the minute too")
    func staleReportWakeWaits() async {
        let source = StubSource()
        // The answer's own time is 20 minutes old when it arrives.
        source.report = Fixtures.report(now: now0.addingTimeInterval(-20 * 60), hours: [.partlyCloudy])
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(20)
        controller.didWake()
        await settle()
        #expect(source.forecasts.count == 1, "inside the minute of the last request")
    }

    @Test("A flip to a place with no report ends the old place's ear")
    func flipToUnreadPlace() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        await eventually { controller.status == .ready }
        source.failure = .unreachable
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        #expect(recorder.ended.contains(WeatherActivity.conditions), "no cloud of Home's weather over Away's")
        await eventually { controller.status == .failed(.unreachable) }
    }

    @Test("A flip back after the minute shows the cached report's ear at once, even while the read fails")
    func flipBackAfterTheMinute() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        await eventually { source.forecasts.count == 2 }
        await eventually { controller.status == .ready }
        source.failure = .unreachable
        recorder.clock = now0.addingTimeInterval(130)
        let before = ears(recorder)
        controller.show(.home)
        #expect(ears(recorder) == before + 1, "Home's ear is back before the read answers")
        await eventually { controller.status == .failed(.unreachable) }
    }

    @Test("A flip to a place whose cached report is over two hours old shows no new ear")
    func flipToOldReport() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source, settings: settings(away: oslo))
        controller.start()
        await eventually { controller.status == .ready }
        // Away's report arrives already three hours old.
        source.report = Fixtures.report(now: now0.addingTimeInterval(-3 * 3600), hours: [.partlyCloudy])
        recorder.clock = now0.addingTimeInterval(61)
        controller.show(.away)
        await eventually { source.forecasts.count == 2 }
        await eventually { controller.status == .ready }
        source.report = Fixtures.report(hours: [.partlyCloudy])
        recorder.clock = now0.addingTimeInterval(130)
        controller.show(.home)
        await eventually { source.forecasts.count == 3 }
        await eventually { controller.status == .ready }
        recorder.clock = now0.addingTimeInterval(150)
        let ears = { recorder.published.filter { $0.id.key == WeatherActivity.conditions }.count }
        let ended = { recorder.ended.filter { $0 == WeatherActivity.conditions }.count }
        let (earsBefore, endedBefore) = (ears(), ended())
        controller.show(.away)
        #expect(ears() == earsBefore, "no new ear for a report that old")
        #expect(ended() == endedBefore + 1, "and Home's ear, which was showing, is ended by the flip")
    }

    @Test("A forecast keeps at most 16 days and a search at most 8 cities")
    func caps() throws {
        let days = (0 ..< 40).map { 1_795_564_800 + $0 * 86400 }
        let list = days.map(String.init).joined(separator: ",")
        let json = """
        {"utc_offset_seconds": 0, "current": {"time": 1795609800, "temperature_2m": 5},
         "daily": {"time": [\(list)]}}
        """
        let report = try OpenMeteoParser.forecast(from: Data(json.utf8), fetchedAt: now0)
        #expect(report.daily.count == OpenMeteoParser.dailyLimit)
        let cities = (0 ..< 30).map { #"{"name": "City\#($0)", "latitude": \#($0), "longitude": 1}"# }.joined(separator: ",")
        let places = try OpenMeteoParser.places(from: Data(#"{"results": [\#(cities)]}"#.utf8))
        #expect(places.count == OpenMeteoParser.placeLimit)
    }
}
