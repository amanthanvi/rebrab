//
//  NowPlayingReporterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchNowPlaying
import Observation
import Testing
@testable import Thaw
import ThawModuleKit

/// What the suite says, as a model the reporter can observe.
@MainActor
@Observable
private final class FakeSuiteState {
    var inputs = NowPlayingStateInputs(suiteEnabled: true, shellKeptOff: false, moduleEnabled: true, moduleKeptOffOrFailed: false, running: .init(title: nil, artist: nil, isPlaying: false))
}

@MainActor
private final class ReadCounter {
    var reads = 0
}

/// A process source the test fires by hand.
private nonisolated final class FakeExit: NowPlayingExitWatching, @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    let handler: @Sendable () -> Void
    init(handler: @escaping @Sendable () -> Void) { self.handler = handler }
    var isCancelled: Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true } }
}

/// When each process started: a pid not listed started at 1000.
@MainActor
private final class FakeStarts {
    var starts: [pid_t: UInt64?] = [:]
    func start(_ pid: pid_t) -> UInt64? { starts[pid] ?? 1000 }
}

/// Every process source the reporter made, by process.
@MainActor
private final class FakeExits {
    private(set) var made: [pid_t: [FakeExit]] = [:]

    func make(pid: pid_t, handler: @escaping @Sendable () -> Void) -> any NowPlayingExitWatching {
        let source = FakeExit(handler: handler)
        made[pid, default: []].append(source)
        return source
    }

    func sources(_ pid: pid_t) -> [FakeExit] { made[pid] ?? [] }

    /// The process ended: its newest source's handler runs.
    func exit(_ pid: pid_t) { made[pid]?.last?.handler() }
}

@MainActor
@Suite("Who watches the Now Playing file, and what it says")
struct NowPlayingReporterTests {
    private let exits = FakeExits()
    private let starts = FakeStarts()
    private static let widgets = "com.example.rebrab.test.module.widgets"

    static func sender(pid: pid_t?, bundle: String = widgets) -> SettingsURISender {
        var sender = SettingsURISender(bundleIdentifier: bundle, teamIdentifier: "TEAM", codeHash: nil)
        sender.replyAddress.processIdentifier = pid
        return sender
    }

    private func makeRig(state: FakeSuiteState? = nil, counter: ReadCounter? = nil) -> (reporter: NowPlayingReporter, writer: WriterRig) {
        let writer = WriterRig()
        var read: (@MainActor () -> NowPlayingStateInputs)?
        if let state {
            read = {
                counter?.reads += 1
                return state.inputs
            }
        }
        let starts = starts
        return (NowPlayingReporter(writer: writer.writer, readInputs: read, startTime: { starts.start($0) }, makeExitWatcher: exits.make), writer)
    }

    /// Waits for the main actor's observation hop and the queue behind it.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: Watchers

    @Test("A watch is keyed by the sending process, and a sender with no process ID is refused")
    func keyedByProcess() {
        let (reporter, rig) = makeRig()
        #expect(!reporter.watch(sender: Self.sender(pid: nil), fields: [.title]), "The Debug manual sender has no pid")
        #expect(reporter.watches.isEmpty)
        rig.writer.flush()
        #expect(!rig.sink.hasFile && rig.sink.writes.isEmpty, "A refused watch writes nothing")
        #expect(!reporter.watch(sender: Self.sender(pid: 0), fields: [.title]))
        #expect(reporter.watch(sender: Self.sender(pid: 10), fields: [.title]))
        #expect(Set(reporter.watches.keys) == [10])
        #expect(reporter.watches[10]?.bundleIdentifier == Self.widgets)
    }

