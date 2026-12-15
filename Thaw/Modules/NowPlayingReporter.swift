//
//  NowPlayingReporter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import NotchCore
import NotchNowPlaying
import Observation
import ThawModuleKit

/// What decides the file's state, read off the notch suite on the main actor.
nonisolated struct NowPlayingStateInputs: Equatable, Sendable {
    /// What the controller says while Now Playing runs; nil while it doesn't.
    struct Running: Equatable, Sendable {
        var title: String?
        var artist: String?
        var isPlaying: Bool
    }

    var suiteEnabled: Bool
    /// Safe mode keeps the suite's shell off.
    var shellKeptOff: Bool
    var moduleEnabled: Bool
    /// Safe mode keeps Now Playing off, or its start failed this session.
    var moduleKeptOffOrFailed: Bool
    var running: Running?
}

/// Something that says when a process ends, and can be stopped.
nonisolated protocol NowPlayingExitWatching: Sendable {
    func cancel()
}

/// The real one: a `DispatchSource` on the process. A module that is an `LSUIElement` app posts no `NSWorkspace` quit
/// notification, so this is the only thing that sees a crashed or quit Widgets module end.
nonisolated struct NowPlayingProcessExitSource: NowPlayingExitWatching, @unchecked Sendable {
    let source: DispatchSourceProcess

    /// Calls `onExit` once `pid` has ended, from a background queue. libdispatch raises the event even for a process that
    /// ended before the source was made, so the `ESRCH` check is only a backstop; it calls on the same queue, never inline,
    /// so every removal takes one path.
    static func make(pid: pid_t, onExit: @escaping @Sendable () -> Void) -> any NowPlayingExitWatching {
        let queue = DispatchQueue.global(qos: .utility)
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler(handler: onExit)
        source.resume()
        if kill(pid, 0) != 0, errno == ESRCH { queue.async(execute: onExit) }
        return NowPlayingProcessExitSource(source: source)
    }

    func cancel() {
        source.cancel()
    }
}

/// What the file says for the suite's state (plan 4.3). The reason is the first that applies:
/// the suite's switch off, safe mode keeping the suite off, Now Playing's switch off, then safe mode (or a failed start)
/// keeping Now Playing off. Now Playing wanted but not running yet, as under safe mode's staging, is `idle`.
nonisolated enum NowPlayingStateRules {
    static func snapshot(_ inputs: NowPlayingStateInputs) -> NowPlayingSnapshot {
        if let running = inputs.running {
            guard let title = running.title else { return NowPlayingSnapshot(kind: .idle) }
            return .track(title: title, artist: running.artist, isPlaying: running.isPlaying)
        }
        if !inputs.suiteEnabled { return NowPlayingSnapshot(kind: .off(.suiteOff)) }
        if inputs.shellKeptOff { return NowPlayingSnapshot(kind: .off(.keptOffAfterCrash)) }
        if !inputs.moduleEnabled { return NowPlayingSnapshot(kind: .off(.moduleOff)) }
        if inputs.moduleKeptOffOrFailed { return NowPlayingSnapshot(kind: .off(.keptOffAfterCrash)) }
        return NowPlayingSnapshot(kind: .idle)
    }
}

/// Keeps the Now Playing file for the Widgets module: who asked for it and with which fields, what the notch's Now Playing
/// says, and the writer that puts it on disk (WID-010).
///
/// A module asks with `rebrab://watch-now-playing?fields=...`, which Rebrab checks first (only the Widgets module, by its
/// bundle ID and team), and stops with `rebrab://unwatch-now-playing`. Each watch is keyed by the **process** that sent it,
/// from its audit token; a process that exits, or a module that quits, takes only its own watch. The file holds the union
/// of the fields the watchers asked for. While no one watches nothing is observed and nothing is written.
///
/// A watcher that crashes or quits would otherwise leave its watch, and the file, behind: Rebrab Widgets is an `LSUIElement`
/// app, for which macOS posts no quit notification, and `ModuleHost` watches no process. So each watch has a process source
/// that removes it when its process ends, and is cancelled when the entry goes.
@MainActor
final class NowPlayingReporter {
    nonisolated static let diagLog = DiagLog(category: "NowPlayingFile")

    /// The app's reporter: the real Caches file, which a test host never touches.
    static let shared: NowPlayingReporter = {
        let isTestHost = TestHosting.isActive(environment: ProcessInfo.processInfo.environment)
        return NowPlayingReporter(writer: isTestHost ? nil : live(), folder: isTestHost ? nil : liveFolder())
    }()

