//
//  RunningAppList.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// The running list, and word of each change to it, without asking again who every process is.
///
/// AppKit forgets what it knows of an `NSRunningApplication` at each turn of the main run loop, so the first property
/// read after that is a round trip to LaunchServices. Asking every process because one started or quit holds the main
/// thread for milliseconds, and for far longer under load. Two things avoid that:
///
/// - A process's ID and bundle ID are kept, and the kernel, which is far cheaper, is asked whether it is still the same
///   process. When it can't confirm that, LaunchServices is asked as if the process were new: it ended, its process ID
///   was reused, or it belongs to another user.
/// - A change is given to all observers in one go, and they share one reading of the list.
///
/// What can change while a process runs, such as its activation policy, isn't kept: ask ``Entry/app``.
@MainActor
public final class RunningAppList {
    public static let shared = RunningAppList()

    /// One running process: what stays the same for as long as it runs, and the app to ask for the rest.
    public struct Entry: Sendable {
        public let app: NSRunningApplication
        public let pid: pid_t
        public let bundleIdentifier: String?
    }

    /// Tells of changes for as long as it is held, or until ``stop()``.
    @MainActor
    public final class Observation {
        private var onStop: (@MainActor () -> Void)?

        fileprivate init(onStop: @escaping @MainActor () -> Void) {
            self.onStop = onStop
        }

        public func stop() {
            onStop?()
            onStop = nil
        }

        isolated deinit {
            onStop?()
        }
    }

    private struct Known {
        let started: UInt64
        var process: Entry
    }

    /// By object. Each is held here, so its address can't be given to another.
    private var known: [ObjectIdentifier: Known] = [:]
    /// In the order they were added, which is the order they are told in.
    private var observers: [(id: Int, onChange: @MainActor () -> Void)] = []
    private var lastID = 0
    /// Stops the one registration for changes, which all observers share. Nil while there are none.
    private var stopWatching: (@MainActor () -> Void)?
    /// The reading shared by everyone inside ``withOneReading(_:)``: nil until one of them asks.
    private var shared: [Entry]?
    private var isSharing = false
    private let list: @MainActor () -> [NSRunningApplication]
    private let startTime: (pid_t) -> UInt64?
    private let watch: @MainActor (_ onChange: @escaping @Sendable () -> Void) -> @MainActor () -> Void

    /// - Parameters:
    ///   - list: The running list; NSWorkspace's unless a test supplies one.
    ///   - startTime: When a running process started, or nil when it has ended or can't be looked up.
    ///   - watch: Calls back at each change to the list, on any thread, until what it returns is called. NSWorkspace's
    ///     changes unless a test supplies its own.
    public init(
        list: @escaping @MainActor () -> [NSRunningApplication] = { NSWorkspace.shared.runningApplications },
        startTime: @escaping (pid_t) -> UInt64? = RunningAppList.kernelStartTime,
        watch: @escaping @MainActor (_ onChange: @escaping @Sendable () -> Void) -> @MainActor () -> Void = RunningAppList.watchWorkspace
    ) {
        self.list = list
        self.startTime = startTime
        self.watch = watch
    }

    /// NSWorkspace's own changes. Its launch and quit notices leave out apps with `LSUIElement`, which most menu bar apps
    /// are; the list has every app.
    public static func watchWorkspace(_ onChange: @escaping @Sendable () -> Void) -> @MainActor () -> Void {
        let observation = NSWorkspace.shared.observe(\.runningApplications) { _, _ in onChange() }
        return { observation.invalidate() }
    }

    // MARK: Changes

    /// Calls back after each change to the running list, on the main actor, while what it returns is held. Observers are told
    /// one after the other, the oldest first, so one must not run the run loop itself, as a modal alert does: the others
    /// would wait for it.
    public func observe(_ onChange: @escaping @MainActor () -> Void) -> Observation {
        lastID += 1
        let id = lastID
        observers.append((id, onChange))
        if stopWatching == nil {
            // A change can arrive on any thread; it is handed to the main actor before the list is read. Each change is told on
            // its own, not merged with the next: Standard hiding tries an assertion that failed again at the next one.
            stopWatching = watch { [weak self] in self?.listChanged() }
        }
        return Observation { [weak self] in self?.remove(id) }
    }

    private func remove(_ id: Int) {
        observers.removeAll { $0.id == id }
        guard observers.isEmpty else { return }
        stopWatching?()
        stopWatching = nil
        known = [:]
    }

    private nonisolated func listChanged() {
        Task { @MainActor in tellObservers() }
    }

    /// Tells every observer that the list changed, all with one reading of it.
    func tellObservers() {
        // Also inside another change's round, should an observer have run the run loop: that one's reading is older.
        shared = nil
        withOneReading {
            // One that an earlier one stopped isn't told, and one added meanwhile has just read the list itself.
            for (id, onChange) in observers where observers.contains(where: { $0.id == id }) {
                onChange()
            }
        }
    }

    // MARK: Reading

    /// Runs `body`, in which ``apps()`` reads the list once at most and then gives the same answer again.
    public func withOneReading<Result>(_ body: () -> Result) -> Result {
        guard !isSharing else { return body() }
        isSharing = true
        defer {
            isSharing = false
            shared = nil
        }
        return body()
    }

    /// Every listed process that hasn't terminated, in the list's order.
    ///
    /// LaunchServices is asked whether one has terminated once the kernel no longer has it. Should LaunchServices know first,
    /// the process is given until the change that takes it off the list, not only until the next change of any other.
    public func apps() -> [Entry] {
        if let shared { return shared }
        let apps = read()
        if isSharing { shared = apps }
        return apps
    }

    private func read() -> [Entry] {
        var current: [ObjectIdentifier: Known] = [:]
        var apps: [Entry] = []
        for app in list() {
            let id = ObjectIdentifier(app)
            if var seen = known[id], startTime(seen.process.pid) == seen.started {
                // A bundle ID never changes, but a process without one gets one if it execs into an app, however old it is.
                if seen.process.bundleIdentifier == nil, let bundleIdentifier = app.bundleIdentifier {
                    seen.process = Entry(app: app, pid: seen.process.pid, bundleIdentifier: bundleIdentifier)
                }
                current[id] = seen
                apps.append(seen.process)
            } else if !app.isTerminated {
                let process = Entry(app: app, pid: app.processIdentifier, bundleIdentifier: app.bundleIdentifier)
                apps.append(process)
                if let started = startTime(process.pid) {
                    current[id] = Known(started: started, process: process)
                }
            }
        }
        // NSWorkspace makes new objects on every turn of the run loop until something observes the list, so what is known
        // would never be found again.
        known = stopWatching == nil ? [:] : current
        return apps
    }

    /// When a process started, in microseconds since 1970. Nil for one that has ended, one that ended and wasn't yet reaped
    /// by its parent, and one the kernel won't describe to this user. `ModuleHostLink`'s `processStartTime` won't do here: its
    /// `sysctl` still finds a process that wasn't reaped, as `kill(pid, 0)` does, and it costs about ten times as much.
    public nonisolated static func kernelStartTime(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }
}