    @Test("A second watch from a process replaces that process's fields, and the file is the union over watchers")
    func replacesFieldsAndUnions() {
        let (reporter, rig) = makeRig()
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title, .artist])
        reporter.watch(sender: Self.sender(pid: 10), fields: [.playing])
        #expect(reporter.watches[10]?.fields == [.playing], "Replaced, not added")
        #expect(reporter.fields == [.playing])
        reporter.watch(sender: Self.sender(pid: 11), fields: [.title])
        #expect(reporter.fields == [.playing, .title])
        rig.writer.flush()
        #expect(rig.file?.state == .off && rig.file?.reason == .suiteOff, "Written, in the state a reporter not wired to the suite says")
    }

    @Test("An unwatch or an exit removes only its own watch, and the last one deletes the file")
    func unwatchAndExit() {
        let (reporter, rig) = makeRig()
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        reporter.watch(sender: Self.sender(pid: 11), fields: [.artist])
        rig.writer.flush()
        #expect(rig.sink.hasFile)
        reporter.unwatch(sender: Self.sender(pid: 10))
        #expect(Set(reporter.watches.keys) == [11])
        reporter.unwatch(sender: Self.sender(pid: 99))
        #expect(Set(reporter.watches.keys) == [11], "A process that never watched removes nothing")
        rig.writer.flush()
        #expect(rig.sink.hasFile, "One watcher is left")
        reporter.processExited(pid: 11)
        #expect(reporter.watches.isEmpty && reporter.fields == nil)
        rig.writer.flush()
        #expect(!rig.sink.hasFile, "The last watcher going deletes the file")
    }

    @Test("A module quitting removes every watch of its bundle and no one else's")
    func moduleQuitRemovesItsBundle() {
        let (reporter, rig) = makeRig()
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        reporter.watch(sender: Self.sender(pid: 11), fields: [.title])
        reporter.watch(sender: Self.sender(pid: 12, bundle: "com.example.other"), fields: [.artist])
        reporter.moduleQuit(bundleIdentifier: Self.widgets)
        #expect(Set(reporter.watches.keys) == [12])
        rig.writer.flush()
        reporter.moduleQuit(bundleIdentifier: "com.example.other")
        rig.writer.flush()
        #expect(reporter.watches.isEmpty && !rig.sink.hasFile)
    }

    @Test("The NSWorkspace termination path removes the quitting process's watch even while another copy of the app still runs")
    func terminationRemovesThePidBeforeTheLastProcessCheck() {
        let (reporter, rig) = makeRig()
        let items = HeldItemReveals(reveal: { _ in }, conceal: { _ in })
        let section = HeldSectionReveals(isRevealed: { false }, reveal: {}, conceal: {})
        let spaces = SpaceReporter(hostBundleIdentifier: "com.example.rebrab.test", snapshot: { ActiveSpaceReport(displays: []) }, deliver: { _, _ in })
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        reporter.watch(sender: Self.sender(pid: 11), fields: [.artist])
        let holder = (bundle: Self.widgets, pid: pid_t(10))
        // Another process of the Widgets app runs on, so the bundle's other holds stay; but process 10's watch is its own.
        AppDelegate.releaseHolds(ofTerminated: holder, running: [10, 11], items: items, section: section, spaces: spaces, nowPlaying: reporter)
        #expect(Set(reporter.watches.keys) == [11])
        AppDelegate.releaseHolds(ofTerminated: (Self.widgets, 11), running: [11], items: items, section: section, spaces: spaces, nowPlaying: reporter)
        #expect(reporter.watches.isEmpty)
        rig.writer.flush()
        #expect(!rig.sink.hasFile)
    }

    @Test("A module's holds release its Now Playing watches with the rest")
    func releaseHoldsForAModule() {
        let (reporter, _) = makeRig()
        let items = HeldItemReveals(reveal: { _ in }, conceal: { _ in })
        let section = HeldSectionReveals(isRevealed: { false }, reveal: {}, conceal: {})
        let spaces = SpaceReporter(hostBundleIdentifier: "com.example.rebrab.test", snapshot: { ActiveSpaceReport(displays: []) }, deliver: { _, _ in })
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        AppDelegate.releaseHolds(for: Self.widgets, items: items, section: section, spaces: spaces, nowPlaying: reporter)
        #expect(reporter.watches.isEmpty)
    }

    // MARK: A watcher's process ends

    @Test("When the watcher's process ends its watch goes, and with the last one the file")
    func exitRemovesTheWatch() async {
        let (reporter, rig) = makeRig()
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        reporter.watch(sender: Self.sender(pid: 11), fields: [.artist])
        rig.writer.flush()
        #expect(rig.sink.hasFile)
        exits.exit(10)
        #expect(await eventually { Set(reporter.watches.keys) == [11] })
        rig.writer.flush()
        #expect(rig.sink.hasFile, "One watcher is left")
        exits.exit(11)
        #expect(await eventually { reporter.watches.isEmpty })
        #expect(await eventually { rig.writer.flush(); return !rig.sink.hasFile }, "The last watcher's exit deletes the file")
        #expect(reporter.fields == nil)
    }

    @Test("One process source per watcher: a replacing watch keeps it, and it is cancelled when the entry goes")
    func sourcesFollowEntries() {
        let (reporter, _) = makeRig()
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        reporter.watch(sender: Self.sender(pid: 10), fields: [.artist])
        #expect(exits.sources(10).count == 1 && !exits.sources(10)[0].isCancelled, "A replacing watch makes no second source")
        reporter.unwatch(sender: Self.sender(pid: 10))
        #expect(exits.sources(10)[0].isCancelled)
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        #expect(exits.sources(10).count == 2 && !exits.sources(10)[1].isCancelled)
        reporter.watch(sender: Self.sender(pid: 11, bundle: "com.example.other"), fields: [.title])
        reporter.moduleQuit(bundleIdentifier: Self.widgets)
        #expect(exits.sources(10)[1].isCancelled && !exits.sources(11)[0].isCancelled, "A module quitting cancels its own sources only")
        reporter.processExited(pid: 11)
        #expect(exits.sources(11)[0].isCancelled)
        reporter.watch(sender: Self.sender(pid: 12), fields: [.title])
        reporter.quitDelete()
        #expect(exits.sources(12)[0].isCancelled, "The quit delete cancels every source")
    }

    @Test("A refused watch makes no source: no pid, no fields, or a process whose start time can't be read")
    func refusedWatchMakesNoSource() {
        let (reporter, _) = makeRig()
        #expect(!reporter.watch(sender: Self.sender(pid: nil), fields: [.title]))
        #expect(!reporter.watch(sender: Self.sender(pid: 10), fields: []))
        starts.starts[12] = .some(nil)
        #expect(!reporter.watch(sender: Self.sender(pid: 12), fields: [.title]), "A gone process has no start time")
        #expect(exits.made.isEmpty && reporter.watches.isEmpty)
    }

    @Test("A recycled pid is another process: its fresh watch gets a source of its own, and the old source's late exit removes only its own watch")
    func recycledPidKeepsItsFreshWatch() async {
        let (reporter, rig) = makeRig()
        starts.starts[10] = 1000
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        // The process ended and the system gave its ID to a new one, which watches before the old exit is handled.
        starts.starts[10] = 2000
        reporter.watch(sender: Self.sender(pid: 10), fields: [.artist])
        guard exits.sources(10).count == 2 else {
            Issue.record("The new process has no source of its own")
            return
        }
        #expect(exits.sources(10)[0].isCancelled && !exits.sources(10)[1].isCancelled)
        #expect(reporter.watches[10]?.startTime == 2000 && reporter.watches[10]?.fields == [.artist])
        exits.sources(10)[0].handler()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(reporter.watches[10]?.startTime == 2000, "The old handler removes nothing of the new watch")
        rig.writer.flush()
        #expect(rig.sink.hasFile, "And the file stays for the new watcher")
        exits.sources(10)[1].handler()
        #expect(await eventually { reporter.watches.isEmpty })
    }

    @Test("The same process watching again keeps its source and its start time")
    func sameProcessKeepsItsSource() {
        let (reporter, _) = makeRig()
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        reporter.watch(sender: Self.sender(pid: 10), fields: [.artist])
        #expect(exits.sources(10).count == 1 && !exits.sources(10)[0].isCancelled)
    }

    @Test("A real process ending removes its watch, and a process already gone is removed at once")
    func realProcessExit() async throws {
        let writer = WriterRig()
        let reporter = NowPlayingReporter(writer: writer.writer)
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer { if sleeper.isRunning { sleeper.terminate() } }
        let pid = sleeper.processIdentifier
        #expect(reporter.watch(sender: Self.sender(pid: pid), fields: [.title]))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(Set(reporter.watches.keys) == [pid], "Still running, still watching")
        sleeper.terminate()
        #expect(await eventually { reporter.watches.isEmpty })
        #expect(await eventually { writer.writer.flush(); return !writer.sink.hasFile })

        let finished = Process()
        finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try finished.run()
        finished.waitUntilExit()
        #expect(!reporter.watch(sender: Self.sender(pid: finished.processIdentifier), fields: [.title]), "A process that has gone has no start time, so it is refused")
    }

    // MARK: Observing

    @Test("Nothing is observed while no one watches: the state isn't even read")
    func nothingObservedWithoutAWatcher() async {
        let state = FakeSuiteState()
        let counter = ReadCounter()
        let (reporter, _) = makeRig(state: state, counter: counter)
        state.inputs.running = .init(title: "A", artist: nil, isPlaying: true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(counter.reads == 0)
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        #expect(counter.reads > 0)
        reporter.unwatch(sender: Self.sender(pid: 10))
        let reads = counter.reads
        state.inputs.running = .init(title: "B", artist: nil, isPlaying: true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(counter.reads == reads, "After the last watcher the observation is over")
    }

    @Test("A watched change reaches the file: the first state at once, a later one paced")
    func observedChangeReachesTheFile() async {
        let state = FakeSuiteState()
        state.inputs.running = .init(title: "First", artist: "Band", isPlaying: true)
        let (reporter, rig) = makeRig(state: state)
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title, .artist, .playing])
        rig.writer.flush()
        #expect(rig.file?.title == "First")
        let start = rig.clock.now
        rig.clock.advance(to: start + 2, writer: rig.writer)
        state.inputs.running = .init(title: "Second", artist: "Band", isPlaying: true)
        #expect(await eventually { rig.writer.flush(); return rig.file?.title == "Second" })
        // A position update with the same values is no write.
        let writes = rig.sink.writes.count
        state.inputs.running = .init(title: "Second", artist: "Band", isPlaying: true)
        try? await Task.sleep(for: .milliseconds(50))
        rig.writer.flush()
        #expect(rig.sink.writes.count == writes)
    }

    @Test("The suite going off while watched writes off with its reason")
    func suiteOffIsWritten() async {
        let state = FakeSuiteState()
        let (reporter, rig) = makeRig(state: state)
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        rig.writer.flush()
        #expect(rig.file?.state == .idle)
        state.inputs = NowPlayingStateInputs(suiteEnabled: false, shellKeptOff: false, moduleEnabled: true, moduleKeptOffOrFailed: false, running: nil)
        #expect(await eventually { rig.writer.flush(); return rig.file?.reason == .suiteOff })
    }

    // MARK: The reasons

    @Test("Each reason comes from its state in order, and a Now Playing wanted but not started yet is idle", arguments: [
        // suite, shell kept off, module on, module kept off or failed, expected
        (false, false, false, false, "off suiteOff"),
        (false, true, true, true, "off suiteOff"),
        (true, true, false, false, "off keptOffAfterCrash"),
        (true, true, true, false, "off keptOffAfterCrash"),
        (true, false, false, false, "off moduleOff"),
        (true, false, false, true, "off moduleOff"),
        (true, false, true, true, "off keptOffAfterCrash"),
        (true, false, true, false, "idle"),
    ])
    func reasons(suite: Bool, shell: Bool, module: Bool, kept: Bool, expected: String) {
        let inputs = NowPlayingStateInputs(suiteEnabled: suite, shellKeptOff: shell, moduleEnabled: module, moduleKeptOffOrFailed: kept, running: nil)
        let snapshot = NowPlayingStateRules.snapshot(inputs)
        let text = switch snapshot.kind {
        case let .off(reason): "off \(reason.rawValue)"
        case .idle: "idle"
        case .track: "track"
        }
        #expect(text == expected)
    }

    @Test("A running Now Playing is a track, or idle without one, whatever else the settings say")
    func runningStates() {
        let base = NowPlayingStateInputs(suiteEnabled: true, shellKeptOff: false, moduleEnabled: true, moduleKeptOffOrFailed: false, running: nil)
        var running = base
        running.running = .init(title: "Song", artist: "Band", isPlaying: false)
        #expect(NowPlayingStateRules.snapshot(running) == .track(title: "Song", artist: "Band", isPlaying: false), "Paused is a track")
        running.running = .init(title: nil, artist: nil, isPlaying: false)
        #expect(NowPlayingStateRules.snapshot(running).kind == .idle)
        running.running = .init(title: "  Tab\tSong  ", artist: nil, isPlaying: true)
        #expect(NowPlayingStateRules.snapshot(running) == .track(title: "Tab Song", artist: nil, isPlaying: true), "The text is cleaned before it is handed over")
    }

    @Test("A real suite drives the file: off with the module's reason, then idle, then kept off after a crash", .scratchDefaults)
    func realSuiteDrivesTheFile() async {
        let name = "NowPlayingReporterTests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        let suite = NotchSuiteController(settings: NotchSettings(store: store), safeMode: NotchSafeMode(store: store), modules: [], usesSystemPermissions: false)
        let (reporter, rig) = makeRig()
        reporter.attach(to: suite)
        let id = NowPlayingModule.moduleID
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        rig.writer.flush()
        #expect(rig.file?.reason == .suiteOff, "The suite's switch is off")
        suite.settings.isEnabled = true
        #expect(await eventually { rig.writer.flush(); return rig.file?.reason == .moduleOff }, "On, with Now Playing off")
        suite.settings.setModule(id, enabled: true)
        #expect(await eventually { rig.writer.flush(); return rig.file?.state == .idle }, "Wanted, and not started yet")
        suite.failedModules.insert(id)
        #expect(await eventually { rig.writer.flush(); return rig.file?.reason == .keptOffAfterCrash }, "Its start failed")
    }

    @Test("The suite's own state gives each reason", .scratchDefaults)
    func suiteInputs() {
        let name = "NowPlayingReporterTests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        let suite = NotchSuiteController(settings: NotchSettings(store: store), safeMode: NotchSafeMode(store: store), modules: [], usesSystemPermissions: false)
        let id = NowPlayingModule.moduleID
        func reason() -> NowPlayingSnapshot.Kind { NowPlayingStateRules.snapshot(NowPlayingReporter.inputs(of: suite)).kind }
        #expect(reason() == .off(.suiteOff))
        suite.settings.isEnabled = true
        #expect(reason() == .off(.moduleOff))
        suite.settings.setModule(id, enabled: true)
        #expect(reason() == .idle, "Wanted and not started yet")
        suite.failedModules.insert(id)
        #expect(reason() == .off(.keptOffAfterCrash))
        suite.settings.setModule(id, enabled: false)
        #expect(reason() == .off(.moduleOff), "The module's own switch is checked before a crash")
    }

    // MARK: The deletes

    private func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "NowPlayingReporterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    @Test("The launch delete removes the file whatever process it names and the temporary files, and nothing else, but not in a test host")
    func launchDelete() throws {
        try withFolder { root in
            let folder = root.appending(path: "Caches/com.example.host", directoryHint: .isDirectory)
            let url = folder.appending(path: NowPlayingReport.fileName)
            let other = NowPlayingReport.Host(processIdentifier: 1, startTime: 1)
            try NowPlayingReport.idle(host: other).write(to: url)
            let temporary = folder.appending(path: ".nowPlaying.plist.123.AAAA")
            #expect(FileManager.default.createFile(atPath: temporary.path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o600]))
            let image = folder.appending(path: "imageCache.plist")
            #expect(FileManager.default.createFile(atPath: image.path, contents: Data("x".utf8)))
            let reporter = NowPlayingReporter(writer: nil, folder: folder)
            #expect(reporter.launchDelete(isTestHost: true) == 0, "A test host never deletes a running app's file")
            #expect(FileManager.default.fileExists(atPath: url.path) && FileManager.default.fileExists(atPath: temporary.path))
            #expect(reporter.launchDelete(isTestHost: false) == 2)
            #expect(!FileManager.default.fileExists(atPath: url.path) && !FileManager.default.fileExists(atPath: temporary.path))
            #expect(FileManager.default.fileExists(atPath: image.path), "The image cache is not ours")
            #expect(try #require(FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int) == 0o700, "The folder is secured too")
        }
    }

    @Test("The launch delete leaves a link and a folder of the same name alone")
    func launchDeleteLeavesLinksAndFolders() throws {
        try withFolder { root in
            let folder = root.appending(path: "Caches/com.example.host", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = root.appending(path: "target.plist")
            #expect(FileManager.default.createFile(atPath: target.path, contents: Data("x".utf8)))
            try FileManager.default.createSymbolicLink(at: folder.appending(path: NowPlayingReport.fileName), withDestinationURL: target)
            try FileManager.default.createDirectory(at: folder.appending(path: ".nowPlaying.plist.dir"), withIntermediateDirectories: false)
            let reporter = NowPlayingReporter(writer: nil, folder: folder)
            #expect(reporter.launchDelete(isTestHost: false) == 0)
            #expect(FileManager.default.fileExists(atPath: target.path))
        }
    }

    @Test("The quit delete removes the file when it returns and nothing is written after it, and a watch after it is refused")
    func quitDeleteIsFirstAndFinal() {
        let state = FakeSuiteState()
        let (reporter, rig) = makeRig(state: state)
        let name = "NowPlayingReporterTests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        let suite = NotchSuiteController(settings: NotchSettings(store: store), safeMode: NotchSafeMode(store: store), modules: [], usesSystemPermissions: false)
        reporter.attach(to: suite)
        #expect(suite.beforeTermination != nil)
        reporter.watch(sender: Self.sender(pid: 10), fields: [.title])
        rig.writer.flush()
        #expect(rig.sink.hasFile)
        // The suite was never set up, which is the case a quit during onboarding is.
        suite.prepareForTermination()
        #expect(!rig.sink.hasFile, "Gone when prepareForTermination returns, with no flush")
        #expect(reporter.watches.isEmpty)
        #expect(!reporter.watch(sender: Self.sender(pid: 10), fields: [.title]), "Quitting: no new watch")
        rig.writer.publish(NowPlayingSnapshot(kind: .off(.suiteOff)))
        rig.writer.flush()
        #expect(!rig.sink.hasFile, "The suite's stop writes no off after the delete")
    }

    @Test("The quit delete is the first thing prepareForTermination does, before the setup guard and before the suite stops")
    func quitDeleteComesFirst() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Thaw/Notch/NotchSuiteController.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "func prepareForTermination()"))
        let body = String(source[start.lowerBound...])
        let hook = try #require(body.range(of: "beforeTermination?()"))
        let guardRange = try #require(body.range(of: "guard isSetUp"))
        let stop = try #require(body.range(of: "\n        stopSuite()\n"), "the call, not the comment")
        #expect(hook.lowerBound < guardRange.lowerBound && guardRange.lowerBound < stop.lowerBound)
    }

    @Test("The app's setup wires the quit delete and runs the launch delete before the notch suite and the modules start, and only there")
    func setupOrder() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Thaw/App/AppState.swift"), encoding: .utf8)
        let setup = try #require(source.range(of: "setUpNotchSuiteAndNowPlayingFile()"))
        // The modules start through one helper (AppState+Modules.swift), and only that helper launches them.
        let modules = try #require(source.range(of: "startModules()"))
        #expect(setup.lowerBound < modules.lowerBound)
        let helper = try String(contentsOf: root.appendingPathComponent("Thaw/App/AppState+Modules.swift"), encoding: .utf8)
        let startModules = try #require(helper.components(separatedBy: "func startModules() {").dropFirst().first)
        #expect(startModules.contains("await moduleHost.startAll()"))
        #expect(!source.contains("moduleHost.startAll()"))
        #expect(!source.contains("notchSuite.performSetup"), "The suite is set up only through the wiring")
        let wiring = try String(contentsOf: root.appendingPathComponent("Thaw/App/AppState+NowPlayingFile.swift"), encoding: .utf8)
        let attach = try #require(wiring.range(of: "NowPlayingReporter.shared.attach(to: notchSuite)"))
        let delete = try #require(wiring.range(of: "NowPlayingReporter.shared.launchDelete()"))
        let suite = try #require(wiring.range(of: "notchSuite.performSetup(with: self)"))
        #expect(attach.lowerBound < suite.lowerBound && delete.lowerBound < suite.lowerBound)
        // Only the bootstrap reaches it: one call, in bootstrapTask, and no other launchDelete call anywhere in the app.
        #expect(source.components(separatedBy: "setUpNotchSuiteAndNowPlayingFile()").count == 2)
        let appFiles = try FileManager.default.subpathsOfDirectory(atPath: root.appendingPathComponent("Thaw").path).filter { $0.hasSuffix(".swift") }
        var callers: [String] = []
        for file in appFiles {
            let text = try String(contentsOf: root.appendingPathComponent("Thaw/\(file)"), encoding: .utf8)
            if text.contains(".launchDelete(") { callers.append(file) }
        }
        #expect(callers == ["App/AppState+NowPlayingFile.swift"])
    }
}
