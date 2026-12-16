//
//  StandInTableIdentityTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// A folded single-item app's stand-in (DrawnOnlyItems, `Item-0`) is listed by the order table's one key for it
/// (StandInTableIdentity.listingKey), a fallback after the store's own resolve. Its identity never changes, nothing is
/// written with the key, and gaining a key never makes a listed item disappear (NativeOverflowSignals.foldedListing).
/// The three tests that build an AppState run on a scratch store, since it writes Defaults (the hidden sidebar panes,
/// the failure ledger). They have only the suite's ten minutes: a shorter limit would count their wait at the store's gate,
/// which a full run makes minutes long. Each other test has a minute.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(10)))
final class StandInTableIdentityTests {
    private static let chevron = CGRect(x: 995, y: 1, width: 18, height: 30)
    /// The real stores' state directories, removed once the test ends.
    private let directory = FileManager.default.temporaryDirectory.appending(path: "StandInTableIdentityTests-\(UUID().uuidString)")

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// What Move to Hidden would move.
    private final class Moved {
        var items: [MenuBarItem] = []
    }
    private static let cKey = ItemKey("status:com.example.c::C")

    /// An app's one item as the walk records it: `Item-0`, on the window ID the walk derives from that title.
    private func standIn(_ namespace: MenuBarItemTag.Namespace = .string("com.example.c"), pid: pid_t = 999_022, x: CGFloat = 960) -> MenuBarItem {
        named(namespace, title: "Item-0", pid: pid, x: x)
    }

    /// An item titled title on the window ID the walk derives from that title (windowTitle, when another).
    private func named(
        _ namespace: MenuBarItemTag.Namespace = .string("com.example.c"), title: String, pid: pid_t = 999_022, x: CGFloat = 960, windowTitle: String? = nil
    ) -> MenuBarItem {
        let windowID = MenuBarItemAXProvider.syntheticWindowID(namespace: namespace, title: windowTitle ?? title, instanceIndex: 0)
        return MenuBarItem(
            tag: MenuBarItemTag(namespace: namespace, title: title, windowID: windowID, instanceIndex: 0),
            windowID: windowID, ownerPID: pid, sourcePID: nil,
            bounds: CGRect(x: x, y: 0, width: 32, height: 24), title: title, isOnScreen: true
        )
    }

    private func entry(pid: pid_t, x: CGFloat, bundle: String = "com.example.c", index: Int, path: String? = nil, executable: String? = nil) -> DrawnItem {
        DrawnItem(kind: .statusItem, frame: CGRect(x: x, y: 0, width: 32, height: 33), ownerPID: pid, bundleID: bundle,
                  bundlePath: path, executableName: executable, childIndex: index)
    }

