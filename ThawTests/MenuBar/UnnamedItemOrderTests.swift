//
//  UnnamedItemOrderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Synchronization
import Testing
@testable import Thaw

/// An app's unnamed items, known in Layout by their AX titles (B0, B1) and in the table as Item-0 and Item-1,
/// are written when the bar pairs them with their keys for certain, and refused, with Layout told why,
/// otherwise (ADR 0014, Inventory and identity).
@MainActor
@Suite(.serialized)
struct UnnamedItemOrderTests {
    static let item0 = "status:com.example.b::Item-0"
    static let item1 = "status:com.example.b::Item-1"
    nonisolated static let bPID: Int32 = 999_318
    nonisolated static let wPID: Int32 = 999_313
    nonisolated static let oPID: Int32 = 999_314
    nonisolated static let cPID: Int32 = 999_315

    /// The Clock (200 pt) at the trailing edge, B1 and B0 left of it, then W: each drawn at the distance its
    /// key says (B1 200, B0 224, W 248) unless values say otherwise.
    static let laidOut: [String: Double] = ["module:Clock": 0, item1: 200, item0: 224, "status:com.example.w::W": 248]

    @Test("Swapping B's two unnamed items from Layout writes the one the user moved, under its Item-N key")
    func certainPairingIsWritten() throws {
        let (store, preferences, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let written = step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock])
        #expect(written == [Self.item0])
        let landed = try #require(value(Self.item0, in: preferences))
        #expect(landed > 0 && landed < 200, "right of B1 (200), left of the Clock; landed at \(landed)")
        #expect(value(Self.item1, in: preferences) == 200)
    }

    @Test("Under drift correction, when the bar pairs a sibling to the moved item's planned key, nothing is written (S4)")
    func driftSiblingTakesThePlannedKey() throws {
        let (store, preferences, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        // The pass prepared B0 as Item-1. The bar now pairs B0 with Item-0 and B1, its sibling, with Item-1, the
        // scoped key; the order asks for Item-1 to move left of W.
        let table = try #require(store.readTable())
        #expect(store.resolve(b0, in: table, peers: [w, b0, b1, clock]) == ItemKey(Self.item0))
        var scope = DriftCorrectionScope.Scope(identifiers: [b0.canonicalIdentifier], keys: [Self.item1])
        scope.plan = [b0.canonicalIdentifier: .init(
            key: Self.item1, owner: Self.bPID, anchor: .init(identifier: w.canonicalIdentifier, isBefore: true), agreedValue: 260
        )]
        scope.agreeing = Set([w, b0, b1, clock].map(\.canonicalIdentifier))
        let written = DriftCorrectionScope.$current.withValue(scope) {
            PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }) {
                store.applyOrder(desiredOrder: [b1, w, b0, clock].map(\.uniqueIdentifier), liveItems: [w, b0, b1, clock], experimentalSystemItemHiding: false)
            }
        }
        #expect(written.isEmpty, "wrote \(written)")
        #expect(value(Self.item1, in: preferences) == 200)
    }

    @Test("Under a swap's landing the allowlist is the write's own pairing: a key that passed to the sibling stays exact")
    func landingAllowsOnlyTheWritesOwnPairing() throws {
        // B1 arrives. B's keys were renumbered since the laid-out read: Item-1 now holds B0's place (224) and Item-0 B1's
        // (200), so the bar pairs B1 with Item-0 and its sibling B0 with Item-1, the key B1 had.
        var table = Self.laidOut
        table[Self.item0] = 200
        table[Self.item1] = 224
        for perItem in [false, true] {
            let (store, preferences, directory) = make(table)
            defer { try? FileManager.default.removeItem(at: directory) }
            let (w, b0, b1, clock) = items()
            let live = [w, b0, b1, clock]
            #expect(store.resolve(b1, in: try #require(store.readTable()), peers: live) == ItemKey(Self.item0))
            // A write asking for B0, the sibling, to go left of W: Item-1 isn't the arriving item's key now.
            let written = SwapWriteScope.$active.withValue(true) {
                SwapWriteScope.$arriving.withValue([b1.canonicalIdentifier]) {
                    ExplicitLayoutEdit.perform {
                        EditScope.$moved.withValue([b0.canonicalIdentifier, b1.canonicalIdentifier]) {
                            PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }) {
                                perItem
                                    ? (store.move(item: b0, to: .leftOfItem(w), liveItems: live, experimentalSystemItemHiding: false) ? ["moved"] : [])
                                    : store.applyOrder(desiredOrder: [b0, w, b1, clock].map(\.uniqueIdentifier), liveItems: live, experimentalSystemItemHiding: false)
                            }
                        }
                    }
                }
            }
            #expect(written.isEmpty, "\(perItem ? "per-item" : "batch"): wrote \(written)")
            #expect(value(Self.item1, in: preferences) == 224, "the sibling's key is exactly as it was")
            #expect(value(Self.item0, in: preferences) == 200 && value("status:com.example.w::W", in: preferences) == 248)
        }
    }

    @Test("A title that reads as another unnamed key's name is paired by the bar, not by the name")
    func pairingOutranksATitleThatReadsItemN() throws {
        let (store, _, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Unlabeled items take Thaw's own Item-k titles, which needn't be MenuBarAgent's creation order.
        let left = app("b", "Item-1", x: 1352, pid: Self.bPID), right = app("b", "Item-0", x: 1376, pid: Self.bPID)
        let table = try #require(store.readTable())
        #expect(store.resolve(left, in: table, peers: [left, right]) == ItemKey(Self.item0))
        #expect(store.resolve(right, in: table, peers: [left, right]) == ItemKey(Self.item1))
    }

    @Test("A table the bar doesn't show (W valued between B's keys, drawn left of them) refuses the edit, and Layout says why")
    func unsettledTableIsRefusedWithAReason() throws {
        var table = Self.laidOut
        table["status:com.example.w::W"] = 210
        table[Self.item0] = 230
        let (store, preferences, directory) = make(table)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let refusals = Refusals()
        let written = step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock])
        #expect(written.isEmpty)
        #expect(value(Self.item0, in: preferences) == 230)
        #expect(refusals.messages.count == 1)
        #expect(refusals.messages.first?.contains("doesn’t match where the menu bar draws them") == true)
    }

    @Test("An app that relaunched since the last read refuses once, then writes")
    func relaunchRefusesOnce() throws {
        let (store, preferences, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        store.unnamed.observations["com.example.b"] = UnnamedItems.Observation(
            ownerPID: 999, drawnCount: 2, keyOrder: [ItemKey(Self.item0), ItemKey(Self.item1)], since: .now - .seconds(5)
        )
        let (w, b0, b1, clock) = items()
        let refusals = Refusals()
        #expect(step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock]).isEmpty)
        #expect(refusals.messages.first?.contains("restarted") == true)
        store.invalidateSnapshot()
        store.unnamed.cache = nil
        #expect(step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock]) == [Self.item0])
        #expect((value(Self.item0, in: preferences) ?? 300) < 200)
    }

    /// Council round 1, 4 and rounds 3 and 4, 4 and 2: a first sighting waits for the order to stand. The store
    /// doesn't sleep: it leaves the deadline, and its caller sleeps and runs the edit once more on a fresh walk.
    @Test("Values MenuBarAgent didn't rewrite to the drawn distances pair once the order has stood, after the caller's one wait")
    func unnormalizedValuesInTheBarsOrderPair() async throws {
        // As seen live: B at 240 and 238 between W at 260 and the Clock, drawn at distances 248 and 224.
        let (store, preferences, directory) = make(["module:Clock": 0, Self.item1: 238, Self.item0: 240, "status:com.example.w::W": 260])
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let refusals = Refusals()
        let start = ContinuousClock.now
        #expect(step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock]).isEmpty)
        #expect(start.duration(to: .now) < .milliseconds(200), "the store itself never waits")
        let deadline = try #require(store.takeSettleDeadline())
        #expect(store.takeSettleDeadline() == nil, "taken once")
        try await Task.sleep(until: deadline, clock: .continuous)
        #expect(step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock]) == [Self.item0])
        #expect((value(Self.item0, in: preferences) ?? 300) < 238)
        #expect(refusals.messages.isEmpty, "Layout isn't told of the refusal the wait resolved")
    }

    /// Council round 3, 4: a profile apply (no item named as moved) right after an app's order changed refused,
    /// even with values that are the drawn distances.
    @Test("A profile apply right after an order change writes after one wait")
    func profileApplyAfterAnOrderChangeWaitsOnce() async throws {
        let (store, preferences, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        // The last read saw B's keys the other way round, long ago; the bar now draws the table's order.
        store.unnamed.observations["com.example.b"] = UnnamedItems.Observation(
            ownerPID: Self.bPID, drawnCount: 2, keyOrder: [ItemKey(Self.item1), ItemKey(Self.item0)], since: .now - .seconds(60)
        )
        let (w, b0, b1, clock) = items()
        let apply = {
            ExplicitLayoutEdit.perform {
                PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }) {
                    store.applyOrder(desiredOrder: [w, b1, b0, clock].map(\.uniqueIdentifier), liveItems: [w, b0, b1, clock], experimentalSystemItemHiding: false)
                }
            }
        }
        #expect(apply().isEmpty)
        let deadline = try #require(store.takeSettleDeadline())
        try await Task.sleep(until: deadline, clock: .continuous)
        #expect(!apply().isEmpty)
        #expect((value(Self.item0, in: preferences) ?? 300) < 200)
    }

    /// Seen live (round 4): a profile switch names as moved only what the record changed, so an app whose items
    /// swapped on the bar wasn't a target and was never waited for. A profile switch's targets are its whole order.
    @Test("A profile switch waits for any app in its order, whatever its moved set names")
    func aProfileSwitchTargetsItsWholeOrder() throws {
        let (store, _, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        store.unnamed.observations["com.example.b"] = UnnamedItems.Observation(
            ownerPID: Self.bPID, drawnCount: 2, keyOrder: [ItemKey(Self.item1), ItemKey(Self.item0)], since: .now - .seconds(60)
        )
        let (w, b0, b1, clock) = items()
        _ = ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue([MenuBarItemTag.canonicalPersistentIdentifier(w.uniqueIdentifier)]) {
                ProfileOrderScope.$apple.withValue(AppleScope(owned: [], listed: [])) {
                    PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }) {
                        store.applyOrder(desiredOrder: [w, b1, b0, clock].map(\.uniqueIdentifier), liveItems: [w, b0, b1, clock], experimentalSystemItemHiding: false)
                    }
                }
            }
        }
        #expect(store.takeSettleDeadline() != nil)
    }

    /// Seen live (round 4): MenuBarAgent renumbers an app's children, flipping their order, when an unrelated app's
    /// item comes or goes. With nothing moved, the next edit writes.
    @Test("An unrelated app coming and going, which reorders B's children, causes no refusal")
    func reorderedChildrenCauseNoRefusal() throws {
        let (store, preferences, directory) = make(Self.laidOut, bar: Bar(reorderedAfterReads: 1))
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        // An edit reads the bar once (B0 child 1, B1 child 2) and moves nothing of B.
        #expect(store.beginEdit())
        #expect(store.resolve(b0, in: try #require(store.readTable()), peers: [b0, b1]) == ItemKey(Self.item0))
        store.endEdit()
        // Later reads: B0 is child 6 and B1 child 5, at the same places.
        let refusals = Refusals()
        #expect(step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock]) == [Self.item0])
        #expect((value(Self.item0, in: preferences) ?? 300) < 200)
        #expect(refusals.messages.isEmpty)
    }

    /// Council round 4 (the lead's decision after the live finding): an edit whose targets include an app known only
    /// by position pairs from a list walked just before it.
    @Test("An edit of an Item-N app asks for a fresh walk first; one of named items doesn't")
    func itemNEditsAskForAFreshWalk() throws {
        let (store, _, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, _, clock) = items()
        #expect(store.needsFreshWalk(for: [b0]))
        #expect(store.needsFreshWalk(for: [w, b0]))
        #expect(!store.needsFreshWalk(for: [w, clock]))
    }

    /// Council round 4, 2: a target that refused only as settling asks for the wait even when other items wrote,
    /// and an edit whose targets don't include the settling app doesn't wait for it.
    @Test("Only the edit's targets ask for the wait, whatever else wrote")
    func onlyTargetsWait() throws {
        let unnormalized: [String: Double] = ["module:Clock": 0, Self.item1: 238, Self.item0: 240, "status:com.example.w::W": 260]
        let (store, _, directory) = make(unnormalized)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        // W and B0 moved: B is settling, so the edit asks for the wait.
        _ = step([w, b0], store: store, order: [b1, b0, w, clock], live: [w, b0, b1, clock])
        #expect(store.takeSettleDeadline() != nil)
        let (quiet, _, quietDirectory) = make(unnormalized)
        defer { try? FileManager.default.removeItem(at: quietDirectory) }
        // Only W moved, beside the settling B: no wait.
        _ = step([w], store: quiet, order: [b0, b1, w, clock], live: [w, b0, b1, clock])
        #expect(quiet.takeSettleDeadline() == nil)
    }

    /// Council round 3, 4: the trace's resolve, a moment before the edit, cached a bar read the edit then reused.
    @Test("A read cached before the edit (the trace's) doesn't decide the edit's pairing")
    func theEditReadsTheBarAfresh() throws {
        let (store, preferences, directory) = make(Self.laidOut, bar: Bar(bAbsentReads: 1))
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let table = try #require(store.readTable())
        // The trace resolves on a read taken while B wasn't drawn yet.
        #expect(store.resolveKey(for: b0, existingKeys: table.keys.map(\.rawValue), positions: [:], liveItems: [w, b0, b1, clock]) != Self.item0)
        #expect(step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock]) == [Self.item0])
        #expect((value(Self.item0, in: preferences) ?? 300) < 200)
    }

    /// Council round 2, 4 (asked again in round 3): a new table order against a bar read before it.
    @Test("A new table order seen against an older cached bar isn't paired")
    func aNewTableOrderAgainstTheCachedBarWaits() throws {
        let (store, preferences, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (_, b0, b1, _) = items()
        let table = try #require(store.readTable())
        // Only an edit records what it saw (council round 4, 1).
        #expect(store.beginEdit())
        #expect(store.resolve(b0, in: table, peers: [b0, b1]) == ItemKey(Self.item0))
        store.endEdit()
        // MenuBarAgent swaps B's values; the bar still shows the old layout.
        var swapped = Self.laidOut
        swapped[Self.item0] = 200
        swapped[Self.item1] = 224
        preferences.externalWrite(.dictionary(swapped.mapValues(PlistValue.real)), forKey: PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))
        let newTable = try #require(store.readTable())
        #expect(store.beginEdit())
        #expect(store.resolve(b0, in: newTable, peers: [b0, b1]) == nil)
        #expect(store.unnamed.cache?.mappings["com.example.b"]?.refusal == .settling)
        store.endEdit()
    }

    /// Council round 4, 3: an order whose app's pairing fails under the lock is refused whole, with no retry (only
    /// settling is retried); the user's next edit pairs from a fresh walk.
    @Test("An order whose app relaunched under the lock writes nothing")
    func anOrderRefusesWholeWhenAPairingFails() throws {
        let (store, preferences, directory) = make(Self.laidOut, bar: Bar(afterReads: 1, relaunchedPID: 999))
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        // W moves right of B; B relaunches between the plan's read and the write.
        #expect(step(w, store: store, order: [b0, b1, w, clock], live: [w, b0, b1, clock]).isEmpty)
        #expect(value("status:com.example.w::W", in: preferences) == 248)
        #expect(value(Self.item0, in: preferences) == 224 && value(Self.item1, in: preferences) == 200)
    }

    /// Council round 4, 1: a read-only resolve (a trace, a stored-order check) a moment before an edit recorded what
    /// it saw, so the edit no longer saw the relaunch or the swap.
    @Test("A read-only resolve right after a relaunch doesn't use up the edit's check")
    func readOnlyResolvesRecordNothing() throws {
        let (w, b0, b1, clock) = items()
        let previous = UnnamedItems.Observation(
            ownerPID: 999, drawnCount: 2, keyOrder: [ItemKey(Self.item0), ItemKey(Self.item1)], since: .now - .seconds(5)
        )
        let (store, preferences, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        store.unnamed.observations["com.example.b"] = previous
        let table = try #require(store.readTable())
        _ = store.resolveKey(for: b0, existingKeys: table.keys.map(\.rawValue), positions: [:], liveItems: [w, b0, b1, clock])
        #expect(store.unnamed.observations["com.example.b"] == previous)
        #expect(step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock]).isEmpty)
        #expect(value(Self.item0, in: preferences) == 224)
    }

    /// Settlement check on #30: the retry (SettleRetryScope) can't read the bar, so it tells Layout why the first
    /// attempt refused.
    @Test("A retry that can't read the bar tells Layout what the first attempt refused")
    func retryWithoutABarReadTellsTheFirstRefusals() throws {
        let unnormalized: [String: Double] = ["module:Clock": 0, Self.item1: 238, Self.item0: 240, "status:com.example.w::W": 260]
        let bar = Bar()
        let (store, _, directory) = make(unnormalized, bar: bar)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let refusals = Refusals()
        _ = step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock])
        #expect(store.takeSettleDeadline() != nil)
        #expect(refusals.messages.isEmpty)
        bar.failsReads = true
        let retried = SettleRetryScope.$isRetry.withValue(true) {
            step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock])
        }
        #expect(retried.isEmpty)
        #expect(refusals.messages == [MechanismPositionStore.explanation(for: .settling)])
    }

    /// Seen after round 5 (SmallReadsTests): a caller holding its own reading of the table (StoredWeights) got no key
    /// when the store couldn't read the table itself. That reading answers; zeros never do.
    @Test("Without a table of its own, resolveKey answers from the caller's keys and values, never from zeros")
    func resolveKeyUsesTheCallersReading() {
        let table = MechanismPositionStore.table(keys: ["status:a::A", "status:b::B"], positions: ["status:a::A": 120])
        #expect(table.raw.count == 1)
        #expect(table[ItemKey("status:a::A")] == 120)
        #expect(MechanismPositionStore.table(keys: ["status:a::A"], positions: [:]).raw.isEmpty)
    }

    /// Council round 5, 3: a deadline an edit left was taken by a later, unrelated edit, which then ran twice; and the
    /// first attempt's refusals were lost when no retry ran.
    @Test("A deadline is never taken by another edit, and a retry that doesn't run still says why the first attempt refused")
    func retryStateStaysWithItsEdit() throws {
        let unnormalized: [String: Double] = ["module:Clock": 0, Self.item1: 238, Self.item0: 240, "status:com.example.w::W": 260]
        let (store, _, directory) = make(unnormalized)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let refusals = Refusals()
        // Edit A refuses B as settling and leaves a deadline its caller never takes.
        _ = step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock])
        #expect(refusals.messages.isEmpty, "kept for the retry")
        // Edit B, of W alone, starts clean: it has no deadline of its own, and none of A's.
        _ = step([w], store: store, order: [b0, b1, w, clock], live: [w, b0, b1, clock])
        #expect(store.takeSettleDeadline() == nil)
        // A retry that never runs (its sleep was cancelled, or the bar couldn't be walked) ends, and Layout hears why.
        let (other, _, otherDirectory) = make(unnormalized)
        defer { try? FileManager.default.removeItem(at: otherDirectory) }
        let told = Refusals()
        _ = step(b0, store: other, order: [w, b1, b0, clock], live: [w, b0, b1, clock])
        #expect(other.takeSettleDeadline() != nil)
        #expect(told.messages.isEmpty)
        other.endRetry()
        #expect(told.messages.count == 1)
        other.endRetry()
        #expect(told.messages.count == 1, "told once")
    }

    /// Council round 5, 2: resolve pairs by position whenever no key matches the item's title, named keys included.
    @Test("An app with named keys whose titles read as none of them is paired by position and needs a fresh walk")
    func namedKeysWithUnreadableTitlesNeedAWalk() throws {
        let (store, _, directory) = make(["module:Clock": 0, "status:com.example.n::Alpha": 230, "status:com.example.n::Beta": 220])
        defer { try? FileManager.default.removeItem(at: directory) }
        // The store finds an item's location from the running app at its PID, and only without one from its bundle
        // identifier. At PID 400 one CI runner had an app, so the item was placed at that app's location; no process
        // has a PID above macOS's 99,999.
        let pid: Int32 = 999_400
        let unreadable = app("n", "", x: 1352, pid: pid)
        let readable = app("n", "Alpha", x: 1352, pid: pid)
        let table = try #require(store.readTable())
        #expect(MechanismPositionStore.pairsByPosition(unreadable, in: table))
        #expect(store.needsFreshWalk(for: [unreadable]))
        #expect(!MechanismPositionStore.pairsByPosition(readable, in: table))
        #expect(!store.needsFreshWalk(for: [readable]))
    }

    @Test("An app that relaunched between the read and the write isn't written")
    func relaunchBeforeTheWriteIsRefused() throws {
        let (store, preferences, directory) = make(Self.laidOut, bar: Bar(bPIDs: [Self.bPID, Self.bPID], afterReads: 1, relaunchedPID: 999))
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        #expect(step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock]).isEmpty)
        #expect(value(Self.item0, in: preferences) == 224)
    }

    /// Council round 1, 2: with an exact pairing, an item whose drawn child wasn't found fell back to Thaw's own
    /// Item-N title, which follows the app's tree; and a midpoint inside a frame took the neighbour's child.
    @Test("Once an app's keys pair, an item whose child isn't found by nesting has no key, whatever its title reads")
    func pairingOrNothing() throws {
        let (store, _, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = try #require(store.readTable())
        // Bounds lagging half a slot right: the middle sits in B1's child (1376-1400), the title reads Item-1.
        let lagging = app("b", "Item-1", x: 1366, pid: Self.bPID)
        let other = app("b", "Item-0", x: 1400, pid: Self.bPID)
        #expect(store.resolve(lagging, in: table, peers: [lagging, other]) == nil)
        #expect(store.resolve(other, in: table, peers: [lagging, other]) == nil)
    }

    /// Council round 1, 3: the re-check under the lock looked at the latest cached pairing, which a newer read had
    /// refused with no keys, and never compared the table read under the lock.
    @Test("Under the lock, a relaunch the newest read saw, or a reordered table, refuses a paired key")
    func lockedCheckUsesThePairingTheKeyCameFrom() throws {
        let bar = Bar(afterReads: 1, relaunchedPID: 999)
        let (store, _, directory) = make(Self.laidOut, bar: bar)
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = try #require(store.readTable())
        let (_, b0, b1, _) = items()
        // Captured when the plan chose the key, as an edit does.
        #expect(store.beginEdit())
        #expect(store.resolve(b0, in: table, peers: [b0, b1]) == ItemKey(Self.item0))
        let stamps = store.unnamed.stamps(for: [ItemKey(Self.item0)])
        store.endEdit()
        // A newer read sees the relaunch and refuses the app's pairing; the plan's own record still counts.
        store.invalidateSnapshot()
        #expect(store.resolve(b0, in: table, peers: [b0, b1]) == nil)
        #expect(throws: MechanismPositionStore.UnnamedItemsRenumbered.self) { try store.requireUnrenumbered(stamps, in: table) }

        let (steady, _, steadyDirectory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: steadyDirectory) }
        #expect(steady.beginEdit())
        #expect(steady.resolve(b0, in: table, peers: [b0, b1]) == ItemKey(Self.item0))
        let steadyStamps = steady.unnamed.stamps(for: [ItemKey(Self.item0)])
        steady.endEdit()
        #expect(throws: Never.self) { try steady.requireUnrenumbered(steadyStamps, in: table) }
        let reordered = table.applying([
            PositionChange(key: ItemKey(Self.item0), from: 224, to: 199), PositionChange(key: ItemKey(Self.item1), from: 200, to: 230),
        ])
        steady.unnamed.lockedBar = nil
        #expect(throws: MechanismPositionStore.UnnamedItemsRenumbered.self) { try steady.requireUnrenumbered(steadyStamps, in: reordered) }
        // Two keys of one app paired under different reads are refused whatever the bar says.
        var split = steadyStamps
        split[ItemKey(Self.item1)] = steadyStamps.values.first.map { stamp in
            var other = stamp
            other.ownerPID = 1234
            return other
        }
        #expect(throws: MechanismPositionStore.UnnamedItemsRenumbered.self) { try steady.requireUnrenumbered(split, in: table) }
    }

    /// Council round 1, 7: a one-item app's named key, resolved by name, was checked as though paired.
    @Test("A key resolved by name isn't checked again under the lock")
    func namedKeysAreNotRechecked() throws {
        let (store, _, directory) = make(Self.laidOut, bar: Bar(afterReads: 1, relaunchedW: 998))
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = try #require(store.readTable())
        let (w, _, _, _) = items()
        #expect(store.resolve(w, in: table, peers: [w]) == ItemKey("status:com.example.w::W"))
        let stamps = store.unnamed.stamps(for: [ItemKey("status:com.example.w::W")])
        #expect(stamps.isEmpty)
        #expect(throws: Never.self) { try store.requireUnrenumbered(stamps, in: table) }
    }

    @Test("A cluster move checks its paired keys under the lock too")
    func clusterMoveIsChecked() throws {
        let (store, preferences, directory) = make(Self.laidOut, bar: Bar(afterReads: 1, relaunchedPID: 999))
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let moved = ExplicitLayoutEdit.perform {
            PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }) {
                store.moveClusterAcrossDivider([b0, b1], to: .leftOfItem(w), liveItems: [w, b0, b1, clock])
            }
        }
        #expect(!moved)
        #expect(value(Self.item0, in: preferences) == 224)
    }

    @Test("A key left by an item the app removed refuses the pairing; the guards then leave B where it is")
    func staleKeyKeepsTheOldRefusal() throws {
        var table = Self.laidOut
        table["status:com.example.b::Item-2"] = 600
        let (store, preferences, directory) = make(table)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let refusals = Refusals()
        #expect(step(b0, store: store, order: [w, b1, b0, clock], live: [w, b0, b1, clock]).isEmpty)
        #expect(value(Self.item0, in: preferences) == 224)
        #expect(refusals.messages.first?.contains("different number") == true)
    }

    // MARK: Fixtures

    /// Collects what Layout is told while it lives.
    @MainActor
    final class Refusals {
        private(set) var messages: [String] = []
        private var observer: (any NSObjectProtocol)?

        init() {
            observer = NotificationCenter.default.addObserver(forName: MechanismPositionStore.unnamedItemRefused, object: nil, queue: nil) { [weak self] note in
                guard let refusal = note.object as? LayoutBarFeedbackCenter.Refusal else { return }
                MainActor.assumeIsolated { self?.messages.append(refusal.message) }
            }
        }

        isolated deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }

    func items() -> (MenuBarItem, MenuBarItem, MenuBarItem, MenuBarItem) {
        (
            app("w", "W", x: 1328, pid: Self.wPID),
            app("b", "B0", x: 1352, pid: Self.bPID),
            app("b", "B1", x: 1376, pid: Self.bPID),
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .menuBarAgent, title: "com.apple.menuextra.clock", instanceIndex: 0),
                windowID: 14001, ownerPID: 1, sourcePID: nil,
                bounds: CGRect(x: 1400, y: 0, width: 200, height: 24), title: "Clock", isOnScreen: true
            )
        )
    }

    func step(_ moved: MenuBarItem, store: MechanismPositionStore, order: [MenuBarItem], live: [MenuBarItem]) -> [String] {
        step([moved], store: store, order: order, live: live)
    }

    func step(_ moved: [MenuBarItem], store: MechanismPositionStore, order: [MenuBarItem], live: [MenuBarItem]) -> [String] {
        ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue(Set(moved.map { MenuBarItemTag.canonicalPersistentIdentifier($0.uniqueIdentifier) })) {
                PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }) {
                    store.applyOrder(desiredOrder: order.map(\.uniqueIdentifier), liveItems: live, experimentalSystemItemHiding: false)
                }
            }
        }
    }

    /// The bar: W, B0 and B1 (24 pt each), then the Clock. With relaunchedPID, B runs under that process from
    /// the read after afterReads on, as a relaunch between the pairing read and the write would show.
    final class Bar: BarReading, @unchecked Sendable {
        let afterReads: Int?
        let relaunchedPID: Int32?
        let relaunchedW: Int32?
        /// The first reads that don't draw B at all.
        let bAbsentReads: Int
        /// From the read after this one on, B's children are renumbered (B0 child 6, B1 child 5), nothing moving.
        let reorderedAfterReads: Int?
        /// B draws only its first item (at 1352).
        let bDrawsOne: Bool
        /// macOS's overflow chevron at 1300-1320, with O (a named item, com.example.o) collapsed left of it at 1200.
        let overflowsO: Bool
        /// macOS's overflow chevron at 1000-1020, with O's two unnamed items: Item-0 drawn at 1100 (476 pt from the
        /// trailing edge, its key's value), Item-1 collapsed left of the chevron at 900.
        let overflowsOItemN: Bool
        /// A system entry drawn at 1300-1324: Wi-Fi by its identifier, one with no identifier, another module's, or a
        /// pinned Control Center control's (its identifier carries the instance UUID).
        let systemEntry: SystemEntry?
        /// A second item of W's process drawn at 1300.
        let drawsWTwin: Bool

        enum SystemEntry {
            case wifi, unidentified, other, chrono
        }
        static let darkMode = ":com.apple.controlcenter:com.apple.controls.display:com.apple.controls.display.dark-mode"
        /// Every read fails while set.
        private let fails = Mutex(false)
        var failsReads: Bool {
            get { fails.withLock { $0 } }
            set { fails.withLock { $0 = newValue } }
        }
        /// Every read succeeds with no items while set, as while the system bar is auto-hidden.
        private let empties = Mutex(false)
        var emptiesReads: Bool {
            get { empties.withLock { $0 } }
            set { empties.withLock { $0 = newValue } }
        }
        private let reads = Mutex(0)

        init(
            bPIDs _: [Int32] = [], afterReads: Int? = nil, relaunchedPID: Int32? = nil, relaunchedW: Int32? = nil, bAbsentReads: Int = 0,
            reorderedAfterReads: Int? = nil, bDrawsOne: Bool = false, overflowsO: Bool = false,
            overflowsOItemN: Bool = false, systemEntry: SystemEntry? = nil, drawsWTwin: Bool = false
        ) {
            self.afterReads = afterReads
            self.relaunchedPID = relaunchedPID
            self.relaunchedW = relaunchedW
            self.bAbsentReads = bAbsentReads
            self.reorderedAfterReads = reorderedAfterReads
            self.bDrawsOne = bDrawsOne
            self.overflowsO = overflowsO
            self.overflowsOItemN = overflowsOItemN
            self.systemEntry = systemEntry
            self.drawsWTwin = drawsWTwin
        }

        func snapshot() throws -> MenuBarSnapshot {
            if failsReads { throw CocoaError(.fileReadUnknown) }
            if emptiesReads { return MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: -33, width: 1728, height: 33), items: []) }
            let count = reads.withLock { reads in
                reads += 1
                return reads
            }
            let later = afterReads.map { count > $0 } == true
            let b = later ? relaunchedPID ?? UnnamedItemOrderTests.bPID : UnnamedItemOrderTests.bPID
            let w = later ? relaunchedW ?? UnnamedItemOrderTests.wPID : UnnamedItemOrderTests.wPID
            let entries: [(Int32, String, Double, Double)] = [
                (w, "w", 1328, 24), (b, "b", 1352, 24), (b, "b", 1376, 24),
            ]
            let labels = ["W", "B0", "B1"]
            var items = entries.enumerated().map { index, entry in
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: entry.2, y: 0, width: entry.3, height: 24), ownerPID: entry.0,
                    bundleID: "com.example.\(entry.1)", bundlePath: "/Applications/\(entry.1).app", executableName: entry.1,
                    label: labels[index], childIndex: index
                )
            }
            if reorderedAfterReads.map({ count > $0 }) == true {
                items[1].childIndex = 6
                items[2].childIndex = 5
            }
            if count <= bAbsentReads { items.removeAll { $0.ownerPID == b } }
            if bDrawsOne { items.remove(at: 2) }
            if let systemEntry {
                let identifier: String? = switch systemEntry {
                case .wifi: "com.apple.menuextra.wifi"
                case .unidentified: nil
                case .other: "com.apple.menuextra.bluetooth"
                case .chrono: Self.darkMode + ":51AF06CF-28BB-497D-94A1-33DD3AFA9A3A"
                }
                items.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 1300, y: 0, width: 24, height: 24), ownerPID: 1,
                                       identifier: identifier, childIndex: 7))
            }
            if drawsWTwin {
                items.append(DrawnItem(
                    kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 24, height: 24), ownerPID: w,
                    bundleID: "com.example.w", bundlePath: "/Applications/w.app", executableName: "w", label: "W", childIndex: 8
                ))
            }
            if overflowsOItemN {
                items.append(DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 1000, y: 0, width: 20, height: 24), ownerPID: 1,
                                       identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 4))
                for (child, x) in [(5, 900.0), (6, 1100.0)] {
                    items.append(DrawnItem(
                        kind: .statusItem, frame: CGRect(x: x, y: 0, width: 24, height: 24), ownerPID: UnnamedItemOrderTests.oPID,
                        bundleID: "com.example.o", bundlePath: "/Applications/o.app", executableName: "o", childIndex: child
                    ))
                }
            }
            if overflowsO {
                items.append(DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 1300, y: 0, width: 20, height: 24), ownerPID: 1,
                                       identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 4))
                items.append(DrawnItem(
                    kind: .statusItem, frame: CGRect(x: 1200, y: 0, width: 24, height: 24), ownerPID: UnnamedItemOrderTests.oPID,
                    bundleID: "com.example.o", bundlePath: "/Applications/o.app", executableName: "o", label: "O", childIndex: 5
                ))
            }
            items.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 1400, y: 0, width: 200, height: 24), ownerPID: 1,
                                   identifier: "com.apple.menuextra.clock", childIndex: 3))
            return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: items)
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    func app(_ name: String, _ title: String, x: Double, pid: Int32) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: title, instanceIndex: 0),
            windowID: CGWindowID(x * 10) + 1, ownerPID: 100, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    func make(_ table: [String: Double], bar: Bar = Bar()) -> (MechanismPositionStore, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "UnnamedItemOrderTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: bar, requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), preferences, directory)
    }

    func value(_ key: String, in preferences: InMemoryPreferences) -> Double? {
        (try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))))?[ItemKey(key)]
    }
}
