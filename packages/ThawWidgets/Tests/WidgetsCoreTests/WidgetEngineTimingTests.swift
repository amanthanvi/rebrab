//
//  WidgetEngineTimingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@_spi(Testing) import ThawModuleKit
@testable import WidgetsCore

@MainActor
private final class QuietPublisher: WidgetItemPublishing {
    func apply(_: WidgetPresentation, for _: WidgetDefinition) { /* The test reads the script's own log. */ }
    func remove(widget _: WidgetDefinition, permanently _: Bool) { /* Nothing to take down. */ }
}

@MainActor
private final class QuietReadings: ReadingsProviding {
    func read(needs _: SourceNeeds, now _: Date) -> SourceReadings { SourceReadings() }
    func stop() { /* Nothing is held. */ }
}

private final class MemoryLibrary: WidgetLibraryStoring {
    var library = WidgetLibrary()
    func load() -> WidgetLibrary { library }
    func save(_: WidgetLibrary) { /* Not kept. */ }
}

extension ProgramTests {
@MainActor
@Suite("A script runs again one interval after it finished, on the engine's own timer")
struct WidgetEngineTimingTests {
    @Test("A slow script isn't held to the next beat of a fixed grid")
    func slowScriptFollowsItsOwnDueDate() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "WidgetTiming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appending(path: "log.txt")
        let script = folder.appending(path: "slow.sh")
        // Notes when it started with millisecond precision, takes a second, then prints.
        try Data("""
        #!/bin/sh
        /usr/bin/perl -MTime::HiRes=time -e 'printf "%.3f\\n", time' >> '\(log.path)'
        sleep 1
        echo ok
        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var settings = ScriptSettings(intervalSeconds: 2)
        settings.chooseProgram(script)
        let widget = WidgetDefinition(title: "Slow", nodes: [
            WidgetNode(id: "s", name: "Script", kind: .script(settings)),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["s"]),
        ])
        let store = MemoryLibrary()
        store.library = WidgetLibrary(widgets: [widget])
        let engine = WidgetEngine(
            store: store, publisher: QuietPublisher(), readings: QuietReadings(), external: ExternalSources(networkSwitch: { false })
        )
        engine.start()
        var starts: [Double] = []
        for _ in 0 ..< 400 where starts.count < 3 {
            try await Task.sleep(for: .milliseconds(50))
            starts = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Double($0) }
        }
        engine.stop()
        // The run in flight is cancelled and reaped on its own thread; the next test counts running programs.
        for _ in 0 ..< 200 where BoundedCommand.runningCount > 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(starts.count >= 3, "the script should have run three times in 20 s")
        // It started, took a second, and is due an interval (2 s) after it ended: 3 s after it started. A fixed
        // beat of 2 s would run it every 4 s or more, never sooner. Other tests share the machine, so one gap may
        // be late; the shortest is what shows when the next run was due.
        let gaps = zip(starts, starts.dropFirst()).map { $1 - $0 }
        let shortest = try #require(gaps.min())
        #expect(shortest > 2.9 && shortest < 3.9, "gaps were \(gaps)")
    }
    @Test("A script that takes longer than its interval wakes the engine about once per run, not thousands of times")
    func longRunDoesNotSpin() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "WidgetSpin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appending(path: "long.sh")
        try Data("#!/bin/sh\nsleep 3\necho ok\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var settings = ScriptSettings(intervalSeconds: 2)
        settings.chooseProgram(script)
        let widget = WidgetDefinition(title: "Long", nodes: [
            WidgetNode(id: "s", name: "Script", kind: .script(settings)),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["s"]),
        ])
        let store = MemoryLibrary()
        store.library = WidgetLibrary(widgets: [widget])
        let engine = WidgetEngine(
            store: store, publisher: QuietPublisher(), readings: QuietReadings(), external: ExternalSources(networkSwitch: { false })
        )
        engine.start()
        try await Task.sleep(for: .seconds(8))
        engine.stop()
        // Runs at 0 and about 5 and 10 s; each wakes the engine to start it and each ends with a call to arm.
        #expect(engine.wakeCount <= 6, "woke \(engine.wakeCount) times in 8 s")
        for _ in 0 ..< 200 where BoundedCommand.runningCount > 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
}
