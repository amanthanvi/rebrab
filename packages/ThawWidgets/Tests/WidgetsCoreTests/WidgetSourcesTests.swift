//
//  WidgetSourcesTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Testing
@_spi(Testing) import ThawModuleKit
@testable import WidgetsCore

/// A throwaway folder with scripts in it.
private struct Scripts {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "WidgetScripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func make(_ name: String, _ body: String, mode: Int = 0o755) throws -> String {
        let url = folder.appending(path: name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url.path
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// The processes that are children of this one.
private func childCount() -> Int {
    let pipe = Pipe()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-P", "\(getpid())", "-x", "sleep"]
    process.standardOutput = pipe
    try? process.run()
    process.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").count
}

/// Everything that starts a program counts processes for the whole test process, so these run one at a time.
@Suite("Programs that widgets start", .serialized)
enum ProgramTests {}

extension ProgramTests {
@Suite("A script runs bounded: in its own group, with a limit on time and output, and is always reaped")
struct BoundedCommandTests {
    @Test("A program's output comes back, with no input and a clean environment")
    func output() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("hi.sh", "echo \"hello $SECRET_FROM_TEST\"; echo second")
        setenv("SECRET_FROM_TEST", "leaked", 1)
        defer { unsetenv("SECRET_FROM_TEST") }
        #expect(await BoundedCommand.run([path], timeout: 5) == "hello \nsecond\n")
        #expect(BoundedCommand.runningCount == 0)
    }

    @Test("A program that runs past the timeout is stopped with everything it started, and reaped")
    func timeout() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("slow.sh", "sleep 30 & sleep 30")
        let started = Date()
        #expect(await BoundedCommand.run([path], timeout: 0.5) == nil)
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(BoundedCommand.runningCount == 0)
        #expect(childCount() == 0)
    }

    @Test("A program that prints too much, or fails, gives nothing")
    func limitsAndFailure() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let loud = try scripts.make("loud.sh", "yes")
        #expect(await BoundedCommand.run([loud], timeout: 5, outputLimit: 1024) == nil)
        let failing = try scripts.make("fail.sh", "echo no; exit 3")
        #expect(await BoundedCommand.run([failing], timeout: 5) == nil)
        #expect(await BoundedCommand.run(["/no/such/program"], timeout: 5) == nil)
        #expect(await BoundedCommand.run([], timeout: 5) == nil)
        #expect(BoundedCommand.runningCount == 0)
        #expect(childCount() == 0)
    }

