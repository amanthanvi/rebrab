//
//  SearchMoveSettlesTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #520: Search's Move to says where a move left the item once the apply it requested has run, from the saved assignment of every key
/// the commit wrote, and gives up waiting after a bound. A real section controller over a scratch record; the hider only records
/// plans and nothing reaches the menu bar, the inventory or the screen.
@MainActor
@Suite("Search's Move to reports the settled result", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct SearchMoveSettlesTests {
    private typealias World = FolderRestoreWorld

    private func world() throws -> (world: World, item: MenuBarItem) {
        let world = try World()
        let item = World.item("Juliet", "J")
        world.run([item])
        world.place(.visible, item)
        return (world, item)
    }

    /// Runs a commit as `perform` does, collecting the keys it writes.
    private func writes(_ commit: () -> Void) -> MoveWrites {
        let writes = MoveWrites()
        MoveWrites.$current.withValue(writes) { commit() }
        return writes
    }

    /// A move through Search's whole path, its cache refresh stubbed so nothing reads the bar.
    private func move(_ item: MenuBarItem, in world: World, to section: MenuBarSection.Name = .hidden, refresh: @escaping @MainActor () async -> Void = {}) async -> Bool {
        await MenuBarSearchItemActions.$cacheRefreshOverride.withValue(refresh) {
            await MenuBarSearchItemActions.performMove(item, to: section, appState: world.appState)
        }
    }

    /// Runs body inside every apply from here on: the hider takes one suspend per apply, so it is armed again each time, through a
    /// weak reference so the hider and its closure don't hold each other. A test clears `suspend` when it ends.
    private func everyApply(_ world: World, _ body: @escaping @MainActor () async -> Void) {
        Self.arm(world.hider, body)
    }

    private static func arm(_ hider: RevealRoomWiringTests.Hider, _ body: @escaping @MainActor () async -> Void) {
        hider.suspend = { [weak hider] in
            if let hider { arm(hider, body) }
            await body()
        }
    }

    private func snapshot(_ world: World, _ item: MenuBarItem, keys: [String]) -> MenuBarSearchItemActions.MoveSnapshot {
        let listing = MenuBarSearchItemActions.MoveListing(moving: [item], among: world.appState.itemManager.managedItems)
        return MenuBarSearchItemActions.snapshotMove(of: item, listing: listing, keys: keys, appState: world.appState)
    }

    /// Runs body with record taking Search's messages, and says whether it ended within a bound: a report that never ends is an
    /// assertion here, not a hang.
    private func endsInTime(_ record: MenuBarSearchItemActions.MoveResultRecord, _ body: @escaping @MainActor () async -> Void) async -> Bool {
        var done = false
        let task = MenuBarSearchItemActions.$resultsForTesting.withValue(record) { Task { await body(); done = true } }
        guard await settingsLinkWait(timeout: .seconds(10), until: { done }) else { return false }
        await task.value
        return true
    }

    /// Reports a move to Hidden, as `perform` does once it has committed, and returns what it shows.
    private func report(
        _ world: World,
        _ item: MenuBarItem,
        keys: [String],
        committed: Bool = true,
        limit: Duration = .seconds(5)
    ) async -> [MoveResultMessage] {
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let shot = snapshot(world, item, keys: keys)
        let ended = await endsInTime(record) {
            await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: committed, snapshot: shot, appState: world.appState, limit: limit)
        }
        #expect(ended, "the report ended")
        return record.shown
    }

    // MARK: The message follows the settled result

    @Test("A move the apply left in place says Moved, and only once the apply has run")
    func settledMoveSaysMoved() async throws {
        let (world, item) = try world()
        let record = MenuBarSearchItemActions.MoveResultRecord()
        var shownDuringApply: Int?
        world.hider.suspend = { shownDuringApply = record.shown.count }
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let plansBefore = world.hider.plans.count
        let shot = snapshot(world, item, keys: written.keys)
        let ended = await endsInTime(record) {
            await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: true, snapshot: shot, appState: world.appState)
        }
        #expect(ended, "the report ended")
        #expect(world.hider.plans.count > plansBefore, "the apply the commit requested ran before the message")
        #expect(shownDuringApply == 0, "nothing was said while the apply was running")
        #expect(record.shown.map(\.isFailure) == [false])
    }

    @Test("A move an apply put back says it didn't stay, with Layout's notice, not that it moved")
    func revertedMoveSaysItDidntStay() async throws {
        let (world, item) = try world()
        world.hider.suspend = { _ = world.controller.setSection(.visible, identifier: item.uniqueIdentifier) }
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let shown = await report(world, item, keys: written.keys)
        #expect(world.section(item) == .visible)
        #expect(shown.map(\.isFailure) == [true], "\(shown.map(\.text))")
        #expect(shown.first?.symbol == "exclamationmark.triangle")
        #expect(shown.first?.detail != nil, "the failure's notice gives a way to retry")
    }

    @Test("A second key the move wrote and the apply put back says it didn't stay, listed first or last", arguments: [false, true])
    func keyPutBackSaysItDidntStay(secondFirst: Bool) async throws {
        let (world, item) = try world()
        let second = "com.example.Juliet:Item-0"
        world.hider.suspend = { _ = world.controller.setSection(.visible, identifier: second) }
        let written = writes {
            _ = world.controller.setSection(.hidden, item: item)
            _ = world.controller.setSection(.hidden, identifier: second)
        }
        let keys = secondFirst ? written.keys.reversed() : written.keys
        let shown = await report(world, item, keys: Array(keys))
        #expect(shown.map(\.isFailure) == [true], "\(shown.map(\.text))")
    }

    @Test("A key the apply removed says it didn't stay, though its app is still hidden through the other key")
    func removedKeyIsNotJudgedByItsApp() async throws {
        let (world, item) = try world()
        let second = "com.example.Juliet:Item-0"
        world.hider.suspend = { _ = world.controller.forgetUntitledKeys([second]) }
        let written = writes {
            _ = world.controller.setSection(.hidden, item: item)
            _ = world.controller.setSection(.hidden, identifier: second)
        }
        #expect(written.keys.count == 2)
        let shown = await report(world, item, keys: written.keys)
        #expect(world.controller.sectionAssignment[SectionLayoutRecord.key(second)] == nil, "the key is gone")
        #expect(shown.map(\.isFailure) == [true], "\(shown.map(\.text))")
    }

    @Test("Every key landing says Moved, and a move that didn't commit says so without waiting for an apply")
    func landedAndUncommitted() async throws {
        let (world, item) = try world()
        let second = "com.example.Juliet:Item-1"
        let written = writes {
            _ = world.controller.setSection(.hidden, item: item)
            _ = world.controller.setSection(.hidden, identifier: second)
        }
        let landed = await report(world, item, keys: written.keys)
        #expect(landed.map(\.isFailure) == [false])

        let plans = world.hider.plans.count
        let refused = await report(world, item, keys: [second], committed: false)
        #expect(refused.map(\.isFailure) == [true])
        #expect(world.hider.plans.count == plans, "nothing to settle when the move didn't commit")
    }

    @Test("A move that didn't commit says so at once, with the apply still held")
    func uncommittedMoveDoesNotWaitForAHeldApply() async throws {
        let (world, item) = try world()
        let gate = Gate()
        defer { gate.open() }
        world.hider.suspend = { await gate.hold() }
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let shot = snapshot(world, item, keys: written.keys)
        let refused = MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            Task { await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: false, snapshot: shot, appState: world.appState, limit: .seconds(30)) }
        }
        #expect(await settingsLinkWait(timeout: .seconds(3)) { !record.shown.isEmpty }, "said without waiting for the held apply")
        #expect(record.shown.map(\.isFailure) == [true])
        gate.open()
        await refused.value
    }

    // MARK: Identity across an overflow change

    /// Items macOS folds can sit on the same frame even when they belong to different apps.
    private func folded(_ app: String, _ title: String) -> MenuBarItem {
        let item = World.item(app, title)
        return MenuBarItem(
            tag: item.tag, windowID: item.windowID, ownerPID: item.ownerPID, sourcePID: item.sourcePID,
            bounds: CGRect(x: 974, y: 0, width: 24, height: 24), title: item.title, isOnScreen: true
        )
    }

    @Test("A new identity left Visible can't borrow the Hidden assignment of a folded item, even when its old snapshot stays listed", arguments: [false, true])
    func changedIdentityCannotConfirmMove(retainsOld: Bool) async throws {
        let world = try World()
        let old = folded("Juliet", "Item-0"), current = folded("Juliet", "J"), neighbour = folded("India", "I")
        world.run([neighbour, old])
        world.place(.visible, neighbour, old, current)
        try world.lock([.hidden, .alwaysHidden], answering: [])
        let record = MenuBarSearchItemActions.MoveResultRecord()
        var announcements = [String]()
        world.appState.layoutFeedback.announce = { text, _ in announcements.append(text) }
        await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            let committed = await move(old, in: world) {
                var walked = MenuBarItemCache(displayID: nil)
                walked[.visible] = [current, neighbour]
                world.appState.itemManager.itemCache = retainsOld
                    ? RebrabMenuBarBackend().rebucket(walked, hider: world.controller, allowsAlwaysHidden: true)
                    : walked
            }
            #expect(committed, "the original key was assigned")
            #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        }
        #expect((world.appState.itemManager.managedItem(withTag: old.tag) != nil) == retainsOld)
        #expect(world.section(old) == .hidden && world.section(current) == .visible && world.section(neighbour) == .visible)
        #expect(world.controller.sectionItemOrder[.visible]?.contains(current.canonicalIdentifier) == true)
        #expect(record.shown.map(\.isFailure) == [true])
        let message = try #require(record.shown.first)
        #expect(message.text == "Couldn’t confirm the move")
        let detail = try #require(message.detail)
        #expect(announcements == ["\(message.text). \(detail)"])
        #expect(!detail.contains("Juliet") && !detail.contains("Item-0"))
    }

    @Test("A folded neighbour, a known sibling and window ID changes don't disprove a move")
    func sharedFrameIsNotIdentity() async throws {
        let world = try World()
        let item = folded("Juliet", "J"), sibling = folded("Juliet", "Other"), neighbour = folded("India", "I")
        world.run([neighbour, sibling, item])
        world.place(.visible, neighbour, sibling, item)
        // Same-app items travel together by default. This move needs a known sibling that stays in Visible.
        world.groups.ungroup(.automatic(item.tag.namespace))
        try #require(MenuBarSearchItemActions.crossSectionGroupMembers(for: item, in: .visible, appState: world.appState) == nil)
        try world.lock([.hidden, .alwaysHidden], answering: [])
        let record = MenuBarSearchItemActions.MoveResultRecord()
        await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            let committed = await move(item, in: world) {
                world.run([folded("Juliet", "J"), sibling, neighbour, folded("Kilo", "Item-0")])
            }
            #expect(committed)
            #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        }
        #expect(world.section(item) == .hidden && world.section(sibling) == .visible && world.section(neighbour) == .visible)
        #expect(world.controller.sectionItemOrder[.hidden] == [item.canonicalIdentifier])
        #expect(record.shown.map(\.text) == ["Moved a locked item to Hidden"])
    }

    @Test("An identity first seen during authorization needs its own assignment, even when the app hides it", arguments: [false, true])
    func identityChangedWhileAsking(assigned: Bool) async throws {
        let world = try World()
        let item = folded("Juliet", "J"), current = folded("Juliet", "Item-0")
        world.run([item])
        world.place(.alwaysHidden, item)
        if assigned { world.place(.hidden, current) }
        try world.lock([.alwaysHidden], answering: [.granted])
        world.script.holdsDialog = true
        let record = MenuBarSearchItemActions.MoveResultRecord()
        await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            let moving = Task { await move(item, in: world) }
            #expect(await world.script.waitForHeldPrompt(1))
            world.run([current])
            world.script.release(.granted)
            #expect(await moving.value)
            #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        }
        #expect(world.section(item) == .hidden && world.controller.section(for: current) == .hidden)
        #expect(world.section(current) == (assigned ? .hidden : nil))
        #expect(record.shown.map(\.isFailure) == [!assigned])
    }

    // MARK: The keys the commit wrote

    @Test("Keys are recorded only inside a scope that collects them, canonical and once")
    func writesCollectOnlyInScope() throws {
        let (world, item) = try world()
        let none = MoveWrites()
        _ = world.controller.setSection(.hidden, item: item)
        #expect(none.keys.isEmpty, "a commit outside a scope records nothing")
        let written = writes {
            _ = world.controller.setSection(.visible, item: item)
            _ = world.controller.setSection(.hidden, item: item)
        }
        #expect(written.keys == [SectionLayoutRecord.key(item.uniqueIdentifier)])
    }

    @Test("A move of an app's overflowed item writes the key it strands, and that key is judged")
    func strandedKeyIsWrittenAndJudged() async throws {
        let world = try World()
        let live = World.item("Bravo", "D"), listed = World.item("Bravo", "Item-1"), old = World.item("Bravo", "B1")
        world.run([live, listed])
        world.place(.visible, live, listed, old)
        await TableListedIDs.$scoped.withValue(TableListedIDs()) {
            MenuBarItemAXProvider.tableListedWindowIDs.withLock { $0 = ([listed.windowID: listed.bounds], []) }
            world.hider.suspend = { _ = world.controller.setSection(.visible, identifier: old.uniqueIdentifier) }
            let written = writes { _ = world.controller.assignGroup([live, listed], to: .hidden, atomically: true) }
            #expect(written.keys.contains(SectionLayoutRecord.key(old.uniqueIdentifier)), "\(written.keys)")
            let shown = await report(world, live, keys: written.keys)
            #expect(shown.map(\.isFailure) == [true], "\(shown.map(\.text))")
        }
    }

    @Test("A sibling a Native move carries is written and judged: one the apply put back says it didn't stay")
    func carriedSiblingIsWrittenAndJudged() async throws {
        let (world, item) = try world()
        let gone = World.item("Juliet", "Gone")
        world.place(.visible, gone)
        world.hider.suspend = { _ = world.controller.setSection(.visible, identifier: gone.uniqueIdentifier) }
        let written = writes {
            world.appState.itemManager.commitKeepingAppsTogether([item], to: .hidden, carrying: true) {
                world.controller.setSection(.hidden, item: item)
            }
        }
        #expect(written.keys.contains(SectionLayoutRecord.key(gone.uniqueIdentifier)), "\(written.keys)")
        let shown = await report(world, item, keys: written.keys)
        #expect(shown.map(\.isFailure) == [true], "\(shown.map(\.text))")
    }

    // MARK: Waiting for the apply

    /// A hider whose next apply holds until released, and what it has seen.
    @MainActor
    private final class Gate {
        private(set) var entered = false
        private var isOpen = false
        private var release: CheckedContinuation<Void, Never>?

        func hold() async {
            entered = true
            guard !isOpen else { return }
            await withCheckedContinuation { release = $0 }
        }

        /// Lets the held apply go, now or when it arrives: a test that fails early still opens it.
        func open() {
            isOpen = true
            release?.resume()
            release = nil
        }
    }

    @Test("A report says nothing while the apply is held, and can't confirm the move when the wait expires")
    func waitExpires() async throws {
        let (world, item) = try world()
        let gate = Gate()
        defer { gate.open() }
        world.hider.suspend = { await gate.hold() }
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            let shot = snapshot(world, item, keys: written.keys)
            let report = Task {
                await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: true, snapshot: shot, appState: world.appState, limit: .milliseconds(300))
            }
            #expect(await settingsLinkWait(timeout: .seconds(10)) { gate.entered })
            #expect(record.shown.isEmpty, "no message before the apply or the deadline")
            #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
            #expect(record.shown.map(\.isFailure) == [true], "an expired wait can't say it moved")
            #expect(record.shown.first?.text == "Couldn’t confirm the move", "the move could still land")
            #expect(world.controller.applyTickets.waiterCount == 0, "the expired wait took itself off the controller")
            gate.open()
            await report.value
        }
        #expect(record.shown.count == 1, "the apply finishing late says nothing more")
    }

    @Test("A move's commit completes without waiting for the apply, and its message follows the apply")
    func commitDoesNotWaitForTheApply() async throws {
        let (world, item) = try world()
        let gate = Gate()
        defer { gate.open() }
        world.hider.suspend = { await gate.hold() }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let committed = await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            await move(item, in: world)
        }
        #expect(committed, "the commit returned while the apply was held")
        #expect(await settingsLinkWait(timeout: .seconds(10)) { gate.entered })
        #expect(record.shown.isEmpty)
        gate.open()
        #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        #expect(record.shown.map(\.isFailure) == [false])
    }

    @Test("Search's whole move, through the commit and the apply, says it didn't stay when the apply put the item back")
    func wholeMoveJudgesAfterTheApply() async throws {
        let (world, item) = try world()
        world.hider.suspend = { _ = world.controller.setSection(.visible, identifier: item.uniqueIdentifier) }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let committed = await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            await move(item, in: world)
        }
        #expect(committed, "the commit itself landed")
        #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        #expect(world.section(item) == .visible)
        #expect(record.shown.map(\.isFailure) == [true], "\(record.shown.map(\.text))")
    }

    @Test("A group's move says it didn't stay when the apply put back a member other than the one chosen")
    func groupMemberPutBackIsNotMoved() async throws {
        let (world, item) = try world()
        let mate = World.item("Kilo", "K")
        world.run([item, mate])
        world.place(.visible, item, mate)
        _ = try world.group([item, mate])
        world.hider.suspend = { _ = world.controller.setSection(.visible, identifier: mate.uniqueIdentifier) }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let committed = await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            await move(item, in: world)
        }
        #expect(committed)
        #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        #expect(world.section(item) == .hidden && world.section(mate) == .visible)
        #expect(record.shown.map(\.isFailure) == [true], "\(record.shown.map(\.text))")
    }

    // MARK: What the move is, and what it isn't

    @Test("An apply's writes aren't the move's: automatic work started inside a collecting scope collects nothing")
    func automaticWorkIsNotCollected() async throws {
        let (world, _) = try world()
        let other = World.item("Juliet", "Other")
        world.place(.hidden, other)
        let written = MoveWrites()
        await MoveWrites.$current.withValue(written) {
            await ExplicitLayoutEdit.automaticTask { _ = world.controller.setSection(.visible, identifier: other.uniqueIdentifier) }.value
        }
        #expect(world.section(other) == .visible, "the automatic write ran")
        #expect(written.keys.isEmpty, "\(written.keys)")
    }

    @Test("An unrelated key the move's own apply assigns while the refresh is held doesn't make the move fail")
    func unrelatedApplyWriteIsNotTheMoves() async throws {
        let (world, item) = try world()
        let other = World.item("Kilo", "K")
        world.place(.hidden, other)
        defer { world.hider.suspend = nil }
        everyApply(world) {
            if world.section(item) == .hidden { _ = world.controller.setSection(.visible, identifier: other.uniqueIdentifier) }
        }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let committed = await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            await move(item, in: world) { _ = await settingsLinkWait(timeout: .seconds(10)) { world.section(other) == .visible } }
        }
        #expect(committed && world.section(other) == .visible && world.section(item) == .hidden)
        #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        #expect(record.shown.map(\.isFailure) == [false], "\(record.shown.map(\.text))")
    }

    @Test("Two writes of one key under both its spellings are one key")
    func aliasSpellingsAreOneKey() throws {
        let (world, _) = try world()
        let written = writes {
            _ = world.controller.setSection(.hidden, identifier: "com.knollsoft.Rectangle:_NS:8")
            _ = world.controller.setSection(.hidden, identifier: "com.knollsoft.Rectangle:Item-0")
        }
        #expect(written.keys.count == 1, "\(written.keys)")
        #expect(written.keys == [SectionLayoutRecord.key("com.knollsoft.Rectangle:Item-0")])
    }

    // MARK: Waiting for the apply the commit asked for

    @Test("A report waits for the apply its commit requested and asks for no other, so a held second pass doesn't fail it")
    func noSecondPassIsRequested() async throws {
        let (world, item) = try world()
        let gate = Gate()
        defer { gate.open() }
        var passes = 0
        defer { world.hider.suspend = nil }
        everyApply(world) {
            guard world.section(item) == .hidden else { return }
            passes += 1
            if passes > 1 { await gate.hold() }
        }
        var requested = 0
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let committed = await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            await move(item, in: world) {
                _ = await settingsLinkWait(timeout: .seconds(10)) {
                    passes == 1 && world.controller.applyTickets.applied == world.controller.applyTickets.requested
                }
                requested = world.controller.applyTickets.requested
            }
        }
        #expect(committed)
        #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        #expect(record.shown.map(\.isFailure) == [false], "\(record.shown.map(\.text))")
        #expect(passes == 1 && !gate.entered, "no second pass was requested")
        #expect(world.controller.applyTickets.requested == requested)
        #expect(world.controller.applyTickets.waiterCount == 0)
    }

    @Test("A cancelled report takes its waiter off and says nothing, and one cancelled before it starts asks for nothing")
    func cancelledReportUnregisters() async throws {
        let (world, item) = try world()
        let gate = Gate()
        defer { gate.open() }
        world.hider.suspend = { await gate.hold() }
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            let shot = snapshot(world, item, keys: written.keys)
            let waiting = Task {
                await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: true, snapshot: shot, appState: world.appState, limit: .seconds(30))
            }
            #expect(await settingsLinkWait(timeout: .seconds(10)) { world.controller.applyTickets.waiterCount == 1 })
            var finished = false
            let watcher = Task { await waiting.value; finished = true }
            waiting.cancel()
            #expect(await settingsLinkWait(timeout: .seconds(3)) { finished }, "cancelling ends the wait at once")
            await watcher.value
            #expect(world.controller.applyTickets.waiterCount == 0, "cancelling took the waiter off")

            let requested = world.controller.applyTickets.requested
            let early = snapshot(world, item, keys: written.keys)
            let cancelled = Task {
                await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: true, snapshot: early, appState: world.appState)
            }
            cancelled.cancel()
            await cancelled.value
            #expect(world.controller.applyTickets.requested == requested && world.controller.applyTickets.waiterCount == 0)
        }
        gate.open()
        #expect(record.shown.isEmpty, "a cancelled report publishes nothing")
    }

    @Test("A report is finished by the pass that covers its request: an independently queued pass held past its deadline holds nothing up")
    func laterPassDoesNotHoldItUp() async throws {
        let (world, item) = try world()
        let other = World.item("Kilo", "K")
        world.place(.hidden, other)
        let gate = Gate()
        defer { gate.open() }
        defer { world.hider.suspend = nil }
        var passes = 0
        everyApply(world) {
            guard world.section(item) == .hidden else { return }
            passes += 1
            if passes == 1 {
                world.controller.scheduleApply()
            } else {
                await gate.hold()
            }
        }
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let first = snapshot(world, item, keys: written.keys)
        let firstReport = MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            Task { await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: true, snapshot: first, appState: world.appState, limit: .seconds(30)) }
        }
        #expect(await settingsLinkWait(timeout: .seconds(10)) { gate.entered }, "the second pass is held")
        #expect(await settingsLinkWait(timeout: .seconds(3)) { record.shown.count == 1 }, "the first move's report ended with the second pass held")
        #expect(record.shown.map(\.isFailure) == [false], "\(record.shown.map(\.text))")
        // The request that queued the held pass is its own: its report waits for that pass.
        let second = snapshot(world, other, keys: [SectionLayoutRecord.key(other.uniqueIdentifier)])
        let secondReport = MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            Task { await MenuBarSearchItemActions.reportMove(of: other, to: .hidden, committed: true, snapshot: second, appState: world.appState, limit: .seconds(30)) }
        }
        #expect(await settingsLinkWait(timeout: .seconds(10)) { world.controller.applyTickets.waiterCount == 1 })
        #expect(record.shown.count == 1, "the second move's report waits for the held pass")
        gate.open()
        #expect(await settingsLinkWait(timeout: .seconds(10)) { record.shown.count == 2 })
        await firstReport.value
        await secondReport.value
    }

    @Test("Two moves of one item that overlap, the first held at its cache refresh, give only the newer result")
    func overlappingMovesGiveTheNewerResult() async throws {
        let (world, item) = try world()
        let refresh = Gate()
        defer { refresh.open() }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let (older, newer): (Task<Bool, Never>, Bool) = await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            let older = Task { await move(item, in: world, to: .hidden) { await refresh.hold() } }
            #expect(await settingsLinkWait(timeout: .seconds(10)) { refresh.entered }, "the first move committed and is refreshing")
            return (older, await move(item, in: world, to: .visible))
        }
        #expect(newer, "the second move landed")
        #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        refresh.open()
        #expect(await older.value, "the first move's commit landed too")
        await mainActorQueueDrained()
        #expect(record.shown.map(\.isFailure) == [false], "only the newer move's result: \(record.shown.map(\.text))")
        #expect(record.shown.first?.text.contains(MenuBarSection.Name.visible.localizedName) == true, "\(record.shown.map(\.text))")
    }

    @Test("A pass that failed or found hiding unavailable still ends the wait for its request", arguments: [false, true])
    func failedOrUnavailablePassEndsTheWait(unavailable: Bool) async throws {
        let (world, item) = try world()
        if unavailable { world.hider.unavailableReason = "off" } else { world.hider.failingAlways = true }
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let shown = await report(world, item, keys: written.keys)
        #expect(world.controller.applyTickets.waiterCount == 0)
        #expect(shown.map(\.isFailure) == [false], "the assignment held, and the wait ended at the pass: \(shown.map(\.text))")
    }

    @Test("A superseded pass finishes nothing: the report waits for the pass that replaces it")
    func supersededPassFinishesNothing() async throws {
        let (world, item) = try world()
        let gate = Gate()
        defer { gate.open() }
        world.hider.supersedeNext = true
        world.hider.suspend = { await gate.hold() }
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let shot = snapshot(world, item, keys: written.keys)
        let reporting = MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            Task { await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: true, snapshot: shot, appState: world.appState, limit: .seconds(30)) }
        }
        #expect(await settingsLinkWait(timeout: .seconds(10)) { gate.entered }, "the replacing pass is held")
        #expect(await settingsLinkWait(timeout: .seconds(10)) { world.controller.applyTickets.waiterCount == 1 })
        let ticket = try #require(shot.applyTicket)
        #expect(world.controller.applyTickets.applied < ticket)
        #expect(record.shown.isEmpty, "the superseded pass said nothing was applied")
        gate.open()
        #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
        #expect(record.shown.map(\.isFailure) == [false])
        await reporting.value
    }

    // MARK: A report that was overtaken

    @Test("Two quick moves of one item give only the newer result: the older report, finishing late, says nothing")
    func olderReportSaysNothing() async throws {
        let (world, item) = try world()
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let older = snapshot(world, item, keys: written.keys)
        let newer = snapshot(world, item, keys: written.keys)
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let ended = await endsInTime(record) {
            await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: false, snapshot: newer, appState: world.appState)
            await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: true, snapshot: older, appState: world.appState)
        }
        #expect(ended, "the reports ended")
        #expect(record.shown.map(\.isFailure) == [true], "only the newer move's result: \(record.shown.map(\.text))")
    }

    @Test("A report taken on a controller that has since been replaced says nothing")
    func replacedControllerSaysNothing() async throws {
        let (world, item) = try world()
        let written = writes { _ = world.controller.setSection(.hidden, item: item) }
        let shot = snapshot(world, item, keys: written.keys)
        world.appState.menuBarManager.sectionController = InertSectionController()
        let record = MenuBarSearchItemActions.MoveResultRecord()
        let ended = await endsInTime(record) {
            await MenuBarSearchItemActions.reportMove(of: item, to: .hidden, committed: true, snapshot: shot, appState: world.appState)
        }
        #expect(ended, "the report ended")
        #expect(record.shown.isEmpty)
    }

    // MARK: A key stranded while the prompt is held

    @Test("A key the move strands only once it is authorized is written and judged: the hider putting it back says it didn't stay")
    func strandedWhilePromptIsHeld() async throws {
        let world = try World()
        let listed = World.item("Bravo", "Item-1"), old = World.item("Bravo", "B1")
        world.run([listed, old])
        world.place(.alwaysHidden, listed)
        world.place(.visible, old)
        try world.lock([.alwaysHidden], answering: [.granted])
        world.script.holdsDialog = true
        defer { world.hider.suspend = nil }
        everyApply(world) {
            if world.section(listed) == .hidden { _ = world.controller.setSection(.visible, identifier: old.uniqueIdentifier) }
        }
        let record = MenuBarSearchItemActions.MoveResultRecord()
        await TableListedIDs.$scoped.withValue(TableListedIDs()) {
            MenuBarItemAXProvider.tableListedWindowIDs.withLock { $0 = ([listed.windowID: listed.bounds], []) }
            await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
                let moving = Task { await move(listed, in: world, to: .hidden) }
                #expect(await world.script.waitForHeldPrompt(1), "the move is asking")
                world.run([listed])
                world.script.release(.granted)
                #expect(await moving.value, "the commit landed")
                #expect(await settingsLinkWait(timeout: .seconds(10)) { !record.shown.isEmpty })
            }
        }
        #expect(world.section(old) == .visible && world.section(listed) == .hidden, "the hider put the stranded key back")
        #expect(record.shown.map(\.isFailure) == [true], "\(record.shown.map(\.text))")
    }

    // MARK: The log line

    @Test("A commit that changes assignments counts how many went where, whether it was explicit, and from which file")
    func changeSummary() throws {
        let change = RebrabSectionController.AssignmentChange(
            toVisible: 0, toHidden: 1, toAlwaysHidden: 2, removed: 3, explicit: true, editActive: false, file: "Thaw/File.swift"
        )
        #expect(RebrabSectionController.assignmentLogSummary(change)
            == "assignments changed: 0 to Visible, 1 to Hidden, 2 to Always Hidden, 3 removed; explicit yes, edit active no, from Thaw/File.swift")
        var before = SectionLayoutRecord()
        _ = before.setSection(.visible, identifiers: ["a.x:One", "a.x:Two"])
        var after = before
        _ = after.setSection(.hidden, identifiers: ["a.x:One"])
        #expect(RebrabSectionController.changesAssignment(from: before, to: after))
        #expect(!RebrabSectionController.changesAssignment(from: after, to: after))
    }

    @Test("A commit says its change once, with the file that asked for it, and an unchanged or order-only commit says nothing")
    func commitSaysItsChangeOnce() throws {
        let (world, item) = try world()
        var said = [RebrabSectionController.AssignmentChange]()
        world.controller.assignmentChangeSink = { said.append($0) }
        _ = world.controller.setSection(.hidden, item: item)
        try #require(said.count == 1)
        #expect(said[0].toHidden == 1 && said[0].toVisible == 0 && said[0].toAlwaysHidden == 0 && said[0].removed == 0)
        #expect(said[0].file.hasSuffix("RebrabSectionController+Assigning.swift"), "the caller's file, not the commit's: \(said[0].file)")
        #expect(said[0].explicit == false && said[0].editActive == false)
        _ = world.controller.setSection(.hidden, item: item)
        #expect(said.count == 1, "assigning where it already is says nothing")
        // An order that changes no assignment is a commit too, and says nothing.
        let other = World.item("Juliet", "K")
        _ = world.controller.setSection(.hidden, identifier: other.uniqueIdentifier)
        #expect(said.count == 2)
        world.controller.setSectionOrder([other.uniqueIdentifier, item.uniqueIdentifier], for: .hidden)
        #expect(said.count == 2, "an order change leaves assignments alone")
        // Forgetting a key is a change too, counted as removed.
        _ = world.controller.forgetUntitledKeys([other.uniqueIdentifier])
        try #require(said.count == 3)
        #expect(said[2].removed == 1 && said[2].toHidden == 0 && said[2].explicit)
    }
}
