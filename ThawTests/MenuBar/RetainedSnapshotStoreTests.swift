//
//  RetainedSnapshotStoreTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
private final class StoreHider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    func userWantsHidden(_: Set<String>) { /* Not asked here. */ }
    func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
        .applied(plan)
    }
}

@MainActor
private final class StoreContext: SectionControlContext {
    var liveItems: [MenuBarItem] = []
    var savedSectionOrder: [String: [String]] = [:]
    var tempShowInterval: TimeInterval = 1
    func isMenuOpen(forItem _: String) async -> Bool {
        false
    }

    func hidingDidChange() { /* Nothing follows. */ }
    func revealWillStart(alreadyRevealed _: Bool) { /* Nothing follows. */ }
    func restoreOrder(revealing _: MenuBarSectionName) async { /* Nothing follows. */ }
    func orderDidCommit() { /* Nothing follows. */ }
}

/// #460, item 2: the retained snapshots are read entry by entry, so one entry this build can't decode is carried rather
/// than emptying the list; a store that can't be split, or dates that can't be read, are set aside by Rebrab itself
/// before anything is saved over them, and without that copy nothing is saved or pruned.
@MainActor
@Suite("The retained-snapshot store", .serialized, .scratchDefaults)
struct RetainedSnapshotStoreTests {
    private let suites = ScratchSuites(prefix: "RetainedSnapshotStoreTests")
    private static let snapshotsKey = RetainedSnapshots.defaultsKey
    private static let datesKey = RetainedSnapshotPrune.lastSeenDefaultsKey
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let old = now.addingTimeInterval(-40 * 86400)
    /// An entry a newer build wrote that this build can't decode.
    private static let newer: [String: Any] = ["tag": ["future": 5], "kind": "newer"]