    @Test("Cancelling the task that started a run kills the program at once")
    func cancel() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("forever.sh", "sleep 30")
        let task = Task { await BoundedCommand.run([path], timeout: 20) }
        for _ in 0 ..< 100 where BoundedCommand.runningCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(BoundedCommand.runningCount == 1)
        task.cancel()
        #expect(await task.value == nil)
        #expect(BoundedCommand.runningCount == 0)
        #expect(childCount() == 0)
    }

    /// Whether a process is gone, giving the system a moment to finish with it.
    private func isGone(_ pid: pid_t) async throws -> Bool {
        for _ in 0 ..< 50 {
            if Darwin.kill(pid, 0) == -1, errno == ESRCH { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func pids(in file: String) throws -> [pid_t] {
        try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n").compactMap { pid_t($0) }
    }

    @Test("Everything a script started is gone afterwards, found by the pids it wrote")
    func grandchildren() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let list = scripts.folder.appending(path: "pids").path
        let path = try scripts.make("spawner.sh", "sleep 30 & echo $! > \(list)\nsleep 30 & echo $! >> \(list)\nsleep 30 & echo $! >> \(list)\nsleep 30")
        #expect(await BoundedCommand.run([path], timeout: 0.6) == nil)
        let written = try pids(in: list)
        #expect(written.count == 3)
        for pid in written { #expect(try await isGone(pid)) }
    }

    @Test("A script that ignores SIGTERM is still ended within the bound, with what it started")
    func ignoresTerm() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let list = scripts.folder.appending(path: "pids").path
        let path = try scripts.make("stubborn.sh", "trap '' TERM\nsleep 30 & echo $! > \(list)\nwhile true; do sleep 1; done")
        let started = ContinuousClock.now
        #expect(await BoundedCommand.run([path], timeout: 0.5) == nil)
        #expect(started.duration(to: .now) < .seconds(4))
        for pid in try pids(in: list) { #expect(try await isGone(pid)) }
        #expect(BoundedCommand.runningCount == 0)
    }

    @Test("A script that closes its output early is still given time to finish, and succeeds")
    func closesOutputEarly() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("early.sh", "echo hi\nexec >&-\nsleep 0.4")
        #expect(await BoundedCommand.run([path], timeout: 5) == "hi\n")
    }

    @Test("A script doesn't inherit the module's ignored SIGTERM")
    func signalsAreDefault() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("self-term.sh", "kill -TERM $$\necho survived")
        let previous = signal(SIGTERM, SIG_IGN)
        defer { signal(SIGTERM, previous) }
        // With SIGTERM at its default the script ends itself; had it inherited "ignored" it would print.
        #expect(await BoundedCommand.run([path], timeout: 5) == nil)
    }

    @Test("Quitting kills every program still running, and refuses a run that starts after")
    func terminateAll() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("forever.sh", "sleep 30")
        let task = Task { await BoundedCommand.run([path], timeout: 20) }
        for _ in 0 ..< 100 where BoundedCommand.runningCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        BoundedCommand.terminateAll()
        defer { BoundedCommand.resumeForTesting() }
        #expect(await task.value == nil)
        #expect(BoundedCommand.runningCount == 0)
        #expect(childCount() == 0)
        let quick = try scripts.make("quick.sh", "echo late")
        #expect(await BoundedCommand.run([quick], timeout: 5) == nil)
    }

    @Test("Quitting while programs are being started leaves none of them running")
    func terminateDuringSpawns() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("forever.sh", "sleep 30")
        let tasks = (0 ..< 24).map { _ in Task { await BoundedCommand.run([path], timeout: 20) } }
        // Not waiting for any of them to be registered: some are mid-spawn when the quit comes.
        BoundedCommand.terminateAll()
        defer { BoundedCommand.resumeForTesting() }
        for task in tasks { #expect(await task.value == nil) }
        #expect(BoundedCommand.runningCount == 0)
        for _ in 0 ..< 100 where childCount() > 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(childCount() == 0)
    }

    @Test("Output that stopped at the deadline, or that a child still holds open, isn't a success")
    func truncatedOutput() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        // Prints, sleeps past the deadline, prints again.
        let late = try scripts.make("late.sh", "echo first\nsleep 3\necho second")
        #expect(await BoundedCommand.run([late], timeout: 1) == nil)
        // The program exits at once but leaves a child holding its output open: the output didn't end.
        let held = try scripts.make("held.sh", "echo first\n(sleep 3) &\nexit 0")
        #expect(await BoundedCommand.run([held], timeout: 1) == nil)
        // One that closes its output early and then finishes in time is still a success.
        let closing = try scripts.make("closing.sh", "echo done\nexec >/dev/null\nsleep 0.3")
        #expect(await BoundedCommand.run([closing], timeout: 5) == "done\n")
        #expect(BoundedCommand.runningCount == 0)
    }

    @Test("The pipe ends are close-on-exec and above the standard descriptors")
    func pipeEnds() throws {
        let ends = try #require(BoundedCommand.makePipeForTesting())
        defer { close(ends.read); close(ends.write) }
        #expect(ends.read > 2 && ends.write > 2)
        for end in [ends.read, ends.write] { #expect(fcntl(end, F_GETFD) & FD_CLOEXEC != 0) }
    }
}

