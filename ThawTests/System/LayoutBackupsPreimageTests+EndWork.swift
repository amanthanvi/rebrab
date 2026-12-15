//
//  LayoutBackupsPreimageTests+EndWork.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #473: a settle's end work counts as settling for Restore and Rebuild (N-1); a refusal after the lane stopped a swap or a
/// profile change says the request was stopped (N-3); and Rebuild's moved set holds the traded items (N-6). Every wait is
/// bounded, so a broken guard fails an assertion and never hangs.
extension LayoutBackupsPreimageTests {
    /// What a Repair run in its own task returned, once it has.
    @MainActor
    final class Finished {
        private(set) var done = false
        private(set) var error: LayoutBackups.RestoreError?

        func finish(_ error: LayoutBackups.RestoreError?) {
            self.error = error
            done = true
        }
    }

    /// Waits at most 5 s for condition.
    func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    /// A profile apply that runs until released: the coordinator's own request path.
    @MainActor
    final class HeldApply {
        private var gate: CheckedContinuation<Void, Never>?
        private var released = false

        func start(on coordinator: ProfileApplyCoordinator) {
            let request = ProfileApplyRequest(attemptID: UUID(), profileID: UUID(), origin: .manual(.profilesPage))
            _ = coordinator.start(for: request) { request in
                await self.wait()
                return request.result(layout: .notRequested)
            }
        }

        private func wait() async {
            guard !released else { return }
            await withCheckedContinuation { gate = $0 }
        }

        func release() {
            released = true
            gate?.resume()
            gate = nil
        }
    }

    // MARK: N-1: end work