    /// The Clock drawn, the chevron, and C's one entry folded left of it; extra entries are appended.
    private func bar(_ extra: [DrawnItem] = [], c: DrawnItem? = nil) -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            c ?? entry(pid: 999_022, x: 960, index: 0),
            DrawnItem(kind: .overflowIndicator, frame: Self.chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ] + extra)
    }

    private func table(_ keys: [String: Double]) -> PositionTable {
        PositionTable(raw: ["module:Clock": .real(0)].merging(keys.mapValues { .real($0) }) { first, _ in first })
    }

    private func key(_ item: MenuBarItem, among items: [MenuBarItem]? = nil, _ snapshot: MenuBarSnapshot, _ table: PositionTable) -> ItemKey? {
        StandInTableIdentity.listingKey(for: item, among: items ?? [item], in: snapshot, table: table)
    }

    /// A real position store over an in-memory table: its resolve is the listing's and the click's.
    private func makeStore() -> MechanismPositionStore {
        let directory = directory.appending(path: UUID().uuidString)
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NativeOverflowWiringTests.ChevronBar(), requiresGrants: false
        )
        return MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
    }

    /// The main display, which must hold the bar's middle for the listing and the warning to use it.
    private func mainDisplay() throws -> CGDirectDisplayID {
        let main = CGMainDisplayID()
        try #require(CGDisplayBounds(main).contains(CGPoint(x: 864, y: 1)), "the main display holds the bar's middle")
        return main
    }

    /// The listing's key: the store's own resolve, then listingKey (NativeOverflowPresence, NativeOverflowSignals).
    private func listingKeys(_ store: MechanismPositionStore, _ table: PositionTable, _ snapshot: MenuBarSnapshot, items: [MenuBarItem]) -> (MenuBarItem) -> ItemKey? {
        { store.resolve($0, in: table, peers: items, forWriting: false, snapshot: snapshot)
            ?? StandInTableIdentity.listingKey(for: $0, among: items, in: snapshot, table: table) }
    }

    // MARK: The rule

    @Test("One key and one folded stand-in: the store can't key Item-0, listingKey gives the key, the listing matches by it, the identity stays", .timeLimit(.minutes(1)))
    func oneKeyOneStandInIsListedByKey() {
        let store = makeStore(), table = table(["status:com.example.c::C": 2001.5]), c = standIn()
        #expect(store.resolve(c, in: table, forWriting: false, snapshot: bar()) == nil, "the store alone can't key Item-0")
        #expect(key(c, bar(), table) == Self.cKey)
        let listed = NativeOverflowSignals.foldedListing([c], snapshot: bar(), table: table, key: listingKeys(store, table, bar(), items: [c]))
        #expect(listed.map(\.match) == [.key(Self.cKey)])
        #expect(listed.map(\.item.canonicalIdentifier) == ["com.example.c:Item-0"], "listed under its own identity: nothing renamed")
    }

    @Test("Two keys for the app: not keyed", .timeLimit(.minutes(1)))
    func twoKeysAreNotKeyed() {
        #expect(key(standIn(), bar(), table(["status:com.example.c::C": 2001.5, "status:com.example.c::C2": 2033.5])) == nil)
    }

    @Test("A /Applications app and an outside app sharing an executable name, both drawn: the outside app's key never keys the other", .timeLimit(.minutes(1)))
    func aSharedExecutableNameIsNotKeyed() {
        let a = entry(pid: 999_022, x: 960, index: 0, path: "/Applications/A.app", executable: "Tool")
        let b = entry(pid: 999_025, x: 1300, bundle: "com.example.b", index: 3, path: "/Users/someone/B.app", executable: "Tool")
        #expect(key(standIn(), bar([b], c: a), table(["status:Tool::B": 151])) == nil)
    }

    @Test("Known limit: an outside app that isn't running and left a key at the shared executable-name location isn't seen", .timeLimit(.minutes(1)))
    func anAbsentAppsKeyIsALimit() {
        // B, outside /Applications and located by its executable name, quit and left `status:Tool::B`. A, in /Applications,
        // shares the name; nothing drawn maps to `Tool` but A, so the identity check finds no conflict and A is keyed by it.
        // The key only lists A (hiding is by A's own app); nothing is written with it.
        let a = entry(pid: 999_022, x: 960, index: 0, path: "/Applications/A.app", executable: "Tool")
        #expect(key(standIn(), bar(c: a), table(["status:Tool::B": 2001.5])) == ItemKey("status:Tool::B"))
    }

    @Test("The read's entry for the stand-in's pid is another app's (a reused pid): not keyed", .timeLimit(.minutes(1)))
    func anotherAppsEntryIsNotKeyed() {
        let d = entry(pid: 999_022, x: 960, bundle: "com.example.d", index: 0)
        #expect(key(standIn(), bar(c: d), table(["status:com.example.d::D": 2001.5])) == nil)
    }

    @Test("A second item of the app, in the listing or only drawn in the read: not keyed", .timeLimit(.minutes(1)))
    func aSecondItemIsNotKeyed() {
        let table = table(["status:com.example.c::C": 2001.5])
        #expect(key(standIn(), among: [standIn(), named(title: "Other", pid: 999_023, x: 1300)], bar(), table) == nil, "another item of the app is listed")
        #expect(key(standIn(), bar([entry(pid: 999_022, x: 1300, index: 3)]), table) == nil, "the read draws a second entry for its process")
    }

    @Test("Only another app's folded stand-in: not a drawn one, a named item, another window, Rebrab's, MenuBarAgent's, OneDrive's, or a key named Item-N", .timeLimit(.minutes(1)))
    func onlyAFoldedStandInIsKeyed() {
        let table = table(["status:com.example.c::C": 0])
        let drawnBar = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            entry(pid: 999_022, x: 1300, index: 0),
            DrawnItem(kind: .overflowIndicator, frame: Self.chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
        ])
        #expect(key(standIn(x: 1300), drawnBar, table) == nil, "drawn on the bar")
        #expect(key(named(title: "Named"), bar(), table) == nil, "a named item: the store keys it, or nothing does")
        #expect(key(named(title: "Item-0", windowTitle: "Something"), bar(), table) == nil, "an Item-0 on another window isn't the walk's stand-in")
        #expect(key(standIn(), bar(), self.table(["status:com.example.c::Item-3": 2001.5])) == nil, "a positional key names nothing")
        for namespace in [MenuBarItemTag.Namespace.thaw, .menuBarAgent, .string("com.microsoft.OneDrive")] {
            let bundle = namespace.bundleIdentifier ?? ""
            #expect(key(standIn(namespace), bar(c: entry(pid: 999_022, x: 960, bundle: bundle, index: 0)), self.table(["status:\(bundle)::X": 2001.5])) == nil, "\(bundle)")
        }
    }

    @Test("Move to Hidden's fresh read keys the stand-in through the real store: the location candidates agree, and the identity stays", .timeLimit(.minutes(1)))
    func moveToHiddensFreshReadKeysTheStandIn() async {
        let store = makeStore(), table = table(["status:com.example.c::C": 2001.5]), snapshot = bar(), c = standIn()
        await NativeOverflowSignals.$freshInputs.withValue({ (store, snapshot, table) }) {
            let (matches, _) = await NativeOverflowSignals.freshMatches(among: [c]) { $0.sourcePID ?? $0.ownerPID }
            #expect(matches == ["com.example.c:Item-0": .key(Self.cKey)])
        }
    }

    // MARK: The invariant: gaining a key never makes a listed item disappear

    @Test("A keyed folded item the real resolver doubts is still listed, by its process; a clean one by its key", .timeLimit(.minutes(1)))
    func aDoubtedKeyFallsBackToTheProcess() {
        let store = makeStore()
        // A saved name, and a leftover second key at the same location: the store keys it by name, but the resolver can't
        // place that key on the folded entry (several candidates, off the chain).
        let saved = named(title: "C")
        let leftover = table(["status:com.example.c::C": 2001.5, "status:com.example.c::C2": 3000])
        #expect(store.resolve(saved, in: leftover, forWriting: false, snapshot: bar()) == Self.cKey, "keyed")
        let doubted = NativeOverflowSignals.foldedListing([saved], snapshot: bar(), table: leftover, key: listingKeys(store, leftover, bar(), items: [saved]))
        #expect(doubted.map(\.match) == [.processOnly], "listed, as when it had no key")
        // Another process at C's location, also folded: a shared location (the resolver's own doubt).
        let one = table(["status:com.example.c::C": 2001.5])
        let shared = bar([entry(pid: 999_024, x: 940, index: 3)])
        #expect(NativeOverflowSignals.foldedListing([saved], snapshot: shared, table: one) { _ in Self.cKey }.map(\.match) == [.processOnly])
        #expect(key(standIn(), shared, one) == nil, "listingKey keys nothing at a shared location")
        // Clean: by its key.
        #expect(NativeOverflowSignals.foldedListing([saved], snapshot: bar(), table: one, key: listingKeys(store, one, bar(), items: [saved])).map(\.match)
            == [.key(Self.cKey)])
    }

    @Test("A key whose overflow entry is another process's: listed by the item's own process, never by that key", .timeLimit(.minutes(1)))
    func anotherProcesssEntryFallsBackToTheProcess() {
        let table = table(["status:com.example.c::C": 2001.5, "status:com.example.e::E": 2101.5])
        let e = entry(pid: 999_024, x: 940, bundle: "com.example.e", index: 3)
        let listed = NativeOverflowSignals.foldedListing([named(title: "C")], snapshot: bar([e]), table: table) { _ in ItemKey("status:com.example.e::E") }
        #expect(listed.map(\.match) == [.processOnly])
    }

    @Test("A shared key, or a key on another process's drawn entry, still lists nothing", .timeLimit(.minutes(1)))
    func aSharedOrDrawnKeyListsNothing() {
        let table = table(["status:com.example.c::C": 151])
        let c = named(title: "C"), d = named(.string("com.example.d"), title: "D", pid: 999_023, x: 940)
        #expect(NativeOverflowSignals.foldedListing([c, d], snapshot: bar(), table: table) { _ in Self.cKey }.isEmpty, "two items claiming one key")
        let drawnElsewhere = bar([entry(pid: 999_024, x: 1300, index: 3)])
        #expect(NativeOverflowSignals.foldedListing([c], snapshot: drawnElsewhere, table: table) { _ in Self.cKey }.isEmpty)
        #expect(NativeOverflowSignals.foldedListing([c], snapshot: drawnElsewhere, table: table) { _ in nil }.map(\.match) == [.processOnly])
    }

    // MARK: Layout's warning and Move to Hidden, end to end

    @Test("Layout names a keyed stand-in and moves it under its own identity; Standard mode then hides the app, though Item-0 was recorded in Visible", .scratchDefaults)
    func moveToHiddenHidesTheApp() async throws {
        let main = try mainDisplay()
        let store = makeStore(), table = table(["status:com.example.c::C": 2001.5]), snapshot = bar(), c = standIn()
        let appState = AppState()
        var cache = MenuBarItemCache(displayID: main)
        cache[.visible] = [c]
        appState.itemManager.itemCache = cache
        let presence = appState.nativeOverflowPresence
        presence.refresh(displays: [main]) { _ in true }
        // The listing, from the scan pass's read.
        try await NativeOverflowSignals.$listingInputs.withValue({ _ in (snapshot, table) }) {
            try await #require(presence.list([c], store: store)).value
        }
        let keyed = presence.keyedMatches(on: main)
        #expect(keyed == [c.canonicalIdentifier: Self.cKey])
        // Layout's warning names it (OutOfRoomSync).
        #expect(OutOfRoomSync.names(true, visibleItems: [c], folded: Set(keyed.keys), appState: appState) == [c.displayName])
        // Move to Hidden confirms it on a fresh read and moves it as it is: `com.example.c:Item-0`.
        let moved = Moved()
        await NativeOverflowSignals.$freshInputs.withValue({ (store, snapshot, table) }) {
            await OutOfRoomWarning.moveNotDrawnItemsToHidden(appState: appState) { moved.items += $0 }?.value
        }
        #expect(moved.items.map(\.canonicalIdentifier) == ["com.example.c:Item-0"])
        // The record already held `Item-0 → Visible` (any Visible edit records it while C is folded). The move overwrites it
        // in the real record, with no second identity, so Standard mode's plan hides the app; a rename would have recorded a
        // second identity beside it and split the app.
        var record = SectionLayoutRecord(savedOrder: ["visible": ["com.example.c:Item-0", "com.example.other:O"]])
        for item in moved.items { record.setSection(.hidden, identifier: item.uniqueIdentifier) }
        #expect(record.assignment == ["com.example.c:Item-0": .hidden, "com.example.other:O": .visible], "overwritten: one identity for C")
        #expect(HidingPlan.make(assignment: record.assignment, revealed: nil).hiddenApps == ["com.example.c"])
        #expect(HidingPlan.make(assignment: ["com.example.c:Item-0": .visible, "com.example.c:C": .hidden], revealed: nil).hiddenApps.isEmpty,
                "what a rename would have left: split, shown")
    }

    @Test("Move to Hidden moves nothing once a sibling appears or a second key is added, so the record stays as it was", .scratchDefaults)
    func theRecordStaysWhenTheMatchGoes() async throws {
        let main = try mainDisplay()
        let store = makeStore(), table = table(["status:com.example.c::C": 2001.5]), c = standIn()
        let appState = AppState()
        var cache = MenuBarItemCache(displayID: main)
        cache[.visible] = [c]
        appState.itemManager.itemCache = cache
        appState.nativeOverflowPresence.refresh(displays: [main]) { _ in true }
        appState.nativeOverflowPresence.setFoldedForTesting([c.canonicalIdentifier], on: main, match: .key(Self.cKey))
        let moved = Moved()
        for (label, freshBar, freshTable) in [
            ("a sibling's entry appeared", bar([entry(pid: 999_022, x: 1300, index: 3)]), table),
            ("a second key was added", bar(), self.table(["status:com.example.c::C": 2001.5, "status:com.example.c::C2": 2033.5])),
        ] {
            await NativeOverflowSignals.$freshInputs.withValue({ (store, freshBar, freshTable) }) {
                await OutOfRoomWarning.moveNotDrawnItemsToHidden(appState: appState) { moved.items += $0 }?.value
            }
            #expect(moved.items.isEmpty, "\(label): nothing moved, the record unchanged")
        }
    }

    @Test("A keyed tile's menu is the Layout item menu and Open Layout Settings…, with no click or show entry; a process-only tile's is Settings alone", .scratchDefaults)
    func aKeyedTilesMenu() throws {
        let appState = AppState(), c = standIn()
        let menu = try #require(ThawBarItemView.tileMenu(for: c, match: .key(Self.cKey), appState: appState) {})
        let titles = menu.items.map(\.title)
        #expect(titles.last == "Open Layout Settings…")
        #expect(Set(titles).isDisjoint(with: SearchActivation.allCases.map(\.menuTitle)), "no click, right-click or show entry")
        #expect(ThawBarItemView.tileMenu(for: c, match: .processOnly, appState: appState) {}?.items.map(\.title) == ["Open Layout Settings…"])
    }
}