@MainActor
@Suite("A script source runs at most once per interval and never overlaps itself")
struct ScriptSourceTests {
    private func widget(_ path: String, interval: Double = 10) -> WidgetDefinition {
        var settings = ScriptSettings(path: path, intervalSeconds: interval, timeoutSeconds: 5)
        if path.hasPrefix("/"), !path.contains("\0") { settings.chooseProgram(URL(fileURLWithPath: path)) }
        return WidgetDefinition(title: "S", nodes: [
            WidgetNode(id: "s", name: "Script", kind: .script(settings)),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["s"]),
        ])
    }

    @Test("A restored widget cannot schedule a program or reuse an approved value")
    func restoredWidget() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("selected.sh", "echo chosen")
        let approved = widget(path)
        let restored = try JSONDecoder().decode(WidgetDefinition.self, from: JSONEncoder().encode(approved))
        let sources = ExternalSources(networkSwitch: { false })
        defer { sources.stopAll() }
        let start = Date()
        #expect(sources.values(for: restored, now: start)["s"] == FlowValue.none)
        #expect(sources.startedReads == 0)
        #expect(sources.earliestDue == nil)
        _ = sources.values(for: approved, now: start)
        for _ in 0 ..< 150 where sources.earliestDue == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sources.values(for: approved, now: start)["s"] == .text("chosen"))
        #expect(sources.values(for: restored, now: start)["s"] == FlowValue.none)
        #expect(sources.earliestDue == nil)
        #expect(sources.startedReads == 1)
    }

    @Test("An executable replaced at the same path gives no value until chosen again")
    func replacedProgram() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("changed.sh", "echo first")
        let file = URL(fileURLWithPath: path)
        var settings = ScriptSettings()
        settings.chooseProgram(file)
        try #require(settings.hasCurrentSelection)
        try FileManager.default.removeItem(at: file)
        _ = try scripts.make("changed.sh", "echo second")
        #expect(!settings.hasCurrentSelection)
        #expect(await settings.read() == FlowValue.none)
        settings.chooseProgram(file)
        #expect(await settings.read() == .text("second"))
    }

    @Test("The first line of its output is the value, and the program isn't started again before the interval")
    func interval() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("seconds.sh", "echo 42; echo ignored")
        let sources = ExternalSources(networkSwitch: { false })
        let start = Date(timeIntervalSinceReferenceDate: 500)
        let definition = widget(path, interval: 10)
        _ = sources.values(for: definition, now: start)
        // A second look while the first run goes on starts nothing.
        _ = sources.values(for: definition, now: start.addingTimeInterval(0.01))
        #expect(sources.startedReads == 1)
        for _ in 0 ..< 150 where sources.heldValueCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sources.values(for: definition, now: start.addingTimeInterval(5))["s"] == .text("42"))
        #expect(sources.startedReads == 1)
        // Early by even a little isn't due: a script never runs more often than its interval.
        _ = sources.values(for: definition, now: start.addingTimeInterval(9.9))
        #expect(sources.startedReads == 1)
        _ = sources.values(for: definition, now: start.addingTimeInterval(10.5))
        #expect(sources.startedReads == 2)
        sources.stopAll()
    }

    @Test("An interval shorter than the least a script is given is raised to it")
    func leastInterval() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("fast.sh", "echo 1")
        let sources = ExternalSources(networkSwitch: { false })
        let start = Date(timeIntervalSinceReferenceDate: 500)
        let definition = widget(path, interval: 0.1)
        _ = sources.values(for: definition, now: start)
        for _ in 0 ..< 150 where sources.heldValueCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = sources.values(for: definition, now: start.addingTimeInterval(1))
        #expect(sources.startedReads == 1)
        _ = sources.values(for: definition, now: start.addingTimeInterval(ScriptSettings.minimumInterval + 1))
        #expect(sources.startedReads == 2)
        sources.stopAll()
    }

    @Test("A program that isn't allowed to run is never run, and gives no value")
    func refusedScript() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let marker = scripts.folder.appending(path: "ran").path
        let open = try scripts.make("open.sh", "touch \(marker)", mode: 0o777)
        let plain = try scripts.make("plain.sh", "touch \(marker)", mode: 0o644)
        let sources = ExternalSources(networkSwitch: { false })
        for path in [open, plain, "/no/such", "", "/tmp/with\0nul"] {
            let definition = widget(path)
            _ = sources.values(for: definition, now: Date())
            for _ in 0 ..< 100 where sources.heldValueCount == 0 {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(sources.values(for: definition, now: Date().addingTimeInterval(1))["s"] == FlowValue.none)
            sources.stopAll()
        }
        #expect(!FileManager.default.fileExists(atPath: marker))
        #expect(BoundedCommand.runningCount == 0)
    }

    @Test("Deleting the widget, or hiding the module, kills a script that is running")
    func killedWithTheWidget() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("forever.sh", "sleep 30")
        let sources = ExternalSources(networkSwitch: { false })
        let definition = widget(path)
        _ = sources.values(for: definition, now: Date())
        for _ in 0 ..< 100 where BoundedCommand.runningCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(BoundedCommand.runningCount == 1)
        sources.forget(widgetID: definition.id)
        for _ in 0 ..< 100 where BoundedCommand.runningCount > 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(BoundedCommand.runningCount == 0)
        #expect(childCount() == 0)
        // The same for hiding every source at once.
        _ = sources.values(for: definition, now: Date().addingTimeInterval(60))
        for _ in 0 ..< 100 where BoundedCommand.runningCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        sources.stopAll()
        for _ in 0 ..< 100 where BoundedCommand.runningCount > 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(BoundedCommand.runningCount == 0)
        #expect(childCount() == 0)
    }

    @Test("A script adds no beat of its own: it reports when it is next due, and Now playing has no pace at all")
    func refreshPace() async throws {
        #expect(widget("/x", interval: 10).refreshInterval == nil)
        #expect(widget("/x", interval: 0.1).refreshInterval == nil)
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("due.sh", "echo 1")
        let sources = ExternalSources(networkSwitch: { false })
        #expect(sources.earliestDue == nil)
        let start = Date()
        var changes = 0
        sources.onScheduleChange = { changes += 1 }
        _ = sources.values(for: widget(path, interval: 10), now: start)
        // While the read is running its due time is only a placeholder, so none is reported: a read that outlasted its
        // interval would otherwise leave a date in the past and the engine's timer would fire again and again.
        #expect(sources.earliestDue == nil)
        for _ in 0 ..< 150 where changes == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(changes == 1, "a finished read tells the engine to arm its timer again, changed value or not")
        #expect(try #require(sources.earliestDue).timeIntervalSince(start) > 10)
        sources.stopAll()
        #expect(sources.earliestDue == nil)
        let nowPlaying = WidgetDefinition(title: "N", nodes: [
            WidgetNode(id: "n", name: "N", kind: .nowPlaying(NowPlayingSettings())),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["n"]),
        ])
        #expect(nowPlaying.refreshInterval == nil)
    }

    @Test("Lengthening or shortening the interval moves the reported due date at once, and keeps it moved")
    func editedIntervalMovesTheDueDate() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("edit.sh", "echo 1")
        let sources = ExternalSources(networkSwitch: { false })
        let original = widget(path)
        func edited(_ interval: Double) -> WidgetDefinition {
            var definition = original
            if case var .script(settings) = definition.nodes[0].kind {
                settings.intervalSeconds = interval
                definition.nodes[0].kind = .script(settings)
            }
            return definition
        }
        let start = Date()
        _ = sources.values(for: edited(10), now: start)
        for _ in 0 ..< 150 where sources.earliestDue == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let due = try #require(sources.earliestDue)
        // Longer: the date is later by the difference, not left where it was (and in the past once it passes).
        _ = sources.values(for: edited(40), now: start.addingTimeInterval(1))
        #expect(abs(try #require(sources.earliestDue).timeIntervalSince(due) - 30) < 0.001)
        // Shorter: the date comes closer at once, not left far away.
        _ = sources.values(for: edited(5), now: start.addingTimeInterval(2))
        #expect(abs(try #require(sources.earliestDue).timeIntervalSince(due) + 5) < 0.001)
        sources.stopAll()
    }

    @Test("Editing the script path drops the old value and the read in flight at once")
    func editingThePath() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let first = try scripts.make("one.sh", "echo one")
        let second = try scripts.make("two.sh", "echo two")
        let sources = ExternalSources(networkSwitch: { false })
        let start = Date(timeIntervalSinceReferenceDate: 500)
        let original = widget(first)
        var edited = widget(second)
        edited.id = original.id
        _ = sources.values(for: original, now: start)
        for _ in 0 ..< 150 where sources.heldValueCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sources.values(for: original, now: start.addingTimeInterval(1))["s"] == .text("one"))
        // The path is edited: the old value isn't served, and the new script runs at once, not an interval later.
        #expect(sources.values(for: edited, now: start.addingTimeInterval(2))["s"] == nil)
        #expect(sources.startedReads == 2)
        for _ in 0 ..< 150 where sources.values(for: edited, now: start.addingTimeInterval(2.5))["s"] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sources.values(for: edited, now: start.addingTimeInterval(3))["s"] == .text("two"))
        sources.stopAll()
    }

    @Test("A finished read is shown at once, without waiting for a tick")
    func finishedReadRepublishes() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("now.sh", "echo 7")
        let sources = ExternalSources(networkSwitch: { false })
        var told = 0
        sources.onNewValue = { told += 1 }
        _ = sources.values(for: widget(path), now: Date())
        for _ in 0 ..< 150 where told == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(told == 1)
        sources.stopAll()
    }

    @Test("A slow read is followed by the next only a whole interval after it ends")
    func intervalCountsFromTheEnd() async throws {
        let scripts = try Scripts()
        defer { scripts.remove() }
        let path = try scripts.make("slow.sh", "sleep 1\necho 1")
        let sources = ExternalSources(networkSwitch: { false })
        let start = Date(timeIntervalSinceReferenceDate: 500)
        let definition = widget(path, interval: 2)
        _ = sources.values(for: definition, now: start)
        for _ in 0 ..< 200 where sources.heldValueCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        // It started at 0 and ended about 1 s later: the next is due about 3 s, not 2.
        _ = sources.values(for: definition, now: start.addingTimeInterval(2.1))
        #expect(sources.startedReads == 1)
        _ = sources.values(for: definition, now: start.addingTimeInterval(3.5))
        #expect(sources.startedReads == 2)
        sources.stopAll()
    }
}

}

