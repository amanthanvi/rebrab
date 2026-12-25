//
//  ThawBarHiddenPartAdmissionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
@preconcurrency import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import os.lock
import Testing
import ThawAXCore
@testable import Thaw

/// #446 item 2: `ThawBarItemView.performClick` takes the admission the Bar made before it hid itself, and serves a Hidden-part tile
/// as well as a Visible-part one. A Hidden-part tile can sit under a reveal lock: the Bar's admission then carries a grant minted
/// from the section's own, and a press whose admission was revoked while the Bar closed must end that grant and press nothing.
@MainActor
@Suite("A Hidden-part tile's admitted press under a reveal lock", .serialized, .scratchDefaults)
struct ThawBarHiddenPartAdmissionTests {
    nonisolated private static let pid: pid_t = 8200
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let item = MenuBarItem(
        tag: MenuBarItemTag(namespace: .string("com.example.locked"), title: "Status", windowID: 951, instanceIndex: 0),
        windowID: 951, ownerPID: pid, sourcePID: pid,
        bounds: CGRect(x: 900, y: 2, width: 28, height: 24), title: "Status", isOnScreen: true
    )

    /// What the controller tells when a temporary reveal ends: the gate ends the grant that reveal held, as the app's does.
    @MainActor
    private final class RevealContext: SectionControlContext {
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

    private struct World {
        let state: AppState
        let gate: RevealGate
        let controller: RebrabSectionController
        let key: String
    }

    /// A locked Hidden section that was unlocked once, holding one Hidden-part item.
    private func world() async throws -> World {
        let appState = AppState()
        appState.itemManager.appState = appState
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
        appState.menuBarManager.revealGate = gate
        let controller = RebrabSectionController(
            context: RevealContext(gate: gate), hider: NativeOverflowRoundTwoTests.Hider(), defaults: defaults, ownBundleIDs: []
        )
        controller.setSection(.hidden, item: item)
        appState.menuBarManager.sectionController = controller
        appState.itemManager.itemCache[.hidden] = [item]
        RevealLockFixture.assign([item.uniqueIdentifier: .hidden], in: defaults)
        gate.attach(appState.menuBarManager)
        #expect(await gate.unlock([.hidden]), "the section was unlocked once, so its grant can cover an item")
        return World(state: appState, gate: gate, controller: controller, key: SectionLayoutRecord.key(item.uniqueIdentifier))
    }

    private struct Press {
        var outcome: MenuBarItemActivationOutcome
        var presses: Int
        var axReads: Int
        var posted: Int
    }

    private static func safeRunner(manager: MenuBarItemManager, posted: OSAllocatedUnfairLock<Int>) -> @Sendable (
        MenuBarItemManager.EventContinuationContext, MenuBarItemManager.EventContinuationState
    ) async throws -> Void {
        { context, state in
            let entryTap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                state.outcome.setContinuation(continuation)
                MenuBarItemManager.$entryTapPostOverride.withValue({ posted.withLock { $0 += 1 } }) {
                    _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                }
                if state.didPost.withLock({ $0 }) { _ = entryTap.invokeCallbackForTesting(context.exitEvent) }
            }
        }
    }

