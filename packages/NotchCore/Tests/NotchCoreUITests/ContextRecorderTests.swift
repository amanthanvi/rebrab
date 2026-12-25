//
//  ContextRecorderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import NotchModuleTestSupport
import Testing

@MainActor
@Suite("ContextRecorder")
struct ContextRecorderTests {
    @Test("Records publishes, ends and log lines for its module")
    func recordsActivityAndLogs() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        let context = recorder.context
        let activity = Activity(id: context.activityID("rain"), createdAt: context.now)

        context.publish(activity)
        context.end(key: "rain")
        context.log(.warning, "hello")

        #expect(recorder.published == [activity])
        #expect(recorder.ended == [ActivityID(module: "weather", key: "rain")])
        #expect(recorder.logs == [ContextRecorder.LogLine(level: .warning, message: "hello")])
    }

    @Test("Counts each time its module asks to open or close the tray on its own page")
    func ownPageToggles() throws {
        let recorder = try ContextRecorder(module: "shelf")
        defer { recorder.tearDown() }
        #expect(recorder.ownPageToggles == 0)
        recorder.context.toggleOwnPage()
        recorder.context.toggleOwnPage()
        #expect(recorder.ownPageToggles == 2)
    }

    @Test("Answers permissions from its settings, read at each call")
    func permissions() async throws {
        let recorder = try ContextRecorder(module: "calendar", permissionStatus: { $0 == .calendars ? .granted : .denied })
        defer { recorder.tearDown() }
        let context = recorder.context

        #expect(context.permissionStatus(.calendars) == .granted)
        #expect(context.permissionStatus(.location) == .denied)
        #expect(await !context.requestPermission(.calendars))
        recorder.requestResult = true
        #expect(await context.requestPermission(.location))
        #expect(recorder.permissionRequests == [.calendars, .location])
    }

    @Test("Counts network reads and hands out the gate it holds")
    func network() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        let context = recorder.context

        #expect(context.network == nil)
        recorder.networkGate = NotchNetworkGate { _ in throw URLError(.notConnectedToInternet) }
        #expect(context.network != nil)
        #expect(recorder.networkReads == 2)
    }

    @Test("Defaults go to a scratch suite that tearDown removes")
    func scratchDefaults() throws {
        let recorder = try ContextRecorder(module: "shelf")
        let context = recorder.context
        let clock = Date(timeIntervalSinceReferenceDate: 5)
        recorder.now = clock

        context.defaults.set(true, forKey: "flag")
        #expect(recorder.store.bool(forKey: "Notch.shelf.flag"))
        #expect(UserDefaults.standard.object(forKey: "Notch.shelf.flag") == nil)
        #expect(context.now == clock)

        recorder.tearDown()
        #expect(recorder.store.object(forKey: "Notch.shelf.flag") == nil)
    }

    @Test("A module can watch the network switch through its context, and stop watching")
    func watchesTheNetworkSwitch() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        let context = recorder.context
        var calls = 0
        let stop = context.observeNetwork { calls += 1 }
        #expect(recorder.networkWatchers == 1)
        recorder.setNetwork(NotchNetworkGate { _ in throw URLError(.cancelled) })
        #expect(calls == 1)
        #expect(context.network != nil)
        recorder.setNetwork(nil)
        #expect(calls == 2)
        #expect(context.network == nil)
        stop()
        recorder.setNetwork(nil)
        #expect(calls == 2)
        #expect(recorder.networkWatchers == 0)
    }

    @Test("A module can listen for the Mac losing its network and getting one back through its context, and stop listening")
    func listensForTheNetworkRoute() throws {
        let recorder = try ContextRecorder(module: "weather")
        defer { recorder.tearDown() }
        var told: [Bool] = []
        let stop = recorder.context.observeNetworkRoute { told.append($0) }
        #expect(recorder.routeWatchers == 1)
        recorder.networkRouteChanged(hasNetwork: false)
        recorder.networkRouteChanged(hasNetwork: true)
        #expect(told == [false, true])
        stop()
        recorder.networkRouteChanged(hasNetwork: false)
        #expect(told == [false, true])
        #expect(recorder.routeWatchers == 0)
    }

    @Test("A context made without a watcher has one that does nothing")
    func defaultWatcherIsInert() {
        let context = NotchModuleContext(
            module: "x", defaults: NotchDefaults(store: .standard, module: "x"), publish: { _ in }, end: { _ in },
            permissionStatus: { _ in .notAsked }, requestPermission: { _ in false }, network: { nil }, log: { _, _ in }
        )
        let stop = context.observeNetwork { Issue.record("never called") }
        stop()
        let stopRoute = context.observeNetworkRoute { _ in Issue.record("never called") }
        stopRoute()
    }
}