/// Counts the requests a session makes and answers them from a script.
private final class CountingProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests = 0
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data("first line\nsecond line".utf8)

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests += 1
        Self.lastRequest = request
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("The web page source goes online only while its switch is on, and only over https", .serialized)
struct WidgetNetworkTests {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CountingProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func reset(status: Int = 200, body: String = "first line\nsecond line") {
        CountingProtocol.requests = 0
        CountingProtocol.status = status
        CountingProtocol.body = Data(body.utf8)
    }

    @MainActor
    @Test("Weather uses the existing switch and session, reuses a forecast for display edits and clears it when switched off")
    func weather() async throws {
        let original = WidgetNetwork.shared
        defer { WidgetNetwork.replaceSharedSessionForTesting(original) }
        WidgetNetwork.replaceSharedSessionForTesting(session())
        reset(body: #"{"current":{"temperature_2m":20}}"#)
        let start = Date()
        let disabled = Counter()
        let sources = ExternalSources(networkSwitch: { disabled.count == 0 })
        defer { sources.stopAll() }
        var settings = WeatherSettings(place: WeatherPlace(latitude: "15.123", longitude: "13.156"), symbol: false)
        var widget = WidgetDefinition(title: "Forecast").addingNode(.weather(settings)).widget.addingNode(.text(TextSettings())).widget
        #expect(sources.values(for: widget, now: start).isEmpty)
        for _ in 0 ..< 150 where sources.earliestDue == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try #require(sources.earliestDue).timeIntervalSince(start) >= 1800)
        #expect(CountingProtocol.lastRequest?.url?.absoluteString == settings.address)
        #expect(CountingProtocol.lastRequest?.value(forHTTPHeaderField: "Accept") == "application/json")
        settings.fahrenheit = true
        widget.nodes[0].kind = .weather(settings)
        let next = start.addingTimeInterval(1799)
        let values = sources.values(for: widget, now: next)
        let context = FlowContext(now: next, startedAt: start, readings: SourceReadings(), external: values)
        #expect(WidgetEvaluator.evaluate(widget, context: context).presentation.parts == [.text("68°F")])
        #expect(sources.startedReads == 1 && CountingProtocol.requests == 1)
        _ = disabled.next()
        #expect(sources.values(for: widget, now: next).isEmpty)
        #expect(sources.earliestDue == nil)
    }

    @Test("Weather responses are bounded and discarded if access goes away during a request")
    func weatherGate() async throws {
        let settings = WeatherSettings(place: WeatherPlace(latitude: "0", longitude: "0"))
        let address = try #require(settings.address)
        reset(body: #"{"current":{"temperature_2m":20}}"#)
        let checks = Counter()
        #expect(try await WidgetNetwork.fetch(address, switchOn: { checks.next() == 1 }, session: session(), format: .weather) == nil)
        #expect(CountingProtocol.requests == 1)
        reset(body: #"{"current":{"temperature_2m":20}}"# + String(repeating: " ", count: WidgetNetwork.sizeLimit))
        #expect(try await WidgetNetwork.fetch(address, switchOn: { true }, session: session(), format: .weather) == nil)
    }

    @Test("With the switch off nothing is requested at all")
    func switchOff() async throws {
        reset()
        #expect(try await WidgetNetwork.fetch("https://example.com/x", switchOn: { false }, session: session()) == nil)
        #expect(CountingProtocol.requests == 0)
        #expect(WidgetNetwork.check("https://example.com", switchOn: false) == .failure(.switchOff))
    }

    @Test("The switch is read again at the last moment: allowed once, then off, and the next fetch sends nothing")
    func switchReadLate() async throws {
        reset()
        let reads = Counter()
        let value = try await WidgetNetwork.fetch("https://example.com/x", switchOn: { reads.next() == 1 }, session: session())
        #expect(value == .text("first line"))
        #expect(CountingProtocol.requests == 1)
        // The switch now reads off: the same fetch again makes no request.
        #expect(try await WidgetNetwork.fetch("https://example.com/x", switchOn: { reads.next() == 1 }, session: session()) == nil)
        #expect(CountingProtocol.requests == 1)
    }

    @Test("Only an https address with a host is asked", arguments: [
        ("http://example.com", false), ("ftp://example.com", false), ("file:///etc/hosts", false), ("example.com", false),
        ("https://", false), ("https:///path", false), ("", false), ("https://example.com/path?q=1", true), ("  https://example.com  ", true),
        ("https://user:pw@example.com", false), ("https://user@example.com", false),
        // This Mac itself and link-local addresses, in every spelling.
        ("https://localhost/x", false), ("https://foo.localhost/x", false), ("https://127.0.0.1/", false), ("https://127.1/", false),
        ("https://0x7f000001/", false), ("https://2130706433/", false), ("https://[::1]/", false), ("https://0.0.0.0/", false),
        ("https://[::]/", false), ("https://169.254.169.254/latest", false), ("https://[fe80::1]/", false),
        ("https://[::ffff:127.0.0.1]/", false),
        // Spellings a URL parser may fold to ASCII: full-width letters and digits, and ideographic dots.
        ("https://ｌｏｃａｌｈｏｓｔ/", false), ("https://127。0。0。1/", false), ("https://１２７.０.０.１/", false),
        ("https://127．0．0．1/", false), ("https://127｡0｡0｡1/", false), ("https://ＬＯＣＡＬＨＯＳＴ/", false), ("https://[::127.0.0.1]/", false), ("https://[64:ff9b::7f00:1]/", false),
        ("https://[64:ff9b::a9fe:a9fe]/", false), ("https://[fe80::1%25en0]/", false),
        // An address on the person's own network is allowed: they typed it.
        ("https://192.168.1.5/", true), ("https://10.0.0.1:8443/", true), ("https://printer.local/", true), ("https://[fd00::1]/", true),
    ])
    func schemes(address: String, allowed: Bool) async throws {
        reset()
        let result = WidgetNetwork.check(address, switchOn: true)
        if case .success = result { #expect(allowed) } else { #expect(!allowed) }
        let value = try await WidgetNetwork.fetch(address, switchOn: { true }, session: session())
        #expect((value != nil) == allowed)
        #expect(CountingProtocol.requests == (allowed ? 1 : 0))
    }

    @Test("The value is the first line, trimmed and cut short; an error status or a huge answer gives nothing")
    func answers() async throws {
        reset(body: "  hello  \nworld")
        #expect(try await WidgetNetwork.fetch("https://example.com", switchOn: { true }, session: session()) == .text("hello"))
        reset(status: 404)
        #expect(try await WidgetNetwork.fetch("https://example.com", switchOn: { true }, session: session()) == nil)
        reset(body: String(repeating: "x", count: WidgetNetwork.sizeLimit + 10))
        #expect(try await WidgetNetwork.fetch("https://example.com", switchOn: { true }, session: session()) == nil)
        reset(body: String(repeating: "y", count: 500))
        #expect(try await WidgetNetwork.fetch("https://example.com", switchOn: { true }, session: session()) == .text(String(repeating: "y", count: WidgetNetwork.lineLimit)))
    }

    @Test("A redirect is followed only to an https address on the same host and port, while the switch is on")
    func redirects() {
        let original = URL(string: "https://example.com/a")
        func follows(_ url: String?, switchOn: Bool = true) -> Bool {
            WidgetNetwork.RedirectCheck.follows(url.flatMap(URL.init(string:)), from: original, switchOn: switchOn)
        }
        #expect(follows("https://example.com/b"))
        #expect(follows("https://EXAMPLE.com/b"))
        #expect(follows("https://example.com:443/b"))
        #expect(!follows("https://example.com:8443/b"))
        #expect(!follows("https://other.example/x"))
        #expect(!follows("https://user:pw@example.com/b"))
        #expect(!follows("https://localhost/x"))
        #expect(!follows("https://192.168.0.1/x"))
        #expect(!follows("http://example.com/x"))
        #expect(!follows("file:///etc/hosts"))
        #expect(!follows("https:///x"))
        #expect(!follows(nil))
        #expect(!follows("https://example.com/b", switchOn: false))
        #expect(!WidgetNetwork.RedirectCheck.follows(URL(string: "https://example.com/b"), from: nil))
    }

    @Test("One session serves every request, so a fetch leaves none behind")
    func oneSession() async throws {
        let original = WidgetNetwork.shared
        defer { WidgetNetwork.replaceSharedSessionForTesting(original) }
        // The shared session, made as the real one is but going nowhere, is what a fetch with no session uses.
        WidgetNetwork.replaceSharedSessionForTesting(session())
        let made = WidgetNetwork.sessionsMade
        reset()
        for _ in 0 ..< 3 {
            #expect(try await WidgetNetwork.fetch("https://example.com", switchOn: { true }) == .text("first line"))
        }
        #expect(CountingProtocol.requests == 3)
        #expect(WidgetNetwork.sessionsMade == made, "no request made a session of its own")
    }

    @Test("A request says Rebrab as its User-Agent, asks with GET, and sends no cookies or credentials")
    func requestCarries() async throws {
        reset()
        _ = try await WidgetNetwork.fetch("https://example.com/path?q=1", switchOn: { true }, session: session())
        let request = CountingProtocol.lastRequest
        #expect(request?.httpMethod == "GET")
        #expect(request?.value(forHTTPHeaderField: "User-Agent") == "Rebrab")
        #expect(request?.value(forHTTPHeaderField: "Accept") == "text/plain, */*;q=0.1")
        #expect(request?.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request?.url?.absoluteString == "https://example.com/path?q=1")
        #expect(request?.httpBody == nil)
    }

    @Test("The switch's name is the one the host writes")
    func keyIsPinned() {
        #expect(WidgetNetwork.accessKey == "WidgetsNetworkAccess")
    }

    @Test("The session keeps no cookies, cache or credentials")
    func sessionKeepsNothing() {
        let configuration = WidgetNetwork.makeSession().configuration
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.timeoutIntervalForRequest == WidgetNetwork.timeout)
    }

    @MainActor
    @Test("A web page source asks nothing while the switch is off, and drops what it had")
    func sourceFollowsSwitch() async {
        let definition = WidgetDefinition(title: "W", nodes: [
            WidgetNode(id: "u", name: "Page", kind: .urlRequest(URLRequestSettings(url: "https://example.com", intervalSeconds: 60))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["u"]),
        ])
        let sources = ExternalSources(networkSwitch: { false })
        #expect(sources.values(for: definition, now: Date()).isEmpty)
        #expect(sources.startedReads == 0)
        #expect(definition.refreshInterval == nil)
    }

    @MainActor
    @Test("A change another process makes to the switch is heard after the source was made, and tells the engine")
    func switchWatcherSurvives() async throws {
        let suite = "WidgetSwitchWatcher-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let sources = ExternalSources(networkSwitch: nil, hostSuite: suite)
        var values = 0
        var schedules = 0
        sources.onNewValue = { values += 1 }
        sources.onScheduleChange = { schedules += 1 }
        let definition = WidgetDefinition(title: "W", nodes: [
            WidgetNode(id: "u", name: "Page", kind: .urlRequest(URLRequestSettings(url: "https://example.com", intervalSeconds: 300))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["u"]),
        ])
        // The first look makes the watcher. Nothing is requested: the switch reads off.
        _ = sources.values(for: definition, now: Date())
        // A different object for the same suite, as another process's write would reach it.
        let writer = try #require(UserDefaults(suiteName: suite))
        writer.set(true, forKey: WidgetNetwork.accessKey)
        for _ in 0 ..< 150 where values == 0 || schedules == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(values > 0 && schedules > 0)
        sources.stopAll()
        let heard = values
        writer.set(false, forKey: WidgetNetwork.accessKey)
        try await Task.sleep(for: .milliseconds(300))
        #expect(values == heard, "a stopped source hears nothing")
    }

    @Test("The switch key the host writes is the one the module observes")
    func switchKeyIsPinned() {
        #expect(WidgetNetwork.accessKey == "WidgetsNetworkAccess")
        #expect(#keyPath(UserDefaults.widgetsNetworkAccess) == WidgetNetwork.accessKey)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func next() -> Int { lock.withLock { value += 1; return value } }
}

@Suite("The Now Playing source says it needs Now Playing and reads nothing")
struct NowPlayingNodeTests {
    @Test("It reads and writes as a source, and gives no value")
    func nowPlaying() {
        let widget = WidgetDefinition(title: "N", nodes: [
            WidgetNode(id: "n", name: "Now playing", kind: .nowPlaying(NowPlayingSettings(field: .artist))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "{value}")), inputs: ["n"]),
        ])
        #expect(NodeKind.nowPlaying(NowPlayingSettings()).category == .source)
        let result = WidgetEvaluator.evaluate(widget, context: FlowContext(now: Date(), startedAt: Date(), readings: SourceReadings()))
        #expect(result.presentation.parts == [.text("–")])
        let again = WidgetLibrary.decode((try? WidgetLibrary(widgets: [widget]).encoded()) ?? Data())
        #expect(again.widgets == [widget])
    }
}

@Suite("Another item's image comes from the pictures Rebrab already took, and nothing is captured here", .serialized)
struct ItemImageSourceTests {
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    private static let now = Date(timeIntervalSince1970: 1_000_000)

    private func cache(_ images: [String: Any], version: Int = HostItemImageCache.supportedVersion, timestamp: TimeInterval = now.timeIntervalSince1970) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: ["version": version, "timestamp": timestamp, "images": images] as [String: Any], format: .binary, options: 0
        )
    }

