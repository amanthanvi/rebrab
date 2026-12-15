//
//  RevealRoomWiringTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// "While Hidden is shown" through the section controller: room only
/// while the user's own unlocked inline reveal of Hidden is in force, released on every end path, a failed replacement
/// included, re-planned when a gate changes, and estimated from the drawn bar.
@MainActor
@Suite("RevealRoom wiring", .serialized)
struct RevealRoomWiringTests {
    @MainActor
    final class Hider: SectionHiding {
        var unavailableReason: String?
        var isPerApp = false
        var perAppHidden: Set<String> = []
        var perAppUntracked: Set<String> = []
        var perAppChangedExternally: Set<String> = []
        /// Each apply takes the next result (true installs); with none left, failingAlways decides.
        var results: [Bool] = []
        var failingAlways = false
        /// The next apply is superseded, as a newer request overtook it.
        var supersedeNext = false
        /// Awaited inside the next apply, once.
        var suspend: (() async -> Void)?
        private(set) var plans: [HidingPlan] = []
        private(set) var installed: [HidingPlan] = []
        private(set) var drops = 0

        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
            plans.append(plan)
            if supersedeNext {
                supersedeNext = false
                return .superseded
            }
            if let suspend {
                self.suspend = nil
                await suspend()
            }
            let installs = results.isEmpty ? !failingAlways : results.removeFirst()
            if installs { installed.append(plan) }
            return installs ? .applied(plan) : .failed
        }

        func userWantsHidden(_: Set<String>) { /* Not asked here. */ }

