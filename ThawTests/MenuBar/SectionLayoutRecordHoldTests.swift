//
//  SectionLayoutRecordHoldTests.swift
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
private final class HoldHider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    /// Each hide request an assignment made.
    var wanted: [Set<String>] = []
    func userWantsHidden(_ owners: Set<String>) {
        wanted.append(owners)
    }
    func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
        .applied(plan)
    }
}

@MainActor
private final class HoldContext: SectionControlContext {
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

/// #474: a saved section layout this build can't read (a newer version's, or bytes it can't decode) is told apart at
/// load, kept byte for byte while the controller runs on the record made from the saved order, and replaced only by Set
/// Aside, once its copy was read back. Injected defaults and scratch folders only.
@MainActor
@Suite("A saved section layout this build can't read", .serialized, .scratchDefaults)
struct SectionLayoutRecordHoldTests {
    private let suites = ScratchSuites(prefix: "SectionLayoutRecordHoldTests")
    private static let key = SectionLayoutRecord.defaultsKey
    private static let a = "com.example.a:A", b = "com.example.b:B", c = "com.example.c:C"
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// Object-shaped bytes that don't decode: the store's own check lets them by, so only the controller keeps them.
    private static let broken = Data(#"{"assignment":{"com.example.a:A":"hidden""#.utf8)

    private static func item(_ identifier: String, x: CGFloat = 100) -> MenuBarItem {
        let parts = identifier.split(separator: ":", maxSplits: 1).map(String.init)
        return MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(parts[0]), title: parts[1], instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: parts[1], isOnScreen: true
        )
    }

