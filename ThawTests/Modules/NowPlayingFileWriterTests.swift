//
//  NowPlayingFileWriterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// A file that is only bytes in memory, and a record of what was done to it.
nonisolated final class FakeNowPlayingSink: NowPlayingFileSink, @unchecked Sendable {
    private let lock = NSLock()
    private var storedBytes: Data?
    private var storedWrites: [NowPlayingReport] = []
    private var storedRemoves = 0
    private var storedConcurrent = 0
    private var storedMaxConcurrent = 0
    private let slow: Bool
    var failure: (any Error)?

    init(slow: Bool = false) {
        self.slow = slow
    }

    var writes: [NowPlayingReport] { lock.withLock { storedWrites } }
    var removes: Int { lock.withLock { storedRemoves } }
    var hasFile: Bool { lock.withLock { storedBytes != nil } }
    var maxConcurrent: Int { lock.withLock { storedMaxConcurrent } }

    func write(_ report: NowPlayingReport) throws {
        lock.withLock {
            storedConcurrent += 1
            storedMaxConcurrent = max(storedMaxConcurrent, storedConcurrent)
        }
        defer { lock.withLock { storedConcurrent -= 1 } }
        if slow { Thread.sleep(forTimeInterval: 0.002) }
        if let failure { throw failure }
        let bytes = try report.encoded()
        lock.withLock {
            storedBytes = bytes
            storedWrites.append(report)
        }
    }

    func currentBytes() -> Data? {
        lock.withLock { storedBytes }
    }

    @discardableResult
    func removeOwn() -> Bool {
        lock.withLock {
            guard storedBytes != nil else { return false }
            storedBytes = nil
            storedRemoves += 1
            return true
        }
    }

    /// The file as a person's widget would read it, or nil.
    func file(host: NowPlayingReport.Host) -> NowPlayingReport? {
        currentBytes().flatMap { NowPlayingReport.decode($0, host: host) }
    }
}

/// A clock and a scheduler the test drives by hand, so no test depends on how fast the runner is.
nonisolated final class HandClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval = 100
    private var due: [(at: TimeInterval, work: DispatchWorkItem)] = []

    var now: TimeInterval { lock.withLock { current } }
    var scheduledCount: Int { lock.withLock { due.count } }

    func schedule(after delay: TimeInterval, work: DispatchWorkItem) {
        lock.withLock { due.append((current + delay, work)) }
    }

    /// Moves time to `time` and runs, on the writer's queue, what has come due.
    func advance(to time: TimeInterval, writer: NowPlayingFileWriter) {
        let ready: [DispatchWorkItem] = lock.withLock {
            current = time
            let ready = due.filter { $0.at <= time }.map(\.work)
            due.removeAll { $0.at <= time }
            return ready
        }
        for work in ready {
            writer.onQueue { if !work.isCancelled { work.perform() } }
        }
        writer.flush()
    }
}

/// A writer on a hand clock, with a sink that is memory.
nonisolated struct WriterRig {
    static let host = NowPlayingReport.Host(processIdentifier: 4242, startTime: 1_700_000_000_000_000)
    let sink: FakeNowPlayingSink
    let clock = HandClock()
    let writer: NowPlayingFileWriter
    let logged: LogBox

    nonisolated final class LogBox: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    init(sink: FakeNowPlayingSink = FakeNowPlayingSink()) {
        self.sink = sink
        let clock = clock
        let logged = LogBox()
        self.logged = logged
        writer = NowPlayingFileWriter(
            host: Self.host,
            sink: sink,
            now: { clock.now },
            schedule: { delay, _, work in clock.schedule(after: delay, work: work) },
            log: { logged.add($0) }
        )
    }

    var file: NowPlayingReport? { sink.file(host: Self.host) }

    static func track(_ title: String, artist: String? = "Band", playing: Bool = true) -> NowPlayingSnapshot {
        .track(title: title, artist: artist, isPlaying: playing)
    }

    static let all: Set<NowPlayingReport.Field> = [.title, .artist, .playing]
}