    private func file(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "imageCache-\(UUID().uuidString).plist")
        try data.write(to: url)
        return url
    }

    @Test("The pictures are read from Rebrab's cache file, by item identifier")
    func reads() throws {
        let data = try cache([
            "com.example.app:Item-0": ["png": Self.png, "scale": 2.0],
            "com.example.other:Title": ["png": Data("not a picture".utf8), "scale": 2.0],
            "com.example.empty:X": ["scale": 2.0],
        ])
        #expect(HostItemImageCache.images(in: data) == ["com.example.app:Item-0": Self.png])
    }

    @Test("A file that isn't the cache gives no picture")
    func foreign() throws {
        #expect(HostItemImageCache.images(in: Data("nonsense".utf8)).isEmpty)
        #expect(HostItemImageCache.images(in: try PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .binary, options: 0)).isEmpty)
        #expect(HostItemImageCache.read(host: nil, file: nil).isEmpty)
        #expect(HostItemImageCache.read(host: nil, file: URL(fileURLWithPath: "/no/such/imageCache.plist")).isEmpty)
    }

    @Test("The cache is in Rebrab's folder in Caches")
    func location() {
        let caches = URL(fileURLWithPath: "/Users/x/Library/Caches")
        #expect(HostItemImageCache.fileURL(host: "com.amanthanvi.rebrab", caches: caches)?.path
            == "/Users/x/Library/Caches/com.amanthanvi.rebrab/imageCache.plist")
    }

    @Test("The host's say-so decides: an old file still shows, but an unknown format, no say-so and app icons show nothing")
    func validityVersionAndAppIcons() throws {
        let images: [String: Any] = ["a:b": ["png": Self.png, "scale": 2.0]]
        // The file's own timestamp says nothing: Rebrab saves only when a capture changes something.
        let old = try file(try cache(images, timestamp: Self.now.timeIntervalSince1970 - 86400))
        defer { try? FileManager.default.removeItem(at: old) }
        #expect(HostItemImageCache.read(host: nil, file: old, isValid: true, usesAppIcons: false) == ["a:b": Self.png])
        // The host deleted the file and wrote false (Screen Recording was lost), or never said.
        #expect(HostItemImageCache.read(host: nil, file: old, isValid: false, usesAppIcons: false).isEmpty)
        #expect(HostItemImageCache.read(host: nil, file: old, isValid: nil, usesAppIcons: false).isEmpty)
        #expect(HostItemImageCache.read(host: nil, file: old, isValid: true, usesAppIcons: true).isEmpty)
        let other = try file(try cache(images, version: HostItemImageCache.supportedVersion + 1))
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(HostItemImageCache.read(host: nil, file: other, isValid: true, usesAppIcons: false).isEmpty)
    }

    @Test("The host's key and the app icons key are the ones the app writes")
    func keysArePinned() {
        #expect(HostItemImageCache.validKey == "RebrabItemImagesValid")
        #expect(HostItemImageCache.appIconsKey == "AlwaysUseAppIconForMenuBarItems")
        #expect(HostItemImageCache.supportedVersion == 12)
    }

    @Test("An unchanged file is parsed once, and a changed one again")
    func parsedOnce() throws {
        let images: [String: Any] = ["a:b": ["png": Self.png, "scale": 2.0]]
        let url = try file(try cache(images))
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = HostItemImageCache.Reader()
        for _ in 0 ..< 5 { #expect(reader.read(host: nil, file: url, isValid: true, usesAppIcons: false)["a:b"] == Self.png) }
        #expect(reader.parseCount == 1)
        // A file of no use is also read once, not on every look.
        let junk = try file(Data("nonsense".utf8))
        defer { try? FileManager.default.removeItem(at: junk) }
        for _ in 0 ..< 3 { #expect(reader.read(host: nil, file: junk, isValid: true, usesAppIcons: false).isEmpty) }
        #expect(reader.parseCount == 2)
        try cache(["c:d": ["png": Self.png, "scale": 2.0]]).write(to: url)
        // A rewritten file differs in size or date, so it is read again.
        try? FileManager.default.setAttributes([.modificationDate: Self.now.addingTimeInterval(5)], ofItemAtPath: url.path)
        #expect(reader.read(host: nil, file: url, isValid: true, usesAppIcons: false)["c:d"] == Self.png)
        #expect(reader.parseCount == 3)
    }

    @MainActor
    @Test("The step takes the item's picture from the cache, drops it when the item changes, and has none without one")
    func step() async throws {
        let sources = ExternalSources(networkSwitch: { false }, itemImages: { ["com.example.app:Item-0": Self.png] })
        func widget(_ item: String) -> WidgetDefinition {
            WidgetDefinition(id: fixedItemID, title: "I", nodes: [
                WidgetNode(id: "i", name: "Image", kind: .itemImage(ItemImageSettings(itemIdentifier: item))),
                WidgetNode(id: "icon", name: "Icon", kind: .icon(IconSettings(content: .image)), inputs: ["i"]),
            ])
        }
        let start = Date(timeIntervalSinceReferenceDate: 100)
        #expect(sources.values(for: widget(""), now: start).isEmpty)
        #expect(sources.startedReads == 0)
        _ = sources.values(for: widget("com.example.app:Item-0"), now: start)
        for _ in 0 ..< 150 where sources.heldValueCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sources.values(for: widget("com.example.app:Item-0"), now: start.addingTimeInterval(0.1))["i"] == .image(Self.png))
        // Another item: the old picture isn't served for it, and the cache has none of it.
        #expect(sources.values(for: widget("com.example.app:Other"), now: start.addingTimeInterval(0.2))["i"] == nil)
        sources.stopAll()
    }

    @Test("Without a picture the icon shows its placeholder, and with one it shows the picture")
    func icon() {
        let widget = WidgetDefinition(title: "I", nodes: [
            WidgetNode(id: "i", name: "Image", kind: .itemImage(ItemImageSettings(itemIdentifier: "a:b"))),
            WidgetNode(id: "icon", name: "Icon", kind: .icon(IconSettings(content: .image)), inputs: ["i"]),
        ])
        let none = WidgetEvaluator.evaluate(widget, context: FlowContext(now: Date(), startedAt: Date(), readings: SourceReadings()))
        #expect(none.presentation.parts == [.symbol("questionmark.square.dashed")])
        let some = WidgetEvaluator.evaluate(widget, context: FlowContext(
            now: Date(), startedAt: Date(), readings: SourceReadings(), external: ["i": .image(Self.png)]
        ))
        #expect(some.presentation.parts == [.image(Self.png)])
    }
}

private let fixedItemID = UUID()

@Suite("What the sources fetch reaches the widget's output")
struct SourceValuesReachOutputTests {
    @Test("A script's and a web page's value are what a wired text shows")
    func valuesFlow() {
        let widget = WidgetDefinition(title: "V", nodes: [
            WidgetNode(id: "s", name: "Script", kind: .script(ScriptSettings(path: "/x"))),
            WidgetNode(id: "u", name: "Page", kind: .urlRequest(URLRequestSettings(url: "https://example.com"))),
            WidgetNode(id: "a", name: "A", kind: .text(TextSettings(template: "script {value}")), inputs: ["s"]),
            WidgetNode(id: "b", name: "B", kind: .text(TextSettings(template: "page {value}")), inputs: ["u"]),
        ])
        func parts(_ external: [String: FlowValue]) -> [WidgetPart] {
            WidgetEvaluator.evaluate(widget, context: FlowContext(now: Date(), startedAt: Date(), readings: SourceReadings(), external: external))
                .presentation.parts
        }
        #expect(parts(["s": .text("42"), "u": .text("hello")]) == [.text("script 42"), .text("page hello")])
        #expect(parts([:]) == [.text("script –"), .text("page –")])
    }
}
