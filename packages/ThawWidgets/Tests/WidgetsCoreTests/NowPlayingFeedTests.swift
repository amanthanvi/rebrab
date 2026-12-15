//
//  NowPlayingFeedTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
@testable import WidgetsCore

/// What the module asked of Rebrab.
private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []
    func add(_ url: URL) { lock.withLock { urls.append(url.absoluteString) } }
    var all: [String] { lock.withLock { urls } }
}

/// The uptime the feed measures its limit on, by hand.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval = 50_000
    var now: TimeInterval { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

/// The feed's one trailing re-ask, run by hand.
@MainActor
private final class Scheduler {
    struct Pending {
        let delay: TimeInterval
        let work: @MainActor () -> Void
        var isCancelled = false
    }

    private(set) var scheduled: [Pending] = []
    /// The re-asks waiting: scheduled and not cancelled.
    var waiting: Int { scheduled.filter { !$0.isCancelled }.count }

    func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
        scheduled.append(Pending(delay: delay, work: work))
        let index = scheduled.count - 1
        return { MainActor.assumeIsolated { self.scheduled[index].isCancelled = true } }
    }

    /// Runs every waiting one, as their time coming.
    func fire() {
        for index in scheduled.indices where !scheduled[index].isCancelled {
            scheduled[index].isCancelled = true
            scheduled[index].work()
        }
    }
}

/// The running processes the feed's watch reads, by hand.
@MainActor
private final class Processes {
    static let host = RunningApplicationsWatcher.Process(pid: 4242, bundleIdentifier: "com.example.rebrab.test")
    static let settings = RunningApplicationsWatcher.Process(pid: 4300, bundleIdentifier: "com.example.rebrab.test")
    static let stranger = RunningApplicationsWatcher.Process(pid: 9, bundleIdentifier: "com.example.other")
    var running: Set<RunningApplicationsWatcher.Process> = [host, settings, stranger]
}

@MainActor
private final class Changes {
    var count = 0
}

@MainActor
@Suite("The Now playing step reads what Rebrab writes, and asks for it only when a widget needs it")
struct NowPlayingFeedTests {
    private static let bundle = "com.example.rebrab.test"
    private static let host = NowPlayingReport.Host(processIdentifier: 4242, startTime: 1_700_000_000_000_000)
    private let all: Set<NowPlayingReport.Field> = [.title, .artist, .playing]

    @MainActor private struct Rig {
        let root: URL
        let file: URL
        let folder: URL
        let sent = Sent()
        let clock = Clock()
        let changes = Changes()
        let scheduler = Scheduler()
        let processes = Processes()
        let feed: NowPlayingFeed

