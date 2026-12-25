//
//  SpaceChangesTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

@Suite("Space change coalescing", .serialized, .scratchDefaults)
struct SpaceChangeCoalescerTests {
    private let start = ContinuousClock.now

    @Test("The two window server events and the notification after them make one switch")
    func oneSwitch() {
        var coalescer = SpaceChangeCoalescer()
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, at: start) == .activeSpace(7))
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, at: start + .milliseconds(5)) == nil)
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, at: start + .milliseconds(300)) == nil)
    }

    @Test("A switch to another Space is delivered at once")
    func quickSwitches() {
        var coalescer = SpaceChangeCoalescer()
        _ = coalescer.admit(.activeSpace, activeSpaceID: 7, at: start)
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 8, at: start + .milliseconds(50)) == .activeSpace(8))
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, at: start + .milliseconds(100)) == .activeSpace(7))
    }

    @Test("A switch on a display that isn't the active one is delivered, though the active Space stays")
    func switchOnAnotherDisplay() {
        var coalescer = SpaceChangeCoalescer()
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, shown: [7, 20], at: start) == .activeSpace(7))
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, shown: [7, 20], at: start + .milliseconds(5)) == nil)
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, shown: [7, 21], at: start + .milliseconds(200)) == .activeSpace(7))
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, shown: [7, 21], at: start + .milliseconds(210)) == nil)
    }

    @Test("The same Space after the window counts again")
    func afterWindow() {
        var coalescer = SpaceChangeCoalescer()
        _ = coalescer.admit(.activeSpace, activeSpaceID: 7, at: start)
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, at: start + SpaceChangeCoalescer.duplicateWindow) == .activeSpace(7))
    }

    @Test("Every Space list event passes, and does not hide a switch")
    func spaceList() {
        var coalescer = SpaceChangeCoalescer()
        #expect(coalescer.admit(.spaceList, activeSpaceID: 7, at: start) == .spaceList)
        #expect(coalescer.admit(.spaceList, activeSpaceID: 7, at: start + .milliseconds(20)) == .spaceList)
        #expect(coalescer.admit(.activeSpace, activeSpaceID: 7, at: start + .milliseconds(30)) == .activeSpace(7))
    }
}

@MainActor
@Suite("Space change source", .serialized, .scratchDefaults)
struct SpaceChangesTests {
    @Test("Subscribers get each change once, in order")
    func deliversOnce() async {
        let clock = TestClock()
        var spaceID: CGSSpaceID = 3
        let source = SpaceChanges(activeSpaceID: { spaceID }, shownSpaceIDs: { [] }, now: { clock.now })
        let (feed, input) = AsyncStream<SpaceSignal>.makeStream()
        source.start(feed: feed)
        var first = source.changes().makeAsyncIterator()
        var second = source.changes().makeAsyncIterator()

        input.yield(.activeSpace)
        input.yield(.activeSpace)
        input.yield(.activeSpace)
        #expect(await first.next() == .activeSpace(3))
        spaceID = 4
        input.yield(.activeSpace)
        input.yield(.spaceList)
        #expect(await first.next() == .activeSpace(4))
        #expect(await first.next() == .spaceList)
        #expect(await second.next() == .activeSpace(3))
        #expect(await second.next() == .activeSpace(4))
        #expect(await second.next() == .spaceList)
        source.stop()
    }

    @Test("A debounced task runs once for a burst, with the last Space")
    func debouncedTask() async {
        var spaceID: CGSSpaceID = 1
        let source = SpaceChanges(activeSpaceID: { spaceID }, shownSpaceIDs: { [] })
        let (seen, seenInput) = AsyncStream<CGSSpaceID>.makeStream()
        let task = source.activeSpaceTask(debounce: .milliseconds(50)) { seenInput.yield($0) }
        await Task.yield()
        source.admit(.activeSpace)
        spaceID = 2
        source.admit(.activeSpace)
        var iterator = seen.makeAsyncIterator()
        #expect(await iterator.next() == 2)
        task.cancel()
    }

    @Test("An undebounced task runs for every switch")
    func plainTask() async {
        var spaceID: CGSSpaceID = 1
        let source = SpaceChanges(activeSpaceID: { spaceID }, shownSpaceIDs: { [] })
        let (seen, seenInput) = AsyncStream<CGSSpaceID>.makeStream()
        let task = source.activeSpaceTask { seenInput.yield($0) }
        source.admit(.activeSpace)
        spaceID = 2
        source.admit(.activeSpace)
        var iterator = seen.makeAsyncIterator()
        #expect(await iterator.next() == 1)
        #expect(await iterator.next() == 2)
        task.cancel()
    }

    @Test("The live feed turns the NSWorkspace notification into a signal")
    func liveFeedNotification() async {
        let center = NotificationCenter()
        let feed = SpaceChanges().liveFeed(center: center, screenCenter: NotificationCenter(), register: { _ in true })
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        var iterator = feed.makeAsyncIterator()
        #expect(await iterator.next() == .activeSpace)
    }

