//
//  ProfileApplyCoordinatorLeaseTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// PRF-019 Stage 1 (#413), the third review round's mutation run: a result whose notice a newer one outranks releases
/// its own backup lease, never the newer notice's. Nothing here waits on a lease's release, so a lease sent the wrong
/// way fails the test instead of hanging it.
@MainActor
@Suite("Profile apply coordinator: an outranked notice's lease")
struct ProfileApplyCoordinatorLeaseTests {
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