@Suite("The Now Playing file Rebrab writes for the Widgets module")
struct NowPlayingFileWriterTests {
    @Test("The first watch writes at once, and with no watcher nothing is written")
    func firstWatchWritesAtOnce() {
        let rig = WriterRig()
        rig.writer.publish(WriterRig.track("Before"))
        rig.writer.flush()
        #expect(rig.sink.writes.isEmpty, "No watcher, so no file")
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("Song"))
        rig.writer.flush()
        #expect(rig.sink.writes.count == 1)
        #expect(rig.file?.title == "Song")
        #expect(rig.file?.host == WriterRig.host)
    }

    @Test("Only the fields that were asked for are written")
    func onlyAskedFields() {
        let rig = WriterRig()
        rig.writer.watch(fields: [.title], snapshot: WriterRig.track("Song"))
        rig.writer.flush()
        let file = rig.file
        #expect(file?.title == "Song")
        #expect(file?.artist == nil && file?.isPlaying == nil)
    }

    @Test("A burst of title changes ends on the newest: ten changes 50 ms apart give two writes, the second holding the tenth")
    func burstGivesTwoWrites() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("Start"))
        rig.writer.flush()
        let afterWatch = rig.sink.writes.count
        // More than a second since the last write: the first change is written at once.
        var time = rig.clock.now + 2
        rig.clock.advance(to: time, writer: rig.writer)
        for number in 1 ... 10 {
            rig.writer.publish(WriterRig.track("Title \(number)"))
            rig.writer.flush()
            if number < 10 {
                time += 0.05
                rig.clock.advance(to: time, writer: rig.writer)
            }
        }
        #expect(rig.sink.writes.count == afterWatch + 1, "The first change at once, the other nine waiting")
        #expect(rig.file?.title == "Title 1")
        rig.clock.advance(to: time + 1, writer: rig.writer)
        #expect(rig.sink.writes.count == afterWatch + 2, "One paced write a second after the last")
        #expect(rig.file?.title == "Title 10", "It holds the newest, not the second")
    }

    @Test("A change inside the second of the last write waits for the second and writes the newest state")
    func changeInsideTheSecondIsPaced() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.flush()
        let start = rig.clock.now
        rig.clock.advance(to: start + 0.3, writer: rig.writer)
        rig.writer.publish(WriterRig.track("B"))
        rig.clock.advance(to: start + 0.6, writer: rig.writer)
        rig.writer.publish(WriterRig.track("C"))
        rig.writer.flush()
        #expect(rig.sink.writes.count == 1, "Nothing yet")
        rig.clock.advance(to: start + 0.99, writer: rig.writer)
        #expect(rig.sink.writes.count == 1)
        rig.clock.advance(to: start + 1.0, writer: rig.writer)
        #expect(rig.sink.writes.count == 2)
        #expect(rig.file?.title == "C")
    }

    @Test("Is playing, the artist and a swing between idle and a track are changes; a new track at the same values is not")
    func whatCountsAsAChange() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("Song"))
        rig.writer.flush()
        var time = rig.clock.now
        func step(_ snapshot: NowPlayingSnapshot) {
            time += 2
            rig.clock.advance(to: time, writer: rig.writer)
            rig.writer.publish(snapshot)
            rig.writer.flush()
        }
        step(WriterRig.track("Song", playing: false))
        #expect(rig.file?.isPlaying == false)
        step(WriterRig.track("Song", artist: "Other", playing: false))
        #expect(rig.file?.artist == "Other")
        step(NowPlayingSnapshot(kind: .idle))
        #expect(rig.file?.state == .idle)
        step(WriterRig.track("Song", artist: "Other", playing: false))
        let writes = rig.sink.writes.count
        step(WriterRig.track("Song", artist: "Other", playing: false))
        step(NowPlayingSnapshot.track(title: "  Song  ", artist: "Other", isPlaying: false))
        #expect(rig.sink.writes.count == writes, "The same cleaned values are no change")
    }

    @Test("A watch that changes the fields is written at once inside the second, and cancels the pending write")
    func fieldChangeIsImmediate() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.flush()
        let start = rig.clock.now
        rig.clock.advance(to: start + 0.2, writer: rig.writer)
        rig.writer.publish(WriterRig.track("B"))
        rig.writer.flush()
        #expect(rig.sink.writes.count == 1, "B waits")
        rig.clock.advance(to: start + 0.3, writer: rig.writer)
        rig.writer.watch(fields: [.title], snapshot: WriterRig.track("B"))
        rig.writer.flush()
        #expect(rig.sink.writes.count == 2, "The new fields are written at once")
        #expect(rig.file?.title == "B" && rig.file?.artist == nil)
        rig.clock.advance(to: start + 1.0, writer: rig.writer)
        #expect(rig.sink.writes.count == 2, "The paced write was cancelled")
    }

    @Test("A watch asked again after the folder was purged writes the file again, and the same bytes are not written twice")
    func askingAgainRewritesAPurgedFile() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.flush()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.flush()
        #expect(rig.sink.writes.count == 1, "The file already says it")
        rig.sink.removeOwn()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.flush()
        #expect(rig.sink.writes.count == 2, "A file that is gone is written again")
        #expect(rig.file?.title == "A")
    }

    @Test("Off and Now Playing starting are written at once, inside the second, and cancel a pending paced write")
    func offAndStartingAreImmediate() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.flush()
        let start = rig.clock.now
        rig.clock.advance(to: start + 0.1, writer: rig.writer)
        rig.writer.publish(WriterRig.track("B"))
        rig.clock.advance(to: start + 0.2, writer: rig.writer)
        rig.writer.publish(NowPlayingSnapshot(kind: .off(.moduleOff)))
        rig.writer.flush()
        #expect(rig.file?.state == .off && rig.file?.reason == .moduleOff, "off at once")
        rig.clock.advance(to: start + 0.3, writer: rig.writer)
        rig.writer.publish(NowPlayingSnapshot(kind: .idle))
        rig.writer.flush()
        #expect(rig.file?.state == .idle, "Now Playing starting is written at once too")
        rig.clock.advance(to: start + 5, writer: rig.writer)
        #expect(rig.file?.state == .idle, "The cancelled paced write didn't land after them")
    }

    @Test("A paced write whose newest state is what the file says is skipped")
    func pacedWriteMatchingTheFileIsSkipped() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.flush()
        let start = rig.clock.now
        rig.clock.advance(to: start + 0.2, writer: rig.writer)
        rig.writer.publish(WriterRig.track("B"))
        rig.clock.advance(to: start + 0.4, writer: rig.writer)
        rig.writer.publish(WriterRig.track("A"))
        rig.clock.advance(to: start + 1.5, writer: rig.writer)
        #expect(rig.sink.writes.count == 1, "A, B, A inside a second leaves the file as it was")
    }

    @Test("Change, change, unwatch leaves no file; change, change, off leaves off")
    func endings() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.publish(WriterRig.track("B"))
        rig.writer.publish(WriterRig.track("C"))
        rig.writer.unwatch()
        rig.writer.flush()
        #expect(!rig.sink.hasFile)
        rig.clock.advance(to: rig.clock.now + 5, writer: rig.writer)
        #expect(!rig.sink.hasFile, "A pending write doesn't bring it back")

        let other = WriterRig()
        other.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        other.writer.publish(WriterRig.track("B"))
        other.writer.publish(WriterRig.track("C"))
        other.writer.publish(NowPlayingSnapshot(kind: .off(.suiteOff)))
        other.writer.flush()
        other.clock.advance(to: other.clock.now + 5, writer: other.writer)
        #expect(other.file?.state == .off && other.file?.reason == .suiteOff)
    }

    @Test("Off is written only while watched: with no watcher after the last one, nothing is written")
    func offOnlyWhileWatched() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.unwatch()
        rig.writer.publish(NowPlayingSnapshot(kind: .off(.moduleOff)))
        rig.writer.flush()
        #expect(!rig.sink.hasFile)
        let writes = rig.sink.writes.count
        rig.writer.publish(WriterRig.track("Later"))
        rig.writer.flush()
        #expect(rig.sink.writes.count == writes)
    }

    @Test("The quit delete is synchronous, removes the file and cancels a pending write")
    func quitDeleteIsSynchronous() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.flush()
        rig.clock.advance(to: rig.clock.now + 0.1, writer: rig.writer)
        rig.writer.publish(WriterRig.track("B"))
        rig.writer.flush()
        #expect(rig.clock.scheduledCount == 1, "A paced write is waiting")
        rig.writer.quitDelete()
        // No flush: the file is gone when quitDelete returns.
        #expect(!rig.sink.hasFile)
        rig.clock.advance(to: rig.clock.now + 5, writer: rig.writer)
        #expect(!rig.sink.hasFile, "The cancelled write did not land")
    }

    @Test("A stopped writer writes and deletes nothing: the off a restart's suite stop would write, a late write, a late watch")
    func stoppedWriterWritesNothing() {
        let rig = WriterRig()
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("A"))
        rig.writer.flush()
        rig.writer.quitDelete()
        let writes = rig.sink.writes.count
        // A restart stops the suite while the module still watches, after the quit delete.
        rig.writer.publish(NowPlayingSnapshot(kind: .off(.suiteOff)))
        rig.writer.publish(WriterRig.track("Late"))
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("Late"))
        rig.writer.unwatch()
        rig.writer.flush()
        rig.clock.advance(to: rig.clock.now + 5, writer: rig.writer)
        #expect(rig.sink.writes.count == writes)
        #expect(!rig.sink.hasFile)
        #expect(rig.sink.removes == 1, "Only the quit delete removed anything")
    }

    @Test("Every write and delete runs on one serial queue")
    func oneSerialQueue() {
        let sink = FakeNowPlayingSink(slow: true)
        let rig = WriterRig(sink: sink)
        let writer = rig.writer
        writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("0"))
        DispatchQueue.concurrentPerform(iterations: 40) { number in
            if number.isMultiple(of: 5) {
                writer.watch(fields: number.isMultiple(of: 10) ? WriterRig.all : [.title], snapshot: NowPlayingSnapshot(kind: .off(.moduleOff)))
            } else {
                writer.publish(WriterRig.track("\(number)"))
            }
        }
        rig.writer.flush()
        #expect(sink.maxConcurrent == 1)
        #expect(!sink.writes.isEmpty)
    }

    @Test("A write that fails leaves the last file and logs the refusal once; the log never holds a field")
    func failureAndLogging() {
        let sink = FakeNowPlayingSink()
        let rig = WriterRig(sink: sink)
        rig.writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("Secret Title", artist: "Secret Artist"))
        rig.writer.flush()
        sink.failure = NowPlayingReport.WriteError.overCap
        var time = rig.clock.now
        for number in 1 ... 3 {
            time += 2
            rig.clock.advance(to: time, writer: rig.writer)
            rig.writer.publish(WriterRig.track("Secret Title \(number)", artist: "Secret Artist"))
            rig.writer.flush()
        }
        #expect(rig.file?.title == "Secret Title", "The last file stays")
        let lines = rig.logged.all
        #expect(lines.count == 2, "One for the write, one for the refusal, not one per attempt: \(lines)")
        #expect(!lines.contains { $0.contains("Secret") }, "No field is logged")
    }

    @Test("The queue never reads the controller or waits on the main thread")
    func queueSourceNeverTouchesTheController() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Thaw/Modules/NowPlayingFileWriter.swift"), encoding: .utf8)
        let code = source.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        #expect(!code.contains("NowPlayingController"), "The writer is handed snapshots, not the controller")
        #expect(!code.contains("MainActor") && !code.contains("DispatchQueue.main") && !code.contains("Thread.isMainThread"), "The queue never waits on the main thread")
        #expect(code.components(separatedBy: "DispatchQueue(label:").count == 2, "One queue")
    }
}