    struct Watch: Equatable {
        let bundleIdentifier: String
        /// When the process started, as `HostTrust` keys a process: a recycled pid is another process.
        let startTime: UInt64
        var fields: Set<NowPlayingReport.Field>
    }

    /// The approved watches, by the process that sent each.
    private(set) var watches: [pid_t: Watch] = [:]
    /// One per watch: ends it when the watcher's process does.
    private var exitWatchers: [pid_t: any NowPlayingExitWatching] = [:]
    private let makeExitWatcher: @MainActor (pid_t, @escaping @Sendable () -> Void) -> any NowPlayingExitWatching
    private let writer: NowPlayingFileWriter?
    /// The folder holding the file, for the launch delete.
    private let folder: URL?
    /// When a process started, in microseconds since 1970, or nil when it isn't running.
    private let startTime: (pid_t) -> UInt64?
    /// Reads what decides the file's state. Called inside `withObservationTracking`, so what it reads is what is watched.
    private var readInputs: (@MainActor () -> NowPlayingStateInputs)?
    private var generation = 0
    private var isObserving = false
    private var isQuitting = false

    init(
        writer: NowPlayingFileWriter?,
        folder: URL? = nil,
        readInputs: (@MainActor () -> NowPlayingStateInputs)? = nil,
        startTime: @escaping (pid_t) -> UInt64? = { ModuleHostLink.Environment.processStartTime($0) },
        makeExitWatcher: @escaping @MainActor (pid_t, @escaping @Sendable () -> Void) -> any NowPlayingExitWatching = { NowPlayingProcessExitSource.make(pid: $0, onExit: $1) }
    ) {
        self.makeExitWatcher = makeExitWatcher
        self.startTime = startTime
        self.writer = writer
        self.folder = folder
        self.readInputs = readInputs
    }

    /// The writer for the real file, or nil when this process's start time can't be read (the module couldn't check it).
    private static func live() -> NowPlayingFileWriter? {
        guard let id = Bundle.main.bundleIdentifier,
              let url = NowPlayingReport.fileURL(host: id),
              let start = ModuleHostLink.Environment.processStartTime(getpid())
        else { return nil }
        let host = NowPlayingReport.Host(processIdentifier: getpid(), startTime: start)
        return NowPlayingFileWriter(host: host, sink: NowPlayingFileSystemSink(url: url, host: host), log: { diagLog.debug("\($0)") })
    }

    private static func liveFolder() -> URL? {
        Bundle.main.bundleIdentifier.flatMap { NowPlayingReport.fileURL(host: $0)?.deletingLastPathComponent() }
    }

    // MARK: Wiring

    /// Follows the notch suite for the state it writes, and makes the quit delete the first thing the suite does when the
    /// app ends. Runs once, at bootstrap, before any module is launched.
    func attach(to suite: NotchSuiteController) {
        readInputs = { [weak suite] in
            guard let suite else { return Self.detachedInputs }
            return Self.inputs(of: suite)
        }
        suite.beforeTermination = { [weak self] in self?.quitDelete() }
    }

    private static let detachedInputs = NowPlayingStateInputs(
        suiteEnabled: false, shellKeptOff: false, moduleEnabled: false, moduleKeptOffOrFailed: false, running: nil
    )

    /// What the suite says now. The reads here are what an observation of it tracks: the settings, safe mode, the running
    /// modules, and the controller's `track` and `isPlaying`.
    static func inputs(of suite: NotchSuiteController) -> NowPlayingStateInputs {
        let id = NowPlayingModule.moduleID
        let controller = (suite.running[id] as? NowPlayingModule)?.controller
        return NowPlayingStateInputs(
            suiteEnabled: suite.registry.isAvailable && suite.settings.isEnabled,
            shellKeptOff: suite.safeMode.isShellKeptOff,
            moduleEnabled: suite.settings.isModuleEnabled(id),
            moduleKeptOffOrFailed: suite.safeMode.isKeptOff(id.rawValue) || suite.failedModules.contains(id),
            running: controller.map { .init(title: $0.track?.title, artist: $0.track?.artist, isPlaying: $0.isPlaying) }
        )
    }

    // MARK: The launch delete

