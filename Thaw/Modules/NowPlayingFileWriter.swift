//
//  NowPlayingFileWriter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Where the writer puts the report; a stand-in in a test. Everything here runs on the writer's queue.
nonisolated protocol NowPlayingFileSink: Sendable {
    /// Writes the report for the module to read.
    func write(_ report: NowPlayingReport) throws
    /// The bytes of the file on disk now, nil when there is none.
    func currentBytes() -> Data?
    /// Removes the file if it names this host. Returns whether it removed one.
    @discardableResult func removeOwn() -> Bool
}

/// The sink for the real file: `~/Library/Caches/<host bundle id>/nowPlaying.plist`.
nonisolated struct NowPlayingFileSystemSink: NowPlayingFileSink {
    let url: URL
    let host: NowPlayingReport.Host

    func write(_ report: NowPlayingReport) throws {
        try report.write(to: url)
    }

    /// What the file says now, read the way the module reads it (no link, no pipe, a regular file of the user's own with no
    /// group or other access, within the cap), so an `==` here means the module would read the same: a file it would
    /// refuse is written over, not skipped.
    func currentBytes() -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o066 == 0, info.st_size <= off_t(NowPlayingReport.maximumFileBytes)
        else { return nil }
        return try? handle.read(upToCount: NowPlayingReport.maximumFileBytes + 1)
    }

    @discardableResult
    func removeOwn() -> Bool {
        NowPlayingReport.removeOwn(at: url, host: host)
    }
}

/// What the host says Now Playing is, ready to write: cleaned already and holding nothing mutable, so the main actor
/// can hand it to the writer's queue, which never reads `NowPlayingController` and never waits on the main thread.
nonisolated struct NowPlayingSnapshot: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case off(NowPlayingReport.Reason)
        /// Now Playing runs and has no track.
        case idle
        case track(title: String, artist: String?, isPlaying: Bool)
    }

    let kind: Kind

    var isOff: Bool {
        if case .off = kind { return true }
        return false
    }

    /// A track as the file holds it: the text cleaned here, so two tracks that read the same compare equal, and a new
    /// `NowPlayingTrack` whose position moved is the same snapshot.
    static func track(title: String, artist: String?, isPlaying: Bool) -> NowPlayingSnapshot {
        NowPlayingSnapshot(kind: .track(title: NowPlayingReport.clean(title), artist: artist.map(NowPlayingReport.clean), isPlaying: isPlaying))
    }
}

