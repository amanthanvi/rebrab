//
//  ProfileApplyCoordinatorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
struct ProfileApplyCoordinatorTests {
    @Test("A refused preflight leaves an already admitted request alone")
    func refusalDoesNotCancelTheRunningApply() async {
        let coordinator = ProfileApplyCoordinator()
        let first = request(), refused = request()
        let gate = Gate()
        let firstTask = coordinator.start(for: first) { request in
            #expect(coordinator.admit(request))
            await gate.pause()
            #expect(coordinator.ownsEffects(request))
            return request.result(settings: .applied(notchWarnings: []), layout: .applied(limits: []))
        }
        await gate.waitUntilPaused()

        let refusedTask = coordinator.start(for: refused) { request in
            #expect(coordinator.ownsPreflight(request))
            return request.result(layout: .refused(.backupUnavailable))
        }
        #expect(await refusedTask.value.attemptID == refused.attemptID)
        #expect(!firstTask.isCancelled && coordinator.ownsEffects(first))
        gate.release()
        let applied = await firstTask.value
        #expect(applied.attemptID == first.attemptID && applied.fullyApplied)
        #expect(coordinator.task == nil)
    }

    @Test("Every request keeps its result when a newer admitted apply takes over")
    func supersededWaitersCannotPublishOverTheNewestApply() async {
        let coordinator = ProfileApplyCoordinator()
        let first = request(), checking = request(), newest = request()
        let runningGate = Gate(), checkingGate = Gate(), newestGate = Gate()
        let firstTask = coordinator.start(for: first) { request in
            #expect(coordinator.admit(request))
            await runningGate.pause()
            #expect(!coordinator.ownsEffects(request))
            return request.result(settings: .applied(notchWarnings: []), layout: .superseded)
        }
        await runningGate.waitUntilPaused()
        let checkingTask = coordinator.start(for: checking) { request in
            await checkingGate.pause()
            #expect(!coordinator.admit(request))
            return request.result(layout: .superseded)
        }
        await checkingGate.waitUntilPaused()
        let newestTask = coordinator.start(for: newest) { request in
            #expect(coordinator.admit(request))
            await newestGate.pause()
            return request.result(settings: .applied(notchWarnings: []), layout: .applied(limits: []))
        }
        await newestGate.waitUntilPaused()

        #expect(firstTask.isCancelled && checkingTask.isCancelled)
        runningGate.release()
        checkingGate.release()
        #expect(await firstTask.value.attemptID == first.attemptID)
        #expect(await checkingTask.value.attemptID == checking.attemptID)
        #expect(coordinator.ownsEffects(newest) && coordinator.pendingProfileID == newest.profileID)
        newestGate.release()
        #expect(await newestTask.value.attemptID == newest.attemptID)
        #expect(coordinator.task == nil)
    }

    @Test("A replacement and its own dismissal release their backup leases once")
    func noticeKeepsItsOwnLeaseUntilReplacedOrDismissed() async {
        let coordinator = ProfileApplyCoordinator()
        let first = ProfileApplyCoordinator.Notice(
            attemptID: UUID(), profileID: UUID(), profileName: "Work", message: "Refused", canApplyAgain: true
        )
        let next = ProfileApplyCoordinator.Notice(
            attemptID: UUID(), profileID: UUID(), profileName: "Home", message: "Unverified", canApplyAgain: true
        )
        var released: [UUID] = []
        let firstTask = coordinator.start(for: .init(attemptID: first.attemptID, profileID: first.profileID, origin: .manual(.menu))) { request in
            await coordinator.updateNotice(for: request.attemptID, notice: first) { released.append(first.attemptID) }
            return request.result(layout: .refused(.backupUnavailable))
        }
        _ = await firstTask.value
        await coordinator.dismissNotice(for: UUID())
        #expect(coordinator.notice == first && released.isEmpty)

        let nextTask = coordinator.start(for: .init(attemptID: next.attemptID, profileID: next.profileID, origin: .manual(.menu))) { request in
            await coordinator.updateNotice(for: request.attemptID, notice: next) { released.append(next.attemptID) }
            return request.result(layout: .refused(.layoutRefused))
        }
        _ = await nextTask.value
        await coordinator.dismissNotice(for: first.attemptID)
        #expect(coordinator.notice == next && released == [first.attemptID])

        await coordinator.dismissNotice(for: next.attemptID)
        await coordinator.dismissNotice(for: next.attemptID)
        #expect(coordinator.notice == nil && released == [first.attemptID, next.attemptID])
    }

    /// Nothing here waits on a lease's release, so a lease sent the wrong way fails the test instead of hanging it.
    @Test("An older result outranked by a newer notice releases its own lease, once, and the newer notice keeps its own")
    func outrankedResultReleasesOnlyItsOwnLease() async {
        let coordinator = ProfileApplyCoordinator()
        let older = request(), newer = request()
        let gate = Gate()
        var released: [UUID] = []
        let olderTask = coordinator.start(for: older) { request in
            #expect(coordinator.admit(request))
            await gate.pause()
            await coordinator.updateNotice(for: request.attemptID, notice: nil) { released.append(request.attemptID) }
            return request.result(settings: .applied(notchWarnings: []), layout: .applied(limits: []))
        }
        await gate.waitUntilPaused()
        let newerTask = coordinator.start(for: newer) { request in
            let notice = ProfileApplyCoordinator.Notice(
                attemptID: request.attemptID, profileID: request.profileID, profileName: "Work", message: "Refused", canApplyAgain: true
            )
            await coordinator.updateNotice(for: request.attemptID, notice: notice) { released.append(request.attemptID) }
            return request.result(layout: .refused(.backupUnavailable))
        }
        _ = await newerTask.value
        gate.release()
        _ = await olderTask.value
        #expect(released == [older.attemptID], "the older result's own lease goes; the newer notice keeps its own")
        #expect(coordinator.notice?.attemptID == newer.attemptID)
        await coordinator.dismissNotice(for: newer.attemptID)
        #expect(released == [older.attemptID, newer.attemptID])
    }

    private func request() -> ProfileApplyRequest {
        ProfileApplyRequest(attemptID: UUID(), profileID: UUID(), origin: .manual(.profilesPage))
    }

    @MainActor
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func pause() async {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                for waiter in waiters { waiter.resume() }
                waiters.removeAll()
            }
        }

        func waitUntilPaused() async {
            guard continuation == nil else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            continuation?.resume()
            continuation = nil
        }
    }
}