        func dropHiding() {
            drops += 1
        }
    }

    @MainActor
    final class Context: SectionControlContext {
        var liveItems: [MenuBarItem] = []
        var savedSectionOrder: [String: [String]] = [:]
        var tempShowInterval: TimeInterval = 1
        var gates = RevealRoomGates()
        var displays: [CGDirectDisplayID: CGRect] = [1: CGRect(x: 0, y: 0, width: 2000, height: 1000)]
        var overflowButtons: [CGDirectDisplayID: CGFloat] = [:]
        var locked: Set<MenuBarSectionName> = []
        var lockOn = false
        private(set) var changes = 0

        func revealRoomGates(on _: CGDirectDisplayID?) -> RevealRoomGates {
            gates
        }

        func revealRoomRow(on displayID: CGDirectDisplayID) -> RevealRoomRow {
            RevealRoomRow.make(items: liveItems, display: displays[displayID] ?? .zero, overflowButtonMaxX: overflowButtons[displayID])
        }

        var lockedSections: Set<MenuBarSectionName> {
            locked
        }

        var isAnyRevealLockOn: Bool {
            lockOn
        }

        func isMenuOpen(forItem _: String) async -> Bool {
            false
        }

        func hidingDidChange() {
            changes += 1
        }

        func revealWillStart(alreadyRevealed _: Bool) { /* Nothing follows here. */ }
        func restoreOrder(revealing _: MenuBarSectionName) async { /* Nothing follows here. */ }
        func orderDidCommit() { /* Nothing follows here. */ }
    }

    private let suites = ScratchSuites(prefix: "RevealRoomWiringTests")

    static func item(_ bundle: String, _ title: String, x: CGFloat, y: CGFloat = 0, width: CGFloat = 24) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
            windowID: CGWindowID(abs(x) + abs(y)) + 1, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: x, y: y, width: width, height: 24), title: title, isOnScreen: true
        )
    }

    /// V1 and V2 in Visible, H in Hidden, all drawn on display 1, with "Hide Shown items" on.
    private func make(_ setting: RevealRoomSetting = .shown) throws -> (RebrabSectionController, Hider, Context) {
        let context = Context()
        context.savedSectionOrder = ["visible": ["com.v1:V1", "com.v2:V2"], "hidden": ["com.h:H"]]
        context.liveItems = [Self.item("com.v1", "V1", x: 100, width: 30), Self.item("com.v2", "V2", x: 140), Self.item("com.h", "H", x: 60)]
        context.gates.setting = setting
        let hider = Hider()
        return try (controller(context, hider), hider, context)
    }

    private func controller(_ context: Context, _ hider: Hider) throws -> RebrabSectionController {
        let controller = try RebrabSectionController(context: context, hider: hider, defaults: #require(suites.make()), ownBundleIDs: [])
        controller.roomReleaseRetry.sleep = { _ in }
        return controller
    }

    /// A reveal as MenuBarSection.show starts it: its cause and display go with it.
    private func reveal(
        _ controller: RebrabSectionController,
        _ section: MenuBarSectionName = .hidden,
        cause: RevealOrigin? = .request,
        display: CGDirectDisplayID? = 1
    ) async {
        if let cause { controller.pendingReveal = (cause, display, false) }
        controller.show(section, reconcileBoundary: false, synchronizeOrder: false)
        await controller.applyNow()
    }

    /// Lets scheduled retries and applies run, then (applying) waits for an apply of its own.
    private func settle(_ controller: RebrabSectionController, applying: Bool = true) async {
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        if applying { await controller.applyNow() }
    }

    // MARK: Who makes room (items 4, 9)

    @Test("The user's own reveal of Hidden makes room on its display, and it ends with the reveal")
    func roomForTheUsersReveal() async throws {
        let (controller, hider, _) = try make()
        await reveal(controller)
        #expect(controller.revealDisplay == 1)
        #expect(hider.plans.last?.hiddenApps == ["com.v1", "com.v2"], "Shown apps make room")
        #expect(hider.plans.last?.madeRoom == ["com.v1:V1", "com.v2:V2"])
        controller.hideRevealedSections()
        await controller.applyNow()
        #expect(hider.plans.last?.hiddenApps == ["com.h"] && hider.plans.last?.madeRoom.isEmpty == true, "the room ends with it")
    }

    @Test("A hover, a request through the icon or a hotkey, makes room; a scroll, Rebrab's own and no cause make none")
    func causes() async throws {
        let cases: [(String, RevealOrigin?, Bool, Bool)] = [
            ("request", .request, false, true),
            ("hover", .gesture, false, true),
            ("scroll", .gesture, true, false),
            ("automatic", .automatic, false, false),
            ("no cause", nil, false, false),
        ]
        for (name, cause, scroll, makesRoom) in cases {
            let (controller, hider, context) = try make()
            context.gates.revealIsScroll = scroll
            await reveal(controller, cause: cause)
            #expect((hider.plans.last?.madeRoom.isEmpty == false) == makesRoom, "\(name)")
        }
    }

    @Test("No room for a drag's reveal (also after the mouse is up), Rebrab's own, a hold, the Rebrab Bar, always-show or Per-app")
    func noRoomWithoutTheUsersReveal() async throws {
        let cases: [(String, (inout RevealRoomGates) -> Void, Bool, MenuBarSectionName)] = [
            ("drag", { $0.dragging = true }, false, .hidden),
            ("policy", { $0.revealIsPolicy = true }, false, .hidden),
            ("module hold", { $0.revealIsModuleHold = true }, false, .hidden),
            ("held", { $0.hiddenHeld = true }, false, .hidden),
            ("Rebrab Bar", { $0.rebrabBarShown = true }, false, .hidden),
            ("always shown", { $0.hiddenAlwaysShown = true }, false, .hidden),
            ("Per-app in force", { _ in }, true, .hidden),
            ("Per-app chosen", { $0.perAppChosen = true }, false, .hidden),
            ("Always Hidden", { _ in }, false, .alwaysHidden),
        ]
        for (name, gate, perApp, section) in cases {
            let (controller, hider, context) = try make()
            gate(&context.gates)
            hider.isPerApp = perApp
            await reveal(controller, section)
            #expect(hider.plans.last?.madeRoom.isEmpty == true, "\(name): no room")
            #expect(hider.plans.last?.hiddenApps.contains("com.v1") == false, "\(name): Shown items stay")
        }
        let (controller, hider, context) = try make()
        context.gates.dragging = true
        await reveal(controller)
        context.gates.dragging = false
        controller.refresh()
        await controller.applyNow()
        #expect(hider.plans.last?.madeRoom.isEmpty == true, "the drag's reveal keeps its origin")
    }

    // MARK: A failed release (item 2)

    @Test("A failed rehide is retried, the old assertion kept; a retry that installs releases the room without a drop")
    func failedRehideRetries() async throws {
        let (controller, hider, _) = try make()
        await reveal(controller)
        #expect(controller.appliedPlan.madeRoom == ["com.v1:V1", "com.v2:V2"])
        let failure = hider.plans.count
        hider.results = [false, true]
        controller.hideRevealedSections()
        await settle(controller)
        #expect(hider.drops == 0, "never dropped: the retry installed")
        #expect(hider.plans.count >= failure + 2, "the failed plan, then its retry")
        #expect(hider.plans[failure].madeRoom.isEmpty && hider.plans[failure + 1].madeRoom.isEmpty)
        #expect(controller.appliedPlan.madeRoom.isEmpty, "the retry's plan is in force")
    }

    @Test("Without a lock, only after every retry fails is the assertion dropped, and the plan applied again")
    func failedRehideDropsAfterRetries() async throws {
        let (controller, hider, _) = try make()
        await reveal(controller)
        let failure = hider.plans.count
        hider.failingAlways = true
        controller.hideRevealedSections()
        for _ in 0 ..< 6 {
            await settle(controller)
        }
        #expect(hider.plans.count - failure >= 1 + RoomReleaseRetry.waits.count, "the first try and each retry")
        #expect(hider.drops == 1)
        #expect(controller.appliedPlan.madeRoom.isEmpty)
    }

    // MARK: With the reveal lock (#108, item 2's combined tests)

    /// An app L with L1 in Always Hidden and L2 in Hidden, besides make()'s items.
    private func makeLocked(_ locked: Set<MenuBarSectionName>) throws -> (RebrabSectionController, Hider, Context) {
        let context = Context()
        context.savedSectionOrder = ["visible": ["com.v1:V1", "com.v2:V2"], "hidden": ["com.h:H", "com.l:L2"], "alwaysHidden": ["com.l:L1"]]
        context.liveItems = [
            Self.item("com.v1", "V1", x: 100, width: 30), Self.item("com.v2", "V2", x: 140), Self.item("com.h", "H", x: 60),
            Self.item("com.l", "L2", x: 40),
        ]
        context.gates.setting = .shown
        context.locked = locked
        context.lockOn = true
        let hider = Hider()
        return try (controller(context, hider), hider, context)
    }

    @Test("Hidden locked, with no grant: its reveal makes no room and frees no width")
    func hiddenLocked() async throws {
        let (controller, hider, _) = try makeLocked([.hidden])
        #expect(controller.revealRoomFreedWidth(on: 1, cause: .request) == 0)
        await reveal(controller)
        #expect(hider.plans.last?.madeRoom.isEmpty == true)
        #expect(hider.plans.last?.hiddenApps.contains("com.v1") == false)
    }

    @Test("Always Hidden locked: the user's Hidden reveal makes room; a failed rehide never drops, L stays hidden throughout")
    func alwaysHiddenLockedRehideFails() async throws {
        let (controller, hider, context) = try makeLocked([.alwaysHidden])
        await reveal(controller)
        #expect(hider.plans.last?.madeRoom.isEmpty == false, "room for the unlocked reveal")
        #expect(hider.plans.last?.hiddenApps.contains("com.l") == true, "L is behind the lock")
        hider.failingAlways = true
        controller.hideRevealedSections()
        // Only the retries apply from here: the first failed run, then each retry's.
        await settle(controller, applying: false)
        let changes = context.changes
        for _ in 0 ..< 6 {
            await settle(controller, applying: false)
        }
        #expect(context.changes == changes, "a failed retry is a room re-plan: no hiding change, so no settle, repair or capture")
        #expect(hider.drops == 0, "a lock is configured: the old assertion stays")
        #expect(controller.appliedPlan.hiddenApps.contains("com.l"), "and it still conceals L")
        #expect(hider.plans.allSatisfy { $0.hiddenApps.contains("com.l") }, "every plan, the retries' too, hides L")
        #expect(hider.plans.count >= 1 + RoomReleaseRetry.waits.count + 2, "under a lock the retries go on after the three waits")
        hider.failingAlways = false
        for _ in 0 ..< 6 {
            await settle(controller, applying: false)
        }
        #expect(controller.appliedPlan.madeRoom.isEmpty, "a later retry's success releases the room, with no hand refresh")
        #expect(controller.appliedPlan.hiddenApps.contains("com.l"))
        #expect(context.changes == changes + 1, "the retry that installs reports the one change")
    }

    @Test("A retry an install cancelled never runs, and keeps the next retry's handle")
    func cancelledRetryNeverRuns() async {
        @MainActor final class Wakes {
            var pending: [CheckedContinuation<Void, Never>] = []
            var runs = 0
        }
        let retry = RoomReleaseRetry(), wakes = Wakes()
        retry.sleep = { _ in await withCheckedContinuation { wakes.pending.append($0) } }
        let first = retry.scheduleIfLeft { wakes.runs += 1 }
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        #expect(first && wakes.pending.count == 1)
        retry.reset()
        let next = retry.scheduleIfLeft { wakes.runs += 1 }
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        #expect(next && wakes.pending.count == 2, "the next failure's retry")
        wakes.pending[0].resume()
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        #expect(wakes.runs == 0, "the cancelled retry never runs")
        let again = retry.scheduleIfLeft { wakes.runs += 1 }
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        #expect(again && wakes.pending.count == 2, "the next retry's handle was kept: no second chain")
        wakes.pending[1].resume()
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        #expect(wakes.runs == 1)
    }

    @Test("Hidden locked: an Always Hidden app with an unassigned drawn item stays hidden")
    func hiddenLockedKeepsAlwaysHiddenApp() async throws {
        let context = Context()
        context.savedSectionOrder = ["visible": ["com.v1:V1"], "hidden": ["com.h:H"], "alwaysHidden": ["com.x:A2"]]
        context.liveItems = [Self.item("com.v1", "V1", x: 100), Self.item("com.h", "H", x: 60), Self.item("com.x", "X1", x: 300)]
        context.gates.setting = .shown
        context.locked = [.hidden]
        context.lockOn = true
        let hider = Hider()
        let controller = try controller(context, hider)
        await reveal(controller)
        #expect(hider.plans.last?.hiddenApps.contains("com.x") == true)
        #expect(hider.plans.last?.madeRoom.isEmpty == true)
        // The plan itself, given room with no revealed section, adds no unassigned item: X stays hidden.
        let row = RevealRoomRow.make(items: context.liveItems, display: context.displays[1] ?? .zero, overflowButtonMaxX: nil)
        #expect(controller.plan(revealed: nil, room: (.shown, row)).hiddenApps.contains("com.x"))
    }

    @Test("With a lock, the plan with room hides everything the plan without it does; a Present admits no locked app")
    func lockOnlyAddsHiding() async throws {
        let (controller, _, context) = try makeLocked([.alwaysHidden])
        await reveal(controller)
        let withRoom = controller.currentPlan()
        context.gates.setting = .off
        let withoutRoom = controller.currentPlan()
        #expect(withRoom.hiddenApps.isSuperset(of: withoutRoom.hiddenApps))
        #expect(!withRoom.madeRoom.isEmpty && withoutRoom.madeRoom.isEmpty)
        context.gates.setting = .shown
        controller.revealItemTemporarily("com.l:L2")
        #expect(controller.currentPlan().hiddenApps.contains("com.l"), "an automatic Present can't admit L through its sibling")
    }

    @Test("A lock turned on while room is in force re-plans, and the room ends")
    func lockTurnedOn() async throws {
        let (controller, hider, context) = try make()
        await reveal(controller)
        #expect(hider.plans.last?.madeRoom.isEmpty == false)
        context.locked = [.hidden]
        context.lockOn = true
        controller.replanRoom()
        await controller.applyNow()
        #expect(hider.plans.last?.madeRoom.isEmpty == true)
    }

    // MARK: Gates changing mid-reveal (items 4, 5)

    @Test("Always show, the setting off, a switch to Per-app and a hold each end the room mid-reveal; the hold's end brings it back")
    func gatesMidReveal() async throws {
        let changes: [(String, (Context, Hider) -> Void)] = [
            ("always shown", { context, _ in context.gates.hiddenAlwaysShown = true }),
            ("setting off", { context, _ in context.gates.setting = .off }),
            ("Per-app", { _, hider in hider.isPerApp = true }),
            ("held", { context, _ in context.gates.hiddenHeld = true }),
        ]
        for (name, change) in changes {
            let (controller, hider, context) = try make()
            await reveal(controller)
            change(context, hider)
            controller.replanRoom()
            await controller.applyNow()
            #expect(hider.plans.last?.madeRoom.isEmpty == true, "\(name)")
            #expect(hider.plans.last?.hiddenApps.contains("com.v1") == false, "\(name)")
        }
        let (controller, hider, context) = try make()
        await reveal(controller)
        context.gates.hiddenHeld = true
        controller.replanRoom()
        await controller.applyNow()
        context.gates.hiddenHeld = false
        controller.replanRoom()
        await controller.applyNow()
        #expect(hider.plans.last?.madeRoom == ["com.v1:V1", "com.v2:V2"], "the user's reveal is still in force: room again")
    }

    @Test("With the setting off, a gate change runs no apply; with room in force it does")
    func replanOnlyWhenRoomCouldChange() async throws {
        let (controller, hider, context) = try make(.off)
        await reveal(controller)
        let count = hider.plans.count
        context.gates.dragging = true
        controller.replanRoom()
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(hider.plans.count == count, "no apply")
        let (other, otherHider, _) = try make()
        await reveal(other)
        let otherCount = otherHider.plans.count
        other.replanRoom()
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(otherHider.plans.count == otherCount + 1, "room in force: one apply")
    }

    @Test("A room re-plan whose effective plan is unchanged reports no change, so it queues no repair")
    func unchangedReplanQueuesNoRepair() async throws {
        let (controller, _, context) = try make()
        await reveal(controller)
        let changes = context.changes
        controller.replanRoom()
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(context.changes == changes, "no hidingDidChange")
        controller.refresh()
        await controller.applyNow()
        #expect(context.changes == changes + 1, "any other apply still reports")
    }

    @Test("Always-show turning on or off asks for a re-plan, even with the reveal already in force")
    func alwaysShowAsksForAReplan() {
        var enabled = false
        var revealed: MenuBarSectionName? = .hidden
        var replans = 0
        let alwaysShow = AlwaysShowHiddenItemsController(
            activeDisplayID: { 1 },
            alwaysShow: { _ in enabled },
            usesThawBar: { _ in false },
            standsDownForZen: { false },
            revealedSection: { revealed },
            reveal: { revealed = $0 },
            resetPresentation: {},
            replan: { replans += 1 }
        )
        enabled = true
        alwaysShow.synchronize()
        #expect(replans == 1 && revealed == .hidden, "the reveal in force isn't made again, but it's re-planned")
        alwaysShow.synchronize()
        #expect(replans == 1, "no change, no re-plan")
        enabled = false
        alwaysShow.synchronize()
        #expect(replans == 2)
    }

    // MARK: A ⌘-drag (item 7)

    @Test("A ⌘-drag during the user's reveal gives Shown items back, and its end makes the room again")
    func dragMidReveal() async throws {
        let (controller, hider, context) = try make()
        await reveal(controller)
        context.gates.dragging = true
        controller.dragStarted()
        await controller.applyNow()
        #expect(hider.plans.last?.madeRoom.isEmpty == true, "no room while an item is dragged")
        context.gates.dragging = false
        controller.dragEnded()
        await settle(controller)
        #expect(hider.plans.last?.madeRoom == ["com.v1:V1", "com.v2:V2"], "the user's reveal makes its room again")
    }

    @Test("A drag that starts and ends while the room's activation is suspended still has a plan without room installed")
    func dragAcrossASuspendedActivation() async throws {
        let (controller, hider, context) = try make()
        var resume: CheckedContinuation<Void, Never>?
        hider.suspend = { await withCheckedContinuation { resume = $0 } }
        controller.pendingReveal = (.request, 1, false)
        controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
        for _ in 0 ..< 50 where resume == nil {
            await Task.yield()
        }
        #expect(resume != nil, "the room's activation is suspended")
        context.gates.dragging = true
        controller.dragStarted()
        context.gates.dragging = false
        controller.dragEnded()
        resume?.resume()
        await settle(controller)
        #expect(hider.installed.first?.madeRoom.isEmpty == false, "the suspended activation made room")
        #expect(hider.installed.dropFirst().contains { $0.madeRoom.isEmpty }, "the drag's release was installed")
        #expect(hider.installed.last?.madeRoom.isEmpty == false, "and the room came back after it")
    }

    // MARK: The estimate, from the drawn bar (item 8)

    @Test("The estimate is the drawn row's: a split app, a presented app, a folded item and another display free nothing")
    func freedWidthFromTheDrawnRow() async throws {
        let (_, _, context) = try make(.leftOfIcon)
        context.savedSectionOrder = ["visible": ["com.v1:V1", "com.s:S1", "com.p:P", "com.v2:V2"], "hidden": ["com.h:H", "com.s:S2"]]
        context.displays[2] = CGRect(x: 0, y: -1000, width: 2000, height: 1000)
        let icon = MenuBarItem(
            tag: .visibleControlItem, windowID: 900, ownerPID: 1, sourcePID: 1,
            bounds: CGRect(x: 250, y: 0, width: 20, height: 24), title: MenuBarItemTag.visibleControlItem.title, isOnScreen: true
        )
        context.liveItems = [
            Self.item("com.v1", "V1", x: 100, width: 30), Self.item("com.s", "S1", x: 140, width: 40),
            Self.item("com.p", "P", x: 190, width: 20), Self.item("com.u", "U", x: 215, width: 25),
            Self.item("com.v9", "V9", x: 100, y: -988, width: 50), icon, Self.item("com.v2", "V2", x: 300),
        ]
        let estimator = try controller(context, Hider())
        estimator.revealItemTemporarily("com.p:P")
        #expect(estimator.revealRoomFreedWidth(on: 1, cause: .request) == 55, "V1 and the unassigned drawn U; not S, P or V9")
        #expect(estimator.revealRoomFreedWidth(on: 2, cause: .request) == 0, "display 2 has no icon")
        context.overflowButtons[1] = 135
        #expect(estimator.revealRoomFreedWidth(on: 1, cause: .request) == 25, "V1, left of macOS's overflow button, is folded")
        context.overflowButtons[1] = nil
        context.gates.dragging = true
        #expect(estimator.revealRoomFreedWidth(on: 1, cause: .request) == 0, "a drag's reveal makes none")
        context.gates.dragging = false
        #expect(estimator.revealRoomFreedWidth(on: 1, cause: .automatic) == 0, "nor does Rebrab's own")
    }

    @Test("Left of the icon is the drawn order: the icon missing from the record still counts, and an owner on both sides stays")
    func leftOfIconFromTheDrawnOrder() async throws {
        let row = RevealRoomRow.make(
            items: [
                Self.item("com.a", "A", x: 100), Self.item("com.s", "S1", x: 130),
                MenuBarItem(
                    tag: .visibleControlItem, windowID: 900, ownerPID: 1, sourcePID: 1,
                    bounds: CGRect(x: 160, y: 0, width: 20, height: 24), title: MenuBarItemTag.visibleControlItem.title, isOnScreen: true
                ),
                Self.item("com.s", "S3", x: 190), Self.item("com.b", "B", x: 220),
            ],
            display: CGRect(x: 0, y: 0, width: 2000, height: 1000),
            overflowButtonMaxX: nil
        )
        let iconItem = MenuBarItem(
            tag: .visibleControlItem, windowID: 900, ownerPID: 1, sourcePID: 1,
            bounds: .zero, title: MenuBarItemTag.visibleControlItem.title, isOnScreen: true
        )
        #expect(row.icon == iconItem.canonicalIdentifier, "the real control item's canonical identifier")
        let rule = HidingPlan.RevealRoom.leftOfIcon(visibleOrder: row.identifiers, icon: row.icon ?? "")
        let assignment: [String: MenuBarSectionName] = ["com.a:A": .visible, "com.s:S1": .visible, "com.s:S3": .visible, "com.b:B": .visible]
        let plan = HidingPlan.make(
            assignment: assignment, revealed: .hidden, presenting: [], presentingIdentifiers: [], ownBundleIDs: [], room: rule
        )
        #expect(plan.hiddenApps == ["com.a"], "S has an item right of the icon, so it stays shown")
    }

    // MARK: Transitions (item 6)

    @Test("A profile apply, a layout reset and a display change end the room")
    func transitionsEndRoom() async throws {
        let ends: [(String, (RebrabSectionController, Hider) -> Void)] = [
            ("profile", { controller, _ in controller.applyProfileLayout(itemSectionMap: [:], itemOrder: [:]) }),
            ("reset", { controller, _ in controller.resetAssignment(to: ["com.v1:V1": .visible, "com.v2:V2": .visible, "com.h:H": .hidden]) }),
            ("display change", { controller, _ in controller.endRoom(because: "the displays changed") }),
        ]
        for (name, end) in ends {
            let (controller, hider, _) = try make()
            await reveal(controller)
            #expect(hider.plans.last?.madeRoom.isEmpty == false, "\(name): room first")
            end(controller, hider)
            await settle(controller)
            #expect(controller.revealOrigin == .lapsed, "\(name)")
            #expect(controller.appliedPlan.madeRoom.isEmpty, "\(name): no room in force")
        }
    }

    @Test("A MenuBarAgent restart installs the plan without room, and its retry hears when that failed")
    func agentRestartInstallsThePlanWithoutRoom() async throws {
        let (controller, hider, _) = try make()
        await reveal(controller)
        #expect(controller.endRoom(because: "MenuBarAgent restarted"), "room was in force")
        // endRoom leaves an apply scheduled. Let it run before arming the failure, so the failure is the retry's own
        // apply's whatever order the two take (#443).
        await settle(controller)
        #expect(hider.installed.last?.madeRoom.isEmpty == true, "the plan without room")
        let installs = hider.installed.count
        hider.results = [false]
        await #expect(throws: RoomPlanNotInstalled.self) { try await controller.applyNowReportingFailure() }
        #expect(hider.installed.count == installs, "the retry's apply failed and nothing installed after it")
        try await controller.applyNowReportingFailure()
        #expect(hider.installed.count == installs + 1)
        #expect(hider.installed.last?.madeRoom.isEmpty == true)
    }

    // MARK: Round 2's findings

    @Test("The row is read once, as the user's reveal starts: left of the icon keeps its room though the hidden items aren't drawn")
    func storedRowKeepsTheRoom() async throws {
        let (controller, hider, context) = try make(.leftOfIcon)
        let icon = MenuBarItem(
            tag: .visibleControlItem, windowID: 900, ownerPID: 1, sourcePID: 1,
            bounds: CGRect(x: 250, y: 0, width: 20, height: 24), title: MenuBarItemTag.visibleControlItem.title, isOnScreen: true
        )
        context.liveItems.append(icon)
        await reveal(controller)
        #expect(hider.plans.last?.madeRoom == ["com.v1:V1", "com.v2:V2"])
        // Room hides V1 and V2: the bar no longer draws them.
        context.liveItems.removeAll { ["V1", "V2"].contains($0.title) }
        controller.refresh()
        await controller.applyNow()
        #expect(hider.plans.last?.madeRoom == ["com.v1:V1", "com.v2:V2"], "a refresh keeps it")
        #expect(controller.revealRoomFreedWidth(on: 1, cause: .request) == 54, "the estimate in force is the stored row's too")
        controller.replanRoom()
        await settle(controller)
        #expect(hider.plans.last?.madeRoom == ["com.v1:V1", "com.v2:V2"], "a re-plan keeps it")
        // Hide Shown items, with an unassigned drawn item: it stays hidden after it stops being drawn.
        let (shown, shownHider, shownContext) = try make()
        shownContext.liveItems.append(Self.item("com.u", "U", x: 180))
        await reveal(shown)
        #expect(shownHider.plans.last?.madeRoom.contains("com.u:U") == true)
        shownContext.liveItems.removeAll { $0.title == "U" }
        shown.refresh()
        await shown.applyNow()
        #expect(shownHider.plans.last?.madeRoom.contains("com.u:U") == true)
    }

    @Test("With the setting off, a ⌘-drag and a transition during the user's reveal run no apply and report no change")
    func settingOffRunsNothing() async throws {
        let (controller, hider, context) = try make(.off)
        await reveal(controller)
        let plans = hider.plans.count, changes = context.changes
        context.gates.dragging = true
        controller.dragStarted()
        context.gates.dragging = false
        controller.dragEnded()
        #expect(!controller.endRoom(because: "a display change"))
        await settle(controller, applying: false)
        #expect(hider.plans.count == plans, "no apply")
        #expect(context.changes == changes, "no hidingDidChange, so no repair")
        #expect(controller.revealOrigin == .lapsed, "the transition still ends the reveal's room")
        // A later switch to a room setting can't make room from the row read before the transition.
        context.gates.setting = .shown
        controller.replanRoom()
        await settle(controller)
        #expect(hider.plans.last?.madeRoom.isEmpty == true)
    }

    @Test("A reveal forced onto the bar makes no room, whatever asked for it")
    func forcedInlineMakesNoRoom() async throws {
        let (controller, hider, _) = try make()
        controller.pendingReveal = (.request, 1, true)
        controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
        await controller.applyNow()
        #expect(controller.revealOrigin == .drag)
        #expect(hider.plans.last?.madeRoom.isEmpty == true)
    }

    @Test("An unassigned drawn item joins the room only if the rule hides it: the plan with room never hides less")
    func unassignedOnlyWhenHidden() async throws {
        // X's one assigned item is in Always Hidden, concealed while Hidden is revealed, so X is hidden. Its unassigned
        // drawn X1 is right of the icon: the rule doesn't hide it, so taking it as Visible would show X.
        let context = Context()
        context.savedSectionOrder = ["visible": ["com.v1:V1", "com.v2:V2"], "hidden": ["com.h:H"], "alwaysHidden": ["com.x:A2"]]
        let icon = MenuBarItem(
            tag: .visibleControlItem, windowID: 900, ownerPID: 1, sourcePID: 1,
            bounds: CGRect(x: 250, y: 0, width: 20, height: 24), title: MenuBarItemTag.visibleControlItem.title, isOnScreen: true
        )
        context.liveItems = [
            Self.item("com.v1", "V1", x: 100, width: 30), Self.item("com.v2", "V2", x: 140), Self.item("com.h", "H", x: 60),
            icon, Self.item("com.x", "X1", x: 300),
        ]
        context.gates.setting = .leftOfIcon
        let controller = try controller(context, Hider())
        await reveal(controller)
        let withRoom = controller.currentPlan()
        context.gates.setting = .off
        let withoutRoom = controller.currentPlan()
        #expect(withoutRoom.hiddenApps.contains("com.x"))
        #expect(withRoom.hiddenApps.contains("com.x"), "X stays hidden with room")
        #expect(withRoom.hiddenApps.isSuperset(of: withoutRoom.hiddenApps))
        #expect(withRoom.madeRoom == ["com.v1:V1", "com.v2:V2"])
    }

    @Test("A show() for a reveal already in force drops the pending cause, so the next reveal can't take it")
    func pendingRevealClearedOnEarlyReturn() async throws {
        let (controller, _, _) = try make()
        await reveal(controller)
        controller.pendingReveal = (.request, 2, false)
        controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
        #expect(controller.pendingReveal == nil)
    }

    @Test("The real controller's repair candidates leave a room-hidden item alone while room is in force, and take it back after")
    func repairCandidatesFollowTheRoom() async throws {
        let (controller, _, context) = try make()
        let v1 = try #require(context.liveItems.first { $0.title == "V1" })
        let candidates = { controller.visibleRepairCandidates(context.liveItems).map(\.canonicalIdentifier) }
        #expect(candidates() == ["com.v1:V1", "com.v2:V2"], "H is Hidden's")
        await reveal(controller)
        #expect(candidates().isEmpty && controller.isRoomConcealed(v1))
        controller.hideRevealedSections()
        await controller.applyNow()
        #expect(candidates() == ["com.v1:V1", "com.v2:V2"])
    }

    @Test("The repair's candidates: assigned Visible app items less what room conceals; a parked one stays a candidate")
    func postRestrictionCandidates() {
        let concealed = Self.item("com.a", "A", x: 100), parked = Self.item("com.p", "P", x: -1), hidden = Self.item("com.h", "H", x: 60)
        let icon = MenuBarItem(
            tag: .visibleControlItem, windowID: 900, ownerPID: 1, sourcePID: 1,
            bounds: CGRect(x: 250, y: 0, width: 20, height: 24), title: MenuBarItemTag.visibleControlItem.title, isOnScreen: true
        )
        let sections: [String: MenuBarSectionName] = ["com.h:H": .hidden]
        let section: (MenuBarItem) -> MenuBarSectionName = { sections[$0.canonicalIdentifier] ?? .visible }
        let candidates = PostRestrictionCandidates.visible([concealed, parked, hidden, icon], section: section, roomConcealed: ["com.a:A"])
        #expect(candidates.map(\.canonicalIdentifier) == ["com.p:P"])
        #expect(PostRestrictionCandidates.visible([concealed], section: section, roomConcealed: []).map(\.canonicalIdentifier) == ["com.a:A"])
    }

    @Test("The repairs' rule: a Visible item is a candidate unless a reveal's room conceals it")
    func repairRule() {
        #expect(RoomRepairRule.isVisibleCandidate(section: .visible, identifier: "com.a:A", roomConcealed: []))
        #expect(!RoomRepairRule.isVisibleCandidate(section: .visible, identifier: "com.a:A", roomConcealed: ["com.a:A"]))
        #expect(!RoomRepairRule.isVisibleCandidate(section: .hidden, identifier: "com.a:A", roomConcealed: []))
    }
}