        init(host: NowPlayingReport.Host? = NowPlayingFeedTests.host) {
            root = FileManager.default.temporaryDirectory.appending(path: "NowPlayingFeedTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: root.appending(path: "Caches"), withIntermediateDirectories: true)
            file = NowPlayingReport.fileURL(host: NowPlayingFeedTests.bundle, caches: root.appending(path: "Caches"))!
            folder = file.deletingLastPathComponent()
            let sent = sent
            let clock = clock
            let scheduler = scheduler
            let processes = processes
            feed = NowPlayingFeed(
                host: host, hostBundleIdentifier: NowPlayingFeedTests.bundle, fileURL: file,
                send: { sent.add($0) }, uptime: { clock.now }, schedule: { scheduler.schedule($0, $1) },
                readProcesses: { processes.running }
            )
            let changes = changes
            feed.observeChanges(owner: changes) { changes.count += 1 }
        }

        func write(_ report: NowPlayingReport) throws {
            try report.write(to: file)
        }

        func cleanUp() {
            feed.stop()
            feed.processWatcher?.stop()
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func track(_ title: String, artist: String? = "Band", playing: Bool = true, fields: Set<NowPlayingReport.Field>? = nil) -> NowPlayingReport {
        .track(title: title, artist: artist, isPlaying: playing, fields: fields ?? all, host: Self.host)
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0 ..< 300 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Waits for a condition to stay false for a while: what must not happen. The wait is long enough for the watch's
    /// wake and the main-queue hop, and short enough not to slow the suite.
    private func staysFalse(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0 ..< 25 {
            if condition() { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return !condition()
    }

    // MARK: What it asks for

    @Test("A watch names the fields, once; a changed set asks again; no fields is an unwatch; the same set asks nothing")
    func watchAndUnwatch() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields([.title])
        rig.feed.setFields([.title])
        #expect(rig.sent.all == ["rebrab://watch-now-playing?fields=title"])
        rig.feed.setFields(all)
        #expect(rig.sent.all.last == "rebrab://watch-now-playing?fields=title,artist,playing")
        rig.feed.setFields([.playing, .artist])
        #expect(rig.sent.all.last == "rebrab://watch-now-playing?fields=artist,playing")
        rig.feed.setFields([])
        #expect(rig.sent.all.last == "rebrab://unwatch-now-playing")
        let count = rig.sent.all.count
        rig.feed.setFields([])
        #expect(rig.sent.all.count == count)
    }

    @Test("A copy opened by hand, with no host, asks for nothing and reads nothing")
    func noHostNoRequests() async {
        let rig = Rig(host: nil)
        defer { rig.cleanUp() }
        rig.feed.setFields(all)
        #expect(rig.sent.all.isEmpty)
        #expect(rig.feed.value(for: .title) == .none)
        try? rig.write(track("Song"))
        #expect(await staysFalse { rig.feed.value(for: .title) != .none }, "It reads nothing")
    }

    @Test("Nothing is asked of a host that has said it is quitting, since that could start it again")
    func nothingAfterQuitting() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields([.title])
        rig.feed.hostIsQuitting()
        rig.feed.setFields([])
        rig.feed.setFields(all)
        rig.feed.hostProcessesQuit([Processes.settings.pid], running: [Processes.host.pid])
        #expect(rig.sent.all == ["rebrab://watch-now-playing?fields=title"])
        #expect(rig.scheduler.waiting == 0)
    }

    @Test("M8: removed public hostQuitting distributed notification is ignored by Widgets and resend continues working")
    func removedPublicHostQuittingNotificationIgnoredByWidgetsAndResendWorks() async throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let feedSource = try String(
            contentsOf: packageRoot.appending(path: "Sources/WidgetsCore/Runtime/NowPlayingFeed.swift"),
            encoding: .utf8
        )
        #expect(!feedSource.contains("DistributedNotificationCenter"))
        #expect(!feedSource.contains("hostQuittingNotificationName"))
        #expect(!feedSource.contains("module.hostQuitting"))

        let randomBundle = "com.example.test.\(UUID().uuidString)"
        let sent = Sent()
        let feed = NowPlayingFeed(
            host: Self.host,
            hostBundleIdentifier: randomBundle,
            fileURL: nil,
            send: { sent.add($0) },
            uptime: { 50_000 },
            schedule: { _, _ in {} },
            readProcesses: { [] }
        )
        defer { feed.stop() }

        feed.setFields([.title])
        #expect(sent.all == ["rebrab://watch-now-playing?fields=title"])

        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(randomBundle).module.hostQuitting"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        try await Task.sleep(for: .milliseconds(50))

        #expect(!feed.isHostQuitting)
        feed.setFields([.title, .artist])
        #expect(sent.all == [
            "rebrab://watch-now-playing?fields=title",
            "rebrab://watch-now-playing?fields=title,artist",
        ])
    }

    @Test("Authenticated hostQuitting latches per host incarnation and resets when a new host incarnation connects")
    func hostQuittingResetsAcrossNewHostIncarnation() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let host1 = HostIncarnation(pid: 4242, startTime: 1000, pidVersion: 1)
        let host2 = HostIncarnation(pid: 5353, startTime: 2000, pidVersion: 1)

        rig.feed.setFields([.title])
        rig.feed.handleHostEvent(.hostQuitting(sequence: 1), from: host1)
        #expect(rig.feed.isHostQuitting)
        rig.feed.setFields(all)
        #expect(rig.sent.all == ["rebrab://watch-now-playing?fields=title"])

        // Same quitting incarnation stays latched.
        rig.feed.hostDidConnect(incarnation: host1)
        #expect(rig.feed.isHostQuitting)

