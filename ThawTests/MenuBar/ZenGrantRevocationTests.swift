//
//  ZenGrantRevocationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #424 r4 item 11: Zen's start, through its production caller (MenuBarManager.activateZenMode), revokes every reveal
/// grant, stops a press admitted before it, and re-plans the hiding at once, so an item shown on its own grant goes back
/// behind the lock without waiting for another apply.
@MainActor
@Suite("Zen's start revokes reveal grants and re-plans the hiding", .serialized, .scratchDefaults)
struct ZenGrantRevocationTests {
    /// Records what each apply presented, for the re-plan checks.
    @MainActor
    private final class PresentingRecorder: SectionHiding {
        var unavailableReason: String?
        var isPerApp: Bool { false }
        var perAppHidden: Set<String> { [] }
        var perAppUntracked: Set<String> { [] }
        var perAppChangedExternally: Set<String> { [] }
        private(set) var presented: [Set<String>] = []

        func apply(_ plan: HidingPlan, presenting: Set<String>) async -> HidingApplyOutcome {
            presented.append(presenting)
            return .applied(plan)
        }

        func userWantsHidden(_: Set<String>) {}

        /// Whether an apply at index `from` or later presented what `accepts` takes, waiting up to `timeout`.
        func waitForApply(from: Int = 0, timeout: Duration = .seconds(2), _ accepts: (Set<String>) -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if presented.indices.contains(where: { $0 >= from && accepts(presented[$0]) }) { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return presented.indices.contains { $0 >= from && accepts(presented[$0]) }
        }
    }

    /// The controller's window onto the gate, as AppSectionControlContext gives it in the app.
    @MainActor
    private final class GateContext: SectionControlContext {
        let gate: RevealGate
        init(gate: RevealGate) { self.gate = gate }
        var liveItems: [MenuBarItem] { [] }
        var savedSectionOrder: [String: [String]] { [:] }
        var tempShowInterval: TimeInterval { 15 }
        func isMenuOpen(forItem _: String) async -> Bool { false }
        func hidingDidChange() {}
        func revealWillStart(alreadyRevealed _: Bool) {}
        func restoreOrder(revealing _: MenuBarSectionName) async {}
        func orderDidCommit() {}
        var lockedSections: Set<MenuBarSectionName> { gate.lockedSections }
        func isOpenedItem(_ key: String) -> Bool { gate.isOpenedItem(key) }
        func presentationEnded(_ key: String, grantID: UInt64?) {
            guard let grantID else { return }
            gate.endItemGrant(key, id: grantID)
        }
    }

    private static let bundle = "com.example.zengrant"

    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    @Test("Zen's start through MenuBarManager revokes an opened item's grant, stops its admitted press and re-plans at once")
    func zenStartRevokesGrantsAndReplans() async throws {
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(Self.bundle), title: "Status", windowID: 77, instanceIndex: 0),
            windowID: 77,
            ownerPID: 4343,
            sourcePID: 4343,
            bounds: CGRect(x: 900, y: 2, width: 28, height: 24),
            title: "Status",
            isOnScreen: true
        )
        let appState = AppState()
        appState.itemManager.appState = appState
        let manager = appState.menuBarManager
        let gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
        manager.revealGate = gate
        let recorder = PresentingRecorder()
        let controller = RebrabSectionController(context: GateContext(gate: gate), hider: recorder, defaults: defaults, ownBundleIDs: [])
        controller.setSection(.hidden, item: item)
        manager.sectionController = controller
        appState.itemManager.itemCache[.hidden] = [item]
        RevealLockFixture.assign([item.uniqueIdentifier: .hidden], in: defaults)
        gate.attach(manager)

        // The item is opened on its own grant, after Touch ID or the password, and shows.
        let admitted = try #require(await gate.admitItemPress(item.uniqueIdentifier, origin: .request, isConcealed: true))
        let grantID = try #require(admitted.mintedItemGrantID)
        _ = controller.beginTemporaryItemReveal(item.uniqueIdentifier, grantID: grantID)
        #expect(await recorder.waitForApply { $0.contains(Self.bundle) }, "the opened item is presented")
        // Settle the apply loop, so any apply after Zen's start is one Zen's start asked for.
        await controller.applyNow()
        #expect(recorder.presented.last?.contains(Self.bundle) == true)
        let appliesBeforeZen = recorder.presented.count

        manager.activateZenMode()
        defer { manager.deactivateZenMode(dragging: false) }

        #expect(gate.zenStarts == 1, "the production caller tells the gate")
        #expect(gate.commitGate.snapshot().zenStarts == 1, "off-main commit checks see Zen's start")
        #expect(gate.itemGrants.isEmpty && gate.sectionGrants.isEmpty, "every reveal grant ends")
        #expect(admitted.authorization.refusalReason() == .zenStarted, "a press admitted before Zen stops at its next check")
        #expect(
            await recorder.waitForApply(from: appliesBeforeZen) { !$0.contains(Self.bundle) },
            "the hiding is re-planned at Zen's start: the item no longer presents without its grant"
        )
    }
}
