//
//  WidgetReadingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import WidgetsCore

@Suite("The readings behind the sources")
struct WidgetReadingTests {
    @Test("CPU usage is the busy share of the time between two reads")
    func cpu() {
        let before = ReadingMath.CPUTicks(busy: 100, total: 1000)
        #expect(ReadingMath.cpuUsage(from: before, to: .init(busy: 150, total: 1100)) == 0.5)
        #expect(ReadingMath.cpuUsage(from: before, to: before) == nil)
        #expect(ReadingMath.cpuUsage(from: before, to: .init(busy: 5000, total: 1100)) == 1)
    }

    @Test("Memory used counts app, wired and compressed pages, not purgeable ones")
    func memory() {
        let used = ReadingMath.memoryUsed(
            internalPages: 300, purgeablePages: 100, wiredPages: 100, compressedPages: 50,
            pageSize: 1000, physicalMemory: 1_000_000
        )
        #expect(used == 0.35)
        #expect(ReadingMath.memoryUsed(internalPages: 1, purgeablePages: 5, wiredPages: 0, compressedPages: 0, pageSize: 1, physicalMemory: 0) == nil)
        #expect(ReadingMath.memoryUsed(internalPages: 9, purgeablePages: 0, wiredPages: 9, compressedPages: 9, pageSize: 1, physicalMemory: 10) == 1)
        let live = SystemReadings.memoryUsed()
        #expect(live.map { (0 ... 1).contains($0) } == true)
    }

    @Test("Network throughput sums the interfaces that were there before, over the elapsed time")
    func network() throws {
        let before = ["en0": ReadingMath.InterfaceCounters(received: 1000, sent: 100)]
        let after = [
            "en0": ReadingMath.InterfaceCounters(received: 5000, sent: 300),
            "en5": ReadingMath.InterfaceCounters(received: 999_999, sent: 999_999),
        ]
        let rate = try #require(ReadingMath.networkRate(from: before, to: after, seconds: 2))
        #expect(rate.download == 2000)
        #expect(rate.upload == 100)
        #expect(ReadingMath.networkRate(from: before, to: after, seconds: 0) == nil)
    }

    @Test("A 32-bit byte counter that wrapped still counts the bytes across the wrap")
    func networkWrap() throws {
        let before = ["en0": ReadingMath.InterfaceCounters(received: UInt32.max - 99, sent: 0)]
        let after = ["en0": ReadingMath.InterfaceCounters(received: 100, sent: 0)]
        let rate = try #require(ReadingMath.networkRate(from: before, to: after, seconds: 1))
        #expect(rate.download == 200)
    }

    @Test("The system's interface counters can be read")
    func liveInterfaces() {
        #expect(SystemReadings.interfaceCounters().keys.allSatisfy { $0.hasPrefix("en") })
    }

    @Test("A random number stays within its range, whole or not, whichever way round the range is given")
    func random() {
        let whole = RandomSettings(minimum: 1, maximum: 6, wholeNumbers: true)
        #expect(ReadingMath.randomValue(whole, draw: 0) == 1)
        #expect(ReadingMath.randomValue(whole, draw: 0.9999) == 6)
        #expect(ReadingMath.randomValue(whole, draw: 1) == 6)
        let reversed = RandomSettings(minimum: 10, maximum: 0, wholeNumbers: false)
        #expect(ReadingMath.randomValue(reversed, draw: 0.5) == 5)
        let none = RandomSettings(minimum: 1.2, maximum: 1.8, wholeNumbers: true)
        #expect(ReadingMath.randomValue(none, draw: 0.5) == 2)
    }

