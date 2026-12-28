//
//  ThawBarVisibleOriginPressTests.swift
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

/// MB-SB-011 (R1): a tile the Rebrab Bar lists in its Visible part is pressed through the same identity checks as every other
/// tile (#424: positive identity, no press that can reach a same-app sibling). Two same-label siblings, A1 and A2; A2 is listed
/// in the Visible part, then disappears or moves before the press. The press inputs are the ones the Bar's tile gives
/// (`ThawBarItemView.triggerClick`: the origin folded or not, and whether the item opens at its frame), and `performClick`
/// is the press `triggerClick` runs once the Bar has closed, with the admission `triggerClick` takes before it hides the Bar
/// (`RevealGate.beginPresentationClick`, what the Bar passes in). No activation may reach A1, and the refusal must be visible.
@MainActor
@Suite("A Visible-part tile's press refuses a sibling", .serialized, .scratchDefaults)
struct ThawBarVisibleOriginPressTests {
    nonisolated private static let pid: pid_t = 8100
    private let display = CGRect(x: 0, y: 0, width: 1440, height: 900)

    private static func tile(window: CGWindowID, x: CGFloat, index: Int) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.dup"), title: "Status", windowID: window, instanceIndex: index),
            windowID: window, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: x, y: 2, width: 28, height: 24), title: "Status", isOnScreen: true
        )
    }

    private let a2 = ThawBarVisibleOriginPressTests.tile(window: 901, x: 900, index: 0)
    private let a1 = ThawBarVisibleOriginPressTests.tile(window: 902, x: 860, index: 1)

    private func world(items: [MenuBarItem]) throws -> (state: AppState, controller: RebrabSectionController) {
        let appState = AppState()
        appState.itemManager.appState = appState
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(RevealLockScript(), RevealLockClock(), defaults, locking: [])
        appState.menuBarManager.revealGate = gate
        let controller = RebrabSectionController(
            context: nil, hider: NativeOverflowRoundTwoTests.Hider(), defaults: defaults, ownBundleIDs: []
        )
        for item in items { controller.setSection(.visible, item: item) }
        appState.menuBarManager.sectionController = controller
        appState.itemManager.itemCache[.visible] = items
        gate.attach(appState.menuBarManager)
        return (appState, controller)
    }

    /// Hidden's Rebrab Bar with the Visible part on, over the seated cache.
    private func listing(_ manager: MenuBarItemManager) -> ThawBarListing {
        ThawBarItems.listing(
            in: .hidden, itemManager: manager, switchedOff: [], replacedOriginals: [],
            visiblePart: ThawBarVisiblePart.Inputs(concealed: [], folded: [], notShown: [], overflowBounds: [], screens: [CGRect(x: 0, y: 0, width: 2000, height: 33)])
        )
    }

    /// What `ThawBarItemView.triggerClick` decides for a tile before the press: whether it is concealed.
    private func isConcealed(_ item: MenuBarItem, in world: (state: AppState, controller: RebrabSectionController)) -> Bool {
        !MenuBarItemManager.opensAtItsFrame(
            section: world.controller.section(for: item),
            isEffectivelyConcealed: world.controller.isEffectivelyConcealed(item),
            isNotShown: world.state.itemManager.itemsNotShownOnBarTags.contains(item.tag),
            isFolded: world.state.itemManager.isFoldedTile(item, foldedOrigin: false)
        )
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

    private struct Press {
        var outcome: MenuBarItemActivationOutcome
        var presses: Int
        var posted: Int
        var notices: Int
        /// Calls into the accessibility tree, hit test and element inspection together.
        var axReads: Int
    }

    /// The press of `listed`, with `freshItems` the cache once the Bar has closed (what `waitForClose` lets refresh) and the
    /// bar drawn as `drawn`. `opensFromAPress` stands for an item a press opened before, which is pressed before any click.
    /// Every sink is a counter: nothing real is pressed or posted.
    private func press(
        _ listed: MenuBarItem, button: CGMouseButton, cached: [MenuBarItem]? = nil, freshItems: [MenuBarItem], drawn: [MenuBarAgentWindow.Entry],
        on barDisplay: CGDirectDisplayID? = nil, opensFromAPress: Bool = false,
        whileTheBarCloses: (@MainActor (RevealGate) -> Void)? = nil
    ) async throws -> Press {
        let (state, controller) = try world(items: cached ?? [a2, a1])
        if opensFromAPress {
            let manager = state.itemManager
            manager.learnedOpenMethods.record(.pressInPlace, for: manager.openMethodIdentity(for: listed), clickedWith: .left)
        }
        let reader = ClickBoundsRead.TestReader(ownApp: { _ in freshItems }, everyApp: { freshItems }, drawnBar: { drawn }, displays: { [display] })
        let presses = OSAllocatedUnfairLock(initialState: 0)
        let posted = OSAllocatedUnfairLock(initialState: 0)
        let notices = OSAllocatedUnfairLock<[String]>(initialState: [])
        let axReads = OSAllocatedUnfairLock(initialState: 0)
        let labels = freshItems.map { AXRawElementLabels(title: $0.title) }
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
                    barChildrenLabels: labels, containerBarIndex: 0
                )
            },
            performPress: { _, _, _, _, _ in
                presses.withLock { $0 += 1 }
                return .opened(.itemChanged)
            }
        )
        let quiet = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let displayID = barDisplay ?? MenuBarItemManager.currentActiveMenuBarDisplayID
        let foldedOrigin = state.nativeOverflowPresence.folded(on: displayID).contains(listed.canonicalIdentifier)
        let concealed = isConcealed(listed, in: (state, controller))
        // The Bar's own admission, taken before it hides itself (`ThawBarItemView.triggerClick`).
        let gate = state.menuBarManager.revealGate
        let admission = gate.beginPresentationClick(listed.uniqueIdentifier, isConcealed: concealed)
        let outcome = await ConcealedPress.$skipInputPause.withValue(true) {
            await ConcealedPress.$identityNotice.withValue({ msg in notices.withLock { $0.append(msg) } }) {
                await MenuBarItemManager.$syntheticPointerOverride.withValue(quiet) {
                    await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in posted.withLock { $0 += 1 } }) {
                        await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(Self.safeRunner(manager: state.itemManager, posted: posted)) {
                            await ClickBoundsRead.$testReader.withValue(reader) {
                                await MenuBarItemDirectPresser.$testHooks.withValue(hooks) {
                                    await ThawBarItemView.performClick(
                                        item: listed, button: button, displayID: displayID, foldedOrigin: foldedOrigin,
                                        itemManager: state.itemManager, admission: admission, isConcealed: concealed
                                    ) {
                                        state.itemManager.itemCache[.visible] = freshItems
                                        whileTheBarCloses?(gate)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return Press(
            outcome: outcome, presses: presses.withLock { $0 }, posted: posted.withLock { $0 },
            notices: notices.withLock { $0.count }, axReads: axReads.withLock { $0 }
        )
    }

    @Test("A2 is listed in the Visible part as a tile that opens at its frame, not as a folded or concealed one")
    func theTileIsListedAsDrawnVisible() throws {
        let world = try world(items: [a2, a1])
        let listed = listing(world.state.itemManager)
        #expect(listed.visible.map(\.uniqueIdentifier).contains(a2.uniqueIdentifier), "A2 is in the Visible part")
        #expect(!isConcealed(a2, in: world), "pressed at its frame, as every Visible item is")
    }

    @Test("Once A2 disappears or moves after the listing, a press of its Visible tile reaches no A1 and says so, direct or synthetic")
    func aSiblingIsNeverPressed() async throws {
        let a1Renumbered = Self.tile(window: 901, x: 860, index: 0)
        let a1AtStaleSeat = Self.tile(window: 901, x: 900, index: 0)
        let a2Moved = Self.tile(window: 901, x: 940, index: 0)
        let seat = { (item: MenuBarItem) in MenuBarAgentWindow.Entry(ownerPID: Self.pid, frame: item.bounds) }
        let scenarios: [(String, [MenuBarItem])] = [
            ("A2 vanished, A1 sole drawn", [a1Renumbered]),
            ("A2 vanished, A1 took the stale seat", [a1AtStaleSeat]),
            ("A2 moved, A1 took the stale seat", [a1AtStaleSeat, a2Moved]),
        ]
        for (label, fresh) in scenarios {
            for (button, opensFromAPress) in [(CGMouseButton.left, false), (.left, true), (.right, false)] {
                let result = try await press(
                    a2, button: button, freshItems: fresh, drawn: fresh.map(seat), opensFromAPress: opensFromAPress
                )
                let way = "\(label), \(button), press first: \(opensFromAPress)"
                #expect(result.outcome == .identityUnverified, "\(way): refused")
                #expect(result.presses == 0, "\(way): no AX press reaches a sibling")
                #expect(result.posted == 0, "\(way): no click is posted to a sibling")
                #expect(result.notices == 1, "\(way): the refusal is visible")
            }
        }
    }

    @Test("A Visible tile on another display aims the verified click there, bypassing the active bar's AX press",
          arguments: [CGMouseButton.left, .right])
    func anotherDisplay(button: CGMouseButton) async throws {
        let seat = MenuBarAgentWindow.Entry(ownerPID: Self.pid, frame: a2.bounds)
        let aims = OSAllocatedUnfairLock(initialState: [CGDirectDisplayID]())
        let result = try await ConcealedPress.$activeMenuBarDisplayID.withValue({ 77 }) {
            try await ClickAim.$pointOverride.withValue({ rect in
                let display = MainActor.assumeIsolated { ClickAim.barDisplay }
                aims.withLock { $0.append(display ?? 0) }
                return CGPoint(x: rect.midX, y: rect.midY)
            }) {
                try await press(a2, button: button, cached: [a2], freshItems: [a2], drawn: [seat], on: 88)
            }
        }
        #expect(result.presses == 0)
        #expect(aims.withLock { !$0.isEmpty && $0.allSatisfy { $0 == 88 } })
        #expect(ClickAim.barDisplay == nil)
    }

    @Test("The Bar's admission for a Visible tile is an authorization, and it is what the press carries")
    func theAdmissionIsAnAuthorization() throws {
        let (state, controller) = try world(items: [a2])
        let admission = state.menuBarManager.revealGate.beginPresentationClick(
            a2.uniqueIdentifier, isConcealed: isConcealed(a2, in: (state, controller))
        )
        guard case let .authorized(authorization, _) = admission else {
            Issue.record("a Visible tile with no lock is admitted at once, got \(admission)")
            return
        }
        #expect(authorization.isStillAuthorized)
    }

    @Test("A press admitted before the Bar closed is refused when the grant is revoked while it closes, before any accessibility read")
    func aRevokedAdmissionNeverReachesTheTree() async throws {
        let seat = { (item: MenuBarItem) in MenuBarAgentWindow.Entry(ownerPID: Self.pid, frame: item.bounds) }
        // Zen starting ends every press admitted before it (the gate's `zenStarts`), whatever the tile's section.
        let result = try await press(
            a2, button: .left, cached: [a2], freshItems: [a2], drawn: [seat(a2)], whileTheBarCloses: { $0.noteZenStarted() }
        )
        #expect(result.outcome == .activationFailed)
        #expect(result.presses == 0, "no AX press")
        #expect(result.posted == 0, "no click is posted")
        #expect(result.axReads == 0, "the tree is not read for a press nobody may make")
    }

    @Test("Control: with no sibling anywhere, the same press of A2 goes through, so the refusals above are the sibling check's")
    func theSamePressWorksWithoutASibling() async throws {
        let seat = { (item: MenuBarItem) in MenuBarAgentWindow.Entry(ownerPID: Self.pid, frame: item.bounds) }
        // A same-app sibling with the same label is never positively identified (#424), so the press that can succeed is
        // A2's with A1 gone from the cache, the bar read and the drawn bar alike.
        let result = try await press(a2, button: .left, cached: [a2], freshItems: [a2], drawn: [seat(a2)], opensFromAPress: true)
        #expect(result.presses == 1, "the press is sent to A2")
        #expect(result.axReads > 0, "through the identity read the refusals above stop at")
        #expect(result.notices == 0, "nothing is refused")
        #expect(result.outcome != .identityUnverified)
    }
}