        // New host incarnation resets quit latch so requests resume cleanly.
        rig.feed.hostDidConnect(incarnation: host2)
        #expect(!rig.feed.isHostQuitting)
        rig.feed.setFields([.artist])
        #expect(rig.sent.all == [
            "rebrab://watch-now-playing?fields=title",
            "rebrab://watch-now-playing?fields=artist",
        ])
    }

    @Test("Opus N1: observeHost starts authenticated Widgets event client and receives hostQuitting")
    func observeHostStartsAuthenticatedWidgetsEventClientAndReceivesHostQuitting() async throws {
        let root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"

        var widgetsReady = false
        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: .widgets, identity: peer, startTime: nil))
                }
            ),
            onPeerReady: { role, _, _ in
                if role == .widgets { widgetsReady = true }
            }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        let sent = Sent()
        let feed = NowPlayingFeed(
            host: NowPlayingReport.Host(processIdentifier: getpid(), startTime: 1000),
            hostBundleIdentifier: hostID,
            fileURL: nil,
            send: { sent.add($0) },
            uptime: { 50_000 },
            schedule: { _, _ in {} },
            readProcesses: { [] },
            eventClientConfiguration: ModuleEventClient.Configuration(
                role: .widgets,
                hostBundleIdentifier: hostID,
                hostProcessIdentifier: getpid(),
                socketPathHint: path,
                moduleBundleURL: nil,
                applicationSupport: root,
                temporaryDirectory: root,
                watchRunningApps: false,
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: peer.pidVersion))
                }
            )
        )
        defer { feed.hostEnded() }

        feed.setFields([.title])
        #expect(sent.all == ["rebrab://watch-now-playing?fields=title"])

        for _ in 0 ..< 100 where !widgetsReady {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(widgetsReady)

        server.broadcastHostQuitting()
        for _ in 0 ..< 100 where !feed.isHostQuitting {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(feed.isHostQuitting)
        feed.setFields([.title, .artist])
        #expect(sent.all == ["rebrab://watch-now-playing?fields=title"])
    }

    @Test("A Rebrab process quitting while the host runs asks again: Settings may have been handed the request and dropped it")
    func askAgainWhenAProcessQuits() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.hostProcessesQuit([Processes.settings.pid], running: [Processes.host.pid])
        #expect(rig.sent.all.isEmpty, "Nothing is watched yet")
        rig.feed.setFields([.title])
        #expect(rig.feed.processWatcher?.isWatching == true, "A watch wanted: the processes are watched")
        // 11 s after the watch, so the limit has passed: the process list says Settings quit.
        rig.clock.advance(11)
        rig.processes.running.remove(Processes.settings)
        rig.feed.processWatcher?.refresh()
        #expect(rig.sent.all.count == 2 && rig.sent.all.last == "rebrab://watch-now-playing?fields=title")
        // A process of another app quitting, or one launching, asks nothing.
        rig.clock.advance(11)
        rig.processes.running.remove(Processes.stranger)
        rig.feed.processWatcher?.refresh()
        rig.processes.running.insert(Processes.settings)
        rig.feed.processWatcher?.refresh()
        #expect(rig.sent.all.count == 2)
    }

    @Test("When the host's own process quit nothing is asked: a request to a host that has gone can start it again")
    func hostOwnQuitAsksNothing() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields([.title])
        rig.clock.advance(11)
        rig.processes.running = [Processes.stranger]
        rig.feed.processWatcher?.refresh()
        #expect(rig.sent.all.count == 1 && rig.scheduler.waiting == 0)
        rig.feed.hostProcessesQuit([Processes.host.pid, Processes.settings.pid], running: [Processes.settings.pid])
        #expect(rig.sent.all.count == 1, "The host's pid isn't running")
    }

    @Test("Asking again is bounded to once in 10 s, with one trailing ask that looks again before it sends")
    func askAgainIsBoundedAndNeverLost() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields([.title])
        _ = rig.feed.value(for: .title) // the reader starts now, so the trailing ask's generation stays the current one
        // Inside 10 s of the watch: nothing now, one trailing ask later, however many triggers.
        rig.feed.hostProcessesQuit([4300], running: [4242])
        rig.feed.hostProcessesQuit([4300], running: [4242])
        #expect(rig.sent.all.count == 1)
        #expect(rig.scheduler.waiting == 1, "One trailing ask")
        #expect(rig.scheduler.scheduled.first.map { $0.delay > 9 && $0.delay <= 10 } == true)
        // It is still wanted and no report came: it sends.
        rig.clock.advance(10)
        rig.scheduler.fire()
        #expect(rig.sent.all.count == 2)
        // A trigger after 10 s more goes at once, and drops any trailing one.
        rig.feed.hostProcessesQuit([4300], running: [4242])
        #expect(rig.scheduler.waiting == 1)
        rig.clock.advance(11)
        rig.feed.hostProcessesQuit([4300], running: [4242])
        #expect(rig.sent.all.count == 3)
        #expect(rig.scheduler.waiting == 0, "The trailing ask was cancelled by the one sent now")
        // The trailing ask looks again: a report that came meanwhile, or no more wish, sends nothing.
        rig.feed.hostProcessesQuit([4300], running: [4242])
        #expect(rig.scheduler.waiting == 1)
        try rig.write(track("Came"))
        #expect(await eventually { rig.feed.value(for: .title) == .text("Came") })
        rig.clock.advance(10)
        rig.scheduler.fire()
        #expect(rig.sent.all.count == 3, "A report is there, so there is nothing to ask for")
        // Letting go of the step cancels what waits.
        rig.feed.setFields([.title, .artist])
        rig.feed.hostProcessesQuit([4300], running: [4242])
        #expect(rig.scheduler.waiting == 1)
        rig.feed.setFields([])
        #expect(rig.scheduler.waiting == 0, "No step: nothing is left to ask, and the processes aren't watched")
        #expect(rig.feed.processWatcher == nil)
    }

    @Test("The watch on the host's processes starts with a watch and stops with the last step, so a later quit sends nothing")
    func processWatchFollowsTheStep() {
        let rig = Rig()
        defer { rig.cleanUp() }
        #expect(rig.feed.processWatcher == nil)
        rig.feed.setFields([.title])
        #expect(rig.feed.processWatcher?.isWatching == true)
        rig.feed.setFields([])
        #expect(rig.feed.processWatcher == nil)
        let sent = rig.sent.all.count
        rig.clock.advance(11)
        rig.processes.running.remove(Processes.settings)
        rig.feed.hostProcessesQuit([Processes.settings.pid], running: [Processes.host.pid])
        #expect(rig.sent.all.count == sent, "Nothing wanted, nothing sent")
        rig.feed.setFields([.artist])
        #expect(rig.feed.processWatcher?.isWatching == true, "Started again with the next watch")
    }

    // MARK: What it shows

    @Test("Title, artist and is playing come from a track; idle reads not playing; off and no file read nothing")
    func values() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields(all)
        #expect(rig.feed.value(for: .title) == .none, "No file yet")
        try rig.write(track("Song", artist: "Band", playing: false))
        #expect(await eventually { rig.feed.value(for: .title) == .text("Song") })
        #expect(rig.feed.value(for: .artist) == .text("Band"))
        #expect(rig.feed.value(for: .playing) == .flag(false))
        try rig.write(.idle(host: Self.host))
        #expect(await eventually { rig.feed.value(for: .playing) == .flag(false) && rig.feed.value(for: .title) == .none })
        try rig.write(.off(reason: .moduleOff, host: Self.host))
        #expect(await eventually { rig.feed.value(for: .playing) == .none })
        #expect(rig.feed.offReason == .moduleOff)
    }

    @Test("A field the report doesn't carry is no value, not an empty text or a false flag")
    func missingFieldIsNoValue() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields(all)
        try rig.write(track("Song", artist: "Band", playing: true, fields: [.title]))
        #expect(await eventually { rig.feed.value(for: .title) == .text("Song") })
        #expect(rig.feed.value(for: .artist) == .none)
        #expect(rig.feed.value(for: .playing) == .none)
        try rig.write(track("Song", artist: "Band", playing: true, fields: [.artist, .playing]))
        #expect(await eventually { rig.feed.value(for: .artist) == .text("Band") })
        #expect(rig.feed.value(for: .playing) == .flag(true))
        #expect(rig.feed.value(for: .title) == .none)
    }

    @Test("The limit on asking again is measured on the system's uptime")
    func limitUsesUptime() {
        #expect(abs(NowPlayingFeed.liveUptime() - ProcessInfo.processInfo.systemUptime) < 1)
    }

    @Test("Stopping doesn't wait for the reader's queue, so a stalled read can't hold the main thread")
    func stopDoesNotBlock() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        // The reader's queue is busy inside this, as it would be on a stalled mount.
        rig.feed.beforeCachesSource = {
            entered.signal()
            _ = release.wait(timeout: .now() + 4)
        }
        rig.feed.setFields(all)
        _ = rig.feed.value(for: .title)
        #expect(entered.wait(timeout: .now() + 3) == .success, "The reader is busy")
        let began = ContinuousClock.now
        rig.feed.stop()
        let took = ContinuousClock.now - began
        release.signal()
        #expect(took < .seconds(1), "stop() returned in \(took)")
    }

    @Test("A field that wasn't asked for reads nothing even if the file has it")
    func unaskedFieldReadsNothing() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields([.title])
        try rig.write(track("Song"))
        #expect(await eventually { rig.feed.value(for: .title) == .text("Song") })
        #expect(rig.feed.value(for: .artist) == .none)
    }

    @Test("A file that names another host, another start time, is a link or has other users' access is not used: each turns a shown value into none")
    func refusedFilesTurnAShownValueIntoNone() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields(all)
        func shown(_ title: String) async throws {
            try rig.write(track(title))
            #expect(await eventually { rig.feed.value(for: .title) == .text(title) }, "\(title) is shown")
        }
        func refused(_ why: String) async {
            #expect(await eventually { rig.feed.value(for: .title) == .none }, "\(why) is refused")
        }
        let other = NowPlayingReport.Host(processIdentifier: 1, startTime: 1)
        try await shown("One")
        try NowPlayingReport.track(title: "Other", artist: nil, isPlaying: true, fields: all, host: other).write(to: rig.file)
        await refused("Another host")
        try await shown("Two")
        let later = NowPlayingReport.Host(processIdentifier: Self.host.processIdentifier, startTime: Self.host.startTime + 1)
        try NowPlayingReport.track(title: "Later", artist: nil, isPlaying: true, fields: all, host: later).write(to: rig.file)
        await refused("The same pid with another start time")
        try await shown("Three")
        // The last two replace the shown file in one rename, so only the rule can have turned the value into none.
        let target = rig.root.appending(path: "target.plist")
        try track("Linked").write(to: target)
        let link = rig.root.appending(path: "link.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(rename(link.path, rig.file.path) == 0)
        await refused("A link to a good file")
        try await shown("Four")
        let loose = rig.root.appending(path: "loose.plist")
        try track("Loose").write(to: loose)
        #expect(chmod(loose.path, 0o644) == 0)
        #expect(rename(loose.path, rig.file.path) == 0)
        await refused("A file with group and other access")
    }

    @Test("A title that looks like a template or a format is shown as it is")
    func forgedTitleIsPlainText() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields(all)
        let forged = "\"…\" {value} %@ %n"
        try rig.write(track(forged))
        #expect(await eventually { rig.feed.value(for: .title) == .text(forged) })
        // Through the evaluator, a `{value}` text step shows it as the one text it is, spoken the same.
        let widget = WidgetDefinition(title: "Forged", nodes: [
            WidgetNode(id: "n", name: "Now", kind: .nowPlaying(NowPlayingSettings(field: .title))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "{value}")), inputs: ["n"]),
        ])
        let result = WidgetEvaluator.evaluate(widget, context: FlowContext(
            now: Date(), startedAt: Date(), readings: SourceReadings(), external: ["n": rig.feed.value(for: .title)]
        ))
        #expect(result.presentation.parts == [.text(forged)])
        #expect(result.presentation.spokenText == forged)
    }

    // MARK: The folder watch

    @Test("The watch fires across two atomic writes, and a file that appears after the watch started is seen")
    func watchFiresAcrossWrites() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: true)
        rig.feed.setFields(all)
        #expect(rig.feed.value(for: .title) == .none)
        try rig.write(track("One"))
        #expect(await eventually { rig.feed.value(for: .title) == .text("One") })
        try rig.write(track("Two"))
        #expect(await eventually { rig.feed.value(for: .title) == .text("Two") })
        try rig.write(track("Three"))
        #expect(await eventually { rig.feed.value(for: .title) == .text("Three") })
        #expect(rig.changes.count == 3, "A changed read calls onChange, once each")
    }

    @Test("A file already there when the source is made is read at once, with no wake")
    func fileAlreadyThere() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        try rig.write(track("Early"))
        rig.feed.setFields(all)
        #expect(rig.feed.value(for: .title) == .none)
        #expect(await eventually { rig.feed.value(for: .title) == .text("Early") })
    }

    @Test("After the folder is deleted, made again and written, the watch follows, and Rebrab is asked again")
    func folderDeletedAndMadeAgain() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        try rig.write(track("Before"))
        rig.feed.setFields(all)
        _ = rig.feed.value(for: .title)
        #expect(await eventually { rig.feed.value(for: .title) == .text("Before") })
        let asked = rig.sent.all.count
        rig.clock.advance(11)
        try FileManager.default.removeItem(at: rig.folder)
        #expect(await eventually { rig.feed.value(for: .title) == .none }, "The file went with the folder")
        #expect(await eventually { rig.sent.all.count == asked + 1 }, "The purge makes the module ask again")
        // The host answers the new watch by making the folder and writing at once.
        try rig.write(track("After"))
        #expect(await eventually { rig.feed.value(for: .title) == .text("After") })
        // And the watch on the new folder works.
        try rig.write(track("Later"))
        #expect(await eventually { rig.feed.value(for: .title) == .text("Later") })
    }

    @Test("A folder that was never there is waited for on Caches, and seen when it comes")
    func folderComesAfterTheSource() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields(all)
        _ = rig.feed.value(for: .title)
        try await Task.sleep(for: .milliseconds(100))
        try rig.write(track("Arrived"))
        #expect(await eventually { rig.feed.value(for: .title) == .text("Arrived") })
    }

    @Test("A folder made again after the failed look and before the Caches source is set up is still seen")
    func folderBackBeforeTheCachesSource() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let file = rig.file
        let host = Self.host
        rig.feed.beforeCachesSource = {
            // The host answers between the module's failed look and the source it makes on Caches.
            try? NowPlayingReport.track(title: "Raced", artist: "Band", isPlaying: true, fields: [.title, .artist, .playing], host: host).write(to: file)
        }
        rig.feed.setFields(all)
        _ = rig.feed.value(for: .title)
        #expect(await eventually { rig.feed.value(for: .title) == .text("Raced") })
        try rig.write(track("Next"))
        #expect(await eventually { rig.feed.value(for: .title) == .text("Next") }, "And the source is the folder's, so the next write is seen")
    }

    @Test("A folder replaced by a link, or by a file, leaves the Caches source in place, and the folder is followed once it is a folder again")
    func folderReplacedByALinkOrAFileRecovers() async throws {
        for plant in ["link", "file"] {
            let rig = Rig()
            defer { rig.cleanUp() }
            try rig.write(track("Before"))
            rig.feed.setFields(all)
            _ = rig.feed.value(for: .title)
            #expect(await eventually { rig.feed.value(for: .title) == .text("Before") }, Comment(rawValue: plant))
            let elsewhere = rig.root.appending(path: "elsewhere", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try FileManager.default.removeItem(at: rig.folder)
            if plant == "link" {
                try FileManager.default.createSymbolicLink(at: rig.folder, withDestinationURL: elsewhere)
            } else {
                #expect(FileManager.default.createFile(atPath: rig.folder.path, contents: Data("x".utf8)))
            }
            #expect(await eventually { rig.feed.value(for: .title) == .none }, "\(plant): the file went with the folder")
            // A link or a file at the path can't be watched. The source on Caches must still be there to hear it go.
            try FileManager.default.removeItem(at: rig.folder)
            try rig.write(track("After"))
            #expect(await eventually { rig.feed.value(for: .title) == .text("After") }, "\(plant): the folder is back and followed")
            try rig.write(track("Later"))
            #expect(await eventually { rig.feed.value(for: .title) == .text("Later") }, "\(plant): and its watch works")
        }
    }

    @Test("Asking again after a purge is at most once every 10 s, and a purge inside the limit is asked later, not dropped")
    func purgeAskIsBounded() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields(all)
        _ = rig.feed.value(for: .title)
        func purge() async throws {
            try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: true)
            try rig.write(track("x"))
            #expect(await eventually { rig.feed.value(for: .title) == .text("x") })
            try FileManager.default.removeItem(at: rig.folder)
            #expect(await eventually { rig.feed.value(for: .title) == .none })
        }
        // Inside 10 s of the watch: one trailing ask, none now.
        try await purge()
        #expect(rig.sent.all.count == 1 && rig.scheduler.waiting == 1)
        rig.clock.advance(10)
        rig.scheduler.fire()
        #expect(rig.sent.all.count == 2)
        // A second purge inside 10 s of that ask is asked later.
        try await purge()
        #expect(rig.sent.all.count == 2 && rig.scheduler.waiting == 1)
        rig.clock.advance(10)
        rig.scheduler.fire()
        #expect(rig.sent.all.count == 3)
        // After the limit a purge asks at once.
        rig.clock.advance(11)
        try await purge()
        #expect(rig.sent.all.count == 4, "Asked at once, since the limit had passed")
        // Never after the host said it is quitting.
        rig.feed.hostIsQuitting()
        rig.clock.advance(11)
        try await purge()
        #expect(rig.sent.all.count == 4 && rig.scheduler.waiting == 0)
    }

    @Test("A read that finds no file while fields are wanted asks again, even with no folder event: a cleaner took only the file")
    func noFileWhileWantedAsksAgain() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        try rig.write(track("Song"))
        rig.feed.setFields(all)
        _ = rig.feed.value(for: .title)
        #expect(await eventually { rig.feed.value(for: .title) == .text("Song") })
        rig.clock.advance(11)
        try FileManager.default.removeItem(at: rig.file)
        #expect(await eventually { rig.feed.value(for: .title) == .none })
        #expect(await eventually { rig.sent.all.count == 2 }, "Only the file went, and the module asks again")
    }

    @Test("Stopping drops the value and the source, and the next read starts them again; a result from before the stop is dropped")
    func stopAndShowAgain() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        try rig.write(track("Song"))
        rig.feed.setFields(all)
        _ = rig.feed.value(for: .title)
        #expect(await eventually { rig.feed.value(for: .title) == .text("Song") })
        let before = rig.feed.generation
        rig.feed.stop()
        #expect(rig.feed.report == nil, "The value goes with the source")
        #expect(rig.feed.generation > before)
        // A late result of the old reader.
        rig.feed.apply(sequence: 99, report: track("Stale"), generation: before)
        #expect(rig.feed.report == nil)
        // Showing again starts the source, which reads the file once straight away.
        #expect(await eventually { rig.feed.value(for: .title) == .text("Song") })
        #expect(rig.sent.all.count == 1, "Stopping and showing again asks Rebrab for nothing")
    }

    @Test("Two reads that finish out of order show the newer")
    func readsInOrder() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.feed.setFields(all)
        let generation = rig.feed.generation
        rig.feed.apply(sequence: 2, report: track("Newer"), generation: generation)
        rig.feed.apply(sequence: 1, report: track("Older"), generation: generation)
        #expect(rig.feed.report?.title == "Newer")
        #expect(rig.changes.count == 1)
    }

    // MARK: Through the external sources

    @Test("The Now playing step shows the feed's value, a changed read calls onNewValue, and stopAll stops the feed but not the watch")
    func externalSourcesShowTheFeed() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let sources = ExternalSources(networkSwitch: { false }, itemImages: { [:] }, hostSuite: nil, nowPlaying: rig.feed)
        var shown = 0
        sources.onNewValue = { shown += 1 }
        let widget = WidgetDefinition(title: "Now", nodes: [
            WidgetNode(id: "n", name: "Now", kind: .nowPlaying(NowPlayingSettings(field: .title))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "x")), inputs: ["n"]),
        ])
        sources.setNowPlayingFields([.title])
        #expect(rig.sent.all == ["rebrab://watch-now-playing?fields=title"])
        #expect(sources.values(for: widget, now: Date())["n"] == FlowValue.none)
        try rig.write(track("Song"))
        #expect(await eventually { shown > 0 })
        #expect(sources.values(for: widget, now: Date())["n"] == .text("Song"))
        sources.stopAll()
        #expect(rig.sent.all.count == 1, "Stopping everything sends no unwatch")
        #expect(rig.feed.report == nil)
        #expect(await eventually { sources.values(for: widget, now: Date())["n"] == .text("Song") }, "Shown again, the source reads the file at once")
    }

    @Test("A second ExternalSources doesn't take the first's change hook, and a released one gives its hook back")
    func changeHooksHaveOwners() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        var first = 0
        var second = 0
        let one = ExternalSources(networkSwitch: { false }, itemImages: { [:] }, hostSuite: nil, nowPlaying: rig.feed)
        one.onNewValue = { first += 1 }
        var other: ExternalSources? = ExternalSources(networkSwitch: { false }, itemImages: { [:] }, hostSuite: nil, nowPlaying: rig.feed)
        other?.onNewValue = { second += 1 }
        rig.feed.setFields([.title])
        _ = rig.feed.value(for: .title)
        try rig.write(track("One"))
        #expect(await eventually { first > 0 && second > 0 }, "Both are told")
        other = nil
        let before = first
        try rig.write(track("Two"))
        #expect(await eventually { first > before }, "The first still is, after the second is gone")
    }

    // MARK: The host ends

    @Test("When the host ends the module deletes a file that names it, and leaves one that names another host")
    func hostEndedDeletesItsFile() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        try rig.write(track("Song"))
        rig.feed.hostEnded()
        #expect(!FileManager.default.fileExists(atPath: rig.file.path))
        let other = NowPlayingReport.Host(processIdentifier: 1, startTime: 1)
        try NowPlayingReport.idle(host: other).write(to: rig.file)
        rig.feed.hostEnded()
        #expect(FileManager.default.fileExists(atPath: rig.file.path), "Another host's file is not ours to delete")
    }

    @Test("The app's quit path deletes the file through the feed")
    func applicationCallsHostEnded() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "Sources/WidgetsCore/WidgetsApplication.swift"), encoding: .utf8)
        let end = try #require(source.range(of: "ModuleHostWatch.endWithHost("))
        let rest = String(source[end.lowerBound...])
        let hostEnded = try #require(rest.range(of: "NowPlayingFeed.shared.hostEnded()"))
        let terminate = try #require(rest.range(of: "NSApp.terminate(nil)"))
        #expect(hostEnded.lowerBound < terminate.lowerBound)
    }

    // MARK: The words

    @Test("The captions are text, name Rebrab Settings › Notch, and the crash one says what Rebrab's pane says")
    func captions() {
        for reason in [NowPlayingReport.Reason.moduleOff, .suiteOff, .keptOffAfterCrash] {
            #expect(NowPlayingCaption.off(reason).contains("Rebrab Settings › Notch"), "\(reason)")
        }
        #expect(NowPlayingCaption.off(.keptOffAfterCrash).contains("Turned off after a crash"))
        #expect(NowPlayingCaption.editor.contains("Rebrab Settings › Notch"))
        #expect(NowPlayingCaption.editor.contains("a private window included"), "The plan's disclosure that a title can come from a web page")
        #expect(!NowPlayingCaption.editor.contains("isn’t wired"))
    }

    @Test("Neither the feed nor the reader logs or prints anything")
    func neverLogged() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let forbidden = ["Logger", "os_log", "NSLog", "print(", "debugPrint(", "dump(", "diagLog", "DiagnosticLogger"]
        for name in ["NowPlayingFeed.swift", "NowPlayingFolderReader.swift"] {
            let source = try String(contentsOf: root.appending(path: "Sources/WidgetsCore/Runtime/\(name)"), encoding: .utf8)
            let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            for word in forbidden {
                #expect(!code.contains(word), "\(name) uses \(word)")
            }
        }
    }
}