    /// A readable record (a in Hidden, b in Visible) as JSON, with the version given (nil: none) and any other fields.
    private static func recordData(version: Int?, extra: [String: Any] = [:]) throws -> Data {
        var record = SectionLayoutRecord()
        _ = record.setSection(.hidden, identifier: a)
        _ = record.setSection(.visible, identifier: b)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        if let version { object["version"] = version }
        object.merge(extra) { _, new in new }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func makeController(
        _ defaults: UserDefaults,
        savedOrder: [String: [String]] = ["hidden": [a]],
        aside: URL? = nil
    ) -> (RebrabSectionController, HoldContext) {
        // As in the app, the context has no saved order yet when the controller is made; the defaults have it (#474).
        let context = HoldContext()
        defaults.set(savedOrder, forKey: SavedSectionOrderDefaults.key)
        let controller = RebrabSectionController(context: context, hider: HoldHider(), defaults: defaults, ownBundleIDs: [], setAsideFolder: aside)
        controller.pruneInputs.now = { Self.now }
        controller.pruneInputs.isAppInstalled = { _ in false }
        controller.pruneInputs.savedLayoutIdentifiers = { [] }
        return (controller, context)
    }

    private static func scratchFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "SectionLayoutRecordHoldTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    // MARK: Loading

    @Test("Each stored shape loads as what it is", arguments: Array(0 ..< 7))
    func classifiesEachShape(shape: Int) throws {
        let readable = try #require(try JSONDecoder().decode(SectionLayoutRecord.self, from: Self.recordData(version: nil)))
        let stored: Any?
        let expected: SectionLayoutRecord.LoadState
        switch shape {
        case 0: (stored, expected) = (nil, .absent)
        case 1: (stored, expected) = (try Self.recordData(version: nil), .loaded(readable))
        case 2: (stored, expected) = (try Self.recordData(version: 1), .loaded(readable))
        case 3: (stored, expected) = (try Self.recordData(version: 2, extra: ["future": ["x": 1]]), .newerVersion(2))
        case 4: (stored, expected) = (Data(#"{"assignment":{"com.example.a:A":"floating"}}"#.utf8), .unreadable)
        case 5: (stored, expected) = (Data("{broken".utf8), .unreadable)
        default: (stored, expected) = ("not data", .unreadable)
        }
        #expect(SectionLayoutRecord.loadState(of: stored) == expected)
        #expect(SectionLayoutRecord.loadState(of: stored).isHeld == (shape >= 3))
    }

    @Test("Only the outermost object's version counts, whatever an item's name spells")
    func onlyTheTopLevelVersionCounts() throws {
        var record = SectionLayoutRecord()
        _ = record.setSection(.hidden, identifier: #"com.example.x:a"version"#)
        _ = record.setSection(.hidden, identifier: #"com.example.y:"version": 9"#)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        object["version"] = 2
        let data = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        #expect(SectionLayoutRecord.storedVersion(in: data) == 2)
        #expect(SectionLayoutRecord.loadState(of: data) == .newerVersion(2))
        #expect(SectionLayoutRecord.storedVersion(in: Data(#"{"version": 12345678901}"#.utf8)) == .max)
        #expect(SectionLayoutRecord.storedVersion(in: Data(#"{"version": "2"}"#.utf8)) == nil)
        // A top-level value spelled "version" isn't the key: the scan goes on to the key itself.
        #expect(SectionLayoutRecord.storedVersion(in: Data(#"{"mode":"version","version":2}"#.utf8)) == 2)
        #expect(SectionLayoutRecord.loadState(of: Data(#"{"mode": "version", "version": 2}"#.utf8)) == .newerVersion(2))
        // A nested key spelled "version", even one read first, isn't the record's.
        #expect(SectionLayoutRecord.storedVersion(in: Data(#"{"assignment":{"version":"hidden"},"order":[{"version":9}],"version":1}"#.utf8)) == 1)
        #expect(SectionLayoutRecord.storedVersion(in: Data(#"{"assignment":{"version":9}}"#.utf8)) == nil)
    }

    @Test("A save writes version 1 beside the fields, which an older build's decoding skips; equality ignores it")
    func saveWritesItsVersion() throws {
        let defaults = try #require(suites.make())
        var record = SectionLayoutRecord()
        _ = record.setSection(.hidden, identifier: Self.a)
        #expect(record.save(to: defaults))
        let data = try #require(defaults.data(forKey: Self.key))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect(try JSONDecoder().decode(SectionLayoutRecord.self, from: data) == record, "a build before #474 reads it")
        #expect(SectionLayoutRecord.load(from: defaults) == record)
    }

    // MARK: The store's backstop (layer 3)

    @Test("A save never writes over a value the store can't take, unless it's Set Aside's own", arguments: Array(0 ..< 3))
    func storeRefusesHeldValues(shape: Int) throws {
        let defaults = try #require(suites.make())
        let held: Any = switch shape {
        case 0: try Self.recordData(version: 2)
        case 1: "not data"
        default: Data("[1,2]".utf8)
        }
        defaults.set(held, forKey: Self.key)
        var record = SectionLayoutRecord()
        _ = record.setSection(.visible, identifier: Self.c)

        #expect(!record.save(to: defaults))
        #expect((defaults.object(forKey: Self.key) as? NSObject) == (held as? NSObject))
        #expect(record.save(to: defaults, replacingHeld: true))
        #expect(SectionLayoutRecord.load(from: defaults) == record)
    }

    // MARK: The controller

    @Test("Bytes this build can't decode are kept byte for byte at init and start(); the record in use is the saved order's")
    func keepsUndecodableBytesAtStart() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let (controller, _) = makeController(defaults)
        controller.start()

        #expect(defaults.data(forKey: Self.key) == Self.broken)
        #expect(controller.isLayoutHeld)
        #expect(controller.recordHold?.state == .unreadable)
        #expect(controller.sectionAssignment[Self.a] == .hidden, "made from the saved order")
    }

    @Test("A newer version's record survives an older build's launch and every write it would make")
    func newerRecordSurvivesALaunch() throws {
        let defaults = try #require(suites.make())
        let newer = try Self.recordData(version: 2, extra: ["future": ["x": 1]])
        defaults.set(newer, forKey: Self.key)
        let (controller, context) = makeController(defaults)
        controller.start()
        let item = Self.item(Self.b)
        context.liveItems = [item]

        #expect(controller.recordHold?.newerVersion == true)
        #expect(!controller.setSection(.hidden, identifier: Self.b))
        #expect(controller.assignGroup([item, Self.item(Self.c, x: 140)], to: .hidden, atomically: true) == .layoutUnreadable)
        controller.setSectionOrder([Self.c, Self.a], for: .hidden)
        _ = controller.adoptObservedOrder([.visible: [Self.a]])
        SwapEnvironment.saveRecordIfUnsaved(of: controller)
        controller.retain([item])
        controller.pruneRetainedSnapshotsNow()

        #expect(defaults.data(forKey: Self.key) == newer)
        #expect(controller.sectionAssignment[Self.a] == .hidden && controller.sectionAssignment[Self.b] == nil)
        #expect(HeldLayoutText.message(newer: true).hasPrefix("A newer version of"))
        #expect(HeldLayoutText.message(newer: true).contains("open the newer version that saved it"))
    }

    @Test("While held, setSection, assignGroup and an order leave the record and the bytes as they are")
    func commitsAreRefused() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let (controller, _) = makeController(defaults, savedOrder: ["hidden": [Self.a], "visible": [Self.b]])
        let before = controller.record

        #expect(!controller.setSection(.visible, identifier: Self.a))
        #expect(!controller.setSection(.hidden, identifier: Self.b))
        #expect(!controller.setSection(.hidden, item: Self.item(Self.c)))
        #expect(!controller.setSection(.visible, item: Self.item(Self.a)), "an item the record assigns, whose snapshot would be kept")
        #expect((controller.hider as? HoldHider)?.wanted.isEmpty == true, "no hide request before the refusal")
        #expect(controller.retained.isEmpty, "no snapshot kept before the refusal")
        #expect(controller.assignGroup([Self.item(Self.b)], to: .hidden, atomically: false) == .layoutUnreadable)
        controller.setSectionOrder([Self.c, Self.a], for: .hidden)

        #expect(controller.record == before)
        #expect(defaults.data(forKey: Self.key) == Self.broken)
    }

    @Test("While held, nothing counts as replacing the saved layout, even an empty record in use")
    func replacementCommittedFailsClosed() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let (controller, _) = makeController(defaults, savedOrder: [:])
        #expect(controller.record.assignment.isEmpty)
        #expect(!SwapController.replacementCommitted(on: controller))
    }

    @Test("While held, saving the record the swap left unsaved writes nothing")
    func saveIfUnsavedIsRefused() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let (controller, _) = makeController(defaults)
        SwapEnvironment.saveRecordIfUnsaved(of: controller)
        #expect(defaults.data(forKey: Self.key) == Self.broken)
    }

    @Test("The HUD's turn comes once a launch")
    func hudTurnComesOnce() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let (controller, _) = makeController(defaults)
        #expect(controller.takeHeldHUDTurn())
        #expect(!controller.takeHeldHUDTurn())
    }