    /// The delete at launch, before any module starts: the file whatever process it names, and every temporary file, in the
    /// host's folder, which is also made and set to 0700. Never in a test host, where a running app's file could be
    /// deleted. It runs on the main thread, in the bootstrap, and is the one delete that doesn't go through the writer's
    /// queue: nothing is watching and nothing has been written yet. Returns how many files it removed.
    @discardableResult
    func launchDelete(isTestHost: Bool = TestHosting.isActive(environment: ProcessInfo.processInfo.environment)) -> Int {
        guard !isTestHost, let folder else { return 0 }
        return NowPlayingReport.removeLeftovers(in: folder)
    }

    // MARK: Watches

    /// A sender asked for the file with `fields`. Refused (false) for a sender with no process ID, which has no entry to
    /// key, for a process whose start time can't be read (it has gone), and once the app is quitting.
    ///
    /// A watch belongs to a process, keyed by its ID **and its start time**. A new process on a recycled ID gets a source
    /// of its own, and an old source's late removal only removes the watch it was made for.
    @discardableResult
    func watch(sender: SettingsURISender, fields: Set<NowPlayingReport.Field>) -> Bool {
        guard !isQuitting, let pid = sender.replyAddress.processIdentifier, pid > 0, !fields.isEmpty,
              let start = startTime(pid)
        else { return false }
        if let known = watches[pid], known.startTime != start { forget(pid) }
        watches[pid] = Watch(bundleIdentifier: sender.bundleIdentifier, startTime: start, fields: fields)
        // One source per process: a replacing watch from the same process keeps it.
        if exitWatchers[pid] == nil {
            exitWatchers[pid] = makeExitWatcher(pid) { [weak self] in
                Task { @MainActor in self?.processExited(pid: pid, startTime: start) }
            }
        }
        changed()
        return true
    }

    func unwatch(sender: SettingsURISender) {
        guard let pid = sender.replyAddress.processIdentifier, forget(pid) else { return }
        changed()
    }

    /// A process ended: only its own watch goes.
    func processExited(pid: pid_t) {
        guard forget(pid) else { return }
        changed()
    }

    /// The process that started at `startTime` ended: its watch goes, unless the ID has been recycled by a process that
    /// has since watched, whose watch this is not.
    func processExited(pid: pid_t, startTime: UInt64) {
        guard watches[pid]?.startTime == startTime else { return }
        processExited(pid: pid)
    }

    /// A module quit or stopped: every watch of its bundle goes.
    func moduleQuit(bundleIdentifier: String) {
        let leaving = watches.filter { $0.value.bundleIdentifier == bundleIdentifier }.keys
        for pid in leaving { forget(pid) }
        if !leaving.isEmpty { changed() }
    }

    /// Removes a watch and stops watching its process. Returns whether there was one.
    @discardableResult
    private func forget(_ pid: pid_t) -> Bool {
        exitWatchers.removeValue(forKey: pid)?.cancel()
        return watches.removeValue(forKey: pid) != nil
    }

    /// The union of the fields the watchers asked for; nil while there is none.
    var fields: Set<NowPlayingReport.Field>? {
        watches.isEmpty ? nil : watches.values.reduce(into: Set()) { $0.formUnion($1.fields) }
    }

    private func changed() {
        guard let fields else {
            stopObserving()
            writer?.unwatch()
            return
        }
        // A watch writes at once, the first or a changed set or a repeat, which the file's bytes then decide.
        writer?.watch(fields: fields, snapshot: currentSnapshot())
        startObserving()
    }

    // MARK: The quit delete

    /// Refuses any new `watch-now-playing` requests once host quit draining starts.
    func markHostQuitting() {
        isQuitting = true
    }

    /// The first thing the suite does when the app ends. It **waits** for the writer's queue, which cancels a pending write,
    /// marks the writer stopped and removes the file if it names this host. Nothing is written or deleted after it.
    func quitDelete() {
        isQuitting = true
        stopObserving()
        exitWatchers.values.forEach { $0.cancel() }
        exitWatchers.removeAll()
        watches.removeAll()
        writer?.quitDelete()
    }

    // MARK: Observing

    private func currentSnapshot() -> NowPlayingSnapshot {
        NowPlayingStateRules.snapshot(readInputs?() ?? Self.detachedInputs)
    }

    private func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        generation += 1
        observe(generation: generation)
    }

    private func stopObserving() {
        isObserving = false
        generation += 1
    }

    /// Reads the state under observation and hands the writer a snapshot; the next change re-arms it. `onChange` fires before
    /// the value lands, so the read waits a turn.
    private func observe(generation current: Int) {
        guard isObserving, current == generation else { return }
        let snapshot = withObservationTracking {
            currentSnapshot()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe(generation: current) }
        }
        writer?.publish(snapshot)
    }
}
