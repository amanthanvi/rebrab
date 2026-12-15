//
//  ConcealedWriteRulingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// The lead's rulings of 12-08 on #461's concealed write (wringer 02#6), through the production entry points: a writer
/// with no token (ArrivalPlacement, ProfileApply) re-derives from the current record instead of dropping (S1); a member
/// that joins its walk is left out of its write and gets a queued write of its own (ruling R); and a write that drops
/// tells the apply under way why (a-S5).
@MainActor
@Suite("Concealed write rulings for writers with no token (#461)", .serialized, .scratchDefaults)
struct ConcealedWriteRulingTests {
    private typealias World = ConcealedOrderWriteWorld

    private static let profileEdit = ProfileEdit(moved: [], apple: AppleScope(owned: [], listed: []))

    /// ArrivalPlacement's environment over the seams' controller, writing through writeConcealedOrderNow's defaults as
    /// the live one does (ArrivalPlacement+Live): the new icon goes right of anchor.
    private func placement(_ seams: ConcealedWriteSeams, rightOf anchor: MenuBarItem) -> (ArrivalPlacement.Environment, ArrivalPlacementTests.Log) {
        let log = ArrivalPlacementTests.Log()
        var environment = ArrivalPlacementTests.environment(log)
        let controller = seams.controller, manager = seams.manager
        environment.markerIndex = { _, others in others.firstIndex(of: anchor.uniqueIdentifier).map { $0 + 1 } }
        environment.commit = { identifier, section, index in controller.commitArrival(identifier, in: section, markerIndex: index) }
        environment.uncommit = { placed in
            log.uncommitted.append(placed)
            controller.uncommitArrival(placed)
        }
        environment.writeConcealed = { await manager.writeConcealedOrderNow(in: $0) }
        return (environment, log)
    }

    private func arrival(_ item: MenuBarItem) -> NewIconArrivals.Placement {
        NewIconArrivals.Placement(identifier: item.uniqueIdentifier, section: .hidden, isNewApp: true)
    }

    private func reorder(_ seams: ConcealedWriteSeams, _ items: [MenuBarItem]) {
        ExplicitLayoutEdit.perform { seams.controller.setSectionOrder(items.map(\.uniqueIdentifier), for: .hidden) }
    }

    private func items(_ seams: ConcealedWriteSeams, _ order: [String], from all: [MenuBarItem]) -> [MenuBarItem] {
        order.compactMap { identifier in all.first { $0.uniqueIdentifier == identifier } }
    }

    // MARK: Ruling R

