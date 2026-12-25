//
//  NetworkReturnTests.swift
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
@Suite("After a failed read, the network's return makes one read ahead of the retry, and moves no other")
struct NetworkReturnTests {
    private let source = StubSource()
    private let recorder = Recorder()
    private let timer = ManualTimer()

    private func at(_ seconds: TimeInterval) {
        recorder.elapsed = seconds
    }

    private func settled(_ controller: WeatherController) async {
        await eventually { controller.status != .loading }
    }

    /// Fires the timer at the moment it is due, and waits for the read it makes. Returns that moment, in seconds from the start.
    /// `due` gives the moment when time has passed since the timer was set.
    @discardableResult
    private func fire(_ controller: WeatherController, at due: TimeInterval? = nil) async -> TimeInterval {
        recorder.elapsed = due ?? recorder.elapsed + (timer.delays.last ?? 0)
        timer.fire()
        await settled(controller)
        return recorder.elapsed
    }

    /// A controller whose first read, at 0 seconds, failed.
    private func failed(settings: WeatherSettings = withHome()) async -> WeatherController {
        source.failure = .unreachable
        let controller = recorder.controller(source: source, timer: timer, settings: settings)
        controller.start()
        await settled(controller)
        return controller
    }

    @Test("Back 3 seconds after a launch with no network: the read goes a minute after the last, not after 5")
    func launchOffline() async {
        let controller = await failed()
        #expect(timer.delays == [300])
        at(3)
        recorder.networkReturned()
        #expect(source.forecasts.count == 1, "the failed request may have gone out, so the minute counts from it")
        #expect(timer.delays.last == 57)
        source.failure = nil
        #expect(await fire(controller) == 60)
        #expect(controller.status == .ready)
        #expect(source.forecasts.count == 2)
        #expect(timer.delays.last == WeatherController.refreshInterval)
    }

    @Test("Back long after the last request: the read goes once the network has had 5 seconds to settle")
    func longOutage() async {
        let controller = await failed()
        await fire(controller)
        await fire(controller)
        #expect(timer.delays == [300, 600, 1200])
        at(1200)
        recorder.networkReturned()
        #expect(timer.delays.last == WeatherEarlyRead.settle)
        source.failure = nil
        #expect(await fire(controller) == 1205)
        #expect(controller.status == .ready)
    }

    @Test("An early read that fails leaves every later read where it was: 5, 10, 20 and 30 minutes")
    func retriesKeepTheirTimes() async {
        let controller = await failed()
        at(100)
        recorder.networkReturned()
        var reads: [TimeInterval] = [0]
        for _ in 0 ..< 5 { reads.append(await fire(controller)) }
        #expect(reads == [0, 105, 300, 900, 2100, 3900])
    }

    /// Runs an hour of a route that is up for `up` seconds after each `down` without one, to a server that never answers. Returns
    /// when each read was made.
    private func hour(up: TimeInterval, down: TimeInterval) async -> [TimeInterval] {
        let controller = await failed()
        var reads: [TimeInterval] = [0]
        var due: TimeInterval = 300
        var isUp = false
        var change = down
        while min(due, change) < 3600 {
            let armed = timer.delays.count
            if due <= change {
                at(due)
                timer.fire()
                await settled(controller)
                reads.append(due)
                due += timer.delays.last ?? 0
                continue
            }
            at(change)
            isUp.toggle()
            if isUp { recorder.networkReturned() } else { recorder.networkLost() }
            if timer.delays.count > armed { due = change + (timer.delays.last ?? 0) }
            change += isUp ? up : down
        }
        #expect(source.forecasts.count == reads.count)
        return reads
    }

    @Test("A route that comes back every 40 seconds to a dead server costs one request in the hour, a minute from any other")
    func flapping() async {
        #expect(await hour(up: 30, down: 10) == [0, 60, 300, 900, 2100], "4 without the network's return")
    }

    @Test("A route never up for 5 seconds costs none, and the retries keep their times")
    func flappingFast() async {
        #expect(await hour(up: 4, down: 3) == [0, 300, 900, 2100])
    }