    private static func item(_ bundle: String, _ title: String, x: CGFloat = 100) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    /// A store of the readable items and raw entries, as JSON.
    private static func store(_ items: [MenuBarItem], raw: [String: Any] = [:]) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            Dictionary(uniqueKeysWithValues: items.map { ($0.canonicalIdentifier, $0) })
        )) as? [String: Any])
        object.merge(raw) { _, new in new }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private static func json(_ data: Data?) -> NSDictionary? {
        // A whole store or one entry, as JSON.
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
    }

    private func makeController(_ defaults: UserDefaults, aside: URL?, assigning keys: [String]) -> RebrabSectionController {
        let context = StoreContext()
        context.savedSectionOrder = ["hidden": keys]
        let controller = RebrabSectionController(context: context, hider: StoreHider(), defaults: defaults, ownBundleIDs: [], setAsideFolder: aside)
        controller.pruneInputs.now = { Self.now }
        controller.pruneInputs.isAppInstalled = { _ in false }
        controller.pruneInputs.savedLayoutIdentifiers = { [] }
        return controller
    }

    private static func scratchFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "RetainedSnapshotStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    // MARK: Reading and writing

    @Test("Reading splits a store into the snapshots this build decodes and the entries it carries")
    func readsEntryByEntry() throws {
        let kept = Self.item("com.example.a", "A")
        let read = try #require(RetainedSnapshotStore.read(Self.store([kept], raw: ["com.example.b:B": Self.newer])))
        #expect(read.readable == [kept.canonicalIdentifier: kept])
        #expect(Self.json(read.carried["com.example.b:B"]) == NSDictionary(dictionary: Self.newer))
        #expect(RetainedSnapshotStore.read(nil)?.readable.isEmpty == true)
    }

    @Test("A store that isn't an object of item keys to objects isn't split", arguments: Array(0 ..< 7))
    func unsplittableStores(shape: Int) throws {
        #expect(try RetainedSnapshotStore.read(Self.unsplittable(shape)) == nil)
    }

    /// A wrapper with a version, a wrapper of two objects, a key that isn't an item key, a value that isn't an object,
    /// broken JSON, a JSON array and a value that isn't Data.
    private static func unsplittable(_ shape: Int) throws -> Any {
        let items = try JSONSerialization.jsonObject(with: store([item("com.example.a", "A")]))
        let object: Any
        switch shape {
        case 0: object = ["version": 2, "items": items]
        case 1: object = ["meta": ["version": 2], "items": items]
        case 2: object = ["notakey": newer]
        case 3: object = ["com.example.a:A": 5]
        case 4: return Data("{broken".utf8)
        case 5: object = [newer]
        default: return "not data"
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    @Test("Saving with nothing carried writes what was written before #460; carried entries go back unless taken over")
    func encodedKeepsCarried() throws {
        let a = Self.item("com.example.a", "A"), b = Self.item("com.example.b", "B")
        let readable = [a.canonicalIdentifier: a]
        // JSONEncoder's key order isn't the same from one call to the next, so the two are compared as JSON.
        let plain = try JSONEncoder().encode(readable)
        let fast = RetainedSnapshotStore.encoded(.init(readable: readable))
        #expect(fast != nil)
        #expect(Self.json(fast) == Self.json(plain))
        let defaults = try #require(suites.make())
        defaults.set(fast, forKey: Self.snapshotsKey)
        #expect(RetainedSnapshots.load(from: defaults) == readable)
        let raw = try JSONSerialization.data(withJSONObject: Self.newer)
        let carried = try #require(RetainedSnapshotStore.encoded(.init(readable: readable, carried: ["com.example.c:C": raw, b.canonicalIdentifier: raw])))
        let reread = try #require(RetainedSnapshotStore.read(carried))
        #expect(reread.readable == readable)
        #expect(Set(reread.carried.keys) == ["com.example.c:C", b.canonicalIdentifier])
        let takenOver = try #require(RetainedSnapshotStore.encoded(.init(readable: [b.canonicalIdentifier: b], carried: [b.canonicalIdentifier: raw])))
        #expect(RetainedSnapshotStore.read(takenOver)?.readable == [b.canonicalIdentifier: b])
    }

    // MARK: The controller

    @Test("One entry this build can't decode keeps the rest, and is saved back as it was")
    func oneUnreadableEntryKeepsTheRest() throws {
        let defaults = try #require(suites.make())
        let hidden = Self.item("com.example.a", "A"), drawn = Self.item("com.example.d", "D", x: 300)
        defaults.set(try Self.store([hidden], raw: ["com.example.b:B": Self.newer]), forKey: Self.snapshotsKey)
        let controller = makeController(defaults, aside: Self.scratchFolder(), assigning: [hidden.uniqueIdentifier, "com.example.b:B", drawn.uniqueIdentifier])

        controller.retainAndDate([drawn])

        let saved = try #require(RetainedSnapshotStore.read(defaults.object(forKey: Self.snapshotsKey)))
        #expect(Set(saved.readable.keys) == [hidden.canonicalIdentifier, drawn.canonicalIdentifier])
        #expect(Self.json(saved.carried["com.example.b:B"]) == NSDictionary(dictionary: Self.newer))
        #expect(controller.snapshot(for: hidden.uniqueIdentifier) != nil)
    }

    @Test("A carried entry is never pruned, and keeps its date")
    func carriedEntryIsNeverPruned() throws {
        let defaults = try #require(suites.make())
        let gone = Self.item("com.example.gone", "Gone")
        defaults.set(try Self.store([gone], raw: ["com.example.b:B": Self.newer]), forKey: Self.snapshotsKey)
        RetainedSnapshotPrune.save([gone.canonicalIdentifier: Self.old, "com.example.b:B": Self.old], to: defaults)
        let controller = makeController(defaults, aside: Self.scratchFolder(), assigning: [gone.uniqueIdentifier, "com.example.b:B"])

        controller.pruneRetainedSnapshotsNow()

        let saved = try #require(RetainedSnapshotStore.read(defaults.object(forKey: Self.snapshotsKey)))
        #expect(saved.readable.isEmpty, "the gone app's snapshot is pruned")
        #expect(saved.carried.keys.contains("com.example.b:B"))
        #expect(RetainedSnapshotPrune.load(from: defaults)["com.example.b:B"] == Self.old)
    }

    @Test("A carried entry goes when its key is no longer assigned, and a fresh snapshot of its item takes over")
    func carriedEntryGoesWithItsKey() throws {
        let defaults = try #require(suites.make())
        let b = Self.item("com.example.b", "B"), c = Self.item("com.example.c", "C")
        defaults.set(try Self.store([], raw: [b.canonicalIdentifier: Self.newer, c.canonicalIdentifier: Self.newer]), forKey: Self.snapshotsKey)
        let controller = makeController(defaults, aside: Self.scratchFolder(), assigning: [b.uniqueIdentifier])

        controller.retainAndDate([b])

        let saved = try #require(RetainedSnapshotStore.read(defaults.object(forKey: Self.snapshotsKey)))
        #expect(saved.readable == [b.canonicalIdentifier: b])
        #expect(saved.carried.isEmpty)
    }

    @Test("A look at the bar keeps the dates of carried entries")
    func carriedEntriesKeepTheirDates() throws {
        let defaults = try #require(suites.make())
        let a = Self.item("com.example.a", "A")
        defaults.set(try Self.store([a], raw: ["com.example.b:B": Self.newer]), forKey: Self.snapshotsKey)
        RetainedSnapshotPrune.save(["com.example.b:B": Self.old], to: defaults)
        let controller = makeController(defaults, aside: Self.scratchFolder(), assigning: [a.uniqueIdentifier, "com.example.b:B"])

        controller.noteRetainedItemsSeen([])

        let dates = RetainedSnapshotPrune.load(from: defaults)
        #expect(dates["com.example.b:B"] == Self.old)
        #expect(dates[a.canonicalIdentifier] == Self.now, "a readable entry with no date starts its clock")
    }

    @Test("A store that can't be split is copied aside, read back, and only then started afresh", arguments: [0, 1, 4, 6])
    func unsplittableStoreIsSetAside(shape: Int) throws {
        let defaults = try #require(suites.make())
        let original = try Self.unsplittable(shape)
        defaults.set(original, forKey: Self.snapshotsKey)
        RetainedSnapshotPrune.save(["com.example.x:X": Self.old], to: defaults)
        let aside = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: aside) }
        let drawn = Self.item("com.example.d", "D")
        let controller = makeController(defaults, aside: aside, assigning: [drawn.uniqueIdentifier])

        let files = try FileManager.default.contentsOfDirectory(atPath: aside.path)
        #expect(files.count == 1)
        let name = try #require(files.first)
        #expect(name.hasPrefix("unreadable-auto-"))
        let record = try #require((SetAsideCopy.readBack(aside.appending(path: name)) as? [Any])?.first as? [String: Any])
        let copied = try #require(record["defaults"] as? [String: Any])
        #expect((copied[Self.snapshotsKey] as? NSObject) == (original as? NSObject))
        #expect(copied[Self.datesKey] as? [String: Date] == ["com.example.x:X": Self.old])
        #expect(defaults.object(forKey: Self.snapshotsKey) == nil)

        controller.retainAndDate([drawn])
        #expect(RetainedSnapshotStore.read(defaults.object(forKey: Self.snapshotsKey))?.readable == [drawn.canonicalIdentifier: drawn])
    }

    @Test("Without a copy, a store that can't be split, wrapped or not, and its dates survive every save and the prune",
          arguments: [0, 1, 2])
    func unsplittableStoreSurvivesWithoutACopy(shape: Int) throws {
        let defaults = try #require(suites.make())
        let original = try Self.unsplittable(shape)
        defaults.set(original, forKey: Self.snapshotsKey)
        let dates = ["com.example.x:X": Self.old]
        RetainedSnapshotPrune.save(dates, to: defaults)
        let blocked = Self.scratchFolder()
        try Data([0]).write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }
        let drawn = Self.item("com.example.d", "D")
        let controller = makeController(defaults, aside: blocked, assigning: [drawn.uniqueIdentifier, "com.example.x:X"])

        controller.retainAndDate([drawn])
        controller.retainMissing([drawn])
        controller.noteRetainedItemsSeen([drawn])
        controller.dropRetainedSnapshot(drawn.canonicalIdentifier)
        controller.pruneRetainedSnapshotsNow()

        #expect((defaults.object(forKey: Self.snapshotsKey) as? NSObject) == (original as? NSObject))
        #expect(RetainedSnapshotPrune.load(from: defaults) == dates)
        #expect(!controller.hasPrunedRetained)
    }

    @Test("Under a test run that names no folder, a store that can't be split is copied nowhere and nothing is saved over it")
    func testRunWithoutAFolderRefuses() throws {
        let defaults = try #require(suites.make())
        let original = try Self.unsplittable(0)
        defaults.set(original, forKey: Self.snapshotsKey)
        let drawn = Self.item("com.example.d", "D")

        try SetAsideCopy.$directoryOverride.withValue(nil) {
            try #require(SetAsideCopy.directory() == nil)
            let controller = makeController(defaults, aside: nil, assigning: [drawn.uniqueIdentifier])
            controller.retainAndDate([drawn])
            #expect(controller.prune.store.refused)
        }

        #expect((defaults.object(forKey: Self.snapshotsKey) as? NSObject) == (original as? NSObject))
    }

    @Test("Dates that can't be read are copied aside and started afresh; the snapshots stay")
    func unreadableDatesAreSetAside() throws {
        let defaults = try #require(suites.make())
        let a = Self.item("com.example.a", "A")
        let snapshots = try Self.store([a])
        defaults.set(snapshots, forKey: Self.snapshotsKey)
        let unreadable: [String: Any] = [a.canonicalIdentifier: "not a date"]
        defaults.set(unreadable, forKey: Self.datesKey)
        let aside = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: aside) }

        let controller = makeController(defaults, aside: aside, assigning: [a.uniqueIdentifier])

        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: aside.path).first)
        let record = try #require((SetAsideCopy.readBack(aside.appending(path: name)) as? [Any])?.first as? [String: Any])
        #expect(NSDictionary(dictionary: (record["defaults"] as? [String: Any])?[Self.datesKey] as? [String: Any] ?? [:]) == NSDictionary(dictionary: unreadable))
        #expect(record["parts"] as? [String] == ["retainedLastSeen"])
        #expect(defaults.data(forKey: Self.snapshotsKey) == snapshots)
        controller.noteRetainedItemsSeen([])
        #expect(RetainedSnapshotPrune.load(from: defaults) == [a.canonicalIdentifier: Self.now])
    }
}