/// A stand-down changes hiding's availability, which resets the controller's record of macOS's overflow
/// (overflowAvailabilityChanged). That record is the controller's own (#217), so this needs no other suite's
/// serialization.
extension RevealRoomWiringTests {
    @Test("A stand-down ends the reveal's room, and a resume doesn't bring it back", .timeLimit(.minutes(2)))
    func standDownEndsTheRoom() async throws {
        let context = RevealRoomWiringTests.Context()
        context.savedSectionOrder = ["visible": ["com.v1:V1"], "hidden": ["com.h:H"]]
        context.liveItems = [RevealRoomWiringTests.item("com.v1", "V1", x: 100), RevealRoomWiringTests.item("com.h", "H", x: 60)]
        context.gates.setting = .shown
        let hider = RevealRoomWiringTests.Hider()
        let suites = ScratchSuites(prefix: "RevealRoomStandDown")
        let controller = try RebrabSectionController(context: context, hider: hider, defaults: #require(suites.make()), ownBundleIDs: [])
        controller.pendingReveal = (.request, 1, false)
        controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
        await controller.applyNow()
        #expect(!controller.appliedPlan.madeRoom.isEmpty, "room first")
        hider.unavailableReason = "standing down"
        controller.refreshHidingAvailability()
        hider.unavailableReason = nil
        controller.refreshHidingAvailability()
        await controller.applyNow()
        #expect(controller.revealOrigin == .lapsed)
        #expect(controller.appliedPlan.madeRoom.isEmpty, "the resume makes no room from the kept reveal")
    }
}