    @Test("Back, gone 2 seconds later and back again: the one early read waits for the network that stays")
    func dropWhileWaiting() async {
        let controller = await failed()
        await fire(controller)
        await fire(controller)
        at(1200)
        recorder.networkReturned()
        #expect(timer.delays.last == 5)
        at(1202)
        recorder.networkLost()
        #expect(timer.delays.last == 898, "the timer is back at the retry due at 2100")
        at(1208)
        recorder.networkReturned()
        #expect(timer.delays.last == 5, "the 5 seconds start over")
        #expect(await fire(controller) == 1213)
        #expect(source.forecasts.count == 4)
        #expect(timer.delays.last == 887, "and the retry is still at 2100")
        // It has gone out, so another return makes no other.
        let armed = timer.delays.count
        recorder.networkLost()
        recorder.networkReturned()
        #expect(timer.delays.count == armed)
        #expect(await fire(controller) == 2100)
    }

    @Test("The network going moves no read but the early one: not a retry, and not a Refresh that waits for the minute")
    func dropLeavesOtherReads() async {
        let controller = await failed()
        at(5)
        recorder.networkLost()
        #expect(timer.delays == [300])
        at(10)
        recorder.networkReturned()
        at(20)
        controller.refreshByRequest()
        #expect(timer.delays.last == 40)
        let armed = timer.delays.count
        at(30)
        recorder.networkLost()
        #expect(timer.delays.count == armed)
        await fire(controller, at: 60)
        #expect(source.forecasts.count == 2)
        #expect(timer.delays.last == 240, "and the retry is still at 300")
    }

    @Test("The network going after the retry's time has passed, as after a sleep, leaves the overdue timer to read")
    func dropAfterRetryPassed() async {
        let controller = await failed()
        at(100)
        recorder.networkReturned()
        #expect(timer.delays == [300, 5])
        at(400)
        recorder.networkLost()
        #expect(timer.delays == [300, 5], "no retry is left to go back to")
        #expect(timer.isSet)
        await fire(controller, at: 400)
        #expect(source.forecasts.count == 2)
        #expect(timer.delays.last == 600, "this read was the retry, so the backoff goes on")
    }

    /// Back at 236 the early read would go at 241, 59 seconds before the retry; back at 235, a whole minute before it.
    @Test("A retry due within a minute of the early read is left to do it", arguments: zip([236.0, 235], [[300.0], [300, 5]]))
    func nearRetryIsLeft(back: TimeInterval, delays: [TimeInterval]) async {
        let controller = await failed()
        at(back)
        recorder.networkReturned()
        #expect(timer.delays == delays)
        #expect(controller.timerIsEarly == (delays.count > 1))
    }

    @Test("Back 5 seconds after a wake: the wake's quick retry is left to do it")
    func wakeRetryIsLeft() async {
        let controller = await failed()
        at(3600)
        controller.didWake()
        await settled(controller)
        #expect(timer.delays.last == WeatherController.wakeRetry)
        let armed = timer.delays.count
        at(3605)
        recorder.networkReturned()
        #expect(timer.delays.count == armed)
        #expect(!controller.timerIsEarly)
        await fire(controller, at: 3630)
        #expect(source.forecasts.count == 3)
    }

    @Test("Back 2 minutes after a wake: read then, though an earlier return was used up")
    func wakeStartsOver() async {
        let controller = await failed()
        at(100)
        recorder.networkReturned()
        await fire(controller)
        at(3600)
        controller.didWake()
        await settled(controller)
        await fire(controller)
        #expect(timer.delays.last == 300, "the wake's one quick retry failed too")
        at(3720)
        recorder.networkReturned()
        #expect(timer.delays.last == 5)
        source.failure = nil
        #expect(await fire(controller) == 3725)
        #expect(controller.status == .ready)
    }

    @Test("A report gives the next failure an early read of its own")
    func reportStartsOver() async {
        let controller = await failed()
        at(100)
        recorder.networkReturned()
        source.failure = nil
        #expect(await fire(controller) == 105)
        source.failure = .unreachable
        await fire(controller)
        #expect(timer.delays.last == 300)
        recorder.clock += 100
        recorder.networkReturned()
        #expect(timer.delays.last == 5)
    }

    @Test("Refresh pressed while the early read waits keeps the minute, and its failure leaves the retry where it was too")
    func refreshWhileWaiting() async {
        let controller = await failed()
        at(10)
        recorder.networkReturned()
        at(20)
        controller.refreshByRequest()
        #expect(source.forecasts.count == 1)
        #expect(timer.delays.last == 40)
        #expect(await fire(controller) == 60)
        #expect(timer.delays.last == 240)
    }