    @Test("The first line of a file is read, trimmed and capped; devices and missing files read nothing")
    func fileContents() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FileContentsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "status.txt")
        try Data("  hello world \nsecond\n".utf8).write(to: file)
        #expect(FileContentsReader.firstLine(path: file.path) == .text("hello world"))
        let long = folder.appending(path: "long.txt")
        try Data(String(repeating: "x", count: 10000).utf8).write(to: long)
        #expect(FileContentsReader.firstLine(path: long.path) == .text(String(repeating: "x", count: FileContentsReader.lineLimit)))
        #expect(FileContentsReader.firstLine(path: folder.appending(path: "none").path) == .none)
        #expect(FileContentsReader.firstLine(path: folder.path) == .none)
        #expect(FileContentsReader.firstLine(path: "/dev/zero") == .none)
        #expect(FileContentsReader.firstLine(path: "relative.txt") == .none)
        #expect(FileContentsReader.firstLine(path: "") == .none)
        // A link to an ordinary file reads the file; a link to a pipe reads nothing and doesn't wait.
        let link = folder.appending(path: "current.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(FileContentsReader.firstLine(path: link.path) == .text("hello world"))
        let pipe = folder.appending(path: "pipe")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        let pipeLink = folder.appending(path: "pipe.txt")
        try FileManager.default.createSymbolicLink(at: pipeLink, withDestinationURL: pipe)
        #expect(FileContentsReader.firstLine(path: pipeLink.path) == .none)
    }

    // The override is read in Debug builds only.
    #if DEBUG
    @Test("The Debug Wi-Fi override reads on and off, and anything else reads the real interface")
    func wifiOverride() throws {
        let name = "WidgetReadingTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(DebugOverrides.wifiPower(defaults) == nil)
        defaults.set("off", forKey: DebugOverrides.wifiPowerKey)
        #expect(DebugOverrides.wifiPower(defaults) == false)
        defaults.set("ON", forKey: DebugOverrides.wifiPowerKey)
        #expect(DebugOverrides.wifiPower(defaults) == true)
        defaults.set("maybe", forKey: DebugOverrides.wifiPowerKey)
        #expect(DebugOverrides.wifiPower(defaults) == nil)
    }

    @MainActor
    @Test("The override reaches the Wi-Fi reading and nothing else needs reading without a need")
    func overrideReachesReading() throws {
        let name = "WidgetReadingTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("off", forKey: DebugOverrides.wifiPowerKey)
        let provider = SystemReadings(defaults: defaults)
        let reading = provider.read(needs: .wifi, now: Date())
        #expect(reading.wifiIsOn == false)
        #expect(reading.cpu == nil && reading.memory == nil && reading.networkDownload == nil)
    }
    #endif

    @MainActor
    @Test("Stopping the readings cancels a read of the audio output that is still in flight")
    func stopCancelsAudio() {
        let provider = SystemReadings(defaults: .standard)
        _ = provider.read(needs: .audio, now: Date())
        #expect(provider.isReadingAudio)
        provider.stop()
        #expect(!provider.isReadingAudio)
    }

    @MainActor
    @Test("A deleted widget's read in flight is cancelled and its late result is thrown away")
    func lateResultIsDropped() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ExternalSourcesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "x.txt")
        try Data("hello".utf8).write(to: file)
        let widget = WidgetDefinition(title: "F", nodes: [
            WidgetNode(id: "f", name: "File", kind: .fileContents(FileContentsSettings(path: file.path))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["f"]),
        ])
        let sources = ExternalSources()
        _ = sources.values(for: widget, now: Date())
        #expect(sources.startedReads == 1)
        sources.forget(widgetID: widget.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(sources.heldValueCount == 0)
    }

    @MainActor
    @Test("A read is due by the clock it is given, not the wall clock")
    func readsFollowTheGivenClock() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ExternalSourcesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "x.txt")
        try Data("hello".utf8).write(to: file)
        let widget = WidgetDefinition(title: "F", nodes: [
            WidgetNode(id: "f", name: "File", kind: .fileContents(FileContentsSettings(path: file.path))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["f"]),
        ])
        let sources = ExternalSources()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        _ = sources.values(for: widget, now: start)
        for _ in 0 ..< 150 where sources.heldValueCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sources.values(for: widget, now: start.addingTimeInterval(0.5))["f"] == .text("hello"))
        #expect(sources.startedReads == 1)
        _ = sources.values(for: widget, now: start.addingTimeInterval(1.5))
        #expect(sources.startedReads == 2)
        sources.stopAll()
        #expect(sources.heldValueCount == 0)
    }

    @MainActor
    @Test("A source no output reaches is never read")
    func unreachedSourceIsNotRead() {
        let widget = WidgetDefinition(title: "F", nodes: [
            WidgetNode(id: "f", name: "File", kind: .fileContents(FileContentsSettings(path: "/etc/hosts"))),
            WidgetNode(id: "t", name: "T", kind: .text(TextSettings(template: "hi"))),
        ])
        let sources = ExternalSources()
        _ = sources.values(for: widget, now: Date())
        #expect(sources.startedReads == 0)
    }

    @MainActor
    @Test("Editing a file source's path drops the value read from the old path at once")
    func pathEditDropsOldValue() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ExternalSourcesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appending(path: "a.txt")
        let second = folder.appending(path: "b.txt")
        try Data("one".utf8).write(to: first)
        try Data("two".utf8).write(to: second)
        func widget(_ file: URL) -> WidgetDefinition {
            WidgetDefinition(id: fixedID, title: "F", nodes: [
                WidgetNode(id: "f", name: "File", kind: .fileContents(FileContentsSettings(path: file.path))),
                WidgetNode(id: "t", name: "T", kind: .text(TextSettings()), inputs: ["f"]),
            ])
        }
        let sources = ExternalSources()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        _ = sources.values(for: widget(first), now: start)
        for _ in 0 ..< 100 where sources.heldValueCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sources.values(for: widget(first), now: start.addingTimeInterval(0.1))["f"] == .text("one"))
        // The path is edited a moment later: the old value must not be served for the new path.
        #expect(sources.values(for: widget(second), now: start.addingTimeInterval(0.2))["f"] == nil)
        for _ in 0 ..< 100 where sources.values(for: widget(second), now: start.addingTimeInterval(0.3))["f"] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sources.values(for: widget(second), now: start.addingTimeInterval(0.4))["f"] == .text("two"))
        sources.stopAll()
    }

    /// The times, from `ticks`, at which a source read every `interval` reads.
    private func reads(every interval: Double, ticks: [Double]) -> [Double] {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        var due: Date?
        var result: [Double] = []
        for tick in ticks {
            let now = start.addingTimeInterval(tick)
            guard ExternalSources.isDue(due, now: now) else { continue }
            due = ExternalSources.nextDue(after: due, now: now, every: interval)
            result.append(tick)
        }
        return result
    }

    @Test("A late beat doesn't push the next read back, so no beat is skipped")
    func lateBeat() {
        #expect(reads(every: 1, ticks: [0, 1.19, 2, 3.18, 4]) == [0, 1.19, 2, 3.18, 4])
    }

    @Test("A slow source keeps its own interval when a faster widget ticks the engine every second")
    func slowSource() {
        let ticks = (0 ... 20).map(Double.init)
        #expect(reads(every: 5, ticks: ticks) == [0, 5, 10, 15, 20])
        #expect(reads(every: 60, ticks: (0 ... 130).map(Double.init)) == [0, 60, 120])
    }

    @Test("A tick between beats, as a save makes, doesn't read again")
    func betweenBeats() {
        #expect(reads(every: 1, ticks: [0, 0.75, 1, 1.5, 2]) == [0, 1, 2])
    }

    @Test("After a pause longer than the interval, reads start again from then rather than catching up")
    func afterPause() {
        #expect(reads(every: 1, ticks: [0, 10, 10.5, 11]) == [0, 10, 11])
        // Waking just before a beat doesn't read twice a second apart.
        #expect(reads(every: 60, ticks: [0, 119, 120, 179]) == [0, 119, 179])
    }

    @Test("A read that comes late, as after a slow read, sets the next beat a whole interval on")
    func afterSlowRead() {
        #expect(reads(every: 1, ticks: [0, 1.97, 2, 2.5, 2.97]) == [0, 1.97, 2.97])
        #expect(reads(every: 1, ticks: [0, 1.99, 2.5, 2.99]) == [0, 1.99, 2.99])
    }

    @Test("Shortening a source's interval takes effect at once, not when the old interval ends")
    func intervalEdited() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let due = ExternalSources.nextDue(after: nil, now: start, every: 3600)
        let rebased = ExternalSources.rebased(due, from: 3600, to: 1)
        #expect(ExternalSources.isDue(rebased, now: start.addingTimeInterval(2)))
        // Lengthening it waits the longer interval from the last read.
        let longer = ExternalSources.rebased(ExternalSources.nextDue(after: nil, now: start, every: 1), from: 1, to: 60)
        #expect(!ExternalSources.isDue(longer, now: start.addingTimeInterval(30)))
        #expect(ExternalSources.isDue(longer, now: start.addingTimeInterval(60)))
    }
}

private let fixedID = UUID()