    @Test("Ruling R: an icon that joins Hidden during the first icon's walk is left out of that write, the first stays placed, and a queued write lands the full order")
    func newcomerDuringArrivalWalkGetsAQueuedWrite() async throws {
        let a = World.item("A", pid: 401), b = World.item("B", pid: 402)
        let first = World.item("X1", pid: 403), second = World.item("X2", pid: 404)
        let seams = ConcealedWriteSeams(hidden: [a, b], cachedHidden: [a, b, first, second])
        let (environment, log) = placement(seams, rightOf: b)
        seams.duringWalk[1] = { _ = ExplicitLayoutEdit.perform { seams.controller.setSection(.hidden, identifier: second.uniqueIdentifier) } }

        let outcome = await seams.run { await ArrivalPlacement.place(arrival(first), in: environment) }
        await seams.settle(results: 1)

        let record = seams.hiddenRecord
        #expect(outcome == .placed, "the first icon is placed")
        #expect(log.uncommitted.isEmpty, "and its placement is never taken back out")
        #expect(record.contains(first.uniqueIdentifier) && record.contains(second.uniqueIdentifier))
        let firstWrite = try #require(seams.store.recordedChanges.first)
        #expect(
            seams.store.recordedOrders.first == record.filter { $0 != second.uniqueIdentifier },
            "the first write is the record's order for the members its walk paired"
        )
        #expect(firstWrite.contains(seams.key(first)))
        #expect(!firstWrite.contains(seams.key(second)), "the newcomer's key isn't written by the first icon's write")
        #expect(seams.results.count == 1, "one write was queued for the newcomer")
        guard case let .wrote(changed)? = seams.results.first else {
            Issue.record("the queued write didn't land: \(seams.results)")
            return
        }
        #expect(changed.contains(seams.key(second)))
        #expect(seams.store.recordedOrders.last == record)
        #expect(seams.tableOrders(items(seams, record, from: [a, b, first, second])), "the table holds the full order, the newcomer included")
        #expect(seams.store.recordedLandingScopes == [true, false], "the queued write is a Layout edit's, outside the first icon's landing")
    }

    @Test("Ruling R, profile apply: a member that joins during the apply's walk gets a queued write, so the section isn't left behind the record")
    func newcomerDuringProfileWalkGetsAQueuedWrite() async {
        let a = World.item("A", pid: 411), b = World.item("B", pid: 412), c = World.item("C", pid: 413), d = World.item("D", pid: 414)
        let seams = ConcealedWriteSeams(hidden: [a, b, c], cachedHidden: [a, b, c, d])
        seams.duringWalk[1] = { _ = ExplicitLayoutEdit.perform { seams.controller.setSection(.hidden, identifier: d.uniqueIdentifier) } }
        let report = LayoutApplyReport()

        let applied = await seams.run {
            await LayoutApplyReport.$current.withValue(report) {
                await Self.profileEdit.apply(
                    concealed: [.hidden],
                    commit: { seams.controller.setSectionOrder([c, a, b].map(\.uniqueIdentifier), for: .hidden) },
                    applyVisible: {},
                    writeConcealed: { _ = await seams.manager.writeConcealedOrderNow(in: $0) }
                )
            }
        }
        await seams.settle(results: 1)

        let record = seams.hiddenRecord
        #expect(applied)
        #expect(record.contains(d.uniqueIdentifier))
        #expect(seams.store.recordedOrders.first == record.filter { $0 != d.uniqueIdentifier }, "the apply writes its order for the members its walk paired")
        #expect(report.droppedConcealedWrites.isEmpty && !report.refusedRequiredOrder(in: nil), "and reports no dropped write")
        #expect(seams.results.count == 1 && seams.results.first?.wroteOrQueued == true)
        #expect(seams.store.recordedOrders.last == record)
        #expect(seams.tableOrders(items(seams, record, from: [a, b, c, d])), "the table isn't left behind the record")
    }

    // MARK: S1

    @Test("S1: an arrival's write re-derives from the current record when Hidden changed while it walked or waited, and keeps the icon placed")
    func arrivalWriteReDerivesFromTheCurrentRecord() async {
        let a = World.item("A", pid: 421), b = World.item("B", pid: 422), first = World.item("X1", pid: 423)

        // Stage 3: Hidden is reordered during the walk.
        let walked = ConcealedWriteSeams(hidden: [a, b], cachedHidden: [a, b, first])
        let (walkEnvironment, walkLog) = placement(walked, rightOf: b)
        walked.duringWalk[1] = { reorder(walked, [b, first, a]) }
        let walkOutcome = await walked.run { await ArrivalPlacement.place(arrival(first), in: walkEnvironment) }
        await walked.settle(results: 0)
        #expect(walkOutcome == .placed && walkLog.uncommitted.isEmpty)
        #expect(walked.store.recordedOrders == [[b, first, a].map(\.uniqueIdentifier)], "the record as it is after the walk")
        #expect(walked.results.isEmpty, "nothing is queued")

        // Stage 1: Hidden is reordered while the write waits for the lane.
        let waited = ConcealedWriteSeams(hidden: [a, b], cachedHidden: [a, b, first])
        let (waitEnvironment, waitLog) = placement(waited, rightOf: b)
        let hold = ConcealedLaneHold()
        await hold.take(waited.manager.repairs)
        let placing = Task { await waited.run { await ArrivalPlacement.place(arrival(first), in: waitEnvironment) } }
        await ConcealedWriteSeams.letStartedTaskWait()
        #expect(waited.walks == 0, "the write waits for the lane")
        reorder(waited, [first, b, a])
        await hold.release()
        let waitOutcome = await placing.value
        await waited.settle(results: 0)
        #expect(waitOutcome == .placed && waitLog.uncommitted.isEmpty)
        #expect(waited.store.recordedOrders == [[first, b, a].map(\.uniqueIdentifier)])
        #expect(waited.results.isEmpty)
    }

    @Test("S1: a profile apply's concealed write re-derives from the current record when Hidden changed while it walked or waited")
    func profileWriteReDerivesFromTheCurrentRecord() async {
        let a = World.item("A", pid: 431), b = World.item("B", pid: 432), c = World.item("C", pid: 433)

        // Stage 3.
        let walked = ConcealedWriteSeams(hidden: [a, b, c])
        walked.duringWalk[1] = { reorder(walked, [b, c, a]) }
        let walkReport = LayoutApplyReport()
        let walkWrote = await walked.run {
            await LayoutApplyReport.$current.withValue(walkReport) {
                await Self.profileEdit.run { await walked.manager.writeConcealedOrderNow(in: .hidden) }
            }
        }
        #expect(walkWrote)
        #expect(walked.store.recordedOrders == [[b, c, a].map(\.uniqueIdentifier)])
        #expect(walkReport.droppedConcealedWrites.isEmpty)

        // Stage 1.
        let waited = ConcealedWriteSeams(hidden: [a, b, c])
        let waitReport = LayoutApplyReport()
        let hold = ConcealedLaneHold()
        await hold.take(waited.manager.repairs)
        let writing = Task {
            await waited.run {
                await LayoutApplyReport.$current.withValue(waitReport) {
                    await Self.profileEdit.run { await waited.manager.writeConcealedOrderNow(in: .hidden) }
                }
            }
        }
        await ConcealedWriteSeams.letStartedTaskWait()
        #expect(waited.walks == 0)
        reorder(waited, [c, a, b])
        await hold.release()
        #expect(await writing.value)
        #expect(waited.store.recordedOrders == [[c, a, b].map(\.uniqueIdentifier)])
        #expect(waitReport.droppedConcealedWrites.isEmpty)
        await waited.settle(results: 0)
        #expect(waited.results.isEmpty)
    }

    // MARK: a-S5

    @Test("a-S5: a write that drops before or after its walk gives the apply under way its reason, so a profile apply can't report success")
    func droppedWriteReachesTheApplyReport() async {
        let a = World.item("A", pid: 441), b = World.item("B", pid: 442)

        // Stage 3: MenuBarAgent stops honouring positions during the walk.
        let walked = ConcealedWriteSeams(hidden: [a, b])
        walked.duringWalk[1] = { walked.manager.positionsDomainAccessCache = (false, .now) }
        let walkReport = LayoutApplyReport()
        let walkWrote = await walked.run {
            await LayoutApplyReport.$current.withValue(walkReport) { await walked.manager.writeConcealedOrderNow(in: .hidden) }
        }
        #expect(!walkWrote && walked.walks == 1)
        #expect(walkReport.droppedConcealedWrites == [.hidden: .cannotWriteNow])
        #expect(walkReport.refusedRequiredOrder(in: nil))

        // Stage 1: the same while it waits for the lane.
        let waited = ConcealedWriteSeams(hidden: [a, b])
        let waitReport = LayoutApplyReport()
        let hold = ConcealedLaneHold()
        await hold.take(waited.manager.repairs)
        let writing = Task {
            await waited.run {
                await LayoutApplyReport.$current.withValue(waitReport) { await waited.manager.writeConcealedOrderNow(in: .hidden) }
            }
        }
        await ConcealedWriteSeams.letStartedTaskWait()
        waited.manager.positionsDomainAccessCache = (false, .now)
        await hold.release()
        #expect(await writing.value == false)
        #expect(waited.walks == 0)
        #expect(waitReport.droppedConcealedWrites == [.hidden: .cannotWriteNow])
        #expect(waitReport.refusedRequiredOrder(in: nil))

        // Control: a write that lands leaves the report clean.
        let landed = ConcealedWriteSeams(hidden: [a, b])
        let cleanReport = LayoutApplyReport()
        let wrote = await landed.run {
            await LayoutApplyReport.$current.withValue(cleanReport) { await landed.manager.writeConcealedOrderNow(in: .hidden) }
        }
        #expect(wrote && cleanReport.droppedConcealedWrites.isEmpty && !cleanReport.refusedRequiredOrder(in: nil))
    }

    // MARK: a-S5 and SF-2

    @Test("SF-2: a dropped write is a refusal with no usable read, but a read showing the table already in the profile's order verifies applied")
    func droppedWriteDefersToAUsableRead() async {
        let a = World.item("A", pid: 445), b = World.item("B", pid: 446)
        let seams = ConcealedWriteSeams(hidden: [a, b])
        seams.duringWalk[1] = { seams.manager.positionsDomainAccessCache = (false, .now) }
        let report = LayoutApplyReport()
        let wrote = await seams.run {
            await LayoutApplyReport.$current.withValue(report) { await seams.manager.writeConcealedOrderNow(in: .hidden) }
        }
        #expect(!wrote && report.droppedConcealedWrites == [.hidden: .cannotWriteNow])
        #expect(report.refusedRequiredOrder(in: nil), "with no usable read nothing shows where the keys are (A-S3)")

        // A usable read whose table already holds Hidden's order: the drop needed no change (#413's N1 rule).
        let row = [seams.key(a), seams.key(b)]
        let expected = ProfileLayoutVerification.Expected(
            displayID: 1, sections: [:], tableOrder: [row], drawnOrder: [], hiddenOwners: [:], limits: []
        )
        let refused = report.refusedRequiredOrder(in: Set(expected.tableOrder.joined().map(ItemKey.init)))
        #expect(!refused)
        let inOrder = ProfileLayoutVerification.Sample(
            displayID: 1, steady: true, sections: [:], positions: [row[0]: 200, row[1]: 190], drawnItems: [], hiddenOwners: [:]
        )
        #expect(ProfileLayoutVerification.verdict(for: expected, first: inOrder, afterSettle: nil, requiredRefusalProved: refused) == .applied(limits: []))

        // Control: a read whose table isn't in that order doesn't verify; the comparison catches what the drop left.
        let outOfOrder = ProfileLayoutVerification.Sample(
            displayID: 1, steady: true, sections: [:], positions: [row[0]: 190, row[1]: 200], drawnItems: [], hiddenOwners: [:]
        )
        #expect(ProfileLayoutVerification.verdict(for: expected, first: outOfOrder, afterSettle: outOfOrder, requiredRefusalProved: refused) != .applied(limits: []))
    }

    // MARK: Supersession (SF-1)

    @Test("SF-1: no writer with no token supersedes a queued edit's write, a placement, a profile apply and Organize alike")
    func whoSupersedesAQueuedWrite() async {
        let a = World.item("A", pid: 451), b = World.item("B", pid: 452)

        let placing = ConcealedWriteSeams(hidden: [a, b])
        let olderPlacement = placing.manager.concealedWriteState.issue(for: .hidden)
        _ = await placing.run { await placing.manager.writeConcealedOrderNow(in: .hidden) }
        #expect(placing.manager.concealedWriteState.isCurrent(olderPlacement, for: .hidden), "an arrival's or a profile's write leaves it")

        let organizing = ConcealedWriteSeams(hidden: [a, b])
        let olderOrganize = organizing.manager.concealedWriteState.issue(for: .hidden)
        _ = await organizing.run {
            await organizing.manager.writeConcealedOrderNow(in: .hidden, order: [b, a].map(\.uniqueIdentifier))
        }
        #expect(organizing.manager.concealedWriteState.isCurrent(olderOrganize, for: .hidden), "Organize's own write leaves it (B1)")
    }

    /// The record's assignment and order, as a profile or a backup stores a layout.
    private func storedLayout(_ seams: ConcealedWriteSeams) -> (sections: [String: String], order: [String: [String]]) {
        let record = seams.controller.record
        return (record.assignment.mapValues(\.rawValue), Dictionary(uniqueKeysWithValues: record.order.map { ($0.key.rawValue, $0.value) }))
    }

    @Test("SF-1 (#462): a queued Hidden edit's write lands across a profile commit that replaced nothing, with the edit's order")
    func queuedEditSurvivesACommitThatReplacedNothing() async {
        let a = World.item("A", pid: 491), b = World.item("B", pid: 492), c = World.item("C", pid: 493)
        let seams = ConcealedWriteSeams(hidden: [a, b, c])
        seams.layTable([a, b, c])
        let hold = ConcealedLaneHold()
        await hold.take(seams.manager.repairs)
        await seams.run {
            reorder(seams, [c, b, a])
            seams.manager.writeConcealedOrderForManualEdit(in: .hidden)
        }
        await ConcealedWriteSeams.letStartedTaskWait()
        // While the edit's write waits, a profile apply commits the layout the record already holds, so it replaces nothing.
        let revision = seams.controller.sectionEditRevision(for: .hidden)
        let layout = storedLayout(seams)
        seams.manager.commitProfileLayout(itemSectionMap: layout.sections, itemOrder: layout.order, to: seams.controller)
        #expect(seams.controller.sectionEditRevision(for: .hidden) == revision, "the commit replaced nothing")
        #expect(seams.hiddenRecord == [c, b, a].map(\.uniqueIdentifier))
        await hold.release()
        await seams.settle(results: 1)

        #expect(seams.results.count == 1 && seams.results.first?.wroteOrQueued == true, "the edit's write landed")
        #expect(seams.store.recordedOrders == [[c, b, a].map(\.uniqueIdentifier)])
        #expect(seams.tableOrders([c, b, a]), "the table holds the edit's order")
    }

    @Test("SF-1: across a profile commit that replaced Hidden's order, a queued edit's write lands the new layout's order, never its stale plan")
    func queuedEditAcrossAReplacementWritesTheNewLayout() async {
        let a = World.item("A", pid: 494), b = World.item("B", pid: 495), c = World.item("C", pid: 496)
        let seams = ConcealedWriteSeams(hidden: [a, b, c])
        seams.layTable([a, b, c])
        let hold = ConcealedLaneHold()
        await hold.take(seams.manager.repairs)
        await seams.run {
            reorder(seams, [c, b, a])
            seams.manager.writeConcealedOrderForManualEdit(in: .hidden)
        }
        await ConcealedWriteSeams.letStartedTaskWait()
        // While the edit's write waits, a profile apply commits a layout with Hidden as [B, C, A].
        var layout = storedLayout(seams)
        layout.order[MenuBarSectionName.hidden.rawValue] = [b, c, a].map(\.uniqueIdentifier)
        seams.manager.commitProfileLayout(itemSectionMap: layout.sections, itemOrder: layout.order, to: seams.controller)
        #expect(seams.hiddenRecord == [b, c, a].map(\.uniqueIdentifier))
        await hold.release()
        await seams.settle(results: 2)

        #expect(seams.results.first == .dropped(.sectionChanged), "the edit's write saw the new record")
        #expect(seams.results.count == 2 && seams.results.last?.wroteOrQueued == true, "and queued one write of it, which landed")
        #expect(seams.store.recordedOrders == [[b, c, a].map(\.uniqueIdentifier)], "only the new layout's order was written")
        #expect(seams.tableOrders([b, c, a]))
    }

    @Test("SF-1: an icon placed while a Layout reorder of Hidden waits for the lane leaves that write queued; the reorder lands, and the record and the table agree")
    func queuedReorderSurvivesAnArrival() async {
        let a = World.item("A", pid: 461), b = World.item("B", pid: 462), c = World.item("C", pid: 463), x = World.item("X", pid: 464)
        let seams = ConcealedWriteSeams(hidden: [a, b, c], cachedHidden: [a, b, c, x])
        seams.layTable([a, b, c])
        let (environment, log) = placement(seams, rightOf: b)

        // 1. The lane is busy.
        let hold = ConcealedLaneHold()
        await hold.take(seams.manager.repairs)
        // 2. The person reorders Hidden in Layout; its write waits for the lane.
        await seams.run {
            reorder(seams, [c, a, b])
            seams.manager.writeConcealedOrderForManualEdit(in: .hidden)
        }
        await ConcealedWriteSeams.letStartedTaskWait()
        // 3. A new app's icon is placed in Hidden; its write waits behind the reorder's.
        let placing = Task { await seams.run { await ArrivalPlacement.place(arrival(x), in: environment) } }
        await ConcealedWriteSeams.letStartedTaskWait()
        #expect(seams.walks == 0, "both writes wait for the lane")
        // 4. The lane frees.
        await hold.release()
        let outcome = await placing.value
        await seams.settle(results: 2)

        let record = seams.hiddenRecord
        #expect(outcome == .placed && log.uncommitted.isEmpty)
        #expect(record == [c, a, b, x].map(\.uniqueIdentifier))
        #expect(seams.results.first == .dropped(.sectionChanged), "the reorder's write, outdated by the icon's commit, queued a fresh one")
        #expect(seams.results.count == 2 && seams.results.last?.wroteOrQueued == true, "which landed")
        #expect(seams.tableOrders(items(seams, record, from: [a, b, c, x])), "the table holds the record's order, the reorder included")
    }

    @Test("Ruling R and SF-1: a newcomer's queued write survives the next placement, so the newcomer's place is written")
    func queuedNewcomerWriteSurvivesTheNextPlacement() async {
        let a = World.item("A", pid: 471), b = World.item("B", pid: 472)
        let first = World.item("X1", pid: 473), second = World.item("X2", pid: 474), third = World.item("X3", pid: 475)
        let seams = ConcealedWriteSeams(hidden: [a, b], cachedHidden: [a, b, first, second, third])
        seams.layTable([a, b])
        // The newcomer's key starts left of every Hidden item, so only a write of its own puts it in the record's place.
        seams.store.raw[seams.key(second)] = 500
        let (firstEnvironment, _) = placement(seams, rightOf: b)
        let (thirdEnvironment, thirdLog) = placement(seams, rightOf: first)
        // X2 joins Hidden during X1's walk, and the lane is asked for then, so the write queued for X2 waits behind it.
        let hold = ConcealedLaneHold()
        seams.duringWalk[1] = { _ = ExplicitLayoutEdit.perform { seams.controller.setSection(.hidden, identifier: second.uniqueIdentifier) } }
        seams.duringWalkAwaiting[1] = {
            hold.start(seams.manager.repairs)
            await ConcealedWriteSeams.letStartedTaskWait()
        }

        let firstOutcome = await seams.run { await ArrivalPlacement.place(arrival(first), in: firstEnvironment) }
        await hold.untilEntered()
        await ConcealedWriteSeams.letStartedTaskWait()
        #expect(firstOutcome == .placed)
        #expect(hold.entered && seams.results.isEmpty, "the newcomer's write waits for the lane")
        // The next placement, while the newcomer's write waits.
        let placing = Task { await seams.run { await ArrivalPlacement.place(arrival(third), in: thirdEnvironment) } }
        await ConcealedWriteSeams.letStartedTaskWait()
        await hold.release()
        let thirdOutcome = await placing.value
        await seams.settle(results: 2)

        let record = seams.hiddenRecord
        #expect(thirdOutcome == .placed && thirdLog.uncommitted.isEmpty)
        #expect(record == [a, b, first, third, second].map(\.uniqueIdentifier))
        #expect(seams.results.first == .dropped(.sectionChanged), "the newcomer's write, outdated by X3's commit, queued a fresh one")
        guard seams.results.count == 2, case let .wrote(changed)? = seams.results.last else {
            Issue.record("the newcomer's write didn't land: \(seams.results)")
            return
        }
        #expect(changed.contains(seams.key(second)))
        #expect(seams.tableOrders(items(seams, record, from: [a, b, first, second, third])), "the record and the table agree")
    }
}
