import CoreGraphics
import Foundation
import Testing
@testable import MenuBarControlCore

/// An app's unnamed items are paired with their Item-N keys by rank only when that is certain.
@Suite struct UnnamedItemsTests {
    static let a = "com.example.a"
    static let item0 = ItemKey("status:com.example.a::Item-0")
    static let item1 = ItemKey("status:com.example.a::Item-1")

    /// The Clock (100 pt) at the trailing edge, then the app's items right to left from x 870, 30 pt each.
    static func snapshot(
        pids: [Int32] = [10, 10], overflowAt cut: CGFloat? = nil, x: [CGFloat] = [870, 840], labels: [String]? = nil, clockWidth: CGFloat = 100
    ) -> MenuBarSnapshot {
        var items = [DrawnItem(kind: .systemItem, frame: CGRect(x: 1000 - clockWidth, y: 0, width: clockWidth, height: 24), ownerPID: 1,
                               identifier: "com.apple.menuextra.clock", childIndex: 0)]
        for (index, (pid, left)) in zip(pids, x).enumerated() {
            items.append(DrawnItem(kind: .statusItem, frame: CGRect(x: left, y: 0, width: 30, height: 24), ownerPID: pid,
                                   bundleID: a, bundlePath: "/Applications/A.app", label: labels?[index] ?? "A\(index)", childIndex: index + 1))
        }
        if let cut {
            items.append(DrawnItem(kind: .overflowIndicator, frame: CGRect(x: cut - 18, y: 0, width: 18, height: 24), ownerPID: 1,
                                   identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: items.count))
        }
        return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: items)
    }

    static func table(_ values: [String: Double]) -> PositionTable {
        PositionTable(raw: values.merging(["module:Clock": 0]) { first, _ in first }.mapValues(PlistValue.real))
    }

    /// Item-1 at 100 is drawn nearer the Clock than Item-0 at 130: the leftmost item is Item-0.
    @Test func pairsTheKeysByRankWhenTheBarShowsTheTable() {
        let table = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let mapping = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table)
        #expect(mapping.refusal == nil)
        #expect(mapping.keys == [2: Self.item0, 1: Self.item1])
        #expect(ItemResolver.identityConflicts(of: Self.item0, table: table, snapshot: Self.snapshot()).isEmpty)
        let bar = ItemResolver.resolve(Self.snapshot(), table: table)
        #expect(bar.item(for: Self.item0)?.isUnambiguous == true)
        #expect(bar.item(for: Self.item0)?.item.childIndex == 2)
    }

    @Test func aStaleKeyLeftByARemovedItemRefuses() {
        let table = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100, "status:com.example.a::Item-2": 400])
        let mapping = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table)
        #expect(mapping.refusal == .countMismatch(drawn: 2, keys: 3))
        #expect(mapping.keys.isEmpty)
        #expect(ItemResolver.identityConflicts(of: Self.item0, table: table, snapshot: Self.snapshot()) == [.positionalName(Self.item0)])
    }

    @Test func itemsInTheOverflowRefuse() {
        let table = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let mapping = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(overflowAt: 860), table: table)
        #expect(mapping.refusal == .inOverflow)
    }

    static let start = ContinuousClock.now

    static func at(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }

    /// MenuBarAgent doesn't always rewrite values to the drawn distances (seen live: B's 240 and 238 drawn at 292
    /// and 260). The order is trusted once the table's order of the keys has stood for `settle`.
    @Test func valuesThatArentTheDistancesAreTrustedOnceTheOrderHasStood() {
        let table = Self.table([Self.item0.rawValue: 240, Self.item1.rawValue: 238])
        let order = [Self.item0, Self.item1]
        let earlier = UnnamedItems.Observation(ownerPID: 10, drawnCount: 2, keyOrder: [Self.item1, Self.item0], since: Self.at(0))
        let justWritten = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table, previous: earlier, now: Self.at(1000))
        #expect(justWritten.refusal == .settling)
        #expect(justWritten.observation?.keyOrder == order)
        let tooSoon = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table, previous: justWritten.observation, now: Self.at(1200))
        #expect(tooSoon.refusal == .settling)
        let stood = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table, previous: tooSoon.observation, now: Self.at(1600))
        #expect(stood.refusal == nil)
        #expect(stood.keys == [2: Self.item0, 1: Self.item1])
        #expect(!stood.isExact)
    }

    /// Council round 1: with no previous read the order counted as having stood forever.
    @Test func aFirstSightingThatIsntExactWaitsForTheOrderToStand() {
        let table = Self.table([Self.item0.rawValue: 240, Self.item1.rawValue: 238])
        let first = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table, previous: nil, now: Self.at(0))
        #expect(first.refusal == .settling)
        let later = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table, previous: first.observation, now: Self.at(600))
        #expect(later.refusal == nil)
        // Values that are the drawn distances need no wait.
        let exact = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        #expect(UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: exact, previous: nil, now: Self.at(0)).refusal == nil)
    }

    /// Council round 1: a read where the app draws nothing replaced the observation, so a relaunch across it
    /// went unnoticed.
    @Test func aRelaunchAcrossAnAbsentReadStillCountsAsRenumbered() {
        let table = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let seen = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(pids: [9, 9]), table: table, previous: nil, now: Self.at(0))
        #expect(seen.refusal == nil)
        let absent = UnnamedItems.mapping(at: Self.a, snapshot: MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [Self.snapshot().items[0]]),
                                          table: table, previous: seen.observation, now: Self.at(300))
        #expect(absent.observation == seen.observation)
        let back = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(pids: [10, 10]), table: table, previous: absent.observation, now: Self.at(900))
        #expect(back.refusal == .renumbered)
    }

    /// Council round 2, 4: a refused read (tied values) started the clock, so the order counted as having stood
    /// the moment the values untied.
    @Test func theClockStartsAtTheFirstUnrefusedRead() {
        let tied = Self.table([Self.item0.rawValue: 238, Self.item1.rawValue: 238])
        let first = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: tied, previous: nil, now: Self.at(0))
        #expect(first.refusal == .orderMismatch)
        #expect(first.observation?.since == nil)
        let untied = Self.table([Self.item0.rawValue: 240, Self.item1.rawValue: 238])
        let soon = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: untied, previous: first.observation, now: Self.at(900))
        #expect(soon.refusal == .settling, "the order has stood since 900, not since 0")
        let later = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: untied, previous: soon.observation, now: Self.at(1500))
        #expect(later.refusal == nil)
    }

    /// Council round 2, 4 and round 3, 3: a refused read keeps the process, so a relaunch after it is still caught;
    /// and a new order of the keys waits to stand, exact values or not.
    @Test func refusedReadsKeepTheProcessAndANewOrderWaitsUntilItStands() {
        let exact = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let seen = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(pids: [9, 9]), table: exact, previous: nil, now: Self.at(0))
        let refused = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(pids: [9, 9], overflowAt: 860), table: exact, previous: seen.observation, now: Self.at(100))
        #expect(refused.refusal == .inOverflow && refused.observation?.ownerPID == 9)
        let relaunched = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(pids: [10, 10]), table: exact, previous: refused.observation, now: Self.at(200))
        #expect(relaunched.refusal == .renumbered)

        let steady = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: exact, previous: nil, now: Self.at(0))
        #expect(steady.refusal == nil)
        let movedTable = Self.table([Self.item0.rawValue: 100, Self.item1.rawValue: 130])
        let moved = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(x: [840, 870]), table: movedTable, previous: steady.observation, now: Self.at(100))
        #expect(moved.refusal == .settling)
        let soon = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(x: [840, 870]), table: movedTable, previous: moved.observation, now: Self.at(200))
        #expect(soon.refusal == .settling, "exact values, but the order changed 100 ms ago")
        let settled = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(x: [840, 870]), table: movedTable, previous: soon.observation, now: Self.at(700))
        #expect(settled.refusal == nil)
    }

    @Test func overlappingItemsOfTheAppRefuse() {
        let table = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        #expect(UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(x: [870, 860]), table: table).refusal == .orderMismatch)
    }

    /// A one-item app drawn left of A's items but valued between A's keys: the bar wasn't drawn from this table.
    @Test func anInterleavingTheBarDoesntShowRefuses() {
        let table = Self.table([Self.item0.rawValue: 240, Self.item1.rawValue: 200, "status:com.example.c::C": 220])
        var snapshot = Self.snapshot()
        snapshot.items.append(DrawnItem(kind: .statusItem, frame: CGRect(x: 810, y: 0, width: 30, height: 24), ownerPID: 30, bundleID: "com.example.c",
                                        bundlePath: "/Applications/C.app", childIndex: 9))
        #expect(UnnamedItems.mapping(at: Self.a, snapshot: snapshot, table: table).refusal == .orderMismatch)
        let agreeing = Self.table([Self.item0.rawValue: 240, Self.item1.rawValue: 200, "status:com.example.c::C": 260])
        #expect(UnnamedItems.mapping(at: Self.a, snapshot: snapshot, table: agreeing).refusal == nil)
    }

    /// Council round 3, 3: unlabeled same-width items swapped by ⌘-drag can be drawn with each child where it was
    /// (the frames look unchanged) and the values rewritten to the drawn distances. The swap changed the key order,
    /// so the pairing waits for it to stand.
    @Test func aSwapThatLeavesTheFramesAsTheyWereWaitsForTheNewOrder() {
        let exact = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let before = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(labels: ["", ""]), table: exact, previous: nil, now: Self.at(0))
        #expect(before.refusal == nil)
        let swapped = Self.table([Self.item0.rawValue: 100, Self.item1.rawValue: 130])
        let after = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(labels: ["", ""]), table: swapped, previous: before.observation, now: Self.at(50))
        #expect(after.refusal == .settling)
        #expect(after.keys.isEmpty)
        let again = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(labels: ["", ""]), table: swapped, previous: after.observation, now: Self.at(300))
        #expect(again.refusal == .settling)
        let stood = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(labels: ["", ""]), table: swapped, previous: again.observation, now: Self.at(600))
        #expect(stood.refusal == nil)
        #expect(stood.keys == [2: Self.item1, 1: Self.item0])
    }

    /// Council round 3, 3: the old check refused whenever a frame or label changed at all.
    @Test func aNeighboursWidthChangeOrALiveLabelDoesntRefuse() {
        let exact = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let seen = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(labels: ["51%", "CPU"]), table: exact, previous: nil, now: Self.at(0))
        #expect(seen.refusal == nil)
        // A live label changes its value: same frames, same pairing, at once.
        let relabeled = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(labels: ["52%", "CPU"]), table: exact, previous: seen.observation, now: Self.at(100))
        #expect(relabeled.refusal == nil)
        // The Clock grows 7 pt: A's items shift left by 7, so the values are no longer the drawn distances, and the
        // order they agree on has stood since the first read.
        let shifted = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(x: [863, 833], labels: ["53%", "GPU"], clockWidth: 107), table: exact,
                                           previous: relabeled.observation, now: Self.at(600))
        #expect(shifted.refusal == nil)
        #expect(shifted.keys == [2: Self.item0, 1: Self.item1])
    }

    /// Council round 3, 3 (Neon 1.4): one drawn item and one key have one pairing.
    @Test func aOneItemAppPairsAtOnce() {
        let only = ItemKey("status:com.example.a::Item-0")
        let table = Self.table([only.rawValue: 400, "status:com.example.c::C": 410])
        var snapshot = Self.snapshot(pids: [10], x: [870])
        snapshot.items.append(DrawnItem(kind: .statusItem, frame: CGRect(x: 810, y: 0, width: 30, height: 24), ownerPID: 30, bundleID: "com.example.c",
                                        bundlePath: "/Applications/C.app", childIndex: 9))
        let first = UnnamedItems.mapping(at: Self.a, snapshot: snapshot, table: table, previous: nil, now: Self.at(0))
        #expect(first.refusal == nil, "neither the values (not the drawn distance), C's order nor a first sighting refuse it")
        #expect(first.keys == [1: only])
        #expect(UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(pids: [10], overflowAt: 900, x: [870]), table: table).refusal == .inOverflow)
    }

    /// Council round 3, 5: two unrelated one-item apps tied or out of order refused every unnamed edit.
    @Test func unrelatedAppsOutOfOrderDontRefuse() {
        var snapshot = Self.snapshot()
        for (index, (bundle, left)) in [("com.example.c", 800.0), ("com.example.d", 770.0)].enumerated() {
            snapshot.items.append(DrawnItem(kind: .statusItem, frame: CGRect(x: left, y: 0, width: 30, height: 24), ownerPID: Int32(30 + index),
                                            bundleID: bundle, bundlePath: "/Applications/\(bundle).app", childIndex: 9 + index))
        }
        for (c, d) in [(300.0, 300.0), (300.0, 280.0)] {
            let table = Self.table([Self.item0.rawValue: 240, Self.item1.rawValue: 238, "status:com.example.c::C": c, "status:com.example.d::D": d])
            #expect(UnnamedItems.mapping(at: Self.a, snapshot: snapshot, table: table).refusal == nil)
        }
        // A neighbour of the app's own keys out of order still refuses.
        let table = Self.table([Self.item0.rawValue: 240, Self.item1.rawValue: 238, "status:com.example.c::C": 239, "status:com.example.d::D": 320])
        #expect(UnnamedItems.mapping(at: Self.a, snapshot: snapshot, table: table).refusal == .orderMismatch)
    }

    /// Council round 3, 9: a hidden app's keys refused as a count mismatch.
    @Test func anAppThatDrawsNothingIsNotDrawn() {
        let table = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let bare = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [Self.snapshot().items[0]])
        #expect(UnnamedItems.mapping(at: Self.a, snapshot: bare, table: table).refusal == .notDrawn)
    }

    /// Council round 2, 4 and round 3, 4: a new table order seen against a bar read before it was laid out pairs
    /// by rank as the old bar draws them, which may be the wrong way round, so it waits.
    @Test func aNewTableOrderAgainstAnOlderBarWaits() {
        let exact = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let seen = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: exact, previous: nil, now: Self.at(0))
        let swapped = Self.table([Self.item0.rawValue: 100, Self.item1.rawValue: 130])
        let stale = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: swapped, previous: seen.observation, now: Self.at(5000))
        #expect(stale.refusal == .settling)
    }

    /// Council round 4, 4: the global child index shifts when an unrelated item appears, which looked like a swap.
    @Test func anUnrelatedItemShiftingTheChildIndexesIsNoSwap() {
        let exact = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let seen = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: exact, previous: nil, now: Self.at(0))
        #expect(seen.refusal == nil)
        // Another app's item appears first among MenuBarAgent's children: A's items are children 2 and 3 now.
        var shifted = Self.snapshot()
        for index in shifted.items.indices where shifted.items[index].kind == .statusItem { shifted.items[index].childIndex += 1 }
        shifted.items.append(DrawnItem(kind: .statusItem, frame: CGRect(x: 700, y: 0, width: 30, height: 24), ownerPID: 50, bundleID: "com.example.new",
                                       bundlePath: "/Applications/New.app", childIndex: 1))
        let after = UnnamedItems.mapping(at: Self.a, snapshot: shifted, table: exact, previous: seen.observation, now: Self.at(100))
        #expect(after.refusal == nil)
        #expect(after.keys == [3: Self.item0, 2: Self.item1])
    }

    /// Seen live (round 4): MenuBarAgent reorders an app's children relative to each other when another app's item
    /// comes or goes, with nothing moving. That is no change: the pairing follows the drawn places.
    @Test func childrenReorderedWithoutMovingAreNoChange() {
        let exact = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let seen = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: exact, previous: nil, now: Self.at(0))
        #expect(seen.keys == [2: Self.item0, 1: Self.item1])
        // The left item (child 2) becomes child 5 and the right one (child 1) child 7: their order among A's children flips.
        var reordered = Self.snapshot()
        for index in reordered.items.indices where reordered.items[index].kind == .statusItem {
            reordered.items[index].childIndex = reordered.items[index].frame.minX < 850 ? 5 : 7
        }
        let after = UnnamedItems.mapping(at: Self.a, snapshot: reordered, table: exact, previous: seen.observation, now: Self.at(100))
        #expect(after.refusal == nil)
        #expect(after.keys == [5: Self.item0, 7: Self.item1])
    }

    @Test func zeroWidthFramesAreNeverOnePlace() {
        #expect(!UnnamedItems.isSamePlace(CGRect(x: 10, y: 0, width: 0, height: 24), CGRect(x: 10, y: 0, width: 0, height: 24)))
        #expect(UnnamedItems.isSamePlace(CGRect(x: 10, y: 0, width: 24, height: 24), CGRect(x: 10, y: 2, width: 24, height: 20)))
    }

    @Test func tiedValuesRefuse() {
        let table = Self.table([Self.item0.rawValue: 100, Self.item1.rawValue: 100])
        #expect(UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table).refusal == .orderMismatch)
    }

    @Test func twoProcessesAtOneLocationRefuse() {
        let table = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        #expect(UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(pids: [10, 11]), table: table).refusal == .sharedLocation)
    }

    /// A relaunch can renumber the items, so the first read after one refuses; the next read agrees with it.
    @Test func anotherProcessThanAtThePreviousReadRefusesOnce() {
        let table = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100])
        let before = UnnamedItems.Observation(ownerPID: 9, drawnCount: 2, keyOrder: [Self.item0, Self.item1], since: Self.at(0))
        let relaunched = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table, previous: before, now: Self.at(1000))
        #expect(relaunched.refusal == .renumbered)
        #expect(relaunched.observation?.ownerPID == 10 && relaunched.observation?.drawnCount == 2)
        let next = UnnamedItems.mapping(at: Self.a, snapshot: Self.snapshot(), table: table, previous: relaunched.observation, now: Self.at(1100))
        #expect(next.refusal == nil)
    }

    @Test func everyAppLocationGetsAMapping() {
        let table = Self.table([Self.item0.rawValue: 130, Self.item1.rawValue: 100, "status:b::Item-0": 300, "status:c::named": 320])
        #expect(UnnamedItems.locationsNeedingMapping(in: table) == [Self.a, "b", "c"])
    }

    /// Chrome is keyed by its executable name with one Item-N key; its AX title is another name.
    @Test func aSingleUnnamedItemAtTheExecutableNameMaps() {
        let chrome = ItemKey("status:Google Chrome::Item-0")
        let table = Self.table([chrome.rawValue: 100])
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            DrawnItem(kind: .systemItem, frame: CGRect(x: 900, y: 0, width: 100, height: 24), ownerPID: 1, childIndex: 0),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 870, y: 0, width: 30, height: 24), ownerPID: 20, bundleID: "com.google.Chrome",
                      bundlePath: "/Applications/Google Chrome.app", executableName: "Google Chrome", label: "Google Chrome", childIndex: 1),
        ])
        #expect(UnnamedItems.mapping(at: "Google Chrome", snapshot: snapshot, table: table).keys == [1: chrome])
        #expect(UnnamedItems.mapping(at: "com.google.Chrome", snapshot: snapshot, table: table).refusal == .countMismatch(drawn: 1, keys: 0))
    }

    @Test func batchMappingsMatchPerLocationMappingsOnRecordedFixture() throws {
        let snapshot = try FixtureData.snapshot()
        let table = try FixtureData.table()
        let now = Self.at(1_000)
        let batch = UnnamedItems.mappings(snapshot: snapshot, table: table, previous: [:], now: now)
        let locations = UnnamedItems.locationsNeedingMapping(in: table)
        #expect(Set(batch.keys) == locations)
        for location in locations {
            let single = UnnamedItems.mapping(at: location, snapshot: snapshot, table: table, previous: nil, now: now)
            #expect(batch[location] == single, "mismatch at \(location)")
        }
    }

    @Test func batchMappingsMatchPerLocationMappingsAcrossMixedOutcomes() {
        let clock = DrawnItem(kind: .systemItem, frame: CGRect(x: 900, y: 0, width: 100, height: 24), ownerPID: 1,
                              identifier: "com.apple.menuextra.clock", childIndex: 0)
        let exact0 = DrawnItem(kind: .statusItem, frame: CGRect(x: 870, y: 0, width: 30, height: 24), ownerPID: 10,
                               bundleID: "com.example.exact", bundlePath: "/Applications/Exact.app", childIndex: 1)
        let exact1 = DrawnItem(kind: .statusItem, frame: CGRect(x: 840, y: 0, width: 30, height: 24), ownerPID: 10,
                               bundleID: "com.example.exact", bundlePath: "/Applications/Exact.app", childIndex: 2)
        let unnorm0 = DrawnItem(kind: .statusItem, frame: CGRect(x: 810, y: 0, width: 30, height: 24), ownerPID: 11,
                                bundleID: "com.example.unnorm", bundlePath: "/Applications/Unnorm.app", childIndex: 3)
        let unnorm1 = DrawnItem(kind: .statusItem, frame: CGRect(x: 780, y: 0, width: 30, height: 24), ownerPID: 11,
                                bundleID: "com.example.unnorm", bundlePath: "/Applications/Unnorm.app", childIndex: 4)
        let singleApp = DrawnItem(kind: .statusItem, frame: CGRect(x: 750, y: 0, width: 30, height: 24), ownerPID: 12,
                                  bundleID: "com.example.one", bundlePath: "/Applications/One.app", childIndex: 5)
        let shared0 = DrawnItem(kind: .statusItem, frame: CGRect(x: 720, y: 0, width: 30, height: 24), ownerPID: 13,
                                bundlePath: "/tmp/a/Tool.app", executableName: "Tool", childIndex: 6)
        let shared1 = DrawnItem(kind: .statusItem, frame: CGRect(x: 690, y: 0, width: 30, height: 24), ownerPID: 14,
                                bundlePath: "/tmp/b/Tool.app", executableName: "Tool", childIndex: 7)
        let chevron = DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 650, y: 0, width: 18, height: 24), ownerPID: 1,
                                identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 8)
        let folded = DrawnItem(kind: .statusItem, frame: CGRect(x: 610, y: 0, width: 30, height: 24), ownerPID: 15,
                               bundleID: "com.example.ovf", bundlePath: "/Applications/Ovf.app", childIndex: 9)
        let snapshot = MenuBarSnapshot(
            agentPID: 1,
            barFrame: CGRect(x: 0, y: 0, width: 1000, height: 24),
            items: [clock, exact0, exact1, unnorm0, unnorm1, singleApp, shared0, shared1, chevron, folded]
        )
        let table = Self.table([
            "status:com.example.exact::Item-0": 130,
            "status:com.example.exact::Item-1": 100,
            "status:com.example.unnorm::Item-0": 260,
            "status:com.example.unnorm::Item-1": 240,
            "status:com.example.one::Item-0": 300,
            "status:Tool::Item-0": 350,
            "status:Tool::Item-1": 380,
            "status:com.example.ovf::Item-0": 420,
            "status:com.example.absent::Item-0": 500,
        ])
        let previous: [String: UnnamedItems.Observation] = [
            "com.example.unnorm": UnnamedItems.Observation(
                ownerPID: 11,
                drawnCount: 2,
                keyOrder: [ItemKey("status:com.example.unnorm::Item-0"), ItemKey("status:com.example.unnorm::Item-1")],
                since: Self.at(0)
            ),
            "com.example.exact": UnnamedItems.Observation(
                ownerPID: 99,
                drawnCount: 2,
                keyOrder: [ItemKey("status:com.example.exact::Item-0"), ItemKey("status:com.example.exact::Item-1")],
                since: Self.at(0)
            ),
        ]
        let now = Self.at(800)
        let batch = UnnamedItems.mappings(snapshot: snapshot, table: table, previous: previous, now: now)
        let locations = UnnamedItems.locationsNeedingMapping(in: table)
        #expect(Set(batch.keys) == locations)
        for location in locations {
            let single = UnnamedItems.mapping(at: location, snapshot: snapshot, table: table, previous: previous[location], now: now)
            #expect(batch[location] == single, "mismatch at \(location)")
        }
        #expect(batch["com.example.exact"]?.refusal == .renumbered)
        #expect(batch["com.example.unnorm"]?.refusal == nil)
        #expect(batch["com.example.one"]?.refusal == nil)
        #expect(batch["Tool"]?.refusal == .sharedLocation)
        #expect(batch["com.example.ovf"]?.refusal == .inOverflow)
        #expect(batch["com.example.absent"]?.refusal == .notDrawn)
    }
}