    @Test("Without window server events, each switch also asks for the Space list again")
    func liveFeedFallbackRereadsTheList() async {
        let center = NotificationCenter()
        let feed = SpaceChanges().liveFeed(center: center, screenCenter: NotificationCenter(), register: { _ in false })
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        var iterator = feed.makeAsyncIterator()
        #expect(await iterator.next() == .activeSpace)
        #expect(await iterator.next() == .spaceList)
    }

    @Test("With window server events, a switch alone does not ask for the Space list")
    func liveFeedRegisteredSwitch() async {
        let center = NotificationCenter()
        let screenCenter = NotificationCenter()
        let feed = SpaceChanges().liveFeed(center: center, screenCenter: screenCenter, register: { _ in true })
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        var iterator = feed.makeAsyncIterator()
        #expect(await iterator.next() == .activeSpace)
        #expect(await iterator.next() == .activeSpace)
    }

    @Test("A display arriving or leaving asks for the Space list again")
    func liveFeedDisplayChange() async {
        let screenCenter = NotificationCenter()
        let feed = SpaceChanges().liveFeed(center: NotificationCenter(), screenCenter: screenCenter, register: { _ in true })
        screenCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        var iterator = feed.makeAsyncIterator()
        #expect(await iterator.next() == .spaceList)
    }

    @Test("A switch on another display reaches subscribers within the duplicate window")
    func deliversAnotherDisplaysSwitch() async {
        let clock = TestClock()
        let shown = FixtureState<Set<CGSSpaceID>>([3, 20])
        let source = SpaceChanges(activeSpaceID: { 3 }, shownSpaceIDs: { shown.value }, now: { clock.now })
        var iterator = source.changes().makeAsyncIterator()

        source.admit(.activeSpace)
        source.admit(.activeSpace)
        shown.value = [3, 21]
        source.admit(.activeSpace)
        source.admit(.spaceList)

        #expect(await iterator.next() == .activeSpace(3))
        #expect(await iterator.next() == .activeSpace(3))
        #expect(await iterator.next() == .spaceList)
    }
}

extension SpaceChangesTests {
    @Test("A raw active-Space notification reaches the raw observers before coalescing, even one the coalescer drops; a list-only event never does")
    func rawActiveSpaceBeforeCoalescing() async {
        let clock = TestClock()
        let source = SpaceChanges(activeSpaceID: { 3 }, shownSpaceIDs: { [3] }, now: { clock.now })
        var raw = 0, coalesced = 0
        let stopRaw = source.observeRawActiveSpace { raw += 1 }
        let stopImmediate = source.observeImmediately { change in
            if case .activeSpace = change { coalesced += 1 }
        }
        defer {
            stopRaw()
            stopImmediate()
        }
        let center = NotificationCenter()
        nonisolated(unsafe) var send: (@Sendable (WindowServerSpaceEvent) -> Void)?
        source.start(feed: source.liveFeed(center: center, screenCenter: NotificationCenter(), register: { handler in
            send = handler
            return true
        }))
        defer { source.stop() }
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(raw == 1, "Inline, before the stream's hop")
        for _ in 0 ..< 20 where coalesced == 0 {
            await Task.yield()
        }
        #expect(coalesced == 1)
        // The same ID and shown Spaces within the duplicate window: the coalescer drops it, the raw hook doesn't.
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(raw == 2)
        send?(.spacesChanged)
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(coalesced == 1, "The repeat was coalesced away")
        #expect(raw == 2, "A list-only event never reaches the raw hook")
    }
}

@MainActor
@Suite("Space directory", .serialized, .scratchDefaults)
struct SpaceDirectoryTests {
    private static func space(_ id: CGSSpaceID, _ key: String) -> Bridging.ManagedSpace {
        Bridging.ManagedSpace(spaceID: id, persistentKey: key, displayIdentifier: "D", ordinal: Int(id))
    }

    @Test("A Space list change re-reads the list; a missing key answers nil")
    func refreshesOnListChange() async {
        var listed = [Self.space(1, "a")]
        let directory = SpaceDirectory(read: { listed })
        let source = SpaceChanges(activeSpaceID: { 1 }, shownSpaceIDs: { [] })
        directory.start(changes: source, debounce: .milliseconds(1))
        #expect(directory.space(forKey: "a")?.spaceID == 1)

        listed = [Self.space(2, "b")]
        let changed = Task { @MainActor in
            for await _ in Observations({ directory.spaces }).dropFirst() {
                return
            }
        }
        await Task.yield()
        source.admit(.spaceList)
        await changed.value
        #expect(directory.space(forKey: "a") == nil)
        #expect(directory.space(forKey: "b")?.spaceID == 2)
        directory.stop()
    }

    @Test("Refreshing an unchanged list keeps the same value")
    func unchangedList() {
        let directory = SpaceDirectory(read: { [Self.space(1, "a")] })
        directory.refresh()
        #expect(directory.spaces.map(\.persistentKey) == ["a"])
    }
}