    @Test("A return while a read is loading starts nothing")
    func returnWhileLoading() async {
        let controller = await failed()
        source.holds = true
        // Pressed long before the retry, which no longer counts once this read has gone.
        at(100)
        controller.refreshByRequest()
        await eventually { source.forecasts.count == 2 }
        recorder.networkReturned()
        #expect(controller.status == .loading)
        #expect(!timer.isSet)
        source.release()
        await settled(controller)
        #expect(source.forecasts.count == 2)
        #expect(timer.delays == [300, 600])
    }

    @Test("The date changed while the early read loads: the retry keeps its time", arguments: [-7200.0, -600, 100, 300, 7200])
    func clockChangedWhileLoading(by change: TimeInterval) async {
        let controller = await failed()
        at(100)
        recorder.networkReturned()
        source.holds = true
        at(105)
        timer.fire()
        await eventually { source.forecasts.count == 2 }
        recorder.changeClock(by: change)
        source.holds = false
        source.release()
        await settled(controller)
        #expect(timer.delays.last == 195)
        #expect(await fire(controller) == 300)
        #expect(await fire(controller) == 900)
    }

    @Test("The date changed just before the network returns: the early read still keeps the minute", arguments: [-600.0, 100, 7200])
    func clockChangedBeforeReturn(by change: TimeInterval) async {
        let controller = await failed()
        at(2)
        recorder.changeClock(by: change)
        at(3)
        recorder.networkReturned()
        #expect(timer.delays.last == 57)
        #expect(await fire(controller) == 60)
        #expect(await fire(controller) == 300)
    }

    @Test("The date set back during a wake's quick retry: the network's return leaves that retry alone")
    func clockSetBackDuringWakeRetry() async {
        let controller = await failed()
        at(3600)
        controller.didWake()
        await settled(controller)
        #expect(timer.delays.last == WeatherController.wakeRetry)
        let armed = timer.delays.count
        recorder.changeClock(by: -600)
        at(3605)
        recorder.networkReturned()
        #expect(timer.delays.count == armed)
        await fire(controller, at: 3630)
        #expect(source.forecasts.count == 3)
    }

    @Test("The date set forward doesn't let Refresh or a wake inside the minute")
    func clockSetForwardKeepsSpacing() async {
        let controller = await failed()
        recorder.changeClock(by: 100)
        at(10)
        controller.refreshByRequest()
        #expect(timer.delays.last == 50)
        at(20)
        controller.didWake()
        #expect(timer.delays.last == 40)
        #expect(source.forecasts.count == 1)
    }

    @Test("The switch turned off while a read loads: its failure starts no listening and no timer, before the change is told")
    func switchOffWhileLoading() async {
        source.failure = .unreachable
        source.holds = true
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await eventually { source.forecasts.count == 1 }
        source.available = false
        source.release()
        await settled(controller)
        #expect(controller.status == .networkOff)
        #expect(recorder.routeWatchesBegun == 0)
        #expect(!timer.isSet)
    }

    @Test("The timer that only ends a stale ear keeps the retry the early read goes ahead of")
    func staleEar() async {
        source.report = Fixtures.report(hours: [.partlyCloudy])
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await settled(controller)
        // Every read since has failed. The last, at 7100, set a retry for 7400, and the ear goes stale at 7200.
        source.failure = .unreachable
        at(7100)
        controller.refresh()
        await settled(controller)
        #expect(timer.delays.last == 100, "the ear's moment comes first")
        at(7100 + 38)
        recorder.networkReturned()
        #expect(timer.delays.last == 22, "the minute since the last request")
        #expect(await fire(controller) == 7160)
        #expect(timer.delays.last == 40, "the ear's moment again")
        at(7200)
        timer.fire()
        #expect(recorder.ended.contains(WeatherActivity.conditions))
        #expect(timer.delays.last == 200, "and the retry is still at 7400")
    }

    @Test("An early read that waits across the ear's own moment is still the early one: the network going cancels it")
    func dropAfterStaleEar() async {
        source.report = Fixtures.report(hours: [.partlyCloudy])
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await settled(controller)
        source.failure = .unreachable
        at(7150)
        controller.refresh()
        await settled(controller)
        at(7153)
        recorder.networkReturned()
        #expect(timer.delays.last == 47, "the ear's moment, at 7200, before the early read at 7210")
        at(7200)
        timer.fire()
        #expect(timer.delays.last == 10)
        at(7205)
        recorder.networkLost()
        #expect(timer.delays.last == 245, "the retry due at 7450")
    }