    /// The press of the item with `admission`, the Bar closing through `whileTheBarCloses`. Every sink is a counter.
    private func press(
        _ world: World, admission: RevealGate.PresentationClickAdmission, whileTheBarCloses: @MainActor () -> Void
    ) async -> Press {
        let state = world.state
        let fresh = [item]
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let entry = MenuBarAgentWindow.Entry(ownerPID: Self.pid, frame: item.bounds)
        let reader = ClickBoundsRead.TestReader(ownApp: { _ in fresh }, everyApp: { fresh }, drawnBar: { [entry] }, displays: { [display] })
        let presses = OSAllocatedUnfairLock(initialState: 0)
        let axReads = OSAllocatedUnfairLock(initialState: 0)
        let posted = OSAllocatedUnfairLock(initialState: 0)
        let hooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            pressPoint: nil,
            hitElement: { _ in
                axReads.withLock { $0 += 1 }
                return (AXUIElementCreateApplication(Self.pid), Self.pid)
            },
            inspectElement: { _ in
                axReads.withLock { $0 += 1 }
                return AXStatusItemMatch.HitTestInspection(
                    isConfirmedContainer: true, containerLabels: AXRawElementLabels(title: "Status"), leafLabels: nil,
                    barChildrenLabels: [AXRawElementLabels(title: "Status")], containerBarIndex: 0
                )
            },
            performPress: { _, _, _, _, _ in
                presses.withLock { $0 += 1 }
                return .opened(.itemChanged)
            }
        )
        let quiet = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let outcome = await ConcealedPress.$skipInputPause.withValue(true) {
            await MenuBarItemManager.$syntheticPointerOverride.withValue(quiet) {
                await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in posted.withLock { $0 += 1 } }) {
                    await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(Self.safeRunner(manager: state.itemManager, posted: posted)) {
                        await ClickBoundsRead.$testReader.withValue(reader) {
                            await MenuBarItemDirectPresser.$testHooks.withValue(hooks) {
                                await ThawBarItemView.performClick(
                                    item: item, button: .left, displayID: 1, foldedOrigin: false,
                                    itemManager: state.itemManager, admission: admission, isConcealed: true,
                                    waitForClose: { whileTheBarCloses() }
                                )
                            }
                        }
                    }
                }
            }
        }
        return Press(outcome: outcome, presses: presses.withLock { $0 }, axReads: axReads.withLock { $0 }, posted: posted.withLock { $0 })
    }

    @Test("The Bar's admission for a Hidden-part tile under the section's grant mints a grant of its own, with no prompt")
    func theAdmissionMintsAGrant() async throws {
        let world = try await world()
        let asked = script.asked
        let admission = world.gate.beginPresentationClick(item.uniqueIdentifier, isConcealed: true)
        guard case let .authorized(authorization, minted) = admission else {
            Issue.record("expected an authorized admission, got \(admission)")
            return
        }
        #expect(minted != nil, "a grant minted from the Hidden section's")
        #expect(authorization.isStillAuthorized)
        #expect(world.gate.itemGrants[world.key]?.contains { $0.id == minted } == true)
        #expect(script.asked == asked, "no prompt")
    }

    @Test("An admission revoked while the Bar closes ends the grant it was given and presses nothing")
    func aRevokedAdmissionEndsItsGrant() async throws {
        let world = try await world()
        let admission = world.gate.beginPresentationClick(item.uniqueIdentifier, isConcealed: true)
        guard case let .authorized(_, minted) = admission, let minted else {
            Issue.record("expected a minted grant, got \(admission)")
            return
        }
        // Termination refuses the admission and leaves every grant alone, so only the press itself can end the one it was given.
        // (Zen starting would clear every grant, and then nothing would tell whether the press did.)
        let grantAliveAtClose = OSAllocatedUnfairLock(initialState: false)
        let result = await press(world, admission: admission) {
            let alive = world.gate.itemGrants[world.key]?.contains { $0.id == minted } == true
            grantAliveAtClose.withLock { $0 = alive }
            world.gate.markTerminating()
        }
        #expect(grantAliveAtClose.withLock { $0 }, "the grant is alive when the Bar has closed")
        #expect(result.outcome == .activationFailed)
        #expect(result.presses == 0, "no AX press")
        #expect(result.posted == 0, "no click is posted")
        #expect(result.axReads == 0, "the tree is not read for a press nobody may make")
        #expect(world.gate.itemGrants[world.key]?.contains { $0.id == minted } != true, "the grant the Bar was given is ended")
    }

    /// What ends the grant the Bar's admission minted for a tile that was concealed (`MENUBAR_CONTROL_BOUNDARY.md`, grant lifetime:
    /// a derived grant "ends with its presentation or unpresented open"). The press reveals the tile temporarily and the grant
    /// stays with that reveal (`finishOwnedPressReveal` ends it at once only for an open with no reveal token), so it is alive
    /// after the press, and ends when the reveal does (`endTemporaryItemReveal` / `concealTemporarilyRevealedItem`, through
    /// `presentationEnded`): the auto-conceal timer or the menu closing.
    @Test("An admitted press of a concealed tile leaves the Bar's grant with the tile's temporary reveal, and ends it when the reveal ends")
    func theGrantLivesWithTheReveal() async throws {
        let world = try await world()
        let admission = world.gate.beginPresentationClick(item.uniqueIdentifier, isConcealed: true)
        guard case let .authorized(_, minted) = admission, let minted else {
            Issue.record("expected a minted grant, got \(admission)")
            return
        }
        // A press opened the item before, so it is pressed once it is revealed, with no click.
        let manager = world.state.itemManager
        manager.learnedOpenMethods.record(.revealAndPress, for: manager.openMethodIdentity(for: item), clickedWith: .left)
        let result = await press(world, admission: admission) {}
        #expect(result.outcome == .completed(reactionObserved: true))
        #expect(result.presses == 1)
        #expect(result.posted == 0)
        #expect(world.controller.presenting.contains(world.key), "the press revealed the tile temporarily")
        #expect(world.gate.itemGrants[world.key]?.contains { $0.id == minted } == true, "the grant stays with the reveal after the press")
        world.controller.concealTemporarilyRevealedItem(item.uniqueIdentifier)
        #expect(!world.controller.presenting.contains(world.key))
        #expect(world.gate.itemGrants[world.key]?.contains { $0.id == minted } != true, "the reveal ending ends the grant")
        #expect(!world.gate.isOpenedItem(world.key))
    }
}