/// Writes `nowPlaying.plist` for the Widgets module (WID-010).
///
/// **One serial queue** runs every write and delete; the main actor hands it snapshots and waits for nothing but
/// `quitDelete()`, which the queue never waits on the main thread for either.
///
/// - **Written at once,** cancelling a pending paced write: a watch (the first for a watcher, or one that changes the
///   fields, or asks again), `off`, and Now Playing starting.
/// - **Paced:** a change of the cleaned title, artist or is-playing, or between `idle` and `track`. Written at once when a
///   second or more has passed since the last write; otherwise one paced write is set for a second after the last and
///   takes the newest snapshot when it fires.
/// - With no watcher, or after the quit delete, nothing is written. A write whose bytes equal the file on disk is skipped.
nonisolated final class NowPlayingFileWriter: @unchecked Sendable {
    /// The least time between two writes of the paced kind.
    static let pace: TimeInterval = 1

    typealias Field = NowPlayingReport.Field

    private let queue = DispatchQueue(label: "com.amanthanvi.rebrab.now-playing-file")
    private let host: NowPlayingReport.Host
    private let sink: any NowPlayingFileSink
    private let now: @Sendable () -> TimeInterval
    /// Runs `work` on the queue after a delay; the real one is a dispatch timer, a test's a hand-driven one.
    private let schedule: @Sendable (TimeInterval, DispatchQueue, DispatchWorkItem) -> Void
    private let log: @Sendable (String) -> Void

    // Everything below is touched only on `queue`.
    private var fields: Set<Field>?
    private var latest: NowPlayingSnapshot?
    private var lastWrite: TimeInterval?
    private var pending: DispatchWorkItem?
    private var stopped = false
    private var lastLogged: String?

    init(
        host: NowPlayingReport.Host,
        sink: any NowPlayingFileSink,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        schedule: @escaping @Sendable (TimeInterval, DispatchQueue, DispatchWorkItem) -> Void = { delay, queue, work in
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        },
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.host = host
        self.sink = sink
        self.now = now
        self.schedule = schedule
        self.log = log
    }

    // MARK: From the main actor

    /// A watcher asked for `fields` (the union over watchers): the file is written at once, whether it is the first or
    /// changes the fields, or asks again after the folder was purged.
    func watch(fields: Set<Field>, snapshot: NowPlayingSnapshot) {
        queue.async { [self] in
            guard !stopped else { return }
            self.fields = fields
            latest = snapshot
            writeNow()
        }
    }

    /// The last watcher went: nothing more is written and the file is deleted.
    func unwatch() {
        queue.async { [self] in
            guard !stopped else { return }
            fields = nil
            latest = nil
            cancelPending()
            if sink.removeOwn() { note("deleted: no watcher") }
        }
    }

    /// What Now Playing is now. It is written at once for `off` and for Now Playing starting, and paced otherwise.
    func publish(_ snapshot: NowPlayingSnapshot) {
        queue.async { [self] in
            guard !stopped else { return }
            let previous = latest
            guard snapshot != previous else { return }
            latest = snapshot
            guard fields != nil else { return }
            if snapshot.isOff || previous?.isOff == true {
                writeNow()
            } else {
                writePaced()
            }
        }
    }

    /// The quit delete: it **waits** for the queue (the one place that does), cancels any pending write, marks the writer
    /// stopped and removes the file if it names this host. A stopped writer writes and deletes nothing, so neither an
    /// `off` that follows nor a late paced write can leave a file.
    func quitDelete() {
        queue.sync {
            stopped = true
            cancelPending()
            fields = nil
            latest = nil
            if sink.removeOwn() { note("deleted: quit") }
        }
    }

    /// Waits until everything handed to the queue so far has run; for tests.
    func flush() {
        queue.sync {}
    }

    /// Runs `work` on the queue; for tests that drive the pace by hand.
    func onQueue(_ work: () -> Void) {
        queue.sync(execute: work)
    }

    // MARK: On the queue

    private func writePaced() {
        let current = now()
        if let lastWrite, current - lastWrite < Self.pace {
            guard pending == nil else { return }
            let work = DispatchWorkItem { [self] in
                pending = nil
                guard !stopped, fields != nil else { return }
                writeNow()
            }
            pending = work
            schedule(lastWrite + Self.pace - current, queue, work)
            return
        }
        writeNow()
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    /// Writes the newest snapshot, unless the file already says it.
    private func writeNow() {
        cancelPending()
        guard !stopped, let fields, let latest else { return }
        let report: NowPlayingReport
        switch latest.kind {
        case let .off(reason): report = .off(reason: reason, host: host)
        case .idle: report = .idle(host: host)
        case let .track(title, artist, isPlaying): report = .track(title: title, artist: artist, isPlaying: isPlaying, fields: fields, host: host)
        }
        do {
            let bytes = try report.encoded()
            if sink.currentBytes() == bytes { return }
            try sink.write(report)
            lastWrite = now()
            note("wrote \(report.state.rawValue)")
        } catch {
            lastWrite = now()
            // The case, or the code: an NSError's description carries the path, which holds the account name.
            note("could not write: \((error as? NowPlayingReport.WriteError).map { "\($0)" } ?? "error \((error as NSError).code)")")
        }
    }

    /// Logs a change of what the writer did, never what it wrote: no field, no hash and no bytes.
    private func note(_ message: String) {
        guard message != lastLogged else { return }
        lastLogged = message
        log(message)
    }
}