    @Test("Restore and Rebuild wait for a settle's end work running when they start, then go on", .timeLimit(.minutes(1)), arguments: Repair.allCases)
    func waitForEndWorkInFlight(repair: Repair) async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let settling = world.appState.itemManager.barSettling
        let endWork = settling.beginEndWork()
        let requests = LayoutBackups.BackupRequests()
        let lane = LayoutApplyReport.LaneRefusal()
        let finished = Finished()
        Task { finished.finish(await run(repair, world, requests: requests, lane: lane)) }
        #expect(await eventually { settling.endWorkWaiterCountForTesting == 1 }, "it waits for the end work")
        #expect(requests.reasons.isEmpty && !finished.done, "no backup before the end work ends")
        // Other end work begins and ends: the wait wakes, checks again and waits on for the end work it awaits.
        settling.endEndWork(settling.beginEndWork())
        #expect(await eventually { settling.endWorkWaiterCountForTesting == 1 }, "woken by other end work, it waits on")
        #expect(requests.reasons.isEmpty && !finished.done, "still no backup while the end work it awaits runs")
        settling.endEndWork(endWork)
        #expect(await eventually { finished.done })
        let wentOn: LayoutBackups.RestoreError = repair == .restore ? .cancelled : .tradedBack(then: .cancelled)
        #expect(finished.error == wentOn, "it went on to the apply, which the test refuses")
        #expect(requests.reasons == [repair.reason])
    }

    @Test("End work that starts after the wait is refused before the stops, nothing changed or stopped", .timeLimit(.minutes(1)), arguments: Repair.allCases)
    func endWorkAfterTheWaitRefusesInTheLane(repair: Repair) async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let record = world.savedRecord()
        let settling = world.appState.itemManager.barSettling
        // A profile apply runs, as the reapply the new end work started would: the refusal mustn't stop it (N9).
        let held = HeldApply()
        defer { held.release() }
        held.start(on: world.appState.profileManager.applyCoordinator)
        let first = settling.beginEndWork()
        let lane = LayoutApplyReport.LaneRefusal()
        let finished = Finished()
        Task { finished.finish(await run(repair, world, requests: LayoutBackups.BackupRequests(), lane: lane)) }
        #expect(await eventually { settling.endWorkWaiterCountForTesting == 1 })
        // One turn: the end work it waits for ends, and another begins.
        settling.endEndWork(first)
        let second = settling.beginEndWork()
        defer { settling.endEndWork(second) }
        #expect(await eventually { finished.done })
        #expect(finished.error == .layoutChangedBeforeApply, "refused before the stops: nothing stopped to name")
        #expect(lane.sources.isEmpty, "no apply reached the lane")
        #expect(world.appState.profileManager.applyCoordinator.cancel(), "the profile apply still ran")
        expectNothingChanged(world, record: record)
    }

    @Test("End work that starts while Restore or Rebuild waits for the lane is refused in it, nothing changed", .timeLimit(.minutes(1)), arguments: Repair.allCases)
    func endWorkWhileWaitingForTheLane(repair: Repair) async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let record = world.savedRecord()
        let manager = world.appState.itemManager
        manager.repairs.request(.standInMerge, cause: .standInProven)
        let busy = try #require(await manager.repairs.enter(.standInMerge, priority: .user))
        let finished = Finished()
        Task { finished.finish(await run(repair, world, requests: LayoutBackups.BackupRequests(), lane: LayoutApplyReport.LaneRefusal())) }
        #expect(await eventually { manager.repairs.lane.queued.contains(.profileLayoutApply) }, "it waits for the lane")
        let endWork = manager.barSettling.beginEndWork()
        defer { manager.barSettling.endEndWork(endWork) }
        manager.repairs.leave(busy)
        #expect(await eventually { finished.done })
        #expect(finished.error == .layoutChangedBeforeApply, "refused in the lane, before any trade back or apply")
        expectNothingChanged(world, record: record)
    }

    @Test("End work that starts during Rebuild's trade back stops it after the trade back, saying the swap went back", .timeLimit(.minutes(1)))
    func endWorkDuringTradeBackStopsRebuild() async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let settling = world.appState.itemManager.barSettling
        var started: Int?
        defer { started.map(settling.endEndWork) }
        // In the lane, past its settle check: end work begins as the trade back is about to run.
        let preflight = Preflight(inLane: { started = settling.beginEndWork() })
        let lane = LayoutApplyReport.LaneRefusal()
        let finished = Finished()
        Task { finished.finish(await run(.rebuild, world, preflight: { try preflight.check() }, requests: LayoutBackups.BackupRequests(), lane: lane)) }
        #expect(await eventually { finished.done })
        #expect(finished.error == .tradedBack(then: .layoutChangedBeforeApply))
        #expect(lane.sources.isEmpty, "no apply reached the lane")
        expectTradedBack(world)
    }

    // MARK: N-3: what the lane stopped

    @Test("A refusal after the lane stopped a profile change says so, and nothing was stopped says its own", .timeLimit(.minutes(1)), arguments: Repair.allCases)
    func refusalAfterAStoppedProfileChange(repair: Repair) async throws {
        for running in [true, false] {
            let world = try World(live: true)
            defer { world.remove() }
            let held = HeldApply()
            defer { held.release() }
            if running { held.start(on: world.appState.profileManager.applyCoordinator) }
            let preflight = Preflight(inLane: { throw LayoutBackups.RestoreError.noTableGrant })
            let result = await run(repair, world, preflight: { try preflight.check() }, requests: LayoutBackups.BackupRequests(), lane: LayoutApplyReport.LaneRefusal())
            let text = result?.errorDescription ?? ""
            if running {
                #expect(result == .stoppedFirst(.profileChange, then: .noTableGrant))
                #expect(text.contains("stopped the profile change in progress") && !text.contains("Nothing was changed"))
            } else {
                #expect(result == .noTableGrant, "control: nothing was stopped")
                #expect(text.contains("Nothing was changed"))
            }
        }
    }

    @Test("A refusal after the lane stopped a swap in flight says the swap was stopped", .timeLimit(.minutes(1)), arguments: Repair.allCases)
    func refusalAfterAStoppedSwap(repair: Repair) async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let landing = Task<Void, Never> { try? await Task.sleep(for: .seconds(30)) }
        defer { landing.cancel() }
        world.appState.menuBarManager.swap.landing = landing
        let reads = BarReads(readable: 1)
        let result = await run(repair, world, places: reads.places, requests: LayoutBackups.BackupRequests(), lane: LayoutApplyReport.LaneRefusal())
        guard case let .stoppedFirst(stopped, then: reason) = result else {
            Issue.record("expected a refusal naming the stopped swap, got \(String(describing: result))")
            return
        }
        #expect(stopped == .swap && isBarUnreadable(reason))
        #expect(landing.isCancelled, "the swap in flight was stopped")
        let message = result?.errorDescription ?? ""
        #expect(message.contains("stopped the swap in progress"))
    }

    @Test("The swap's and the profile apply's stops say whether they stopped work in flight")
    func stopsReportWorkInFlight() {
        let appState = AppState()
        let swap = appState.menuBarManager.swap
        #expect(!swap.stop(), "nothing in flight")
        let landing = Task<Void, Never> { try? await Task.sleep(for: .seconds(30)) }
        defer { landing.cancel() }
        swap.landing = landing
        #expect(swap.stop() && !swap.stop(), "a swap in flight, once")
        let coordinator = appState.profileManager.applyCoordinator
        #expect(!coordinator.cancel(), "nothing running")
        let held = HeldApply()
        defer { held.release() }
        held.start(on: coordinator)
        #expect(coordinator.cancel(), "a running attempt is stopped")
        #expect(!coordinator.cancel(), "an attempt already cancelled, still finishing, isn't stopped again")
    }

    // MARK: N-6: Rebuild's moved set

    /// Rebuild's edit is worked out once its apply holds the lane, from the cache as the trade back left it: nothing suspends
    /// from the trade back's commit to that read (LayoutBackups+App, rebuildInLane). The lane is refused, so nothing is
    /// written; the edit the apply carried there is worked out at once after, with nothing in between to refile the cache.
    @Test("Rebuild names the traded items on the bar as moved, read from the bar before the trade back", .timeLimit(.minutes(1)))
    func rebuildMovesTheTradedItems() async throws {
        let world = try World(live: true)
        defer { world.remove() }
        func item(_ id: String, _ x: CGFloat) -> MenuBarItem {
            let parts = id.split(separator: ":").map(String.init)
            return MenuBarItem(
                tag: MenuBarItemTag(namespace: .string(parts[0]), title: parts[1], instanceIndex: 0),
                windowID: CGWindowID(x * 10 + 3),
                ownerPID: 100,
                sourcePID: 41,
                bounds: CGRect(x: x, y: 0, width: 24, height: 24),
                title: parts[1],
                isOnScreen: true
            )
        }
        // The bar shows the swap: A in Hidden, W and V in Visible; X, which the record doesn't name, sits in Visible.
        let control = "com.example.x:X"
        let manager = world.appState.itemManager
        manager.itemCache[.visible] = [item(World.w, 400), item(World.v, 430), item(control, 460)]
        manager.itemCache[.hidden] = [item(World.a, 200)]
        let lane = LayoutApplyReport.LaneRefusal()
        let onBar: LayoutBackups.Places = { items in Dictionary(uniqueKeysWithValues: items.map { ($0.uniqueIdentifier, .bar) }) }
        let result = await run(.rebuild, world, places: onBar, requests: LayoutBackups.BackupRequests(), lane: lane)
        #expect(result == .tradedBack(then: .cancelled), "it traded back and went on to the apply, which the test refuses")
        expectTradedBack(world)
        let carried = try #require(lane.overrides.first ?? nil, "Rebuild's apply carried its edit into the lane")
        let moved = try #require(carried()?.edit?.moved, "the edit reads the bar")
        for traded in [World.a, World.w, World.v] {
            #expect(moved.contains(MenuBarItemTag.canonicalPersistentIdentifier(traded)), "\(traded) is moved")
        }
        #expect(!moved.contains(MenuBarItemTag.canonicalPersistentIdentifier(control)), "control: an item the record doesn't name isn't moved")
    }
}
