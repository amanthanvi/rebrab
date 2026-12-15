//
//  PerAppFallbackLogTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// #274: Per-app hiding chosen without a usable Control Center grant says so in the log, at its start and at a pass, once per
/// change, with the reason's category only.
@MainActor
@Suite("Per-app's fallback in the log")
struct PerAppFallbackLogTests {
    /// Records the lines a log would write.
    @MainActor
    private final class Lines {
        var all: [String] = []
    }

    private func log(_ point: PerAppFallbackLog.Point, into lines: Lines) -> PerAppFallbackLog {
        var log = PerAppFallbackLog(point: point)
        log.sink = { lines.all.append($0) }
        return log
    }

    @Test("Each grant state that stops Per-app has its reason, and a usable grant has none")
    func reasons() {
        #expect(PerAppFallbackLog.reason(for: .missing) == .noGrant)
        #expect(PerAppFallbackLog.reason(for: .needsRegrant("anything")) == .grantLapsed)
        #expect(PerAppFallbackLog.reason(for: .readableWithoutGrant) == .notThroughGrant)
        #expect(PerAppFallbackLog.reason(for: .bookmark(refreshed: false)) == nil)
        #expect(PerAppFallbackLog.reason(for: .bookmark(refreshed: true)) == nil)
        #expect(PerAppFallbackLog.reason(for: .fullDiskAccess) == nil)
    }

    @Test("A line is said once per change: the fallback, another reason, and Per-app able to run again")
    func oncePerChange() {
        let lines = Lines()
        var log = log(.pass, into: lines)
        log.note(.bookmark(refreshed: false))
        #expect(lines.all.isEmpty, "nothing to say while it runs")
        log.note(.missing)
        log.note(.missing)
        #expect(lines.all.count == 1, "the second pass says nothing")
        log.note(.needsRegrant("x"))
        #expect(lines.all.count == 2, "another reason")
        log.note(.bookmark(refreshed: false))
        log.note(.fullDiskAccess)
        #expect(lines.all.count == 3, "running again, once")
        #expect(lines.all[2].contains("can run again"))
    }

    @Test("The line names the reason's category only, never a path or the text macOS gave with the grant")
    func noPathOrGrantText() throws {
        let lines = Lines()
        var log = log(.start, into: lines)
        let text = "/Users/someone/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/x.plist refused"
        log.note(.needsRegrant(text))
        let line = try #require(lines.all.first)
        #expect(line.contains(PerAppFallbackLog.Reason.grantLapsed.rawValue))
        #expect(line.contains("its start"))
        for forbidden in ["/", ".plist", "group.com.apple", "refused"] {
            #expect(!line.contains(forbidden), "\(forbidden)")
        }
    }

    // MARK: The two points

    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    /// A mechanism on a scratch controller whose Control Center grant has lapsed, as one refused after re-resolving does.
    private func lapsedMechanism() -> (MenuBarMechanism, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "PerAppFallbackLogTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences([:]), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: false
        )
        let mechanism = MenuBarMechanism(testing: control)
        mechanism.noteAccessLapsed(.tracked)
        return (mechanism, directory)
    }

    @Test("A Per-app pass stopped by a lapsed grant says so once, however many passes it stops")
    func passPointLogs() async {
        let (mechanism, directory) = lapsedMechanism()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lines = Lines()
        mechanism.perAppFallbackLog.sink = { lines.all.append($0) }
        await mechanism.applyPerApp(hide: ["com.example.a"])
        await mechanism.applyPerApp(hide: ["com.example.a"])
        #expect(lines.all.count == 1)
        #expect(lines.all.first?.contains("a hiding pass") == true)
        #expect(lines.all.first?.contains(PerAppFallbackLog.Reason.grantLapsed.rawValue) == true)
        #expect(mechanism.lastHidingError == MenuBarMechanism.trackedGrantMissing, "Settings is told as before")
    }

    @Test("A launch's start of Per-app without a usable grant says so once, and keeps the choice as before")
    func startPointLogs() async {
        let (mechanism, directory) = lapsedMechanism()
        defer { try? FileManager.default.removeItem(at: directory) }
        let experiment = NativeAppHidingExperiment(mechanism: mechanism)
        let lines = Lines()
        experiment.startFallbackLog.sink = { lines.all.append($0) }
        let settings = LayoutSettings()
        await experiment.enable(settings: settings, isLaunch: true)
        await experiment.enable(settings: settings, isLaunch: true)
        #expect(lines.all.count == 1)
        #expect(lines.all.first?.contains("its start") == true)
        #expect(experiment.failedStartNotice == nil, "a launch keeps the choice, as before")
    }
}