@Suite("The Now Playing file on disk")
struct NowPlayingFileOnDiskTests {
    @Test("The writer's file is the module's to read: 0600 in a 0700 folder, again after the folder is purged, and gone on the last unwatch")
    func realFile() throws {
        try withFolder { root in
            let host = WriterRig.host
            let url = root.appending(path: "Caches/com.example.host/\(NowPlayingReport.fileName)")
            let writer = NowPlayingFileWriter(host: host, sink: NowPlayingFileSystemSink(url: url, host: host))
            writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("Song"))
            writer.flush()
            #expect(NowPlayingReport.read(at: url, host: host)?.title == "Song")
            let folder = url.deletingLastPathComponent()
            #expect(try #require(FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int) == 0o700)
            #expect(try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) == 0o600)
            // The folder is purged; the module asks again, and the host writes at once.
            try FileManager.default.removeItem(at: folder)
            writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("Song"))
            writer.flush()
            #expect(NowPlayingReport.read(at: url, host: host)?.title == "Song")
            writer.unwatch()
            writer.flush()
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    /// Plants something at the path, has a writer watch, and checks the module would find its report there: a regular file
    /// at 0600. The writer runs off this thread, so a path that blocks it fails the test after `timeLimit` rather than
    /// hanging the run.
    ///
    /// It runs on a thread of its own, which starts at once. It ran in a block on `DispatchQueue.global()`, which waits for
    /// one of that pool's workers (as many as the cores) while they are busy, and in one CI run all three tests that use
    /// this ran out their 10 s together. Nothing the writer waits on is held by this thread, and the writer's own serial
    /// queue gets a thread even while that pool is busy.
    private func expectReplacedByTheReport(at url: URL, timeLimit: TimeInterval = 10, planted: () throws -> Void) throws {
        let host = WriterRig.host
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try planted()
        let writer = NowPlayingFileWriter(host: host, sink: NowPlayingFileSystemSink(url: url, host: host))
        let done = DispatchSemaphore(value: 0)
        Thread {
            writer.watch(fields: WriterRig.all, snapshot: WriterRig.track("Song"))
            writer.flush()
            done.signal()
        }.start()
        guard done.wait(timeout: .now() + timeLimit) == .success else {
            Issue.record("The writer did not finish within \(timeLimit) s")
            return
        }
        var info = stat()
        #expect(lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG, "A regular file now")
        #expect(info.st_mode & 0o777 == 0o600)
        #expect(NowPlayingReport.read(at: url, host: host) != nil, "One the module would read")
    }