    // MARK: Retained snapshots (§6)

    @Test("While held, retained snapshots the record in use doesn't assign stay saved through retain, retainMissing and the prune")
    func retainedSnapshotsStaySaved() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let kept = Self.item(Self.c)
        let raw = try JSONSerialization.data(withJSONObject: ["kind": "newer"])
        let store = try #require(RetainedSnapshotStore.encoded(.init(readable: [kept.canonicalIdentifier: kept], carried: ["com.example.d:D": raw])))
        defaults.set(store, forKey: RetainedSnapshots.defaultsKey)
        let dates = [kept.canonicalIdentifier: Self.now.addingTimeInterval(-40 * 86400)]
        RetainedSnapshotPrune.save(dates, to: defaults)
        let savedDates = defaults.object(forKey: RetainedSnapshotPrune.lastSeenDefaultsKey) as? NSObject
        let (controller, _) = makeController(defaults)

        controller.retain([Self.item(Self.a)])
        controller.retainMissing([Self.item(Self.a)])
        controller.pruneRetainedSnapshotsNow()

        #expect(controller.prune.store.refused)
        #expect(defaults.data(forKey: RetainedSnapshots.defaultsKey) == store)
        #expect(defaults.object(forKey: RetainedSnapshotPrune.lastSeenDefaultsKey) as? NSObject == savedDates)
    }

