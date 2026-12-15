//
//  ConcealedWriteInstallationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import Testing
@testable import Thaw

/// #488: a concealed-order write is bound to the controller's installation, not its address, which a later controller
/// can reuse once the old one is freed. "Another installation, then the first again" is the deterministic stand-in for
/// that reuse: under a test's override, a new Box around the same controller; on the manager, another controller and
/// then the first again. Stubs only: the world's store and a pairing that lists the cache.
@MainActor
@Suite("A concealed-order write is bound to the controller's installation (#488)", .serialized, .scratchDefaults)
struct ConcealedWriteInstallationTests {
    private typealias World = ConcealedOrderWriteWorld

    private static let a = World.item("A", pid: 881), b = World.item("B", pid: 882)

    /// Seams over Hidden [B, A], with the table holding the other order so a write changes it.
    private func seams() -> ConcealedWriteSeams {
        let seams = ConcealedWriteSeams(hidden: [Self.b, Self.a])
        seams.layTable([Self.a, Self.b])
        return seams
    }

    /// Seams whose manager reads its controller from an app state, as production does, instead of an override.
    private func managed() -> (ConcealedWriteSeams, AppState) {
        let seams = seams()
        let appState = AppState()
        appState.menuBarManager.sectionController = seams.controller
        seams.manager.appState = appState
        return (seams, appState)
    }

    /// Another controller, then the first again.
    private func reinstall(_ appState: AppState) {
        let first = appState.menuBarManager.sectionController
        appState.menuBarManager.sectionController = InertSectionController()
        appState.menuBarManager.sectionController = first
    }

    private func context(
        _ seams: ConcealedWriteSeams,
        _ installation: ControllerInstallation
    ) -> MenuBarItemManager.ConcealedWriteTokenContext {
        MenuBarItemManager.ConcealedWriteTokenContext(
            section: .hidden,
            controllerInstallation: installation,
            expectedSectionRevision: seams.controller.sectionEditRevision(for: .hidden),
            enqueuedMembers: Set([Self.b, Self.a].map(\.uniqueIdentifier)),
            explicitOrder: nil,
            writeToken: nil,
            requeuesLeft: 0
        )
    }

    private func refuses(_ validation: MenuBarItemManager.ConcealedWriteValidation) -> Bool {
        if case .invalid(.cannotWriteNow) = validation { return true }
        return false
    }

    @Test("A write prepared for an earlier installation drops before its walk, though the controller is the same")
    func prepareRefusesAnEarlierInstallation() async throws {
        let seams = seams()
        let earlier = try #require(await seams.run { seams.manager.rulesControllerInstallation })
        let stale = await seams.run {
            await seams.manager.concealedOrderWrite(in: .hidden, expectedControllerInstallation: earlier, requeuesLeft: 0)
        }
        #expect(stale == .dropped(.cannotWriteNow))
        #expect(seams.walks == 0 && seams.store.recordedOrders.isEmpty, "nothing was walked or written")

        // Control: the installation it runs under writes.
        let current = await seams.run {
            await seams.manager.concealedOrderWrite(
                in: .hidden,
                expectedControllerInstallation: seams.manager.rulesControllerInstallation,
                requeuesLeft: 0
            )
        }
        #expect(current.wroteOrQueued && seams.store.recordedOrders.count == 1)
    }

    @Test("A stage refuses an earlier installation's context, though the controller is the same")
    func stageRefusesAnEarlierInstallation() async throws {
        let seams = seams()
        let earlier = try #require(await seams.run { seams.manager.rulesControllerInstallation })
        let (stale, current) = await seams.run {
            let installation = seams.manager.rulesControllerInstallation
            return (
                refuses(seams.manager.validateConcealedWriteContext(context(seams, earlier))),
                installation.map { refuses(seams.manager.validateConcealedWriteContext(context(seams, $0))) }
            )
        }
        #expect(stale, "an earlier Box around the same controller is another installation")
        #expect(current == false, "the installation it runs under passes")
    }

    @Test("A queued write enqueued on one installation drops after another controller, then the first again, is installed")
    func queuedWriteRefusesAfterReinstall() async {
        let (seams, appState) = managed()
        let queued = await seams.run(overriding: false) {
            let queued = seams.manager.writeConcealedOrderForManualEdit(in: .hidden, requeuesLeft: 0)
            reinstall(appState)
            return queued
        }
        #expect(queued)
        await seams.settle(results: 1)
        #expect(seams.results == [.dropped(.cannotWriteNow)])
        #expect(seams.walks == 0 && seams.store.recordedOrders.isEmpty)
        withExtendedLifetime(appState) {}
    }

    @Test(
        "The commit is skipped when another controller, then the first again, is installed while the order is written",
        arguments: [false, true]
    )
    func commitRefusesAfterReinstall(reinstalls: Bool) async {
        let (seams, appState) = managed()
        if reinstalls { seams.store.afterRespace = { reinstall(appState) } }
        let result = await seams.run(overriding: false) {
            await seams.manager.concealedOrderWrite(in: .hidden, requeuesLeft: 0)
        }
        #expect(seams.store.recordedOrders.count == 1, "the order was written")
        guard case let .wrote(changed) = result else {
            Issue.record("expected a write, got \(result)")
            return
        }
        #expect(changed.isEmpty == reinstalls, reinstalls ? "nothing is committed" : "control: the write commits")
        withExtendedLifetime(appState) {}
    }

    @Test("A context prepared under an override is refused on the manager after the override ends, at the same number")
    func overrideNeverEqualsTheManager() async throws {
        let (seams, appState) = managed()
        let manager = appState.menuBarManager
        let first = manager.sectionController
        // An override's installation at least two above the manager's generation, so the manager can reach its number.
        var serial: UInt64 = 0
        var earlier: ControllerInstallation?
        for _ in 0 ..< 4 where serial < manager.sectionControllerGeneration + 2 {
            earlier = await seams.run { seams.manager.rulesControllerInstallation }
            switch earlier {
            case let .override(number), let .manager(number): serial = number
            case nil: Issue.record("no installation under the override"); return
            }
        }
        let prepared = try #require(earlier)
        // Bounded, so a number no run reaches fails here rather than running the loop below for ever.
        let gap = serial &- manager.sectionControllerGeneration
        try #require(serial >= manager.sectionControllerGeneration + 2 && gap < 1_000_000, "the override's number is \(serial)")
        // Bring the manager's generation to that number, ending on the same controller: +3 once if the gap is odd, then
        // +2 at a time.
        if (serial - manager.sectionControllerGeneration) % 2 == 1 {
            manager.sectionController = InertSectionController()
            manager.sectionController = InertSectionController()
            manager.sectionController = first
        }
        while manager.sectionControllerGeneration < serial {
            manager.sectionController = InertSectionController()
            manager.sectionController = first
        }
        try #require(manager.sectionControllerGeneration == serial && manager.sectionController === first)
        let (stale, current) = await seams.run(overriding: false) {
            let installation = seams.manager.rulesControllerInstallation
            return (
                refuses(seams.manager.validateConcealedWriteContext(context(seams, prepared))),
                installation.map { refuses(seams.manager.validateConcealedWriteContext(context(seams, $0))) }
            )
        }
        #expect(stale, "the override's number is the manager's generation, but not its installation")
        #expect(current == false, "control: the manager's own installation passes")
    }
}
