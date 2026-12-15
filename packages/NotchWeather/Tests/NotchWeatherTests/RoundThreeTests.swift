//
//  RoundThreeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
@testable import NotchWeather
import Testing

@MainActor
@Suite("Round three of the council: a flip's state, the wake mark, a repeated location and the stale ear")
struct RoundThreeTests {
    private func settle() async {
        for _ in 0 ..< 10 { await Task.yield() }
    }

    @Test("Clearing a city and choosing it again within the minute shows its report, not \"Choose a city\"")
    func chooseAgain() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        await eventually { controller.status == .ready }
        controller.clearPlace(in: .home)
        #expect(controller.status == .needsPlace)
        controller.choose(zurich, for: .home)
        #expect(controller.status == .ready)
        #expect(controller.report != nil)
        await settle()
        #expect(source.forecasts.count == 1, "the minute holds the read")
    }

    @Test("A wake with the switch off marks nothing: switching on and failing gives the 5-minute floor, not the quick retry")
    func wakeWithSwitchOff() async {
        let source = StubSource()
        source.available = false
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        controller.didWake()
        #expect(controller.status == .networkOff)
        source.available = true
        source.failure = .unreachable
        controller.networkSwitchMayHaveChanged()
        await eventually { controller.status == .failed(.unreachable) }
        #expect(timer.delays.last == WeatherController.retryFloor, "\(timer.delays)")
    }

    @Test("Three failures, a wake, two more failures: the wake's quick retry once, then the floor")
    func failuresWakeFailures() async {
        let source = StubSource()
        source.failure = .unreachable
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .failed(.unreachable) }
        for step in 1 ... 2 {
            recorder.clock = now0.addingTimeInterval(TimeInterval(step) * 120)
            timer.fire()
            await eventually { source.forecasts.count == step + 1 }
            await eventually { timer.isSet }
        }
        recorder.clock = now0.addingTimeInterval(400)
        controller.didWake()
        await eventually { source.forecasts.count == 4 }
        await eventually { timer.isSet }
        #expect(timer.delays.last == WeatherController.wakeRetry, "the wake's read: \(timer.delays)")
        recorder.clock = now0.addingTimeInterval(450)
        timer.fire()
        await eventually { source.forecasts.count == 5 }
        await eventually { timer.isSet }
        #expect(timer.delays.last == WeatherController.retryFloor, "the next failure starts the backoff again: \(timer.delays)")
    }

    @Test("A wake while a read is loading is that read: its failure is retried quickly")
    func wakeDuringLoad() async {
        let source = StubSource()
        source.holds = true
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { source.forecasts.count == 1 }
        controller.didWake()
        source.holds = false
        source.failure = .unreachable
        source.release()
        await eventually { controller.status == .failed(.unreachable) }
        #expect(timer.delays.last == WeatherController.wakeRetry, "\(timer.delays)")
    }

    @Test("A wake during a load resets the failures: after earlier failures, the retry's failure starts the backoff over")
    func wakeDuringLoadResetsFailures() async {
        let source = StubSource()
        source.failure = .unreachable
        let recorder = Recorder()
        let timer = ManualTimer()
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { controller.status == .failed(.unreachable) }
        // A second failure, then a read that is held while the Mac wakes.
        recorder.clock = now0.addingTimeInterval(400)
        timer.fire()
        await eventually { source.forecasts.count == 2 }
        await eventually { timer.isSet }
        source.holds = true
        recorder.clock = now0.addingTimeInterval(1000)
        timer.fire()
        await eventually { source.forecasts.count == 3 }
        controller.didWake()
        source.holds = false
        source.release()
        await eventually { timer.delays.last == WeatherController.wakeRetry }
        recorder.clock = now0.addingTimeInterval(1100)
        timer.fire()
        await eventually { source.forecasts.count == 4 }
        await eventually { timer.isSet && timer.delays.last != WeatherController.wakeRetry }
        #expect(timer.delays.last == WeatherController.retryFloor, "\(timer.delays)")
    }

    @Test("A failed status with a fresh report is read on a wake only after the minute")
    func failedStatusWake() async {
        let source = StubSource()
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        await eventually { controller.status == .ready }
        // The next scheduled read fails, so the status is failed while the report is still fresh.
        source.failure = .unreachable
        recorder.clock = now0.addingTimeInterval(61)
        controller.refreshByRequest()
        await eventually { controller.status == .failed(.unreachable) }
        #expect(source.forecasts.count == 2)
        recorder.clock = now0.addingTimeInterval(90)
        controller.didWake()
        await settle()
        #expect(source.forecasts.count == 2, "inside the minute of the failed request")
        recorder.clock = now0.addingTimeInterval(125)
        controller.didWake()
        await eventually { source.forecasts.count == 3 }
    }

    @Test("\"Use my location\" pressed again at the same spot keeps the alert memory of that place")
    func locationAgain() async {
        let source = StubSource()
        source.report = Fixtures.report(hours: [.partlyCloudy, .partlyCloudy, .moderateRain])
        let recorder = Recorder()
        recorder.permission = .granted
        let controller = recorder.controller(source: source, settings: settings(home: nil))
        controller.start()
        controller.choose(WeatherPlace(name: "Current location", coordinate: zurich.coordinate, isCurrentLocation: true, setAt: now0), for: .home)
        await eventually { !controller.alerts.isEmpty }
        let banners = { recorder.published.filter { $0.id.key == WeatherActivity.alert }.count }
        #expect(banners() == 1)
        recorder.clock = now0.addingTimeInterval(120)
        controller.choose(
            WeatherPlace(name: "Current location", coordinate: zurich.coordinate, isCurrentLocation: true, setAt: recorder.clock),
            for: .home
        )
        await eventually { source.forecasts.count == 2 }
        await eventually { controller.status == .ready }
        #expect(banners() == 1, "the same rain isn't said again")
    }

    @Test("A request within the minute still ends a stale ear")
    func waitingBranchEndsStaleEar() async {
        let source = StubSource()
        // A report already over two hours old when it arrives (its time is the answer's).
        source.report = Fixtures.report(now: now0.addingTimeInterval(-3 * 3600), hours: [.partlyCloudy])
        let recorder = Recorder()
        let controller = recorder.controller(source: source)
        controller.start()
        await eventually { controller.status == .ready }
        #expect(!recorder.ended.contains(WeatherActivity.conditions), "published when it arrived")
        controller.refreshByRequest()
        await settle()
        #expect(source.forecasts.count == 1, "the minute holds the read")
        #expect(recorder.ended.contains(WeatherActivity.conditions))
    }
}