    @Test("Set Aside lifts only the layout's reason: a store whose own copy failed stays refused")
    func setAsideLiftsOnlyTheLayoutReason() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        defaults.set(Data("{broken".utf8), forKey: RetainedSnapshots.defaultsKey)
        let failing: @Sendable (Data, URL) throws -> Void = { _, _ in throw CocoaError(.fileWriteNoPermission) }
        let (controller, _) = SetAsideCopy.$writeForTesting.withValue(failing) { makeController(defaults) }
        #expect(controller.prune.store.refusedNoCopy && controller.prune.store.refusedLayoutHeld)

        let folder = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try controller.setAsideHeldRecord(in: folder)

        #expect(!controller.prune.store.refusedLayoutHeld)
        #expect(controller.prune.store.refused, "the automatic copy's reason stays")
    }

    // MARK: Set Aside (§5)

    @Test("Set Aside copies the bytes, the saved order read at launch and both retained keys, reads it back, then saves")
    func setAsideCopiesFirst() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let snapshots = try #require(RetainedSnapshotStore.encoded(.init(readable: [:])))
        defaults.set(snapshots, forKey: RetainedSnapshots.defaultsKey)
        RetainedSnapshotPrune.save([Self.c: Self.now], to: defaults)
        let launchOrder = ["hidden": [Self.a]]
        let (controller, _) = makeController(defaults, savedOrder: launchOrder)
        defaults.set(["visible": [Self.a]], forKey: SavedSectionOrderDefaults.key)
        let folder = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let url = try controller.setAsideHeldRecord(in: folder, now: Self.now)

        let array = try #require(SetAsideCopy.readBack(url) as? [Any])
        let copy = try #require(array.first as? [String: Any])
        let values = try #require(copy["defaults"] as? [String: Any])
        #expect(copy["parts"] as? [String] == ["sectionLayout"])
        #expect(values[Self.key] as? Data == Self.broken)
        #expect(values[RebrabSectionController.savedOrderAtLaunchCopyKey] as? [String: [String]] == launchOrder, "as read at launch")
        #expect(values[RetainedSnapshots.defaultsKey] as? Data == snapshots)
        #expect(values[RetainedSnapshotPrune.lastSeenDefaultsKey] != nil)
        #expect(!controller.isLayoutHeld)
        #expect(SectionLayoutRecord.load(from: defaults) == controller.record)
        #expect(!controller.takeHeldHUDTurn(), "no hold, no HUD")

        // Commits save again.
        #expect(controller.setSection(.visible, identifier: Self.b))
        #expect(SectionLayoutRecord.load(from: defaults)?.assignment[Self.b] == .visible)
    }

    @Test("Set Aside copies the saved order's own value as well, a shape this build can't read included")
    func setAsideKeepsTheSavedOrderWhole() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let (controller, _) = makeController(defaults, savedOrder: [:])
        let unreadable: [String: Any] = ["visible": "com.a:A", "layout": 2]
        defaults.set(unreadable, forKey: SavedSectionOrderDefaults.key)
        let folder = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let url = try controller.setAsideHeldRecord(in: folder, now: Self.now)

        let array = try #require(SetAsideCopy.readBack(url) as? [Any])
        let values = try #require((array.first as? [String: Any])?["defaults"] as? [String: Any])
        #expect((values[SavedSectionOrderDefaults.key] as? NSDictionary)?.isEqual(to: unreadable) == true, "kept whole")
        #expect(values[RebrabSectionController.savedOrderAtLaunchCopyKey] as? [String: [String]] == [:], "the shape this build read")
    }

    @Test("A copy that isn't written and read back changes nothing", arguments: [false, true])
    func failedCopyChangesNothing(readBackDiffers: Bool) throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let (controller, _) = makeController(defaults)
        let folder = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let write: @Sendable (Data, URL) throws -> Void = { data, url in
            guard readBackDiffers else { throw CocoaError(.fileWriteNoPermission) }
            try Data(data.reversed()).write(to: url)
        }

        #expect(throws: SetAsideCopy.Failure.self) {
            try SetAsideCopy.$writeForTesting.withValue(write) { try controller.setAsideHeldRecord(in: folder) }
        }
        #expect(defaults.data(forKey: Self.key) == Self.broken)
        #expect(controller.isLayoutHeld && controller.prune.store.refusedLayoutHeld)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty)
    }

    @Test("Set Aside is refused in the Settings process and when nothing is held")
    func setAsideRefusals() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.broken, forKey: Self.key)
        let (held, _) = makeController(defaults)
        let folder = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(throws: RebrabSectionController.RecordSetAsideRefusal.settingsProcess) {
            try GroupFolders.$settingsProcessForTesting.withValue(true) { try held.setAsideHeldRecord(in: folder) }
        }
        #expect(defaults.data(forKey: Self.key) == Self.broken && held.isLayoutHeld)

        let readable = try #require(suites.make())
        let (free, _) = makeController(readable)
        #expect(throws: RebrabSectionController.RecordSetAsideRefusal.notHeld) { try free.setAsideHeldRecord(in: folder) }
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty)
    }

    // MARK: The Settings process's lists (B5)

    @Test("With no controller, held bytes put every item behind every lock; readable ones screen by their assignments")
    func settingsProcessListsFailClosed() throws {
        let defaults = try #require(suites.make())
        let gate = RevealLockFixture.gate(RevealLockScript(), RevealLockClock(), defaults, locking: [.hidden])
        RevealLockFixture.assign([Self.a: .hidden], in: defaults)
        #expect(gate.isScreened(Self.a) && !gate.isScreened(Self.c))

        defaults.set(Self.broken, forKey: Self.key)
        #expect(gate.isScreened(Self.c), "an item the held record may lock")
        #expect(gate.lockSections(of: Self.c) == [.hidden])
    }

    @Test("With no controller and held bytes, a section one host unlocked stays locked in every other list read")
    func hostScopedListsFailClosed() async throws {
        let defaults = try #require(suites.make())
        let script = RevealLockScript()
        let gate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.hidden])
        defaults.set(Self.broken, forKey: Self.key)
        let hostA = UUID(), hostB = UUID()
        gate.presentationOpened(hostA)
        gate.presentationOpened(hostB)
        await LayoutBarLockedPlaceholder.unlock([.hidden], gate: gate, presentationID: hostA, remote: nil)
        #expect(script.asked == 1)
        var cache = MenuBarItemCache(displayID: 1)
        cache[.visible] = [Self.item(Self.c)]

        #expect(gate.lockedSections(for: hostB) == [.hidden] && gate.lockedSections == [.hidden])
        #expect(gate.isScreened(Self.c, for: hostB), "an item the held record may lock, in another host's list")
        #expect(gate.isScreened(Self.c, for: nil) && gate.isScreened(Self.c), "and in every list with no host")
        #expect(gate.screened(cache, for: hostB)[.visible].isEmpty)
        #expect(gate.screened(cache)[.visible].isEmpty)
        #expect(!gate.isScreened(Self.c, for: hostA), "the host whose own Unlock opened Hidden lists it")
    }

    // MARK: Reset All

    @Test("Reset All Settings leaves the saved layout's bytes")
    func resetAllLeavesTheRecord() throws {
        Defaults.store.set(Self.broken, forKey: Self.key)
        let zoom = try #require(suites.make())
        try AppSettings().resetAllSettingsToDefaults(zoomDefaults: zoom)
        #expect(Defaults.store.data(forKey: Self.key) == Self.broken)
    }
}