    @Test("A timer that fires late, as after a sleep: the retry keeps a minute from the early read, or the backoff goes on")
    func lateTimer() async {
        let controller = await failed()
        at(100)
        recorder.networkReturned()
        at(270)
        timer.fire()
        await settled(controller)
        #expect(timer.delays.last == 60, "30 seconds after the retry's time, a minute after this read")

        let slept = Recorder()
        let other = slept.controller(source: source, timer: timer)
        other.start()
        await settled(other)
        slept.elapsed = 100
        slept.networkReturned()
        slept.elapsed = 400
        timer.fire()
        await settled(other)
        #expect(timer.delays.last == 600, "the retry's time has passed, so this read was it")
    }

    @Test("It listens only while a read has failed: once, and not after a report, a stop, the switch or a place that can't be read")
    func listensOnlyAfterAFailure() async {
        let controller = recorder.controller(source: source, timer: timer)
        controller.start()
        await settled(controller)
        await fire(controller)
        #expect(controller.status == .ready)
        #expect(recorder.routeWatchesBegun == 0, "never while reads succeed")

        let endings: [(String, @MainActor () -> Void)] = [
            ("the switch off", {
                source.available = false
                controller.networkSwitchMayHaveChanged()
            }),
            ("the place cleared", { controller.clearPlace(in: .home) }),
            ("a stop", { controller.stop() }),
        ]
        for (index, ending) in endings.enumerated() {
            source.available = true
            controller.networkSwitchMayHaveChanged()
            if controller.settings.home == nil { controller.choose(zurich, for: .home) }
            source.failure = .unreachable
            recorder.clock += 3600
            controller.refresh()
            await settled(controller)
            await fire(controller)
            #expect(recorder.routeWatches == 1, "one, however many reads fail")
            #expect(recorder.routeWatchesBegun == index + 1)
            ending.1()
            #expect(recorder.routeWatches == 0, "\(ending.0)")
            #expect(!timer.isSet, "\(ending.0)")
        }
    }

    @Test("A place whose Location was revoked ends the listening too, and a good report does")
    func listeningEnds() async {
        recorder.permission = .granted
        let here = WeatherPlace(name: "Current location", coordinate: zurich.coordinate, isCurrentLocation: true, setAt: now0)
        let controller = await failed(settings: settings(home: here))
        #expect(recorder.routeWatches == 1)
        recorder.permission = .denied
        await fire(controller)
        #expect(controller.status == .locationOff)
        #expect(recorder.routeWatches == 0)
        recorder.permission = .granted
        recorder.clock += 3600
        controller.refresh()
        await settled(controller)
        #expect(recorder.routeWatches == 1)
        source.failure = nil
        await fire(controller)
        #expect(controller.status == .ready)
        #expect(recorder.routeWatches == 0)
    }

    @Test("The switch turned off while the early read waits: nothing is requested, no timer and no listening remain")
    func switchOffWhileWaiting() async {
        let controller = await failed()
        at(3)
        recorder.networkReturned()
        #expect(timer.isSet)
        source.available = false
        controller.networkSwitchMayHaveChanged()
        #expect(!timer.isSet)
        #expect(recorder.routeWatches == 0)
        at(3600)
        recorder.networkReturned()
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(source.forecasts.count == 1)
        #expect(controller.status == .networkOff)
    }

    @Test("The module listens through its context: not with the switch off, only after a failure, and not once stopped")
    func module() async throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        var config = WeatherSettings()
        config.home = zurich
        config.save(.home, to: recorder.context.defaults)
        let module = WeatherModule()
        try module.start(context: recorder.context)
        #expect(module.controller?.status == .networkOff)
        #expect(recorder.routeWatchers == 0)
        recorder.setNetwork(NotchNetworkGate { _ in throw URLError(.notConnectedToInternet) })
        await eventually { module.controller?.status == .failed(.unreachable) }
        #expect(recorder.routeWatchers == 1)
        #expect(module.controller?.timerDelay == WeatherController.retryFloor)
        recorder.networkRouteChanged(hasNetwork: true)
        #expect((module.controller?.timerDelay ?? .infinity) <= WeatherController.manualRefreshSpacing, "the read is moved up to the minute")
        recorder.setNetwork(nil)
        #expect(recorder.routeWatchers == 0)
        recorder.setNetwork(NotchNetworkGate { _ in throw URLError(.notConnectedToInternet) })
        await eventually { module.controller?.status == .failed(.unreachable) }
        #expect(recorder.routeWatchers == 1)
        module.stop()
        #expect(recorder.routeWatchers == 0)
    }
}