    @Test("A file with the right bytes that the module would refuse is written over, not skipped: mode 0644")
    func exactReportAt0644IsReplaced() throws {
        try withFolder { root in
            let url = root.appending(path: "Caches/com.example.host/\(NowPlayingReport.fileName)")
            try expectReplacedByTheReport(at: url) {
                try NowPlayingReport.track(title: "Song", artist: "Band", isPlaying: true, fields: WriterRig.all, host: WriterRig.host).encoded().write(to: url)
                #expect(chmod(url.path, 0o644) == 0)
            }
        }
    }

    @Test("A symlink to a copy with the same bytes is replaced by a regular file")
    func linkToTheSameBytesIsReplaced() throws {
        try withFolder { root in
            let url = root.appending(path: "Caches/com.example.host/\(NowPlayingReport.fileName)")
            try expectReplacedByTheReport(at: url) {
                let copy = root.appending(path: "copy.plist")
                try NowPlayingReport.track(title: "Song", artist: "Band", isPlaying: true, fields: WriterRig.all, host: WriterRig.host).encoded().write(to: copy)
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: copy)
            }
        }
    }

    @Test("A named pipe at the path doesn't block the writer: it is replaced")
    func pipeAtThePathIsReplaced() throws {
        try withFolder { root in
            let url = root.appending(path: "Caches/com.example.host/\(NowPlayingReport.fileName)")
            try expectReplacedByTheReport(at: url) { #expect(mkfifo(url.path, 0o600) == 0) }
        }
    }

    @Test("The later deletes remove only a file that names this host: another host's file stays")
    func laterDeletesRemoveOnlyOwn() throws {
        try withFolder { root in
            let url = root.appending(path: "Caches/com.example.host/\(NowPlayingReport.fileName)")
            let other = NowPlayingReport.Host(processIdentifier: 1, startTime: 1)
            try NowPlayingReport.idle(host: other).write(to: url)
            let host = WriterRig.host
            let writer = NowPlayingFileWriter(host: host, sink: NowPlayingFileSystemSink(url: url, host: host))
            writer.unwatch()
            writer.quitDelete()
            #expect(NowPlayingReport.read(at: url, host: other) != nil, "Another host's file stays")
            let sameProcessLater = NowPlayingReport.Host(processIdentifier: host.processIdentifier, startTime: host.startTime + 1)
            try NowPlayingReport.idle(host: sameProcessLater).write(to: url)
            writer.quitDelete()
            #expect(NowPlayingReport.read(at: url, host: sameProcessLater) != nil, "The same pid with another start time is another process")
        }
    }
}

/// Runs body with a temporary folder, removed afterwards.
func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
    let folder = FileManager.default.temporaryDirectory.appending(path: "NowPlayingFile-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try body(folder)
}
