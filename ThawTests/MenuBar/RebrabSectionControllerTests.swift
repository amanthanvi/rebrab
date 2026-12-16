//
//  RebrabSectionControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

// MARK: - Doubles

/// A hiding backend that records each plan it is handed.
@MainActor
private final class RecordingHider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    private(set) var plans: [HidingPlan] = []
    private(set) var presented: [Set<String>] = []

    var last: HidingPlan? {
        plans.last
    }

    var succeeds = true
    var retainsOldAssertion = false
    private(set) var wantedHidden: [Set<String>] = []

    func userWantsHidden(_ bundleIDs: Set<String>) {
        wantedHidden.append(bundleIDs)
    }

    /// Whether each apply ran marked as an explicit Layout edit.
    private(set) var applyFlags: [Bool] = []

    /// Holds the next apply, once recorded, until release().
    var suspends = false
    private var held: CheckedContinuation<Void, Never>?

    var isSuspended: Bool {
        held != nil
    }

    func release() {
        held?.resume()
        held = nil
    }

    func apply(_ plan: HidingPlan, presenting: Set<String>) async -> HidingApplyOutcome {
        plans.append(plan)
        presented.append(presenting)
        applyFlags.append(ExplicitLayoutEdit.isActive)
        if suspends {
            suspends = false
            await withCheckedContinuation { held = $0 }
        }
        if !succeeds, retainsOldAssertion { return .failed }
        return .applied(succeeds ? plan : HidingPlan())
    }
}

/// The app side of the controller, answered from fields.
@MainActor
private final class FakeContext: SectionControlContext {
    var liveItems: [MenuBarItem] = []
    var savedSectionOrder: [String: [String]] = [:]
    var tempShowInterval: TimeInterval = 1
    var openMenus: Set<String> = []
    private(set) var hidingChanges = 0
    private(set) var restoredOrders: [MenuBarSectionName] = []
    var roomGates = RevealRoomGates()
    func revealRoomGates(on _: CGDirectDisplayID?) -> RevealRoomGates { roomGates }

    func isMenuOpen(forItem identifier: String) async -> Bool {
        openMenus.contains(identifier)
    }

    /// Whether each hidingDidChange ran marked as an explicit Layout edit.
    private(set) var hidingChangeFlags: [Bool] = []

    func hidingDidChange() {
        hidingChanges += 1
        hidingChangeFlags.append(ExplicitLayoutEdit.isActive)
    }

    private(set) var revealStarts: [Bool] = []

    func revealWillStart(alreadyRevealed: Bool) {
        revealStarts.append(alreadyRevealed)
    }

    func restoreOrder(revealing section: MenuBarSectionName) async {
        restoredOrders.append(section)
    }

    private(set) var committedOrders = 0

    func orderDidCommit() {
        committedOrders += 1
    }

    var lockedSections: Set<MenuBarSectionName> = []
    var openedItems: Set<String> = []

    func isOpenedItem(_ key: String) -> Bool {
        openedItems.contains(key)
    }

    /// The gate a capture lease is read from, when a test gives one (#499).
    weak var gate: RevealGate?

    func isCaptureLeased(_ key: String) -> Bool {
        gate?.isCaptureLeased(key) ?? false
    }

    private(set) var endedPresentations: [String] = []
    func presentationEnded(_ key: String, grantID _: UInt64?) {
        endedPresentations.append(key)
        openedItems.remove(key)
    }

    var isAnyRevealLockOn = false
    var refusesMoves = false
    func allowsMove(_: [String], to _: MenuBarSectionName) -> Bool {
        !refusesMoves
    }
}

private func item(_ bundle: String, _ title: String, x: CGFloat = 100, width: CGFloat = 24) -> MenuBarItem {
    MenuBarItem(
        tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
        windowID: CGWindowID(x) + 1,
        ownerPID: 100,
        sourcePID: 999_200,
        bounds: CGRect(x: x, y: 0, width: width, height: 24),
        title: title,
        isOnScreen: true
    )
}

// MARK: - The layout record

@MainActor
@Suite("The section layout record")
struct SectionLayoutRecordTests {
    @Test("A saved order seeds membership and order, and an item listed twice keeps its first section")
    func seedsFromSavedOrder() {
        let record = SectionLayoutRecord(savedOrder: [
            "visible": ["com.a:A", "com.b:B"],
            "hidden": ["com.c:C", "com.a:A"],
        ])
        #expect(record.assignment == ["com.a:A": .visible, "com.b:B": .visible, "com.c:C": .hidden])
        #expect(record.members(of: .visible) == ["com.a:A", "com.b:B"])
        #expect(record.members(of: .hidden) == ["com.c:C"])
    }

    @Test("Assigning an item moves it out of its old section's order and appends it to the new one")
    func setSectionMovesBetweenOrders() {
        var record = SectionLayoutRecord(savedOrder: ["visible": ["com.a:A", "com.b:B"], "hidden": ["com.c:C"]])
        let moved = record.setSection(.hidden, identifier: "com.a:A")
        #expect(moved)
        #expect(record.members(of: .visible) == ["com.b:B"])
        #expect(record.members(of: .hidden) == ["com.c:C", "com.a:A"])
        let again = record.setSection(.hidden, identifier: "com.a:A")
        #expect(!again, "assigning it again changes nothing")
    }

    @Test("An order keeps members it leaves out, never moves an item from another section, and adopts an unassigned one")
    func setOrderKeepsOmittedMembers() {
        var record = SectionLayoutRecord(savedOrder: ["hidden": ["com.a:A", "com.b:B", "com.c:C"], "visible": ["com.v:V"]])
        record.setOrder(["com.c:C", "com.a:A", "com.v:V", "com.new:N"], for: .hidden)
        #expect(record.members(of: .hidden) == ["com.c:C", "com.a:A", "com.new:N", "com.b:B"])
        #expect(record.assignedSection(of: "com.v:V") == .visible)
        #expect(record.assignedSection(of: "com.new:N") == .hidden)
    }

    @Test("An observed order reorders recorded members only and never changes membership")
    func adoptObservedReorders() {
        var record = SectionLayoutRecord(savedOrder: ["visible": ["com.a:A", "com.b:B", "com.c:C"], "hidden": ["com.h:H"]])
        let changed = record.adoptObserved([.visible: ["com.c:C", "com.h:H", "com.a:A", "com.x:X"]])
        #expect(changed)
        #expect(record.members(of: .visible) == ["com.c:C", "com.b:B", "com.a:A"])
        #expect(record.assignedSection(of: "com.h:H") == .hidden)
        #expect(record.assignedSection(of: "com.x:X") == nil)
    }

    @Test("A profile replaces membership and order; a reset keeps the Visible order of items still in Visible")
    func profileAndReset() {
        var record = SectionLayoutRecord(savedOrder: ["visible": ["com.a:A", "com.b:B"]])
        record.applyProfile(sectionMap: ["com.a:A": "hidden", "com.z:Z": "alwaysHidden"], itemOrder: ["hidden": ["com.a:A"], "visible": ["com.b:B"]])
        #expect(record.assignment == ["com.a:A": .hidden, "com.b:B": .visible, "com.z:Z": .alwaysHidden])

        var visible = SectionLayoutRecord(savedOrder: ["visible": ["com.b:B", "com.a:A"]])
        visible.reset(to: ["com.a:A": .visible, "com.b:B": .visible, "com.c:C": .hidden])
        #expect(visible.members(of: .visible) == ["com.b:B", "com.a:A"])
        #expect(visible.members(of: .hidden) == ["com.c:C"])
    }

    @Test("The record survives a save and a load")
    func persistence() throws {
        let suites = ScratchSuites(prefix: "SectionLayoutRecordTests")
        let defaults = try #require(suites.make())
        let record = SectionLayoutRecord(savedOrder: ["hidden": ["com.a:A"], "visible": ["com.b:B"]])
        record.save(to: defaults)
        #expect(SectionLayoutRecord.load(from: defaults) == record)
    }
}

// MARK: - The hiding plan

@MainActor
@Suite("The hiding plan")
struct HidingPlanTests {
    @Test("An app is hidden only when every item of it is in a concealed section")
    func appHiddenWhenAllItemsConcealed() {
        let plan = HidingPlan.make(
            assignment: ["com.a:A1": .hidden, "com.a:A2": .alwaysHidden, "com.b:B1": .hidden, "com.b:B2": .visible],
            revealed: nil
        )
        #expect(plan.hiddenApps == ["com.a"])
        #expect(plan.splitApps == ["com.b"], "one Visible item keeps the whole app on the bar")
        #expect(plan.concealedIdentifiers == ["com.a:A1", "com.a:A2"])
    }

    @Test("Revealing Hidden shows Hidden but not Always Hidden; revealing Always Hidden shows everything")
    func revealedSections() {
        let assignment: [String: MenuBarSectionName] = ["com.h:H": .hidden, "com.ah:AH": .alwaysHidden]
        #expect(HidingPlan.make(assignment: assignment, revealed: .hidden).hiddenApps == ["com.ah"])
        #expect(HidingPlan.make(assignment: assignment, revealed: .alwaysHidden).isEmpty)
        #expect(HidingPlan.make(assignment: assignment, revealed: nil).hiddenApps == ["com.h", "com.ah"])
    }

    @Test("A presented app and Rebrab itself are never hidden; Apple items are named by title")
    func presentingOwnAndSystem() {
        let plan = HidingPlan.make(
            assignment: [
                "com.p:P": .hidden,
                "com.amanthanvi.rebrab.dev:Thaw.Spacer.1": .hidden,
                "com.apple.MenuBarAgent:com.apple.menuextra.wifi": .hidden,
            ],
            revealed: nil,
            presenting: ["com.p"],
            ownBundleIDs: ["com.amanthanvi.rebrab.dev"]
        )
        #expect(plan.hiddenApps.isEmpty)
        #expect(plan.hiddenSystemTitles == ["com.apple.menuextra.wifi"])
        #expect(MenuBarMechanism.systemItems(for: plan.hiddenSystemTitles) == [.wifi])
    }
}

// MARK: - The controller

@MainActor
@Suite("Rebrab's section controller")
struct RebrabSectionControllerTests {
    private let suites = ScratchSuites(prefix: "RebrabSectionControllerTests")

    private func make(
        saved: [String: [String]] = [:],
        hider: RecordingHider = RecordingHider()
    ) throws -> (RebrabSectionController, RecordingHider, FakeContext, UserDefaults) {
        let defaults = try #require(suites.make())
        let context = FakeContext()
        context.savedSectionOrder = saved
        let controller = RebrabSectionController(context: context, hider: hider, defaults: defaults, ownBundleIDs: ["com.rebrab"])
        return (controller, hider, context, defaults)
    }

    @Test("Moving an item to Hidden hides its app; showing Hidden reveals it; hiding conceals it again")
    func hideRevealRehide() async throws {
        let (controller, hider, context, _) = try make(saved: ["visible": ["com.fx:FX"]])
        let fixture = item("com.fx", "FX")
        context.liveItems = [fixture]

        controller.setSection(.hidden, item: fixture)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"])
        #expect(controller.section(for: fixture) == .hidden)
        #expect(controller.isSectionHidden(.hidden))
        #expect(controller.isSectionHidden(.visible), "the icon's section reads hidden, so a click on the icon shows")
        #expect(controller.effectivelyConcealedIdentifiers == ["com.fx:FX"])

        controller.show(.visible)
        #expect(controller.revealedSection == .hidden, "the Rebrab icon reveals Hidden")
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.isEmpty == true)
        #expect(!controller.isSectionHidden(.hidden))
        #expect(!controller.isSectionHidden(.visible), "so the next click hides again")

        controller.hideRevealedSections()
        await controller.applyNow()
        #expect(controller.revealedSection == nil)
        #expect(hider.last?.hiddenApps == ["com.fx"])
        #expect(context.hidingChanges > 0)
    }

    /// MB-SEC-056: the reveal lock's own check is at the reveal; the plan is the backstop for one that missed it.
    @Test("A locked section stays hidden in the plan however it was revealed, and its items aren't presented")
    func lockedSectionStaysHidden() async throws {
        let (controller, hider, context, _) = try make(saved: ["visible": ["com.fx:FX"]])
        let fixture = item("com.fx", "FX")
        context.liveItems = [fixture]
        controller.setSection(.hidden, item: fixture)
        context.lockedSections = [.hidden]

        controller.show(.visible)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"], "a reveal of a locked Hidden shows nothing")

        controller.hideRevealedSections()
        controller.revealItemTemporarily("com.fx:FX")
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"], "nor does presenting one of its items")
        #expect(hider.presented.last?.isEmpty == true)

        context.openedItems = ["com.fx:FX"]
        controller.refresh()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.isEmpty == true, "an item opened on its own shows while its section stays locked")

        context.openedItems = []
        context.lockedSections = []
        controller.refresh()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.isEmpty == true, "unlocked, the presented item shows")
    }

    /// #108 council round 1, finding 7: hiding is per app.
    @Test("An app with a Hidden and an Always Hidden item stays hidden while Hidden shows and Always Hidden is locked")
    func lockedSiblingKeepsItsAppHidden() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.mixed:H"], "alwaysHidden": ["com.mixed:A"], "visible": ["com.split:V"]])
        context.liveItems = [item("com.mixed", "H"), item("com.mixed", "A"), item("com.split", "V"), item("com.split", "A")]
        controller.setSection(.alwaysHidden, item: item("com.split", "A"))
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.contains("com.mixed") == true)

        context.lockedSections = [.alwaysHidden]
        controller.show(.hidden)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.contains("com.mixed") == true, "its Always Hidden item would show with the app")
        #expect(hider.last?.shownApps.contains("com.split") == true, "an app with an item in Visible can't be protected")

        context.lockedSections = []
        controller.refresh()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.contains("com.mixed") == false, "unlocked, it shows with Hidden")
    }

    @Test("An unassigned item of a locked app is placed with it and doesn't let the app show")
    func unassignedSiblingStaysHidden() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        context.liveItems = [item("com.fx", "FX"), item("com.fx", "New")]
        await controller.applyNow()
        #expect(controller.section(for: "com.fx:New") == .hidden, "placed with its hidden app")
        context.lockedSections = [.hidden]
        controller.show(.hidden)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"])
    }

    /// #108 council round 1, finding 6, settled live on 2026-11-27: with a locked section kept concealed during the bridge,
    /// Notification Center didn't open, so the bridge shows the whole bar, locked sections too. The accepted limit.
    @Test("The Clock bridge shows the whole bar for Notification Center, a locked section too; outside it the lock holds")
    func clockBridgeShowsLockedSections() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.fx:FX"], "alwaysHidden": ["com.deep:D"]])
        context.liveItems = [item("com.fx", "FX"), item("com.deep", "D")]
        context.lockedSections = [.alwaysHidden]
        controller.bridgingClock = true
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.isEmpty == true, "Notification Center needs the bar shown while the Clock is bridged")

        controller.bridgingClock = false
        controller.refresh()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.contains("com.deep") == true, "once the bridge ends, the locked section is hidden again")
    }

    /// #108 council round 2, finding 1: owners come from assignments, never from the last applied plan, so a plan that
    /// showed everything (the Clock bridge) can't make an unassigned sibling read as Visible and show its app.
    @Test("After a Clock bridge cycle, an app with an unassigned sibling of a locked item is hidden again")
    func clockBridgeCycleKeepsAppHidden() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        context.liveItems = [item("com.fx", "FX"), item("com.fx", "New")]
        context.lockedSections = [.hidden]
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"])
        controller.bridgingClock = true
        controller.refresh()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.isEmpty == true, "the bridge shows the bar")
        controller.endClockActivationBridge()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"], "once it ends, the locked app is hidden again")
    }

    @Test("Unlock, reveal and relock leave the locked app hidden")
    func unlockRevealRelock() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        context.liveItems = [item("com.fx", "FX"), item("com.fx", "New")]
        controller.show(.hidden)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.contains("com.fx") == false, "unlocked, Hidden shows")
        controller.hideRevealedSections()
        context.lockedSections = [.hidden]
        controller.refresh()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"])
    }

    @Test("The lock only ever adds hiding: a locked plan hides at least what the plan without it hides", arguments: [
        MenuBarSectionName?.none, .hidden, .alwaysHidden,
    ])
    func lockOnlyAddsHiding(revealed: MenuBarSectionName?) async throws {
        let (controller, _, context, _) = try make(saved: [
            "visible": ["com.split:V", "com.plain:V"],
            "hidden": ["com.mixed:H", "com.fx:FX", "com.split:H"],
            "alwaysHidden": ["com.mixed:A", "com.deep:D", "com.split:A"],
        ])
        context.liveItems = [item("com.fx", "New"), item("com.deep", "New"), item("com.split", "New")]
        if let revealed { controller.show(revealed) }
        for locked in [Set<MenuBarSectionName>([.hidden]), [.alwaysHidden], [.hidden, .alwaysHidden]] {
            context.lockedSections = []
            let base = controller.currentPlan().hiddenApps
            context.lockedSections = locked
            let withLock = controller.currentPlan().hiddenApps
            #expect(withLock.isSuperset(of: base), "locked \(locked) with \(String(describing: revealed)) revealed")
        }
    }

    /// The Clock bridge's time, driven by a test: now, and each wait the bridge starts, resumed when the test says.
    @MainActor
    private final class BridgeTime {
        var now = ContinuousClock.now
        var waits: [(until: ContinuousClock.Instant, resume: CheckedContinuation<Void, Never>)] = []

        var time: ClockBridgeTime {
            ClockBridgeTime(now: { self.now }, sleep: { until in await withCheckedContinuation { self.waits.append((until, $0)) } })
        }

        /// Waits for the bridge to start its next wait, a turn or so after it took the lease.
        func nextWait(after count: Int) async throws -> (until: ContinuousClock.Instant, resume: CheckedContinuation<Void, Never>) {
            for _ in 0..<200 where waits.count <= count {
                await Task.yield()
            }
            return try #require(waits.count > count ? waits[count] : nil, "the bridge started its wait")
        }
    }

    /// Waits a while for the hider to get more plans than count.
    private func waitForPlans(_ hider: RecordingHider, beyond count: Int) async throws {
        for _ in 0..<50 where hider.plans.count <= count {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// #108 council round 2, finding 6, and round 3, finding 8: with a lock configured, the bridge shows the bar for a fixed
    /// time from the lease, and the plan is made again then, while the lease is still held. The bridge's time is the test's
    /// (#276), so what the backend got and the re-apply at the fixed end are checked on every run, however busy the main
    /// actor is.
    @Test("With a lock configured, the Clock bridge conceals again at its fixed end, the lease still held, however much input came")
    func lockedClockBridgeHasAFixedEnd() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        let time = BridgeTime()
        controller.clockBridgeTime = time.time
        context.liveItems = [item("com.fx", "FX")]
        await controller.applyNow()
        context.isAnyRevealLockOn = true
        // A grant current at the start: Hidden isn't locked yet, but a lock is configured.
        #expect(controller.beginClockActivationBridge(scope: .global))
        let acquired = try #require(controller.clockBridgeAcquired)
        #expect(acquired == time.now, "the lease is taken on the bridge's clock")
        let end = acquired + RebrabSectionController.lockedClockBridgeLimit
        #expect(controller.currentPlan().hiddenApps.isEmpty, "the bridge shows the bar")
        #expect(!controller.beginClockActivationBridge(scope: .global), "a second click or key starts nothing")
        #expect(controller.clockBridgeAcquired == acquired)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.isEmpty == true, "the bridge shows the bar")
        #expect(controller.isClockBridgeShowingBar(at: end - .milliseconds(1)))
        #expect(!controller.isClockBridgeShowingBar(at: end))
        context.lockedSections = [.hidden]
        let plans = hider.plans.count
        let wait = try await time.nextWait(after: 0)
        #expect(wait.until == end, "the bridge waits for its fixed end")
        // The fixed end: no applyNow here, so only the re-apply the bridge scheduled can add a plan.
        time.now = end
        wait.resume.resume()
        try await waitForPlans(hider, beyond: plans)
        #expect(hider.plans.count > plans, "the scheduled re-apply ran")
        #expect(hider.last?.hiddenApps == ["com.fx"], "concealed at the fixed end, the lease still held")
        #expect(controller.bridgingClock)
        controller.endClockActivationBridge()
    }

    @Test("A Clock bridge lease that ended re-applies nothing at its fixed end: only the current lease's end counts")
    func endedLeaseDoesNothingAtItsEnd() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        let time = BridgeTime()
        controller.clockBridgeTime = time.time
        context.liveItems = [item("com.fx", "FX")]
        await controller.applyNow()
        context.isAnyRevealLockOn = true
        #expect(controller.beginClockActivationBridge(scope: .global))
        let first = try await time.nextWait(after: 0)
        controller.endClockActivationBridge()
        await controller.applyNow()
        time.now += .seconds(5)
        #expect(controller.beginClockActivationBridge(scope: .global))
        _ = try await time.nextWait(after: 1)
        await controller.applyNow()
        let plans = hider.plans.count
        time.now = first.until
        first.resume.resume()
        try await waitForPlans(hider, beyond: plans)
        #expect(hider.plans.count == plans, "the first lease's end found another lease, so it did nothing")
        controller.endClockActivationBridge()
    }

    @Test("The Clock bridge's time defaults to the continuous clock")
    func bridgeTimeDefaultsToTheContinuousClock() {
        let before = ContinuousClock.now
        let now = ClockBridgeTime().now()
        let after = ContinuousClock.now
        #expect(before <= now && now <= after)
    }

    /// #108 council round 3, finding 1: per-app hiding shows an app whose item is presented, so the presented set the
    /// backend gets must leave out an item whose app has an item behind a lock.
    @Test("An automatic reveal of a Hidden item leaves its app hidden and out of the backend's presenting while its Always Hidden item is locked")
    func automaticSiblingRevealKeepsAppHidden() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.mixed:H"], "alwaysHidden": ["com.mixed:A"]])
        context.liveItems = [item("com.mixed", "H"), item("com.mixed", "A")]
        context.lockedSections = [.alwaysHidden]
        controller.revealItemTemporarily("com.mixed:H")
        await controller.applyNow()
        #expect(hider.presented.last?.contains("com.mixed") == false, "the backend isn't told to show the app")
        #expect(hider.last?.hiddenApps.contains("com.mixed") == true)

        context.openedItems = ["com.mixed:H"]
        controller.refresh()
        await controller.applyNow()
        #expect(hider.presented.last?.contains("com.mixed") == true, "an item opened after asking is presented")

        controller.concealTemporarilyRevealedItem("com.mixed:H")
        await controller.applyNow()
        #expect(context.endedPresentations == ["com.mixed:H"], "its grant ends with the presentation")
        #expect(hider.presented.last?.isEmpty == true)
        #expect(hider.last?.hiddenApps.contains("com.mixed") == true, "concealing restores the hide")
    }

    @Test("A commit that would take a key out of a locked section writes nothing")
    func commitRefusesALockedMove() async throws {
        let (controller, _, context, _) = try make(saved: ["alwaysHidden": ["com.deep:D"]])
        context.refusesMoves = true
        controller.setSection(.visible, identifier: "com.deep:D")
        #expect(controller.section(for: "com.deep:D") == .alwaysHidden)
        context.refusesMoves = false
        controller.setSection(.visible, identifier: "com.deep:D")
        #expect(controller.section(for: "com.deep:D") == .visible)
    }

    /// Council round 3, 2 and round 4, 5: an item that entered the overflow is listed under its key's name, and its
    /// old identity kept its Visible assignment when the app was moved to Hidden, so the app counted as split and
    /// stayed shown. Only that case moves an absent item, and never one the user put in Always Hidden.
    @Test("Moving an app with an overflowed listed item takes its stranded assignments; nothing else moves")
    func movingAnAppTakesItsStrandedAssignments() async throws {
        let (controller, hider, context, _) = try make(saved: [
            "visible": ["com.b:B1", "com.b:D", "com.c:C", "com.c:Gone", "com.e:E", "com.e:Old"],
            "alwaysHidden": ["com.b:Deep"],
        ])
        let d = item("com.b", "D", x: 100), listed = item("com.b", "Item-1", x: 130), c = item("com.c", "C", x: 160), c2 = item("com.c", "C2", x: 190)
        let e = item("com.e", "E", x: 220)
        context.liveItems = [d, listed, c, c2, e]
        // A store of its own: a real walk in another test writes the process's when it finishes (#448).
        await TableListedIDs.$scoped.withValue(TableListedIDs()) {
            MenuBarItemAXProvider.tableListedWindowIDs.withLock { $0 = ([listed.windowID: listed.bounds], []) }
            controller.assignGroup([d, listed], to: .hidden, atomically: true)
            await controller.applyNow()
            #expect(controller.section(for: "com.b:B1") == .hidden)
            #expect(controller.section(for: "com.b:Deep") == .alwaysHidden, "an absent item the user put in Always Hidden stays there")
            #expect(hider.last?.hiddenApps == ["com.b"])
            // An app with a live item left behind keeps its other assignments: it is split, as the user made it.
            controller.setSection(.hidden, item: c)
            await controller.applyNow()
            #expect(controller.section(for: "com.c:Gone") == .visible)
            // An app with no listed overflowed item moves only what was moved.
            controller.setSection(.hidden, item: e)
            await controller.applyNow()
            #expect(controller.section(for: "com.e:Old") == .visible)
        }
    }

    /// Council round 5, 8: Rebrab's own items never move with the stranded-assignment rule.
    @Test("Rebrab's own absent items stay where they are when its live items move")
    func ownItemsAreNeverStranded() async throws {
        let (controller, _, context, _) = try make(saved: ["visible": ["com.rebrab:Gone", "com.rebrab:Live", "com.rebrab:Item-1"]])
        let live = item("com.rebrab", "Live", x: 100), listed = item("com.rebrab", "Item-1", x: 130)
        context.liveItems = [live, listed]
        await TableListedIDs.$scoped.withValue(TableListedIDs()) {
            MenuBarItemAXProvider.tableListedWindowIDs.withLock { $0 = ([listed.windowID: listed.bounds], []) }
            controller.assignGroup([live, listed], to: .hidden, atomically: false)
            await controller.applyNow()
            #expect(controller.section(for: "com.rebrab:Gone") == .visible)
        }
    }

    @Test("A Present shows one hidden app until it is concealed again, and never while its menu is open")
    func presentAndConceal() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        context.tempShowInterval = 0
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"])

        controller.revealItemTemporarily("com.fx:FX")
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.isEmpty == true)
        #expect(hider.presented.last == ["com.fx"])

        controller.concealTemporarilyRevealedItem("com.fx:FX")
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"])
    }

    @Test("Quitting Per-app closes overlapping presentations and ignores late requests")
    func exitDuringPresentation() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.fx:FX", "com.fy:FY"]])
        hider.isPerApp = true
        controller.show(.hidden)
        let first = controller.beginTemporaryItemReveal("com.fx:FX", grantID: 15)
        _ = controller.beginTemporaryItemReveal("com.fx:FX", grantID: 16)
        controller.scheduleTemporaryItemConceal("com.fx:FX", token: first)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == [])
        await controller.finishPresentationsForExit()
        #expect(hider.last?.hiddenApps == ["com.fx", "com.fy"])
        #expect(controller.activeTemporaryReveals.isEmpty)
        #expect(context.endedPresentations == ["com.fx:FX", "com.fx:FX"])
        controller.endTemporaryItemReveal("com.fx:FX", token: first)
        controller.revealItemTemporarily("com.fx:FX")
        controller.show(.hidden)
        #expect(controller.revealedSection == nil)
        #expect(controller.presenting.isEmpty)
        #expect(context.endedPresentations.count == 2)
        #expect(context.committedOrders == 0)
    }

    @Test("A switch or quit never puts an item back in a section it left while open")
    func editedDuringPresentation() async throws {
        let (controller, hider, _, _) = try make(saved: ["hidden": ["com.fx:FX", "com.fy:FY"]])
        hider.isPerApp = true
        let old = controller.beginTemporaryItemReveal("com.fx:FX")
        controller.setSection(.visible, identifier: "com.fx:FX")
        controller.endPresentationsForModeChange()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fy"])
        let fresh = controller.beginTemporaryItemReveal("com.fx:FX")
        controller.endTemporaryItemReveal("com.fx:FX", token: old)
        #expect(controller.presenting.contains("com.fx:FX"))
        #expect(fresh != old)
        await controller.finishPresentationsForExit()
        #expect(hider.last?.hiddenApps == ["com.fy"])
        #expect(controller.section(for: "com.fx:FX") == .visible)
    }

    @Test("A recovery handoff cannot re-hide anything at exit")
    func exitDuringStandDown() async throws {
        let (controller, hider, _, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        hider.isPerApp = true
        controller.revealItemTemporarily("com.fx:FX")
        await controller.applyNow()
        hider.unavailableReason = "Restoring"
        let count = hider.plans.count
        await controller.finishPresentationsForExit()
        #expect(hider.plans.count == count)
        #expect(hider.last?.hiddenApps == [])
    }

    @Test("A slow switch write cannot hold quit indefinitely, and its eventual pass conceals the item")
    func pendingQuitWrite() async throws {
        let (controller, hider, _, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        hider.isPerApp = true
        hider.suspends = true
        controller.revealItemTemporarily("com.fx:FX")
        try await waitForPlans(hider, beyond: 0)
        #expect(hider.isSuspended)
        await controller.finishPresentationsForExit(within: .milliseconds(10))
        #expect(controller.applyTickets.waiterCount == 0)
        hider.release()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"])
    }

    @Test("The layout survives a relaunch: a new controller on the same defaults reads the same record")
    func layoutPersists() async throws {
        let (controller, hider, _, defaults) = try make(saved: ["visible": ["com.a:A", "com.b:B"]])
        controller.setSection(.hidden, identifier: "com.a:A")
        controller.setSectionOrder(["com.b:B"], for: .visible)
        await controller.applyNow()

        let relaunched = RebrabSectionController(context: FakeContext(), hider: hider, defaults: defaults, ownBundleIDs: [])
        #expect(relaunched.sectionAssignment == controller.sectionAssignment)
        #expect(relaunched.sectionItemOrder == controller.sectionItemOrder)
        #expect(relaunched.section(for: "com.a:A") == .hidden)
    }

    @Test("Layout changes publish, and an observed order is adopted without moving membership")
    func layoutChangesAndAdoption() throws {
        let (controller, _, _, _) = try make(saved: ["visible": ["com.a:A", "com.b:B"]])
        var published = 0
        let subscription = controller.layoutChanges.sink { published += 1 }
        defer { subscription.cancel() }

        #expect(controller.adoptObservedOrder([.visible: ["com.b:B", "com.a:A"]]))
        #expect(controller.sectionItemOrder[.visible] == ["com.b:B", "com.a:A"])
        #expect(!controller.adoptObservedOrder([.visible: ["com.b:B", "com.a:A"]]))
        #expect(published == 1)
        let ordered = controller.ordered([item("com.a", "A"), item("com.b", "B")], in: .visible)
        #expect(ordered.map(\.uniqueIdentifier) == ["com.b:B", "com.a:A"])
    }

    @Test("Saved ranks keep equal live identities and unassigned windows in scan order")
    func stableRankTies() throws {
        let (controller, _, _, _) = try make(saved: ["visible": ["com.b:B", "com.sindresorhus.Dato:Item"]])
        let scan = [
            item("com.z", "Unassigned", x: 9),
            item("com.sindresorhus.Dato", "Morning", x: 8),
            item("com.a", "Unassigned", x: 7),
            item("com.b", "B", x: 6),
            item("com.sindresorhus.Dato", "Evening", x: 5),
        ]
        #expect(controller.ordered(scan, in: .visible).map(\.windowID) == [7, 9, 6, 10, 8])
        #expect(controller.ordered(scan, in: .hidden).map(\.windowID) == scan.map(\.windowID))
    }

    @Test("A group cannot move to a concealed section while hiding is unavailable, and says so")
    func groupRefusedWhileUnavailable() throws {
        let hider = RecordingHider()
        hider.unavailableReason = "Another menu bar manager is running"
        let (controller, _, _, _) = try make(hider: hider)
        let refusal = controller.assignGroup([item("com.a", "A")], to: .hidden, atomically: true)
        #expect(refusal == .hidingUnavailable)
        #expect(!controller.isHidingAvailable)
        #expect(controller.hidingUnavailableReason == "Another menu bar manager is running")
        #expect(controller.assignGroup([item("com.a", "A")], to: .visible, atomically: true) == nil)
    }

    @Test("The Clock bridge lifts Standard hiding for a global reveal and puts it back")
    func clockBridge() async throws {
        let (controller, hider, _, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        await controller.applyNow()
        #expect(controller.shouldBridgeClockActivation)
        #expect(!controller.beginClockActivationBridge(scope: .clockOnly))
        #expect(controller.beginClockActivationBridge(scope: .global))
        await controller.applyNow()
        #expect(hider.last?.isEmpty == true)
        controller.endClockActivationBridge()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"])
    }

    @Test("A Present stays shown while its menu is open and is hidden again once the menu closes")
    func presentWaitsForTheMenu() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.fx:FX"]])
        context.tempShowInterval = 1
        context.openMenus = ["com.fx:FX"]
        controller.revealItemTemporarily("com.fx:FX")
        controller.scheduleTemporaryItemConceal("com.fx:FX")
        try await Task.sleep(for: .milliseconds(1_400))
        #expect(controller.presenting == ["com.fx:FX"], "an open menu keeps the item shown past the interval")

        context.openMenus = []
        try await Task.sleep(for: .milliseconds(600))
        await controller.applyNow()
        #expect(controller.presenting.isEmpty)
        #expect(hider.last?.hiddenApps == ["com.fx"])
    }

    @Test("A hide the backend could not carry out is not reported as concealed")
    func failedHideIsNotConcealed() async throws {
        let hider = RecordingHider()
        hider.succeeds = false
        let (controller, _, _, _) = try make(saved: ["hidden": ["com.fx:FX"]], hider: hider)
        await controller.applyNow()
        #expect(controller.effectivelyConcealedIdentifiers.isEmpty)
        #expect(!controller.isRestrictionApplied)
    }

    @Test("The controller keeps the app context it was given")
    func contextIsRetained() throws {
        let defaults = try #require(suites.make())
        let controller = RebrabSectionController(context: FakeContext(), hider: RecordingHider(), defaults: defaults, ownBundleIDs: [])
        #expect(controller.context != nil)
    }

    @Test("A concealed item that is not drawn is rebucketed from its retained snapshot")
    func retainedSnapshotsRebucket() async throws {
        let (controller, _, context, _) = try make()
        let fixture = item("com.fx", "FX")
        context.liveItems = [fixture]
        controller.setSection(.hidden, item: fixture)
        await controller.applyNow()

        let cache = RebrabMenuBarBackend().rebucket(MenuBarItemCache(displayID: 1), hider: controller, allowsAlwaysHidden: true)
        #expect(cache[.hidden].map(\.uniqueIdentifier) == ["com.fx:FX"])
        #expect(controller.assignedSnapshotTags == [fixture.tag])
    }
}

// MARK: - The position store

@MainActor
@Suite(.serialized)
struct MechanismPositionStoreTests {
    /// A store over an in-memory table, with its own lock and journal.
    private func make(_ table: [String: Double]) -> (MechanismPositionStore, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MechanismPositionStoreTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")),
            reader: EmptyBar(),
            requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), preferences, directory)
    }

    /// A bar that draws none of the test's items, only the Clock: a drawn bar always lists it, and a read that lists
    /// nothing is no read, so nothing would be written (HiddenBarGate, #53).
    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [clockOnlyBarClock])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    /// Runs body as a writer holding the lane inside an explicit Layout edit, as a user's move is.
    private func holding<T>(_ body: () throws -> T) rethrows -> T {
        try ExplicitLayoutEdit.perform {
            try PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }, operation: body)
        }
    }

    private func table(_ preferences: InMemoryPreferences) -> [String: Double] {
        (try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))))?
            .raw.compactMapValues(\.number) ?? [:]
    }

    @Test("A move writes the moved key alone, keeps every other value exactly and journals the original")
    func moveWritesOneKey() throws {
        let (store, preferences, directory) = make([
            "module:Clock": 0, "module:BentoBox-0": 40, "status:com.example.a::A": 100.5,
            "status:com.example.b::B": 200, "status:com.example.c::C": 300,
        ])
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = item("com.example.a", "A"), c = item("com.example.c", "C")

        let wrote = holding { store.move(item: c, to: .rightOfItem(a), liveItems: [], experimentalSystemItemHiding: false) }
        #expect(wrote)
        let after = table(preferences)
        #expect(after["status:com.example.a::A"] == 100.5, "a half-point value of an entry not moved survives")
        #expect(after["status:com.example.b::B"] == 200)
        let moved = try #require(after["status:com.example.c::C"])
        #expect(moved < 100.5 && moved > 40 && moved == moved.rounded())
        let journal = try JournalStore(url: directory.appending(path: "journal.json"), lock: .at(directory.appending(path: "mechanism.lock"))).load()
        #expect(journal.table.original?["status:com.example.c::C"] == .real(300))
    }

    @Test("A key that cannot be told apart is never written")
    func ambiguousKeyIsNotWritten() {
        let (store, preferences, directory) = make(["module:Clock": 0, "status:com.example.a::A": 100])
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = table(preferences)
        let unknown = item("com.example.z", "Z")
        let moved = holding {
            store.move(item: unknown, to: .leftOfItem(item("com.example.a", "A")), liveItems: [], experimentalSystemItemHiding: false)
        }
        #expect(!moved)
        #expect(table(preferences) == before)
    }

    @Test("A write made without the lane's hold, or for an item with a same-titled sibling, writes nothing")
    func holdAndNamesakeAreRequired() {
        let (store, preferences, directory) = make([
            "module:Clock": 0, "module:BentoBox-0": 40, "status:com.example.a::A": 100, "status:com.example.c::C": 300,
        ])
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = table(preferences)
        let a = item("com.example.a", "A"), c = item("com.example.c", "C")

        #expect(!store.move(item: c, to: .rightOfItem(a), liveItems: [], experimentalSystemItemHiding: false))
        let twin = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.c"), title: "C", instanceIndex: 1),
            windowID: 99, ownerPID: 100, sourcePID: 999_200, bounds: CGRect(x: 400, y: 0, width: 24, height: 24),
            title: "C", isOnScreen: true
        )
        let moved = holding { store.move(item: c, to: .rightOfItem(a), liveItems: [a, c, twin], experimentalSystemItemHiding: false) }
        #expect(!moved)
        #expect(table(preferences) == before)
    }

    @Test("A patch under a hold the lane gave away is refused; removal deletes only named keys")
    func patchAndRemove() throws {
        let (store, preferences, directory) = make(["module:Clock": 0, "status:com.example.a::A": 100, "status:gone::Item-0": 50])
        defer { try? FileManager.default.removeItem(at: directory) }
        let stale = PositionWriteHold(label: "stale") { false }
        #expect(throws: PositionWriteRefusal.staleHold("stale")) {
            try store.patchPositions(["status:com.example.a::A": 120], hold: stale)
        }
        #expect(table(preferences)["status:com.example.a::A"] == 100)

        let current = PositionWriteHold(label: "current") { true }
        let (patched, removed) = try ExplicitLayoutEdit.perform {
            (try store.patchPositions(["status:com.example.a::A": 120], hold: current), try store.removePositions(["status:gone::Item-0"], hold: current))
        }
        #expect(patched == ["status:com.example.a::A"])
        #expect(removed == ["status:gone::Item-0"])
        #expect(table(preferences) == ["module:Clock": 0, "status:com.example.a::A": 120])
    }

    @Test("The whole-point view is read-only and rounds half points")
    func intView() {
        let (store, _, directory) = make(["module:Clock": 0, "status:com.example.a::A": 100.5])
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(store.readPositions()["status:com.example.a::A"] == 101 || store.readPositions()["status:com.example.a::A"] == 100)
        #expect(store.currentPositions().count == 2)
    }
}

// MARK: - Session rules

@MainActor
@Suite("Menu bar control session rules")
struct MenuBarControlSessionRuleTests {
    @Test("Bartender, Thaw and another Rebrab build are conflicting managers; this build and other apps are not")
    func conflictingManagers() {
        let running: [(bundleIdentifier: String?, name: String?, isTerminated: Bool)] = [
            ("com.surteesstudios.Bartender-setapp", "Bartender 6", false),
            ("com.stonerl.Thaw", "Thaw", false),
            ("com.amanthanvi.rebrab", "Rebrab", false),
            ("com.amanthanvi.rebrab.dev", "Rebrab Dev", false),
            ("com.apple.finder", "Finder", false),
            ("com.stonerl.Thaw.dev", "Thaw Dev", true),
        ]
        let conflicts = MenuBarControlSession.conflictingManagers(among: running, ownBundleIdentifier: "com.amanthanvi.rebrab.dev")
        #expect(conflicts == ["Bartender 6", "Thaw", "Rebrab"])
    }

    @Test("The restore flag forward is answered only by the build it names")
    func restoreForwardAddressing() throws {
        let url = try #require(RestoreFlag.forwardURL(for: "com.amanthanvi.rebrab.dev"))
        #expect(url.absoluteString == "rebrab://restore-per-app-hides?build=com.amanthanvi.rebrab.dev")
        #expect(RestoreFlag.isForward(url, toBuild: "com.amanthanvi.rebrab.dev"))
        #expect(!RestoreFlag.isForward(url, toBuild: "com.amanthanvi.rebrab"))
        let unaddressed = try #require(URL(string: "rebrab://restore-per-app-hides"))
        #expect(!RestoreFlag.isForward(unaddressed, toBuild: "com.amanthanvi.rebrab.dev"))
        #expect(RestoreFlag.isRequested(in: ["Rebrab", "--restore-per-app-hides"]))
    }

    @Test("Apple items map to the assessment-mode system items they are")
    func systemItemTitles() {
        #expect(MenuBarMechanism.systemItem(forTitle: "com.apple.menuextra.battery") == .battery)
        #expect(MenuBarMechanism.systemItem(forTitle: "com.apple.menuextra.sound") == .volume)
        #expect(MenuBarMechanism.systemItem(forTitle: "com.apple.menuextra.focusmode") == nil)
        #expect(MenuBarMechanism.systemItem(forTitle: "com.apple.menuextra.keyboardbrightness") == nil)
        #expect(MenuBarMechanism.systemItem(forTitle: "com.apple.menuextra.textinput") == .keyboard)
    }
}

// MARK: - Council round 1

@MainActor
@Suite(.serialized)
struct MechanismRoundOneTests {
    private static let home = "/nonexistent"

    private func tracked(_ allowed: [String: Bool]) throws -> PlistValue {
        let pairs = allowed.sorted { $0.key < $1.key }.map { bundleID, isAllowed in
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]),
                value: .dictionary(["isAllowed": .bool(isAllowed)])
            )
        }
        return try TrackedApplications(pairs: pairs).plist()
    }

    private func make(
        table: [String: Double] = ["module:Clock": 0],
        tracked allowed: [String: Bool] = [:]
    ) throws -> (MenuBarController, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MechanismRoundOneTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([
            .menuBar(home: Self.home): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
            .controlCenter(home: Self.home): [TrackedApplications.preferenceKey: try tracked(allowed)],
        ])
        let control = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: Self.home,
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")),
            requiresGrants: false
        )
        return (control, preferences, directory)
    }

    private func isAllowed(_ bundleID: String, in preferences: InMemoryPreferences) -> Bool? {
        let value = preferences.externalRead(TrackedApplications.preferenceKey, in: .controlCenter(home: Self.home))
        return (try? TrackedApplications(plist: value))?.isAllowed(bundleID: bundleID)
    }

    @Test("Standard keeps no assertion while no hidden app runs, and keeps one up through a Present")
    func assertionOnlyWhenItHidesSomething() throws {
        let quitOnly = StandardAllowListHider.allowance(
            hidden: ["com.quit"], hiddenSystemItems: [], alwaysAllowed: ["com.rebrab"],
            running: ["com.a"], keepsAssertion: false, isActive: true
        )
        #expect(quitOnly == nil, "a hidden app that isn't running needs no assertion")

        let hiding = try #require(StandardAllowListHider.allowance(
            hidden: ["com.h", "com.quit"], hiddenSystemItems: [], alwaysAllowed: ["com.rebrab"],
            running: ["com.a", "com.h"], keepsAssertion: false, isActive: false
        ))
        #expect(hiding.apps == ["com.a", "com.rebrab"])
        #expect(hiding.systemItems == AssessmentSystemItem.allCases)

        let present = try #require(StandardAllowListHider.allowance(
            hidden: [], hiddenSystemItems: [], alwaysAllowed: ["com.rebrab"],
            running: ["com.a", "com.h"], keepsAssertion: true, isActive: true
        ))
        #expect(present.apps == ["com.a", "com.h", "com.rebrab"], "a Present hands over to an allow-everything assertion")
        let nothingUp = StandardAllowListHider.allowance(
            hidden: [], hiddenSystemItems: [], alwaysAllowed: [], running: ["com.a"], keepsAssertion: true, isActive: false
        )
        #expect(nothingUp == nil)
    }

    @Test("Per-app leaves an app the user turned back on in System Settings alone, and reports it")
    func perAppRespectsSystemSettings() throws {
        let (control, preferences, directory) = try make(tracked: ["com.a": true, "com.b": true])
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = MenuBarMechanism.perAppPass(hide: ["com.a", "com.b"], leftAlone: [], control: control)
        #expect(first.hidden == ["com.a", "com.b"])
        #expect(isAllowed("com.a", in: preferences) == false)

        // The user switches com.a back on in System Settings.
        var current = try TrackedApplications(plist: preferences.externalRead(TrackedApplications.preferenceKey, in: .controlCenter(home: Self.home)))
        _ = try current.setAllowed(true, bundleID: "com.a")
        preferences.externalWrite(try current.plist(), forKey: TrackedApplications.preferenceKey, in: .controlCenter(home: Self.home))

        let second = MenuBarMechanism.perAppPass(hide: ["com.a", "com.b"], leftAlone: [], control: control)
        #expect(second.leftAlone == ["com.a"])
        #expect(second.hidden == ["com.b"])
        #expect(isAllowed("com.a", in: preferences) == true, "Rebrab did not switch it off again")
        #expect(try control.journal.load().tracked["com.a"] == nil, "back at its original value, its entry is dropped")

        // Left alone for the session, even with no journal entry to tell.
        let third = MenuBarMechanism.perAppPass(hide: ["com.a", "com.b"], leftAlone: second.leftAlone, control: control)
        #expect(isAllowed("com.a", in: preferences) == true)
        #expect(third.hidden == ["com.b"])
    }

    @Test("A Per-app pass that finds Rebrab stood down writes nothing")
    func standDownStopsThePass() throws {
        let (control, preferences, directory) = try make(tracked: ["com.a": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        let outcome = MenuBarMechanism.perAppPass(hide: ["com.a"], leftAlone: [], control: control, isStoodDown: { true })
        #expect(outcome.stoodDown)
        #expect(isAllowed("com.a", in: preferences) == true)
        #expect(try control.journal.load().tracked.isEmpty)
    }

    @Test("An Apple item outside the nine keeps the assertion up, which hides it with the rest")
    func appleItemOutsideTheNineNeedsTheAssertion() {
        let needed = StandardAllowListHider.allowance(
            hidden: [], hiddenSystemItems: [], alwaysAllowed: ["com.rebrab"],
            running: ["com.a"], keepsAssertion: false, isActive: false, needsAssertion: true
        )
        #expect(needed?.systemItems == AssessmentSystemItem.allCases)
        #expect(MenuBarMechanism.systemItem(forTitle: "com.apple.menuextra.focusmode") == nil)
    }

    @Test("The launch replay undoes an earlier session's Per-app hides except those the layout hides again")
    func launchReplayKeepsWhatIsHiddenAgain() async throws {
        let (control, preferences, directory) = try make(tracked: ["com.a": true, "com.b": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = MenuBarMechanism.perAppPass(hide: ["com.a", "com.b"], leftAlone: [], control: control)
        let mechanism = MenuBarMechanism(testing: control)

        #expect(await mechanism.replayLeftoverPerAppHides(keeping: ["com.a"]) == nil)
        #expect(isAllowed("com.a", in: preferences) == false, "kept hidden: no flicker")
        #expect(isAllowed("com.b", in: preferences) == true)
        let journal = try control.journal.load()
        #expect(Set(journal.tracked.keys) == ["com.a"], "writing the original value back ends the entry")
        #expect(mechanism.hasJournaledPerAppHides)
    }

    @Test("Restore and Quit stays running and says why when the restore fails")
    func failedRestoreDoesNotQuit() async throws {
        // The journal has an order write to undo, but the table can't be read for writing (no Clock).
        let (control, _, directory) = try make(table: ["status:com.example.a::A": 100])
        defer { try? FileManager.default.removeItem(at: directory) }
        try control.journal.update { journal in
            journal.recordTableWrite(
                before: PositionTable(raw: ["module:Clock": .real(0), "status:com.example.a::A": .real(50)]),
                changes: [PositionChange(key: ItemKey("status:com.example.a::A"), from: 50, to: 100)]
            )
        }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        var shown: [String] = []
        var quit = false
        session.presentRestoreFailure = { shown = $0 }
        session.terminate = { quit = true }
        session.runningApplicationsForCoexistence = { [] }
        var recoveries = 0
        session.restorePendingPlacement = { [unowned session] _ in
            #expect(session.activeExclusiveOperation == nil)
            #expect(MenuBarControlSession.restoring == 0)
            recoveries += 1
        }

        await session.restoreAndQuit()

        #expect(recoveries == 1)
        #expect(!quit)
        #expect(!shown.isEmpty)
        #expect(mechanism.standDownReason == nil, "hiding resumes after the failed restore")

        // Stood down for another manager before: a failed restore keeps that stand-down.
        mechanism.standDown(because: "Another menu bar manager is running (Bartender)")
        await session.restoreAndQuit()
        #expect(mechanism.standDownReason == "Another menu bar manager is running (Bartender)")
        #expect(recoveries == 1, "a conflicting manager still blocks the recovery pass")
    }

    @Test("Per-app's plan in force names only the apps it switched off, and leaves Apple items alone")
    func planInForce() {
        let plan = HidingPlan.make(
            assignment: ["com.a:A": .hidden, "com.b:B": .hidden, "com.apple.MenuBarAgent:com.apple.menuextra.wifi": .hidden],
            revealed: nil
        )
        let inForce = plan.restricted(toApps: ["com.a"])
        #expect(inForce.hiddenApps == ["com.a"])
        #expect(inForce.concealedIdentifiers == ["com.a:A"])
        #expect(inForce.hiddenSystemTitles.isEmpty)
    }
}

@MainActor
@Suite("Unassigned items of a hidden app")
struct UnassignedItemsOfHiddenAppsTests {
    private let suites = ScratchSuites(prefix: "UnassignedItemsOfHiddenAppsTests")

    @Test("An item never assigned reads as hidden while its app is hidden")
    func unassignedSiblingIsHidden() async throws {
        let defaults = try #require(suites.make())
        let context = FakeContext()
        context.savedSectionOrder = ["hidden": ["com.fx:FX"]]
        let sibling = item("com.fx", "FX2")
        context.liveItems = [item("com.fx", "FX"), sibling]
        let controller = RebrabSectionController(context: context, hider: RecordingHider(), defaults: defaults, ownBundleIDs: [])
        await controller.applyNow()

        #expect(controller.section(for: sibling) == .hidden)
        #expect(controller.authoredSection(for: sibling.uniqueIdentifier) == .visible, "it was never assigned")
        #expect(controller.effectivelyConcealedIdentifiers.contains(sibling.canonicalIdentifier))
    }
}

// MARK: - Council round 3

/// A container that refuses every read and write, as cfprefsd does once a grant's access lapsed.
private struct RefusingPreferences: PreferenceStore {
    func read(_: String, in container: PreferenceContainer) throws -> PlistValue? {
        throw PreferenceError.accessDenied(path: container.plistPath)
    }

    func write(_: PlistValue?, forKey _: String, in container: PreferenceContainer) throws {
        throw PreferenceError.accessDenied(path: container.plistPath)
    }
}

@MainActor
@Suite(.serialized)
struct MechanismRoundThreeTests {
    private func control(_ preferences: any PreferenceStore) -> (MenuBarController, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MechanismRoundThreeTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let control = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")),
            requiresGrants: false
        )
        return (control, directory)
    }

    @Test("A container that keeps refusing marks its grant as needing a new pick, and nothing is written")
    func lapsedAccessIsReported() {
        let (control, directory) = control(RefusingPreferences())
        defer { try? FileManager.default.removeItem(at: directory) }
        let mechanism = MenuBarMechanism(testing: control)
        let store = MechanismPositionStore(mechanism: mechanism)
        #expect(mechanism.canWriteTable)

        #expect(store.currentPositions().isEmpty)

        #expect(mechanism.lapsedGrants == [.table])
        #expect(!mechanism.canWriteTable)
        #expect(!mechanism.grantState(.table).isUsableForWrites, "the permission row shows the lapse")
    }

    @Test("Putting an item in a hidden section lets Per-app hide an app it left alone")
    func userAssignmentEndsLeftAlone() throws {
        let (control, directory) = control(InMemoryPreferences())
        defer { try? FileManager.default.removeItem(at: directory) }
        let mechanism = MenuBarMechanism(testing: control)
        mechanism.perAppLeftAlone = ["com.a", "com.b"]
        mechanism.perAppChangedExternally = ["com.a", "com.b"]

        mechanism.userWantsHidden(["com.a"])

        #expect(mechanism.perAppLeftAlone == ["com.b"])
        #expect(mechanism.perAppChangedExternally == ["com.b"])
    }

    @Test("The controller tells the backend when the user hides an app's item, and not for Visible")
    func controllerReportsHiddenAssignments() throws {
        let suites = ScratchSuites(prefix: "MechanismRoundThreeTests")
        let defaults = try #require(suites.make())
        let hider = RecordingHider()
        let controller = RebrabSectionController(context: FakeContext(), hider: hider, defaults: defaults, ownBundleIDs: [])
        controller.setSection(.visible, identifier: "com.v:V")
        controller.setSection(.hidden, identifier: "com.a:A")
        _ = controller.assignGroup([item("com.b", "B")], to: .alwaysHidden, atomically: false)
        #expect(hider.wantedHidden == [["com.a"], ["com.b"]])
    }

    @Test("Ending a stand-down replays the Per-app hides a stood-down launch skipped")
    func resumeReplaysLeftovers() async throws {
        let tracked = try TrackedApplications(pairs: [
            TrackedApplications.Pair(key: .dictionary(["bundle": .dictionary(["_0": .string("com.a")])]), value: .dictionary(["isAllowed": .bool(true)])),
        ]).plist()
        let preferences = InMemoryPreferences([.controlCenter(home: "/nonexistent"): [TrackedApplications.preferenceKey: tracked]])
        let (control, directory) = control(preferences)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = MenuBarMechanism.perAppPass(hide: ["com.a"], leftAlone: [], control: control)
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        session.runningApplicationsForCoexistence = { [("com.surteesstudios.Bartender", "Bartender", false)] }
        session.checkCoexistence()
        #expect(mechanism.standDownReason != nil)

        session.runningApplicationsForCoexistence = { [] }
        await session.checkCoexistence()?.value

        #expect(mechanism.standDownReason == nil)
        let now = try TrackedApplications(plist: preferences.externalRead(TrackedApplications.preferenceKey, in: .controlCenter(home: "/nonexistent")))
        #expect(now.isAllowed(bundleID: "com.a") == true)
        #expect(!mechanism.hasJournaledPerAppHides)
    }

    @Test("Owners of drawn items count as apps that can show menu bar items")
    func drawnOwnersCount() {
        #expect(StandardAllowListHider.menuBarCapableApps(knownOwners: ["com.example.helper"]).contains("com.example.helper"))
    }
}

// MARK: - Council round 4

/// An assertion whose activations suspend, so applies overlap as they do on a busy bar.
@MainActor
private final class GatedAssessment: AssessmentControlling {
    private(set) var isActive = false
    /// The request version each activation saw when it started.
    private(set) var activatedVersions: [Int] = []
    var currentVersion = 0

    func activate(allowedBundleIDs _: [String], systemItems _: [AssessmentSystemItem], timeout _: TimeInterval) async throws {
        let version = currentVersion
        for _ in 0 ..< 3 { await Task.yield() }
        activatedVersions.append(version)
        isActive = true
    }

    func invalidate() {
        isActive = false
    }
}

@MainActor
@Suite("Standard hiding, round 4")
struct StandardHidingRoundFourTests {
    @Test("Overlapping applies each return only after an activation that saw their request")
    func noApplyIsLost() async throws {
        let assessment = GatedAssessment()
        let hider = StandardAllowListHider(assessment: assessment)
        let apps = Set((0 ..< 200).map { "com.example.app\($0)" })
        hider.runningBundleIDs = { apps }
        hider.allRunningBundleIDs = { apps }

        // Requests arrive staggered, so some land while an activation runs and some as one finishes.
        var applies: [Task<Bool, Never>] = []
        for index in 0 ..< 200 {
            applies.append(Task { @MainActor in
                assessment.currentVersion = index + 1
                let version = index + 1
                try? await hider.apply(hidden: ["com.example.app\(index)"], hiddenSystemItems: [], alwaysAllowed: [])
                return (assessment.activatedVersions.max() ?? 0) < version
            })
            for _ in 0 ..< index % 5 {
                await Task.yield()
            }
        }
        var lost = 0
        for apply in applies where await apply.value {
            lost += 1
        }
        #expect(lost == 0, "\(lost) of 200 applies returned before any activation saw them")
        hider.stop()
    }

    @Test("A hidden background-only app stays hidden: it is kept in the allowance input whatever its policy")
    func hiddenBackgroundAppStaysHidden() async throws {
        let assessment = GatedAssessment()
        let hider = StandardAllowListHider(assessment: assessment)
        // The hidden app is .prohibited: not among the menu bar capable apps, but running.
        hider.runningBundleIDs = { ["com.example.visible"] }
        hider.allRunningBundleIDs = { ["com.example.visible", "com.example.background"] }
        try await hider.apply(hidden: ["com.example.background"], hiddenSystemItems: [], alwaysAllowed: [])
        #expect(assessment.isActive, "the assertion stays up to hide it")
        hider.stop()
    }

    @Test("Apps Rebrab knows are shown are allowed whatever their activation policy")
    func knownShownAppsAreAllowed() {
        let plan = HidingPlan.make(assignment: ["com.h:H": .hidden, "com.v:V": .visible], revealed: nil)
        #expect(plan.shownApps == ["com.v"])
        #expect(plan.hiddenApps == ["com.h"])
    }
}

@MainActor
@Suite(.serialized)
struct MechanismRoundFourTests {
    private func make(
        _ table: [String: Double],
        tracked: PlistValue? = nil
    ) -> (MechanismPositionStore, MenuBarController, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MechanismRoundFourTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        if let tracked {
            preferences.externalWrite(tracked, forKey: TrackedApplications.preferenceKey, in: .controlCenter(home: "/nonexistent"))
        }
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), control, preferences, directory)
    }

    /// A bar that draws none of the test's items, only the Clock: a drawn bar always lists it, and a read that lists
    /// nothing is no read, so nothing would be written (HiddenBarGate, #53).
    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [clockOnlyBarClock])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    private func table(_ preferences: InMemoryPreferences) -> [String: Double] {
        (try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))))?
            .raw.compactMapValues(\.number) ?? [:]
    }

    @Test("A patch writes the named raw values, half points included")
    func patchKeepsHalfPoints() throws {
        let (store, _, preferences, directory) = make(["module:Clock": 0, "status:com.example.a::A": 100])
        defer { try? FileManager.default.removeItem(at: directory) }
        let hold = PositionWriteHold(label: "test") { true }
        let patched = try ExplicitLayoutEdit.perform { try store.patchPositions(["status:com.example.a::A": 120.5], hold: hold) }
        #expect(patched == ["status:com.example.a::A"])
        #expect(table(preferences)["status:com.example.a::A"] == 120.5)
        #expect(store.readRawPositions()["status:com.example.a::A"] == 120.5)
    }

    @Test("Removing several keys skips the ones awaiting restore and removes the rest")
    func removalSkipsRefusedKeys() throws {
        let (store, control, preferences, directory) = make([
            "module:Clock": 0, "status:gone::Item-0": 50, "status:com.example.moved::M": 80,
        ])
        defer { try? FileManager.default.removeItem(at: directory) }
        try control.journal.update { journal in
            journal.recordTableWrite(
                before: PositionTable(raw: ["module:Clock": .real(0), "status:com.example.moved::M": .real(70)]),
                changes: [PositionChange(key: ItemKey("status:com.example.moved::M"), from: 70, to: 80)]
            )
        }
        let hold = PositionWriteHold(label: "test") { true }
        let removed = try ExplicitLayoutEdit.perform { try store.removePositions(["status:gone::Item-0", "status:com.example.moved::M"], hold: hold) }
        #expect(removed == ["status:gone::Item-0"])
        #expect(table(preferences)["status:com.example.moved::M"] == 80)
        #expect(table(preferences)["status:gone::Item-0"] == nil)
    }

    @Test("An unreadable journal is reported, never read as empty")
    func unreadableJournalIsReported() throws {
        let (_, control, _, directory) = make(["module:Clock": 0])
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not a journal".utf8).write(to: control.journal.url)
        let mechanism = MenuBarMechanism(testing: control)

        #expect(mechanism.journal == nil)
        #expect(mechanism.journalProblem != nil)
        #expect(mechanism.journalIsQuarantined)
        #expect(mechanism.hasJournaledChanges, "an unreadable journal may still hold writes to undo")

        mechanism.acknowledgeJournalQuarantine()
        #expect(!mechanism.journalIsQuarantined)
        #expect(mechanism.journal?.isEmpty == true)
        #expect(mechanism.journalProblem == nil)
    }

    @Test("A Per-app pass keeps an app the user asked to hide while it ran out of the left-alone set")
    func passKeepsUserReleases() async throws {
        let tracked = try TrackedApplications(pairs: ["com.a", "com.b"].map { bundleID in
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]),
                value: .dictionary(["isAllowed": .bool(true)])
            )
        }).plist()
        let (_, control, _, directory) = make(["module:Clock": 0], tracked: tracked)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mechanism = MenuBarMechanism(testing: control)
        mechanism.perAppLeftAlone = ["com.a", "com.b"]
        mechanism.perAppChangedExternally = ["com.a", "com.b"]

        let pass = Task { await mechanism.applyPerApp(hide: ["com.a"]) }
        await Task.yield() // the pass is off the main actor now
        mechanism.userWantsHidden(["com.a"])
        await pass.value

        #expect(mechanism.perAppLeftAlone == ["com.b"])
        #expect(mechanism.perAppChangedExternally == ["com.b"])
    }
}

// MARK: - Council round 5

/// Counts the stop checks a pass makes and answers true from the nth on.
private nonisolated final class StopAfterChecks: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let stopAt: Int

    init(stopAt: Int) {
        self.stopAt = stopAt
    }

    var check: @Sendable () -> Bool {
        { [self] in
            lock.withLock {
                count += 1
                return count >= stopAt
            }
        }
    }
}

extension MechanismRoundOneTests {
    @Test("No Per-app pass writes once leaving Per-app began, during the undo or after it")
    func leavingPerAppStopsPasses() async throws {
        let suites = ScratchSuites(prefix: "MechanismRoundFiveTests")
        let defaults = try #require(suites.make())
        let (control, preferences, directory) = try make(tracked: ["com.a": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = MenuBarMechanism.perAppPass(hide: ["com.a"], leftAlone: [], control: control)
        defaults.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: defaults)
        // A pass that began before the switch and reaches the lock only later.
        let inFlight = mechanism.perAppPassShouldStop

        #expect(await mechanism.setMode(.standard))
        let during = MenuBarMechanism.perAppPass(hide: ["com.a"], leftAlone: [], control: control, isStoodDown: inFlight)
        let after = MenuBarMechanism.perAppPass(hide: ["com.a"], leftAlone: [], control: control, isStoodDown: inFlight)

        #expect(during.stoodDown && after.stoodDown)
        #expect(isAllowed("com.a", in: preferences) == false, "Standard must take over before replay restores the switch")
        #expect(try control.journal.load().tracked["com.a"] != nil)
        #expect(mechanism.mode == .standard)

        // Entering Per-app again lets passes write.
        #expect(await mechanism.setMode(.perApp))
        let next = MenuBarMechanism.perAppPass(
            hide: ["com.a"], leftAlone: [], control: control, isStoodDown: mechanism.perAppPassShouldStop
        )
        #expect(next.hidden == ["com.a"])
    }

    @Test("A Per-app pass and the replay check for a stand-down before each write")
    func passesRecheckBeforeEachWrite() throws {
        let (control, preferences, directory) = try make(tracked: ["com.a": true, "com.b": true])
        defer { try? FileManager.default.removeItem(at: directory) }

        // Checks: at the lock, before com.a, before com.b (stood down by then).
        let pass = MenuBarMechanism.perAppPass(
            hide: ["com.a", "com.b"], leftAlone: [], control: control, isStoodDown: StopAfterChecks(stopAt: 3).check
        )
        #expect(pass.stoodDown)
        #expect(isAllowed("com.a", in: preferences) == false)
        #expect(isAllowed("com.b", in: preferences) == true)

        _ = MenuBarMechanism.perAppPass(hide: ["com.a", "com.b"], leftAlone: [], control: control)
        // Checks: at the lock, before com.a, before com.b (stood down by then).
        let replay = MenuBarMechanism.replayPass(keeping: [], control: control, isStoodDown: StopAfterChecks(stopAt: 3).check)
        #expect(replay.stoodDown)
        #expect(isAllowed("com.a", in: preferences) == true)
        #expect(isAllowed("com.b", in: preferences) == false, "left journaled for the resume to replay")
        #expect(Set(try control.journal.load().tracked.keys) == ["com.b"])
    }

    @Test("A failed Restore and Quit stays stood down for a manager that started meanwhile, never resuming in between")
    func failedRestoreKeepsNewStandDown() async throws {
        // An order write to undo, but no Clock in the table: the restore fails.
        let (control, _, directory) = try make(table: ["status:com.example.a::A": 100])
        defer { try? FileManager.default.removeItem(at: directory) }
        try control.journal.update { journal in
            journal.recordTableWrite(
                before: PositionTable(raw: ["module:Clock": .real(0), "status:com.example.a::A": .real(50)]),
                changes: [PositionChange(key: ItemKey("status:com.example.a::A"), from: 50, to: 100)]
            )
        }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        var quit = false
        session.presentRestoreFailure = { _ in }
        session.terminate = { quit = true }
        session.runningApplicationsForCoexistence = { [("com.surteesstudios.Bartender", "Bartender", false)] }
        var reasons: [String?] = []
        mechanism.onStateChange = { [unowned mechanism] in reasons.append(mechanism.standDownReason) }

        await session.restoreAndQuit()

        #expect(!quit)
        #expect(mechanism.standDownReason?.contains("Bartender") == true)
        #expect(!reasons.contains(nil), "Rebrab never resumed between the restore and the new stand-down")
    }
}

extension MechanismRoundFourTests {
    @Test("A table write refused by an unreadable journal shows the journal problem")
    func refusedWriteShowsJournalProblem() throws {
        let (store, control, preferences, directory) = make(["module:Clock": 0, "status:com.example.a::A": 100])
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not a journal".utf8).write(to: control.journal.url)
        let hold = PositionWriteHold(label: "test") { true }

        let patched = try ExplicitLayoutEdit.perform { try store.patchPositions(["status:com.example.a::A": 120], hold: hold) }
        #expect(patched.isEmpty)
        #expect(table(preferences)["status:com.example.a::A"] == 100)
        #expect(store.mechanism.journalProblem != nil, "Layout says why the move did nothing")
    }
}

// MARK: - M1 gate

@MainActor
@Suite("Structural re-lay and macOS's overflow")
struct StructuralRelayOverflowTests {
    private func drawn(_ x: CGFloat, _ w: CGFloat, kind: DrawnItem.Kind = .statusItem, identifier: String? = nil) -> DrawnItem {
        DrawnItem(kind: kind, frame: CGRect(x: x, y: 0, width: w, height: 24), ownerPID: 1, identifier: identifier, childIndex: 0)
    }

    private func barItem(_ title: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(title)"), title: title, instanceIndex: 0),
            windowID: 1, ownerPID: 100, sourcePID: 999_200, bounds: CGRect(x: x, y: 0, width: 32, height: 24),
            title: title, isOnScreen: true
        )
    }

    @Test("Items drawn left of the overflow chevron are left out of the automatic re-lay")
    func overflowItemsAreNotRelaid() {
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            drawn(1030, 43), drawn(1056, 18, kind: .overflowIndicator, identifier: ItemResolver.overflowIndicatorIdentifier), drawn(1092, 32),
        ])
        let edge = MechanismPositionStore.overflowEdge(of: snapshot)
        #expect(edge == 1074)
        #expect(MechanismPositionStore.isInOverflow(barItem("stacked", x: 1030), edge: edge), "a collapsed item")
        #expect(!MechanismPositionStore.isInOverflow(barItem("shown", x: 1092), edge: edge))
        #expect(!MechanismPositionStore.isInOverflow(barItem("any", x: 10), edge: nil), "no chevron, no overflow")
        #expect(MechanismPositionStore.overflowEdge(of: MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [drawn(1092, 32)])) == nil)
    }
}

@MainActor
@Suite("Committed order reaches the item manager")
struct CommittedOrderTests {
    @Test("Every committed edit tells the context, so a Layout reorder is applied to the bar; a no-op does not")
    func commitsReachTheContext() throws {
        let suites = ScratchSuites(prefix: "CommittedOrderTests")
        let defaults = try #require(suites.make())
        let context = FakeContext()
        let controller = RebrabSectionController(context: context, hider: RecordingHider(), defaults: defaults, ownBundleIDs: [])
        controller.setSectionOrder(["com.a:A", "com.b:B"], for: .visible)
        #expect(context.committedOrders == 1)
        controller.setSectionOrder(["com.b:B", "com.a:A"], for: .visible)
        #expect(context.committedOrders == 2)
        #expect(controller.sectionItemOrder[.visible] == ["com.b:B", "com.a:A"])
        controller.setSectionOrder(["com.b:B", "com.a:A"], for: .visible)
        #expect(context.committedOrders == 2, "an unchanged order commits nothing")
        controller.setSection(.hidden, identifier: "com.a:A")
        #expect(context.committedOrders == 3)
    }
}


// MARK: - macOS's overflow and Rebrab's icon (M1 gate decisions)

@MainActor
@Suite(.serialized)
struct OverflowOrderPolicyTests {
    /// A bar with macOS's overflow chevron at x 1056–1074, C collapsed left of it, and A and B drawn on the
    /// bar. D and E (PID 999_300) aren't drawn: concealed, their bounds are retained snapshots'.
    private struct OverflowBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
                DrawnItem(kind: .statusItem, frame: CGRect(x: 1030, y: 0, width: 24, height: 24), ownerPID: 999_200),
                DrawnItem(
                    kind: .overflowIndicator, frame: CGRect(x: 1056, y: 0, width: 18, height: 24), ownerPID: 1,
                    identifier: ItemResolver.overflowIndicatorIdentifier
                ),
                DrawnItem(kind: .statusItem, frame: CGRect(x: 1250, y: 0, width: 24, height: 24), ownerPID: 999_200),
                DrawnItem(kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 24, height: 24), ownerPID: 999_200),
            ])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    private func make() -> (MechanismPositionStore, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "OverflowOrderPolicyTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let table = [
            "module:Clock": 0.0, "status:com.example.a::A": 100, "status:com.example.b::B": 200, "status:com.example.c::C": 300,
            "status:com.example.d::D": 400, "status:com.example.e::E": 500,
        ]
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: OverflowBar(), requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), preferences, directory)
    }

    /// Concealed in Hidden: not drawn, with bounds left of the chevron from a retained snapshot.
    private static func concealed(_ title: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(title.lowercased())"), title: title, instanceIndex: 0),
            windowID: CGWindowID(x), ownerPID: 999_300, sourcePID: 999_300, bounds: CGRect(x: x, y: 0, width: 24, height: 24),
            title: title, isOnScreen: true
        )
    }

    @Test("An item the bar doesn't draw is never overflowed, so a one-item reorder in Hidden writes on a full bar")
    func concealedIsNeverOverflowed() throws {
        let (store, preferences, directory) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let d = Self.concealed("D", x: 1000), e = Self.concealed("E", x: 1010)
        let table = try #require(store.readTable())
        #expect(store.overflowedIdentifiers(among: [d, e, c], in: table, peers: [d, e, c]) == [c.uniqueIdentifier], "only the drawn C is")
        // The user steps E right of D in Hidden: the concealed write orders them.
        let written = ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue([MenuBarItemTag.canonicalPersistentIdentifier(e.uniqueIdentifier)]) {
                holding { store.applyOrder(desiredOrder: [d, e].map(\.uniqueIdentifier), liveItems: [a, b, c, d, e], experimentalSystemItemHiding: false) }
            }
        }
        #expect(!written.isEmpty)
        let dValue = try #require(value("status:com.example.d::D", in: preferences))
        let eValue = try #require(value("status:com.example.e::E", in: preferences))
        #expect(dValue > eValue, "D now left of E")
    }

    @Test("An explicit apply that moved only X leaves the overflowed neighbour where it is")
    func explicitApplyLeavesUnmovedNeighbour() {
        let (store, preferences, directory) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        // B steps left past the overflowed C; only B is named. C stays as a fixed anchor, and B lands left of it.
        _ = ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue([MenuBarItemTag.canonicalPersistentIdentifier(b.uniqueIdentifier)]) {
                holding { store.applyOrder(desiredOrder: [b, c, a].map(\.uniqueIdentifier), liveItems: [a, b, c], experimentalSystemItemHiding: false) }
            }
        }
        #expect(value("status:com.example.c::C", in: preferences) == 300)
        #expect((value("status:com.example.b::B", in: preferences) ?? 0) > 300, "the step landed")
    }

    @Test("Overflowed by its key, then by a keyless overflow entry of its process; on the bar by its key; else by drawn bounds")
    func overflowedByKeyOrDrawnBounds() {
        typealias Bar = MechanismPositionStore.BarOverflow
        let key = ItemKey("status:com.example.c::C")
        let chevronEnd: CGFloat = 1074
        // C's bounds match no drawn frame (another display's bar, or stale), but its key is in the overflow.
        let elsewhere = item("com.example.c", "C", x: 2500)
        #expect(MechanismPositionStore.isOverflowed(elsewhere, key: key, on: Bar(overflowKeys: [key], edge: chevronEnd)))
        // An item of its process is in the overflow without a key: it may be this one, so it counts (fails closed).
        #expect(MechanismPositionStore.isOverflowed(elsewhere, key: key, on: Bar(visibleKeys: [key], keylessOverflowPIDs: [999_200], edge: chevronEnd)))
        // Its key is on the bar: bounds from a display to the left (left of this bar's chevron) don't overflow it.
        let leftDisplay = MenuBarItem(
            tag: elsewhere.tag, windowID: 9, ownerPID: 100, sourcePID: 999_200,
            bounds: CGRect(x: -900, y: 0, width: 24, height: 24), title: "C", isOnScreen: true
        )
        let drawnThere = DrawnItem(kind: .statusItem, frame: CGRect(x: -910, y: 0, width: 24, height: 24), ownerPID: 999_200)
        #expect(!MechanismPositionStore.isOverflowed(leftDisplay, key: key, on: Bar(visibleKeys: [key], edge: chevronEnd, drawn: [drawnThere])))
        // Concealed: its key isn't on the bar and no item of its process is drawn there, so stale bounds left of
        // the chevron don't make it overflowed.
        let stale = item("com.example.c", "C", x: 1000)
        #expect(!MechanismPositionStore.isOverflowed(stale, key: key, on: Bar(edge: chevronEnd)))
        // Drawn by its source process at its place, with no certain key: overflowed.
        let frame = DrawnItem(kind: .statusItem, frame: CGRect(x: 990, y: 0, width: 24, height: 24), ownerPID: 999_200)
        #expect(MechanismPositionStore.isOverflowed(stale, key: nil, on: Bar(edge: chevronEnd, drawn: [frame])))
        // A frame of its owner (Control Center, on macOS 26 and later, for every item) is not its own.
        let ownerFrame = DrawnItem(kind: .statusItem, frame: CGRect(x: 990, y: 0, width: 24, height: 24), ownerPID: 100)
        #expect(!MechanismPositionStore.isOverflowed(stale, key: nil, on: Bar(edge: chevronEnd, drawn: [ownerFrame])))
    }

    @Test("Two items of one app in the overflow without keys: each of the app's items counts as overflowed")
    func keylessOverflowFailsClosed() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "OverflowOrderPolicyTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Three keys for two drawn items, and values that don't continue the bar's width chain: the resolver
        // can't tell which drawn item is which, so neither has a key.
        let table = ["module:Clock": 0.0, "status:com.example.f::F1": 400, "status:com.example.f::F2": 500, "status:com.example.f::F3": 600]
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: KeylessOverflowBar(), requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        let positions = try #require(store.readTable())
        // F1's own key resolves, and its bounds (stale) sit right of the chevron, where nothing of F's is drawn.
        let f1 = item("com.example.f", "F1", x: 1300), f2 = item("com.example.f", "F2", x: 1400)
        #expect(store.resolve(f1, in: positions, peers: [f1, f2], forWriting: false) == ItemKey("status:com.example.f::F1"))
        #expect(store.overflowedIdentifiers(among: [f1, f2], in: positions, peers: [f1, f2]) == [f1.uniqueIdentifier, f2.uniqueIdentifier])
        // An explicit edit that moved neither (they'd swap: F1 left of F2) writes neither.
        let written = ExplicitLayoutEdit.perform {
            holding { store.applyOrder(desiredOrder: [f1, f2].map(\.uniqueIdentifier), liveItems: [f1, f2], experimentalSystemItemHiding: false) }
        }
        #expect(written.isEmpty)
        #expect(value("status:com.example.f::F1", in: preferences) == 400)
        #expect(value("status:com.example.f::F2", in: preferences) == 500)
    }

    /// F's two items, both collapsed left of the chevron, and nothing else drawn.
    private struct KeylessOverflowBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [0, 1].map { index in
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: 1000 + CGFloat(index) * 26, y: 0, width: 24, height: 24), ownerPID: 999_200,
                    bundleID: "com.example.f", bundlePath: "/Applications/F.app", executableName: "F", childIndex: index
                )
            } + [
                DrawnItem(
                    kind: .overflowIndicator, frame: CGRect(x: 1056, y: 0, width: 18, height: 24), ownerPID: 1,
                    identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 2
                ),
            ])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    @Test("Two displays: an item whose bounds come from the other bar stays overflowed by its key in this one")
    func twoDisplayMismatch() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "OverflowOrderPolicyTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = ["module:Clock": 0.0, "status:com.example.a::A": 100, "status:com.example.c::C": 300]
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: MainDisplayBar(), requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        // The cache's bounds for C come from the active display, far right of this bar's chevron.
        let c = item("com.example.c", "C", x: 2500)
        let positions = try #require(store.readTable())
        #expect(store.overflowedIdentifiers(among: [c], in: positions, peers: [c]) == [c.uniqueIdentifier])
        // An explicit edit that didn't move C writes nothing for it.
        let a = item("com.example.a", "A", x: 1400)
        let moved = ExplicitLayoutEdit.perform {
            holding { store.move(item: c, to: .rightOfItem(a), liveItems: [a, c], experimentalSystemItemHiding: false) }
        }
        #expect(!moved)
        #expect(value("status:com.example.c::C", in: preferences) == 300)
    }

    /// The main display's bar: C, of its own app, collapsed left of the chevron.
    private struct MainDisplayBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: 1030, y: 0, width: 24, height: 24), ownerPID: 203,
                    bundleID: "com.example.c", bundlePath: "/Applications/C.app", executableName: "C", childIndex: 0
                ),
                DrawnItem(
                    kind: .overflowIndicator, frame: CGRect(x: 1056, y: 0, width: 18, height: 24), ownerPID: 1,
                    identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1
                ),
            ])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    @Test("An order keeps a longest decreasing run through its fixed keys, and moves only the others")
    func orderAroundFixedKeys() throws {
        // Values: B 200, C 300 (fixed), A 100, desired left to right B, C, A.
        #expect(MechanismPositionStore.keptIndices([200, 300, 100], fixed: [1], above: 0) == [1, 2])
        #expect(MechanismPositionStore.keptIndices([100, 200], fixed: [0, 1], above: 0) == nil, "fixed keys out of order")
        let table = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:a::A": .real(100), "status:b::B": .real(200), "status:c::C": .real(300), "status:d::D": .real(400),
        ]))
        let a = ItemKey("status:a::A"), b = ItemKey("status:b::B"), c = ItemKey("status:c::C")
        let changes = try MechanismPositionStore.orderChanges([b, c, a], in: table, fixed: [c])
        #expect(changes.map(\.key) == [b], "only the moved key changes")
        #expect((changes.first?.to ?? 0) > 300)
        // Two fixed keys out of order between themselves (O1 and O2 overflowed, desired O1 then O2): one stays as
        // the anchor, the other is left out, and the edit still lands: X left of Y, O1 and O2 where they were.
        let overflowed = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:x::X": .real(200), "status:y::Y": .real(300), "status:o1::O1": .real(400), "status:o2::O2": .real(500),
        ]))
        let o1 = ItemKey("status:o1::O1"), o2 = ItemKey("status:o2::O2"), x = ItemKey("status:x::X"), y = ItemKey("status:y::Y")
        let landed = try MechanismPositionStore.orderChanges([o1, o2, x, y], in: overflowed, fixed: [o1, o2])
        #expect(!landed.isEmpty)
        #expect(!landed.contains { $0.key == o1 || $0.key == o2 }, "O1 and O2 keep their values")
        let after = overflowed.applying(landed)
        #expect((after[x] ?? 0) > (after[y] ?? 0), "X left of Y")
        // X one slot past Y can be planned by moving either; past two items, X is the one off the run, and written.
        let farther = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:x::X": .real(200), "status:z::Z": .real(250), "status:y::Y": .real(300),
            "status:o1::O1": .real(400), "status:o2::O2": .real(500),
        ]))
        let z = ItemKey("status:z::Z")
        let stepped = try MechanismPositionStore.orderChanges([o1, o2, x, y, z], in: farther, fixed: [o1, o2])
        #expect(stepped.map(\.key) == [x], "X is written; O1, O2, Y and Z keep their values")
        #expect((stepped.first?.to ?? 0) > 300 && (stepped.first?.to ?? 0) < 400, "X left of Y, right of the anchor O1")
        // A tie the planner would make (E spread onto B's 200) moves only the key off the run, next to its neighbour.
        let tied = try PositionTable(plist: .dictionary([
            "module:Clock": .real(0), "status:b::B": .real(200), "status:c::C": .real(300), "status:d::D": .real(400), "status:e::E": .real(500),
        ]))
        let d = ItemKey("status:d::D"), e = ItemKey("status:e::E")
        let untie = try MechanismPositionStore.orderChanges([d, e], in: tied)
        #expect(untie.map(\.key) == [e])
        #expect((untie.first?.to ?? 0) > 300 && (untie.first?.to ?? 0) < 400, "E lands just right of D")
    }

    private func value(_ key: String, in preferences: InMemoryPreferences) -> Double? {
        (try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))))?[ItemKey(key)]
    }

    private func holding<T>(_ body: () throws -> T) rethrows -> T {
        try PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }, operation: body)
    }

    private let a = item("com.example.a", "A", x: 1300)
    private let b = item("com.example.b", "B", x: 1250)
    /// Drawn left of the chevron: collapsed into macOS's overflow.
    private let c = item("com.example.c", "C", x: 1030)

    @Test("The rule: an automatic apply never moves an overflowed item; an explicit edit moves only what it moved")
    func rule() {
        #expect(OverflowOrderPolicy.mayWrite("com.a:A", isInOverflow: false, isExplicitEdit: false, editMoved: []))
        #expect(!OverflowOrderPolicy.mayWrite("com.a:A", isInOverflow: true, isExplicitEdit: false, editMoved: ["com.a:A"]))
        #expect(OverflowOrderPolicy.mayWrite("com.a:A", isInOverflow: true, isExplicitEdit: true, editMoved: ["com.a:A"]))
        #expect(!OverflowOrderPolicy.mayWrite("com.b:B", isInOverflow: true, isExplicitEdit: true, editMoved: ["com.a:A"]))
    }

    @Test("What an edit moved is what a longest common subsequence leaves out")
    func movedItems() {
        #expect(OverflowOrderPolicy.moved(from: ["d", "a", "b", "c"], to: ["a", "b", "c", "d"]) == ["d"])
        #expect(OverflowOrderPolicy.moved(from: ["a", "b", "c"], to: ["a", "b", "c"]).isEmpty)
        // One item stepped past its neighbour: the orders can't tell which, so neither counts as moved.
        #expect(OverflowOrderPolicy.moved(from: ["a", "b", "c", "d"], to: ["a", "c", "b", "d"]).isEmpty)
        #expect(OverflowOrderPolicy.moved(from: ["a", "n", "x", "b"], to: ["a", "x", "n", "b"]).isEmpty)
        // Moved farther than one slot, it is certain.
        #expect(OverflowOrderPolicy.moved(from: ["a", "b", "c", "x"], to: ["x", "a", "b", "c"]) == ["x"])
        #expect(OverflowOrderPolicy.moved(from: [], to: ["a"]).isEmpty)
        #expect(OverflowOrderPolicy.moved(from: ["a", "b"], to: ["x", "a", "b"]).isEmpty, "new to the order is not moved")
    }

    @Test("An automatic apply or move leaves an item in macOS's overflow where it is")
    func automaticLeavesOverflow() {
        let (store, preferences, directory) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ids = [c, a, b].map(\.uniqueIdentifier)
        _ = holding { store.applyOrder(desiredOrder: ids, liveItems: [a, b, c], experimentalSystemItemHiding: false) }
        #expect(value("status:com.example.c::C", in: preferences) == 300)
        let moved = holding { store.move(item: c, to: .rightOfItem(a), liveItems: [a, b, c], experimentalSystemItemHiding: false) }
        #expect(!moved)
        #expect(value("status:com.example.c::C", in: preferences) == 300)
    }

    @Test("An explicit Layout edit that moved an overflowed item writes it")
    func explicitMoveWritesOverflow() {
        let (store, preferences, directory) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = SectionLayoutRecord(savedOrder: ["visible": [c, b, a].map(\.uniqueIdentifier)])
        let after = SectionLayoutRecord(savedOrder: ["visible": [b, a, c].map(\.uniqueIdentifier)])
        // What the edit moved travels with it (EditScope), read here from the record before and after.
        let editMoved = OverflowOrderPolicy.recordMoved(from: before, to: after)
        #expect(editMoved.contains(MenuBarItemTag.canonicalPersistentIdentifier(c.uniqueIdentifier)))
        let moved = ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue(editMoved) {
                holding { store.move(item: c, to: .rightOfItem(a), liveItems: [a, b, c], experimentalSystemItemHiding: false) }
            }
        }
        #expect(moved)
        let written = value("status:com.example.c::C", in: preferences)
        #expect(written != 300 && (written ?? 0) < 100, "C now right of A")
    }
}

@Suite("Rebrab's icon on a full bar")
struct OwnIconPlacementTests {
    private let icon = ItemKey.status(location: "com.example.rebrab", name: "Thaw.ControlItem.Visible")
    private let divider = ItemKey.status(location: "com.example.rebrab", name: "Thaw.ControlItem.Hidden")

    @Test("The icon goes between the leftmost drawn item and its neighbour, the divider left of it")
    func placesBetweenLeftmostAndNeighbour() throws {
        let drawn: [Double] = [0, 159, 233, 255, 287]
        let values = try #require(MechanismPositionStore.ownIconValues(drawn: drawn, own: [icon, divider], taken: Set(drawn), floor: 159))
        let iconValue = try #require(values[icon]), dividerValue = try #require(values[divider])
        #expect(iconValue > 255 && iconValue < 287, "right of the leftmost drawn item, left of its neighbour")
        #expect(dividerValue > iconValue && dividerValue < 287)
        #expect(iconValue == iconValue.rounded())
    }

    @Test("Without room for the divider only the icon moves; without room at all nothing does")
    func roomLimits() throws {
        let tight: [Double] = [0, 255, 258]
        let values = try #require(MechanismPositionStore.ownIconValues(drawn: tight, own: [icon, divider], taken: Set(tight), floor: 0))
        #expect(values.keys.sorted() == [icon])
        #expect(MechanismPositionStore.ownIconValues(drawn: [0, 255, 256], own: [icon], taken: [0, 255, 256], floor: 0) == nil)
        #expect(MechanismPositionStore.ownIconValues(drawn: [], own: [icon], taken: [], floor: 0) == nil)
    }

    @Test("Never at or below Control Center")
    func respectsFloor() throws {
        let values = try #require(MechanismPositionStore.ownIconValues(drawn: [0, 160], own: [icon], taken: [0, 151, 160], floor: 151))
        #expect(try #require(values[icon]) > 151)
    }

    @Test("Only this app's own keys: its bundle ID from /Applications, else its executable name")
    func ownLocationOnly() {
        #expect(MechanismPositionStore.ownLocation(bundleID: "com.example.rebrab", bundlePath: "/Applications/Rebrab.app", executableName: "Rebrab")
            == "com.example.rebrab")
        #expect(MechanismPositionStore.ownLocation(bundleID: "com.example.rebrab", bundlePath: "/tmp/build/Rebrab.app", executableName: "Rebrab")
            == "Rebrab")
    }

    @Test("One placement per stay in the overflow: seeing the icon on the bar re-arms")
    func placesOncePerStay() {
        var armed = true
        #expect(OwnIconPlacer.shouldPlace(missing: true, armed: &armed), "at launch")
        #expect(!OwnIconPlacer.shouldPlace(missing: true, armed: &armed), "not again while still missing")
        #expect(!OwnIconPlacer.shouldPlace(missing: false, armed: &armed), "seen on the bar")
        #expect(OwnIconPlacer.shouldPlace(missing: true, armed: &armed), "back in the overflow")
    }
}

// MARK: - Gate safety decisions (round 3)

@MainActor
@Suite("Thaw paths Rebrab's controller replaces")
struct RebrabReplacedThawPathsTests {
    @Test("Thaw's relocation of new leftmost icons is off under Rebrab's controller")
    func relocationOff() throws {
        let suites = ScratchSuites(prefix: "RebrabReplacedThawPathsTests")
        let defaults = try #require(suites.make())
        let controller = RebrabSectionController(context: FakeContext(), hider: RecordingHider(), defaults: defaults, ownBundleIDs: [])
        #expect(!MenuBarItemManager.relocatesNewLeftmostItems(under: controller))
        #expect(MenuBarItemManager.relocatesNewLeftmostItems(under: InertSectionController()))
    }

    @Test("Sections are assignments under Rebrab's controller: positional readers change nothing on their own")
    func positionalReadersOff() throws {
        let suites = ScratchSuites(prefix: "RebrabReplacedThawPathsTests")
        let defaults = try #require(suites.make())
        let controller = RebrabSectionController(context: FakeContext(), hider: RecordingHider(), defaults: defaults, ownBundleIDs: [])
        let thaw = InertSectionController()
        #expect(!MenuBarItemManager.adoptsPositionalMembership(under: controller))
        #expect(MenuBarItemManager.adoptsPositionalMembership(under: thaw))
        #expect(!MenuBarItemManager.repairsStrandsAcrossDividers(under: controller))
        #expect(MenuBarItemManager.repairsStrandsAcrossDividers(under: thaw))
        #expect(!MenuBarItemManager.judgesMoveLandingByPosition(under: controller))
        #expect(MenuBarItemManager.judgesMoveLandingByPosition(under: thaw))
        #expect(MenuBarItemManager.readsDragsByDropSide(under: controller))
        #expect(!MenuBarItemManager.readsDragsByDropSide(under: thaw))
        // A new item is an assignment only: no New Items slot write under Rebrab.
        #expect(!MenuBarItemManager.placesNewItemsInSlot(under: controller))
        #expect(MenuBarItemManager.placesNewItemsInSlot(under: thaw))
        // A concealed section's order is written at edit time under Rebrab, whatever the arrangement mode.
        #expect(MenuBarItemManager.writesConcealedOrderNow(arrangementIsManual: false, controller: controller))
        #expect(MenuBarItemManager.writesConcealedOrderNow(arrangementIsManual: true, controller: controller))
        #expect(!MenuBarItemManager.writesConcealedOrderNow(arrangementIsManual: false, controller: thaw))
        #expect(MenuBarItemManager.writesConcealedOrderNow(arrangementIsManual: true, controller: thaw))
        #expect(ProfileEdit.concealedSections(in: ["hidden": ["a"], "alwaysHidden": [], "visible": ["b"]]) == [.hidden])
        #expect(!MenuBarItemManager.seatsItemsForSectionTransition(under: controller))
        #expect(MenuBarItemManager.seatsItemsForSectionTransition(under: thaw))
    }

    @Test("An overflowed icon listed under a new identity (Item-0 for its title) is not reassigned")
    func newIdentityIsNotNew() {
        // Codex is keyed by its title in the table; pushed into the overflow, it was listed as Item-0.
        let codex = NewIconArrivals.Placement(identifier: "com.openai.codex:Item-0", section: .hidden, isNewApp: true)
        #expect(NewIconArrivals.wasThere(codex, key: nil, executable: "Codex", keysAtBaseline: ["status:com.openai.codex::ChatGPT"]))
        var arrivals = NewIconArrivals(seen: ["com.openai.codex:ChatGPT"])
        let placed = arrivals.placements(current: ["com.openai.codex:Item-0"], saved: [], authored: { _ in .visible }, newItemsSection: .hidden)
        let sorted = NewIconArrivals.dropPreexisting(placed) {
            NewIconArrivals.wasThere($0, key: nil, executable: "Codex", keysAtBaseline: ["status:com.openai.codex::ChatGPT"])
        }
        #expect(sorted.new.isEmpty)
    }
}

@MainActor
@Suite(.serialized)
struct GateSafetyStoreTests {
    /// A bar that draws none of the test's items, only the Clock: a drawn bar always lists it, and a read that lists
    /// nothing is no read, so nothing would be written (HiddenBarGate, #53).
    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [clockOnlyBarClock])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    private static let visibleKey = "status:\(ThawMenuBarIdentity.bundleIdentifier)::Thaw.ControlItem.Visible"
    private static let hiddenKey = "status:\(ThawMenuBarIdentity.bundleIdentifier)::Thaw.ControlItem.Hidden"

    private func make() -> (MechanismPositionStore, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "GateSafetyStoreTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let table = [
            "module:Clock": 0.0, "status:com.example.a::A": 100, "status:com.example.b::B": 200,
            Self.visibleKey: 150, Self.hiddenKey: 300,
        ]
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), preferences, directory)
    }

    private func value(_ key: String, in preferences: InMemoryPreferences) -> Double? {
        (try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))))?[ItemKey(key)]
    }

    private func holding<T>(_ body: () throws -> T) rethrows -> T {
        try PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }, operation: body)
    }

    private func control(_ name: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(ThawMenuBarIdentity.bundleIdentifier), title: name, instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: 100, sourcePID: 999_200, bounds: CGRect(x: x, y: 0, width: 24, height: 24),
            title: name, isOnScreen: true
        )
    }

    @Test("A structural re-lay with the user's items out of divider order writes none of their keys")
    func relayWritesNoUserKey() {
        let (store, preferences, directory) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = item("com.example.a", "A", x: 1300), b = item("com.example.b", "B", x: 1200)
        let visible = control("Thaw.ControlItem.Visible", x: 1250), hidden = control("Thaw.ControlItem.Hidden", x: 1100)
        // Thaw's order would put both user items left of the Hidden divider, and A left of B.
        _ = holding {
            store.applyControlItemOrder(desiredOrder: [a, b, hidden, visible], opaqueVisibleKeys: [], liveItems: [a, b, hidden, visible])
        }
        #expect(value("status:com.example.a::A", in: preferences) == 100)
        #expect(value("status:com.example.b::B", in: preferences) == 200)
    }

    @Test("The testing write scope refuses writes outside it and keeps Rebrab's own keys")
    func scopeLimitsWrites() throws {
        let (store, preferences, directory) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hold = PositionWriteHold(label: "test") { true }
        let written = try ExplicitLayoutEdit.perform {
            try TestingWriteScope.$locations.withValue(["com.example.a"]) {
                try store.patchPositions(["status:com.example.a::A": 120, "status:com.example.b::B": 250], hold: hold)
            }
        }
        #expect(written == ["status:com.example.a::A"])
        #expect(value("status:com.example.b::B", in: preferences) == 200, "outside the scope: refused")
        let b = item("com.example.b", "B", x: 1200), a = item("com.example.a", "A", x: 1300)
        let moved = ExplicitLayoutEdit.perform {
            TestingWriteScope.$locations.withValue(["com.example.a"]) {
                holding { store.move(item: b, to: .rightOfItem(a), liveItems: [a, b], experimentalSystemItemHiding: false) }
            }
        }
        #expect(!moved)
        #expect(value("status:com.example.b::B", in: preferences) == 200)
    }
}

@MainActor
@Suite("Icon placement and the testing write scope")
struct GateSafetyRulesTests {
    @Test("A placement writes the icon's key alone and leaves the dividers")
    func iconOnly() throws {
        let raw: [String: PlistValue] = [
            "status:com.example.rebrab::Thaw.ControlItem.Visible": .real(900),
            "status:com.example.rebrab::Thaw.ControlItem.Hidden": .real(901),
            "status:com.example.rebrab::Thaw.ControlItem.AlwaysHidden": .real(902),
        ]
        let keys = MechanismPositionStore.placementKeys(location: "com.example.rebrab", table: PositionTable(raw: raw))
        #expect(keys == [ItemKey.status(location: "com.example.rebrab", name: "Thaw.ControlItem.Visible")])
        #expect(MechanismPositionStore.placementKeys(location: "com.example.other", table: PositionTable(raw: raw)).isEmpty)
    }

    @Test("The scope argument is read as a list of locations")
    func parsesArgument() {
        #expect(TestingWriteScope.parse(["Rebrab", "-RebrabTestingWriteScope", "com.a, RebrabGateD"]) == ["com.a", "RebrabGateD"])
        #expect(TestingWriteScope.parse(["Rebrab"]) == nil)
        #expect(TestingWriteScope.parse(["Rebrab", "-RebrabTestingWriteScope", " , "]) == nil)
    }

    @Test("Keys: scoped locations and Rebrab's own are allowed, the rest refused")
    func keys() {
        let scope: Set<String> = ["com.gate.a", "GateD"]
        #expect(TestingWriteScope.allowsKey("status:com.gate.a::A1", scope: scope, ownLocation: "com.rebrab"))
        #expect(TestingWriteScope.allowsKey("status:GateD::D1", scope: scope, ownLocation: "com.rebrab"))
        #expect(TestingWriteScope.allowsKey("status:com.rebrab::Thaw.ControlItem.Visible", scope: scope, ownLocation: "com.rebrab"))
        #expect(!TestingWriteScope.allowsKey("status:com.user.app::Item-0", scope: scope, ownLocation: "com.rebrab"))
        #expect(!TestingWriteScope.allowsKey("module:WiFi", scope: scope, ownLocation: "com.rebrab"))
        #expect(TestingWriteScope.allowsKey("status:com.user.app::Item-0", scope: nil, ownLocation: "com.rebrab"))
    }

    @Test("A refused hide leaves the app visible: it is shown in the plan and stays in Standard's allow-list")
    func refusedHideStaysVisible() throws {
        let plan = HidingPlan.make(
            assignment: ["com.gate.a:A1": .hidden, "com.user.app:Item-0": .hidden, "com.apple.MenuBarAgent:com.apple.menuextra.wifi": .hidden],
            revealed: nil
        )
        let scoped = TestingWriteScope.scoped(plan, scope: ["com.gate.a"], executableName: { _ in nil })
        #expect(scoped.hiddenApps == ["com.gate.a"])
        #expect(scoped.shownApps.contains("com.user.app"))
        #expect(scoped.hiddenSystemTitles.isEmpty)
        #expect(scoped.concealedIdentifiers == ["com.gate.a:A1"])
        let allowance = try #require(StandardAllowListHider.allowance(
            hidden: scoped.hiddenApps, hiddenSystemItems: [], alwaysAllowed: scoped.shownApps,
            running: ["com.gate.a", "com.user.app"], keepsAssertion: false, isActive: false
        ))
        #expect(allowance.apps.contains("com.user.app"))
        #expect(!allowance.apps.contains("com.gate.a"))
        // An app outside /Applications is scoped by its executable name.
        let byExecutable = TestingWriteScope.scoped(plan, scope: ["GateA"], executableName: { $0 == "com.gate.a" ? "GateA" : nil })
        #expect(byExecutable.hiddenApps == ["com.gate.a"])
    }
}

/// On a scratch store: a Layout commit writes Defaults (a swap's memory of the user's moves, SwapController.noteLayoutCommit).
@MainActor
@Suite(.serialized, .scratchDefaults)
struct ExplicitOrderCommitTests {
    @Test("A Layout edit records what the pane moved, not where the record's observed order differed")
    func recordsPaneMove() throws {
        let suites = ScratchSuites(prefix: "ExplicitOrderCommitTests")
        let defaults = try #require(suites.make())
        let controller = RebrabSectionController(context: FakeContext(), hider: RecordingHider(), defaults: defaults, ownBundleIDs: [])
        let user1 = item("com.user.one", "Item-0", x: 1030), user2 = item("com.user.two", "Item-0", x: 1031)
        let c = item("com.gate.c", "C1", x: 1200), d = item("com.gate.d", "D1", x: 1170)
        // The record observed the overflowed user items in the other order.
        controller.setSectionOrder(from: [user2, user1, d, c], for: .visible)
        var carried: (explicit: Bool, moved: Set<String>)?
        // The user stepped C left past D: C is what moved, named by the caller.
        OverflowOrderPolicy.commitPaneOrder([user1, user2, c, d], moved: [c], previous: [user1, user2, d, c], section: .visible, controller: controller) {
            carried = (ExplicitLayoutEdit.isActive, EditScope.moved)
        }
        let scope = try #require(carried)
        #expect(scope.explicit)
        #expect(scope.moved == Set(OverflowOrderPolicy.canonical([c])))
        #expect(controller.sectionItemOrder[.visible] == [user1, user2, c, d].map(\.uniqueIdentifier))
        // Unnamed, the one-slot step back moves neither.
        var fallback: Set<String>?
        OverflowOrderPolicy.commitPaneOrder([user1, user2, d, c], previous: [user1, user2, c, d], section: .visible, controller: controller) {
            fallback = EditScope.moved
        }
        #expect(fallback?.isEmpty == true)
        // Outside the edit nothing is carried.
        #expect(EditScope.moved.isEmpty)
    }

    @Test("A cross-section drop next to overflowed items the record saw in another order moves only the dropped item")
    func crossSectionDropBesideOverflow() throws {
        let suites = ScratchSuites(prefix: "ExplicitOrderCommitTests")
        let defaults = try #require(suites.make())
        let controller = RebrabSectionController(context: FakeContext(), hider: RecordingHider(), defaults: defaults, ownBundleIDs: [])
        let user1 = item("com.user.one", "Item-0", x: 1030), user2 = item("com.user.two", "Item-0", x: 1031)
        let x = item("com.gate.x", "X1", x: 1300)
        // Overflowed u1 and u2 sit in the record in the order the bar was last seen in; the pane shows u1, u2.
        controller.setSectionOrder(from: [user2, user1], for: .visible)
        var carried: Set<String>?
        OverflowOrderPolicy.commitPaneOrder([user1, x, user2], previous: nil, reassigned: [x], section: .visible, controller: controller) {
            carried = EditScope.moved
        }
        #expect(carried == Set(OverflowOrderPolicy.canonical([x])), "neither overflowed neighbour counts as moved")
        #expect(OverflowOrderPolicy.paneMoved(previous: ["u1", "u2"], order: ["u1", "x", "u2"], reassigned: ["x"]) == ["x"])
        #expect(OverflowOrderPolicy.paneMoved(previous: nil, order: ["u1", "x", "u2"], reassigned: ["x"]) == ["x"])
        // Unnamed, a one-slot reorder in the pane moves neither item; named, it moves the named one only.
        #expect(OverflowOrderPolicy.paneMoved(previous: ["a", "b", "c"], order: ["b", "a", "c"], reassigned: []).isEmpty)
        #expect(OverflowOrderPolicy.editMoved(explicit: ["b"], previous: ["a", "b", "c"], order: ["b", "a", "c"], reassigned: []) == ["b"])
    }

    @Test("The Layout editor's and bar's commits go through the pane recorder, explicit and carrying the dropped item")
    func dropCommitWiring() {
        let controller = RecordingSectionController()
        let user1 = item("com.user.one", "Item-0", x: 1030), user2 = item("com.user.two", "Item-0", x: 1031)
        let x = item("com.gate.x", "X1", x: 1300)
        LayoutDropCommit.recordIntent(of: x, orderedAs: [user1, x, user2], from: .hidden, to: .visible, controller: controller, previous: nil)
        let scope = controller.commitScopes.last
        #expect(scope?.explicit == true)
        #expect(scope?.moved == Set(OverflowOrderPolicy.canonical([x])))
        // A same-section reorder carries what the pane moved.
        LayoutDropCommit.recordIntent(of: x, orderedAs: [x, user1, user2], from: .visible, to: .visible, controller: controller, previous: [user1, x, user2])
        #expect(controller.commitScopes.last?.moved.count == 1)
    }
}

// MARK: - Automatic passes write only Rebrab's own keys (round 4)

@MainActor
@Suite(.serialized)
struct OrderWriteOriginTests {
    /// A bar that draws none of the test's items, only the Clock: a drawn bar always lists it, and a read that lists
    /// nothing is no read, so nothing would be written (HiddenBarGate, #53).
    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [clockOnlyBarClock])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    private static let userA = "status:com.example.a::A"
    private static let userB = "status:com.example.b::B"
    private static let apple = "module:WiFi"
    private var ownIcon: String {
        ItemKey.status(location: OrderWriteOrigin.ownLocation ?? "none", name: "Thaw.ControlItem.Visible").rawValue
    }

    private func make() -> (MechanismPositionStore, InMemoryPreferences, URL, [String: Double]) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "OrderWriteOriginTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let table = ["module:Clock": 0.0, "module:BentoBox-0": 40, Self.userA: 100, Self.apple: 150, Self.userB: 200, ownIcon: 300]
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), preferences, directory, table)
    }

    private func current(_ preferences: InMemoryPreferences) -> [String: Double] {
        (try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))))?
            .raw.compactMapValues(\.number) ?? [:]
    }

    /// An automatic pass: the lane's hold, no explicit Layout edit.
    private func automatic<T>(_ body: () throws -> T) rethrows -> T {
        try PositionWriteHold.$current.withValue(PositionWriteHold(label: "automatic") { true }, operation: body)
    }

    private let a = item("com.example.a", "A", x: 1300)
    private let b = item("com.example.b", "B", x: 1200)

    private func expectUserAndAppleUntouched(_ preferences: InMemoryPreferences, _ table: [String: Double]) {
        let now = current(preferences)
        for key in [Self.userA, Self.userB, Self.apple] {
            #expect(now[key] == table[key], "\(key) written by an automatic pass")
        }
    }

    @Test("The rule: an explicit edit writes any key, an automatic pass only Rebrab's own")
    func rule() {
        #expect(OrderWriteOrigin.mayWrite("status:com.user::A", isExplicit: true, ownLocation: "com.rebrab"))
        #expect(!OrderWriteOrigin.mayWrite("status:com.user::A", isExplicit: false, ownLocation: "com.rebrab"))
        #expect(!OrderWriteOrigin.mayWrite("module:WiFi", isExplicit: false, ownLocation: "com.rebrab"))
        #expect(OrderWriteOrigin.mayWrite("status:com.rebrab::Thaw.ControlItem.Visible", isExplicit: false, ownLocation: "com.rebrab"))
        #expect(!OrderWriteOrigin.mayWrite("status:com.rebrab::A", isExplicit: false, ownLocation: nil))
    }

    @Test("Arrival restore and deferred layout reconcile (whole-section applyOrder) write no user or Apple key")
    func arrivalRestoreAndDeferredReconcile() {
        let (store, preferences, directory, table) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = automatic { store.applyOrder(desiredOrder: [b, a].map(\.uniqueIdentifier), liveItems: [a, b], experimentalSystemItemHiding: false) }
        expectUserAndAppleUntouched(preferences, table)
    }

    @Test("Reveal reconcile (respaceOrder) writes no user or Apple key")
    func revealReconcile() {
        let (store, preferences, directory, table) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = automatic { store.respaceOrder(desiredOrder: [b, a].map(\.uniqueIdentifier), liveItems: [a, b], experimentalSystemItemHiding: false) }
        expectUserAndAppleUntouched(preferences, table)
    }

    @Test("Overflow rebalance and strand repair (moveClusterAcrossDivider, move) write no user or Apple key")
    func overflowRebalance() {
        let (store, preferences, directory, table) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = automatic { store.moveClusterAcrossDivider([a], to: .leftOfItem(b), liveItems: [a, b]) }
        _ = automatic { store.move(item: a, to: .leftOfItem(b), liveItems: [a, b], experimentalSystemItemHiding: false) }
        expectUserAndAppleUntouched(preferences, table)
    }

    @Test("Tie-breaks and post-restriction repair (breakTiedSiblingWeights) write no user or Apple key")
    func tieBreaks() {
        let (store, preferences, directory, table) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = automatic { store.breakTiedSiblingWeights(liveItems: [a, b]) }
        expectUserAndAppleUntouched(preferences, table)
    }

    @Test("Store hygiene (removePositions) and automatic patches leave user and Apple keys; Rebrab's own key is written")
    func hygieneAndPatches() throws {
        let (store, preferences, directory, table) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hold = PositionWriteHold(label: "automatic") { true }
        #expect(try store.removePositions([Self.userA, Self.apple], hold: hold).isEmpty)
        let patched = try store.patchPositions([Self.userB: 250, Self.apple: 160, ownIcon: 320], hold: hold)
        #expect(patched == [ownIcon])
        expectUserAndAppleUntouched(preferences, table)
        #expect(current(preferences)[ownIcon] == 320)
    }

    @Test("A profile switch writes the user's item, and Apple's only when its order lists them")
    func profileSwitchWrites() throws {
        let (store, preferences, directory, table) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hold = PositionWriteHold(label: "profile") { true }
        // Apple's Wi-Fi is not in the profile's order: left alone; the user's B is written.
        let patched = try ExplicitLayoutEdit.perform {
            try ProfileOrderScope.$apple.withValue(AppleScope(owned: [Self.apple], listed: [])) {
                try store.patchPositions([Self.userB: 250, Self.apple: 160], hold: hold)
            }
        }
        #expect(patched == [Self.userB])
        #expect(current(preferences)[Self.apple] == table[Self.apple])
        // Listed in the profile's order, Wi-Fi is written too.
        let listed = try ExplicitLayoutEdit.perform {
            try ProfileOrderScope.$apple.withValue(AppleScope(owned: [Self.apple], listed: [Self.apple])) {
                try store.patchPositions([Self.apple: 165], hold: hold)
            }
        }
        #expect(listed == [Self.apple])
    }

    @Test("The rule for a profile switch's Apple items")
    func profileAppleRule() {
        let none = AppleScope(owned: [], listed: [])
        #expect(OrderWriteOrigin.mayWrite("module:WiFi", isExplicit: true, ownLocation: "com.rebrab", apple: none) == false, "shape alone marks a module Apple's")
        #expect(OrderWriteOrigin.mayWrite("module:WiFi", isExplicit: true, ownLocation: "com.rebrab", apple: AppleScope(owned: ["module:WiFi"], listed: ["module:WiFi"])))
        #expect(OrderWriteOrigin.mayWrite("status:com.user::A", isExplicit: true, ownLocation: "com.rebrab", apple: none))
        #expect(OrderWriteOrigin.mayWrite("status:com.rebrab::Thaw.ControlItem.Visible", isExplicit: false, ownLocation: "com.rebrab", apple: none))
        #expect(!OrderWriteOrigin.mayWrite("status:com.user::A", isExplicit: false, ownLocation: "com.rebrab", apple: none))
    }

    @Test("An explicit Layout edit still writes the user's item")
    func explicitEditWrites() {
        let (store, preferences, directory, table) = make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let moved = ExplicitLayoutEdit.perform {
            automatic { store.move(item: a, to: .leftOfItem(b), liveItems: [a, b], experimentalSystemItemHiding: false) }
        }
        #expect(moved)
        #expect(current(preferences)[Self.userA] != table[Self.userA])
    }
}


@MainActor
@Suite("Rebrab's own items resolve only under its own location")
struct OwnItemKeyResolutionTests {
    /// A bar that draws none of the test's items, only the Clock: a drawn bar always lists it, and a read that lists
    /// nothing is no read, so nothing would be written (HiddenBarGate, #53).
    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [clockOnlyBarClock])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    @Test("A stale key another build left under the other location leaves Rebrab's own divider resolvable")
    func staleKeyUnderAnotherLocation() throws {
        let own = try #require(OrderWriteOrigin.ownLocation)
        // The other place MenuBarAgent could key this app, read from the bundle (a test host's executable is not
        // the release app's): a key there under the same name came from another build.
        let other = try #require(ItemLocation.candidates(
            bundleID: Bundle.main.bundleIdentifier,
            bundlePath: Bundle.main.bundlePath,
            executableName: Bundle.main.executableURL?.lastPathComponent
        ).first { $0 != own })
        let name = "Thaw.ControlItem.Hidden"
        let ownKey = ItemKey.status(location: own, name: name).rawValue
        let staleKey = ItemKey.status(location: other, name: name).rawValue
        let table = ["module:Clock": 0.0, ownKey: 500, staleKey: 600]

        let directory = FileManager.default.temporaryDirectory.appending(path: "OwnItemKeyResolutionTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))

        let pid = ProcessInfo.processInfo.processIdentifier
        let divider = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(Bundle.main.bundleIdentifier ?? "own"), title: name, instanceIndex: 0),
            windowID: 7, ownerPID: pid, sourcePID: pid, bounds: CGRect(x: 1000, y: 0, width: 1, height: 24),
            title: name, isOnScreen: true
        )
        #expect(MechanismPositionStore.locationCandidates(for: divider) == [own])
        #expect(store.resolveKey(for: divider, existingKeys: Array(table.keys), positions: [:], liveItems: [divider]) == ownKey)
    }
}

@Suite("A ⌘-drag under Rebrab's controller is read by where the grabbed item was dropped")
struct DragDropSideTests {
    private static func item(_ index: Int) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.drop.app\(index)"), title: "Item-0", instanceIndex: 0),
            windowID: CGWindowID(index + 1), ownerPID: 1, sourcePID: 1,
            bounds: CGRect(x: CGFloat(index) * 30, y: 3, width: 24, height: 24), title: "Item-0", isOnScreen: true
        )
    }

    // Visible control at 100, Hidden divider at 300: weights past 300 are on the Hidden side.
    private let dividers = ObservedMembership.Dividers(hidden: 300, alwaysHidden: nil, visibleControl: 100)!

    private func moves(
        _ item: MenuBarItem,
        authored: MenuBarSectionName?,
        from before: Int,
        to after: Int,
        pressed: Set<MenuBarItemTag>? = nil,
        dividers: ObservedMembership.Dividers? = nil,
        alwaysHiddenShownAtDrop: Bool? = nil
    ) -> [MenuBarSectionName: [CGWindowID]] {
        let dividers = dividers ?? self.dividers
        let baseline = ObservedMembership.DragBaseline(
            candidates: [ObservedMembership.Candidate(item: item, weight: before, authored: authored)],
            dividers: dividers
        )
        let result = ObservedMembership.dropMoves(
            for: [ObservedMembership.Candidate(item: item, weight: after, authored: authored)],
            dividers: dividers,
            since: baseline,
            pressed: pressed ?? [item.tag],
            alwaysHiddenShownAtDrop: alwaysHiddenShownAtDrop
        )
        return Dictionary(uniqueKeysWithValues: result.map { ($0.section, $0.items.map(\.windowID)) })
    }

    @Test("Hidden to Visible: an item assigned Hidden dropped on the Visible side goes to Visible, wherever its weight was")
    func hiddenToVisible() {
        let item = Self.item(0)
        // Its weight already read Visible (Rebrab hides by assignment): crossing nothing, it still moves.
        #expect(moves(item, authored: .hidden, from: 250, to: 200) == [.visible: [item.windowID]])
        #expect(moves(item, authored: .hidden, from: 450, to: 200) == [.visible: [item.windowID]])
    }

    @Test("Visible to Hidden: an item dropped past the Hidden divider goes to Hidden")
    func visibleToHidden() {
        let item = Self.item(0)
        #expect(moves(item, authored: nil, from: 250, to: 400) == [.hidden: [item.windowID]])
        #expect(moves(item, authored: .visible, from: 250, to: 400) == [.hidden: [item.windowID]])
    }

    @Test("A drag within a section changes nothing")
    func withinSectionChangesNothing() {
        let item = Self.item(0)
        #expect(moves(item, authored: nil, from: 250, to: 200).isEmpty)
        #expect(moves(item, authored: .hidden, from: 400, to: 450).isEmpty)
        // Dropped back where it was: the drag did not move it.
        #expect(moves(item, authored: .hidden, from: 250, to: 250).isEmpty)
    }

    @Test("Only the grabbed item moves: a neighbour the drop shifted keeps its section")
    func neighbourStays() {
        let item = Self.item(0), grabbed = Self.item(1)
        #expect(moves(item, authored: nil, from: 290, to: 310, pressed: [grabbed.tag]).isEmpty)
    }

    @Test("A drop past a concealed Always Hidden divider goes to Hidden")
    func concealedAlwaysHiddenReadsHidden() throws {
        let item = Self.item(0)
        let dividers = try #require(ObservedMembership.Dividers(hidden: 300, alwaysHidden: 1000, visibleControl: 100))
        #expect(moves(item, authored: nil, from: 250, to: 1200, dividers: dividers, alwaysHiddenShownAtDrop: false) == [.hidden: [item.windowID]])
        #expect(moves(item, authored: nil, from: 250, to: 1200, dividers: dividers, alwaysHiddenShownAtDrop: true) == [.alwaysHidden: [item.windowID]])
    }
}

/// On a scratch store: an explicit edit writes Defaults (a swap's memory of the user's moves).
@MainActor
@Suite("Automatic work never runs as the explicit edit that scheduled it", .scratchDefaults)
struct ExplicitEditMarkTests {
    private let suites = ScratchSuites(prefix: "ExplicitEditMarkTests")

    @Test("The apply an explicit setSection schedules, and its hidingDidChange, run without the edit's mark")
    func applyAfterExplicitSetSection() async throws {
        let defaults = try #require(suites.make())
        let context = FakeContext(), hider = RecordingHider()
        let controller = RebrabSectionController(context: context, hider: hider, defaults: defaults, ownBundleIDs: [])
        let fixture = item("com.fx", "FX")
        context.liveItems = [fixture]
        _ = ExplicitLayoutEdit.perform { controller.setSection(.hidden, item: fixture) }
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx"])
        #expect(!hider.applyFlags.isEmpty && hider.applyFlags.allSatisfy { !$0 })
        #expect(!context.hidingChangeFlags.isEmpty && context.hidingChangeFlags.allSatisfy { !$0 })
    }

    @MainActor
    private final class Marks {
        var seen: [Bool] = []
    }

    @Test("A post-restriction repair scheduled inside an explicit edit runs without its mark")
    func postRestrictionRepair() async {
        let schedule = PostRestrictionRepairSchedule(sleep: { _ in })
        let marks = Marks()
        ExplicitLayoutEdit.perform {
            schedule.schedule {
                marks.seen.append(ExplicitLayoutEdit.isActive)
                return false
            }
        }
        await schedule.task?.value
        #expect(marks.seen == [false])
    }

    @Test("automaticTask drops the mark; ExplicitLayoutEdit.task keeps it")
    func automaticTaskDropsTheMark() async {
        let marks = Marks()
        await ExplicitLayoutEdit.perform { ExplicitLayoutEdit.automaticTask { marks.seen.append(ExplicitLayoutEdit.isActive) } }.value
        await ExplicitLayoutEdit.task { marks.seen.append(ExplicitLayoutEdit.isActive) }.value
        #expect(marks.seen == [false, true])
    }
}

@MainActor
@Suite("A profile switch moves what its order moves")
struct ProfileSwitchOrderTests {
    private let suites = ScratchSuites(prefix: "ProfileSwitchOrderTests")

    @Test("A profile switch reorders the user's items and leaves an overflowed item it doesn't move where it is")
    func reordersAndLeavesOverflowed() throws {
        let defaults = try #require(suites.make())
        let controller = RebrabSectionController(context: FakeContext(), hider: RecordingHider(), defaults: defaults, ownBundleIDs: [])
        // X sits in macOS's overflow; the profile swaps A and B and keeps X last.
        controller.setSectionOrder(["com.a:A", "com.b:B", "com.x:X"], for: .visible)
        let sectionMap = ["com.a:A": "visible", "com.b:B": "visible", "com.x:X": "visible"]
        let order = ["visible": ["com.b:B", "com.a:A", "com.x:X"]]
        // Read before the profile commits: what a switch carries as its edit's moved items.
        let moved = controller.movedByProfile(itemSectionMap: sectionMap, itemOrder: order)
        controller.applyProfileLayout(itemSectionMap: sectionMap, itemOrder: order)
        #expect(controller.movedByProfile(itemSectionMap: sectionMap, itemOrder: order).isEmpty, "applied, it moves nothing more")
        // A and B swap places one slot apart: the orders can't tell which moved, so neither counts, and an
        // overflowed X the profile leaves in place stays put; the drawn ones are written all the same.
        #expect(moved.isEmpty)
        #expect(OverflowOrderPolicy.mayWrite("com.x:X", isInOverflow: true, isExplicitEdit: true, editMoved: moved) == false)
        #expect(OverflowOrderPolicy.mayWrite("com.b:B", isInOverflow: false, isExplicitEdit: true, editMoved: moved))
        // A profile that moves an item farther is certain about it.
        controller.setSectionOrder(["com.a:A", "com.b:B", "com.x:X"], for: .visible)
        let far = controller.movedByProfile(itemSectionMap: sectionMap, itemOrder: ["visible": ["com.b:B", "com.x:X", "com.a:A"]])
        #expect(far == ["com.a:A"])
    }
}

@MainActor
private final class Committed {
    var value = false
}

/// On a scratch store: a Layout commit writes Defaults (a swap's memory of the user's moves, SwapController.noteLayoutCommit).
@MainActor
@Suite("A section move keeps a pending explicit apply", .serialized, .scratchDefaults)
struct SectionMoveKeepsPendingApplyTests {
    private let suites = ScratchSuites(prefix: "SectionMoveKeepsPendingApplyTests")

    @Test("Moving B to Hidden during A's debounce leaves A's explicit apply pending, with what A moved")
    func moveDuringDebounce() async throws {
        let defaults = try #require(suites.make())
        let controller = RebrabSectionController(context: FakeContext(), hider: RecordingHider(), defaults: defaults, ownBundleIDs: [])
        let manager = MenuBarItemManager(barSettling: BarSettling())
        manager.savedSectionOrder = ["visible": ["com.a:A", "com.c:C"]]
        let b = item("com.b", "B")
        let committed = Committed()
        await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            ExplicitLayoutEdit.perform { EditScope.carrying(["com.a:A"]) { manager.scheduleSectionOrderApply(for: .visible) } }
            #expect(manager.authoredVisibleOrderApply.isPending && manager.authoredVisibleOrderApply.isExplicit)
            await ExplicitLayoutEdit.task {
                await manager.seatItemsForSectionTransition([b], to: .hidden) { committed.value = true; return true }
            }.value
            #expect(committed.value)
            #expect(manager.authoredVisibleOrderApply.isPending, "the move cancelled nothing")
            #expect(manager.authoredVisibleOrderApply.isExplicit && manager.authoredVisibleOrderApply.moved == ["com.a:A"])
            manager.authoredVisibleOrderApply.cancel()
        }
    }
}

/// The Clock as MenuBarAgent draws it, for the fakes above that draw none of a test's items.
private let clockOnlyBarClock = DrawnItem(
    kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"
)

// MARK: - The capture lease in the plan (#499)

@MainActor
@Suite("A capture lease in the plan", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct CaptureLeasePlanTests {
    private let suites = ScratchSuites(prefix: "CaptureLeasePlanTests")
    private let clock = RevealLockClock()
    private let host = UUID()
    private static let key = "com.fx:FX"

    /// Hidden and Always Hidden locked; FX and FY (one app) and O in Hidden; the controller and a gate with no controller
    /// on one store, so the gate reads what the controller commits; the host's own Hidden grant; the hook re-plans.
    private func world(_ hider: RecordingHider = RecordingHider()) throws -> (RebrabSectionController, RecordingHider, RevealGate) {
        let defaults = try #require(suites.make())
        RevealLockFixture.assign([Self.key: .hidden, "com.fx:FY": .hidden, "com.other:O": .hidden], in: defaults)
        let gate = RevealLockFixture.gate(RevealLockScript(), clock, defaults, locking: [.hidden, .alwaysHidden])
        let context = FakeContext()
        context.gate = gate
        context.lockedSections = gate.lockedSections
        let controller = RebrabSectionController(context: context, hider: hider, defaults: defaults, ownBundleIDs: ["com.rebrab"])
        gate.presentationOpened(host)
        let grant = gate.grant(exactDeadline: gate.currentUptime() + .seconds(60), epoch: gate.settings.epoch, isAuthenticated: true)
        gate.presentations.install(grant, for: [.hidden], in: host, opening: gate.presentations.opening(of: host) ?? 0)
        gate.presentations.onLeasesChanged = { [weak controller] in controller?.refresh() }
        return (controller, hider, gate)
    }

    private func mint(_ gate: RevealGate) throws -> RevealGate.CaptureLease {
        let pressed = try #require(RevealGate.CaptureHost.pressing(host, in: gate))
        return try #require(gate.beginCaptureLease([Self.key], for: pressed, isSettingsProcess: false))
    }

    @Test("A lease shows only its presented key's app, never an unpresented one's, and its end re-plans though another token still presents it")
    func leaseShowsItsAppUntilItEnds() async throws {
        let (controller, hider, gate) = try world()
        await controller.applyNow()
        let minted = hider.plans.count
        let lease = try mint(gate)
        await RevealLockFixture.yield { hider.plans.count > minted }
        #expect(hider.plans.count == minted + 1, "the mint re-plans")
        #expect(hider.presented.last?.isEmpty == true && hider.last?.hiddenApps.contains("com.fx") == true, "a lease alone shows nothing (M62)")

        let other = controller.beginTemporaryItemReveal(Self.key, grantID: nil)
        let capture = controller.beginTemporaryItemReveal(Self.key, grantID: nil)
        await controller.applyNow()
        #expect(hider.presented.last == ["com.fx"], "M27")
        #expect(hider.last?.hiddenApps.contains("com.fx") == false && hider.last?.shownApps.contains("com.fx") == true, "FY shows with it (M28)")
        #expect(hider.last?.hiddenApps.contains("com.other") == true && hider.last?.concealedIdentifiers.contains("com.other:O") == true)

        controller.endTemporaryItemReveal(Self.key, token: capture)
        let plans = hider.plans.count
        gate.endCaptureLease(lease.id)
        await RevealLockFixture.yield { hider.plans.count > plans }
        #expect(hider.presented.last?.isEmpty == true && hider.last?.hiddenApps.contains("com.fx") == true, "the end re-plans (M25)")
        controller.endTemporaryItemReveal(Self.key, token: other)
    }

    @Test("A membership commit that puts the leased key's app behind another lock fails its read, and its own apply hides it")
    func commitThatGrowsCoverageHidesTheKey() async throws {
        let (controller, hider, gate) = try world()
        _ = controller.beginTemporaryItemReveal(Self.key, grantID: nil)
        let lease = try mint(gate)
        await controller.applyNow()
        try #require(hider.presented.last == ["com.fx"])
        let plans = hider.plans.count
        _ = controller.commit(reapply: true) { $0.setSection(.alwaysHidden, identifier: "com.fx:FY") }
        #expect(gate.presentations.captureLease == lease && !gate.isCaptureLeased(Self.key), "M17")
        await RevealLockFixture.yield { hider.plans.count > plans && controller.hidingPlanIsInForce(hider.last ?? HidingPlan()) }
        #expect(hider.presented.last?.isEmpty == true && hider.last?.hiddenApps.contains("com.fx") == true)
    }

    @Test("A lease that ends while an apply under it is suspended is followed by one more apply, which hides the key")
    func endDuringAnApplyIsFollowed() async throws {
        let (controller, hider, gate) = try world()
        _ = controller.beginTemporaryItemReveal(Self.key, grantID: nil)
        await controller.applyNow()
        hider.suspends = true
        // A failed requirement below still lets the held apply finish.
        defer { hider.release() }
        let lease = try mint(gate)
        await RevealLockFixture.yield { hider.isSuspended }
        try #require(hider.isSuspended && hider.presented.last == ["com.fx"], "the apply under the lease shows it")
        let plans = hider.plans.count
        gate.endCaptureLease(lease.id)
        hider.release()
        await RevealLockFixture.yield { hider.plans.count > plans && controller.hidingPlanIsInForce(hider.last ?? HidingPlan()) }
        #expect(hider.plans.count == plans + 1 && hider.presented.last?.isEmpty == true, "M29")
        #expect(hider.last?.hiddenApps.contains("com.fx") == true)
    }
}

// MARK: - Zen in Standard hiding

extension RebrabSectionControllerTests {
    @Test("Zen clears Visible until the end of a drag, without authoring a section or an order")
    func zenClearsShownUntilDrop() async throws {
        let (controller, hider, context, defaults) = try make(saved: [
            "visible": ["com.fx:FX", "com.rebrab:Own"], "hidden": ["com.hidden:H"],
        ])
        let before = controller.record
        let shown = item("com.fx", "FX")
        let arrival = item("com.new", "New")
        context.liveItems = [shown, item("com.rebrab", "Own"), item("com.hidden", "H"), arrival]
        let manager = MenuBarManager()
        manager.sectionController = controller
        manager.activateZenMode()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx", "com.hidden", "com.new"])
        #expect(hider.last?.madeRoom == ["com.fx:FX", "com.new:New"])
        #expect(controller.section(for: arrival) == .visible)
        #expect(controller.isEffectivelyConcealed(arrival))
        #expect(controller.retained[arrival.canonicalIdentifier] == nil)
        let cache = RebrabMenuBarBackend().rebucket(MenuBarItemCache(displayID: nil), hider: controller, allowsAlwaysHidden: true)
        #expect(Set(cache[.visible].map(\.canonicalIdentifier)) == [shown.canonicalIdentifier, arrival.canonicalIdentifier])
        manager.deactivateZenMode(dragging: true)
        controller.dragStarted()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps.contains("com.fx") == true)
        manager.finishZenRestoreIfPending()
        controller.dragEnded()
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.hidden"])
        #expect(controller.zenSnapshots.isEmpty)
        #expect(controller.record == before)
        #expect(context.committedOrders == 0)
        #expect(SectionLayoutRecord.loadState(from: defaults).record == nil)
    }

    @Test("Zen preserves an escape, never hides a generic system host and keeps optional controls")
    func zenSystemControls() async throws {
        let (controller, hider, context, _) = try make()
        let system = SharedConstants.menuBarHostingBundleID
        let wifi = item(system, "com.apple.menuextra.wifi")
        let clock = item(system, "com.apple.menuextra.clock")
        let control = item(system, "com.apple.menuextra.controlcenter")
        context.liveItems = [
            item("com.rebrab", "Own"), item("com.apple.systemuiserver", "VPN"),
            item("com.apple.controlcenter", "Weather"), item(system, "InternalCaptureIndicator"),
            item("com.apple.Unknown", "Item-0"), item(system, "Item-0"), wifi, clock, control,
            item("com.apple.Siri", "Siri"),
        ]
        controller.setZenConcealment(true)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.apple.Siri"])
        #expect(hider.last?.hiddenSystemTitles == [wifi.tag.title, clock.tag.title, control.tag.title])
        #expect(hider.last?.madeRoom.contains(clock.canonicalIdentifier) == true)
        #expect(!controller.shouldBridgeClockActivation)
        #expect(!controller.beginClockActivationBridge(scope: .global))
        controller.setZenConcealment(true, keepingControls: true)
        await controller.applyNow()
        #expect(hider.last?.hiddenSystemTitles == [wifi.tag.title])
        #expect(!controller.isEffectivelyConcealed(clock))
        #expect(!controller.isEffectivelyConcealed(control))
        #expect(!controller.beginClockActivationBridge(scope: .global))
        controller.setZenConcealment(false)
        await controller.applyNow()
        #expect(hider.last?.isEmpty == true)
    }

    @Test("Zen can cover dedicated visible Apple owners without a switch write", .scratchDefaults)
    func zenPreservesStandardAppleSwitches() async throws {
        Defaults.set(true, forKey: .enableStandardAppleItems)
        let (controller, hider, context, _) = try make()
        context.liveItems = [
            item("com.apple.Siri", "Siri"), item("com.apple.weather.menu", "Item-0"),
            item("com.apple.systemuiserver", "TimeMachine"), item("com.apple.controlcenter", "Weather"),
        ]
        let original = controller.record
        controller.setZenConcealment(true)
        await controller.applyNow()
        let plan = try #require(hider.last)
        #expect(plan.hiddenApps == ["com.apple.Siri", "com.apple.weather.menu"])
        #expect(plan.standardAppleItems && plan.appleItems.requested.isEmpty)
        #expect(!controller.beginClockActivationBridge(scope: .global))
        controller.setZenConcealment(false)
        await controller.applyNow()
        #expect(hider.last?.isEmpty == true)
        #expect(controller.record == original)
    }

    @Test("The chosen and effective hiding methods must both be Standard for Zen to clear Visible")
    func zenNeverWritesPerApp() async throws {
        let (controller, hider, context, _) = try make(saved: ["visible": ["com.fx:FX"], "hidden": ["com.hidden:H"]])
        context.liveItems = [item("com.fx", "FX"), item("com.new", "New")]
        controller.setZenConcealment(true)
        for (chosen, effective) in [(true, false), (true, true), (false, true), (false, false)] {
            hider.isPerApp = effective
            context.roomGates.perAppChosen = chosen
            await controller.applyNow()
            let allowed = !chosen && !effective
            #expect(hider.last?.hiddenApps.contains("com.fx") == allowed)
            #expect(hider.last?.hiddenApps.contains("com.new") == allowed)
            #expect(hider.last?.hiddenApps.contains("com.hidden") == true)
            #expect(hider.last?.appleItems.identifiers.isEmpty == true)
        }
        hider.unavailableReason = "test"
        #expect(controller.currentPlan().madeRoom.isEmpty)
    }

    @Test("Opt-in Per-app Zen keeps temporary owners outside the persistent hiding request")
    func zenTemporaryLayer() async throws {
        let (controller, hider, context, defaults) = try make(saved: [
            "visible": ["com.fx:FX", "com.other:O"], "hidden": ["com.fx:Second", "com.hidden:H"],
        ])
        hider.isPerApp = true
        context.roomGates.perAppChosen = true
        let wifi = item(SharedConstants.menuBarHostingBundleID, "com.apple.menuextra.wifi")
        let clock = item(SharedConstants.menuBarHostingBundleID, "com.apple.menuextra.clock")
        context.liveItems = [
            item("com.fx", "FX"), item("com.hidden", "Sibling"), item("com.new", "New"),
            item("com.rebrab", "Own"), item("com.apple.systemuiserver", "VPN"), wifi, clock,
        ]
        let before = controller.currentPlan()
        controller.setZenConcealment(true, keepingControls: true, clearingPerApp: true)
        await controller.applyNow()
        var plan = try #require(hider.last)
        #expect(plan.perAppZen == ["com.fx:FX", "com.other:O", "com.new:New", wifi.canonicalIdentifier])
        #expect(plan.madeRoom.isEmpty)
        #expect(!RebrabSectionController.roomOutlives(applied: HidingPlan(madeRoom: ["com.fx:FX"]), next: plan))
        plan.perAppZen = []
        #expect(plan == before)

        let lease = controller.beginTemporaryItemReveal("com.fx:FX")
        await controller.applyNow()
        #expect(hider.last?.perAppZen.contains("com.fx:FX") == false)
        controller.endTemporaryItemReveal("com.fx:FX", token: lease)
        context.roomGates.perAppChosen = false
        #expect(controller.currentPlan().perAppZen.isEmpty)
        context.roomGates.perAppChosen = true
        controller.setZenConcealment(true, clearingPerApp: false)
        await controller.applyNow()
        #expect(hider.last == before)
        controller.setZenConcealment(false)
        #expect(SectionLayoutRecord.loadState(from: defaults).record == nil)
        #expect(context.committedOrders == 0)
    }

    @Test("Zen remembers a new arrival once and excludes unassigned siblings of locked apps")
    func zenExtendsWithNewApps() async throws {
        let (controller, hider, context, _) = try make(saved: ["hidden": ["com.hidden:H"]])
        context.lockedSections = [.hidden]
        controller.setZenConcealment(true)
        await controller.applyNow()
        let fresh = item("com.fresh", "New")
        let sibling = item("com.hidden", "New")
        var cache = MenuBarItemCache(displayID: nil)
        cache[.visible] = [fresh, sibling]
        context.liveItems = cache.managedItems
        controller.cacheDidPublish(cache)
        await controller.applyNow()
        let requested = controller.applyTickets.requested
        controller.cacheDidPublish(cache)
        #expect(controller.applyTickets.requested == requested)
        #expect(hider.last?.madeRoom == [fresh.canonicalIdentifier])
        #expect(controller.zenSnapshots.map(\.canonicalIdentifier) == [fresh.canonicalIdentifier])
        controller.show(.hidden)
        controller.revealItemTemporarily(sibling.canonicalIdentifier)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.hidden", "com.fresh"])
        #expect(controller.section(for: sibling) == .hidden)
        controller.concealTemporarilyRevealedItem(sibling.canonicalIdentifier)
    }

    @Test("Zen ends older item and clock leases but allows a deliberate single-owner presentation")
    func zenScopedPresent() async throws {
        let (controller, hider, context, _) = try make(saved: [
            "visible": ["com.fx:FX", "com.fx:Second", "com.other:O"], "hidden": ["com.fx:Third", "com.hidden:H"],
        ])
        context.liveItems = [item("com.fx", "FX"), item("com.fx", "Second")]
        await controller.applyNow()
        #expect(controller.beginClockActivationBridge(scope: .global))
        let old = controller.beginTemporaryItemReveal("com.hidden:H")
        controller.setZenConcealment(true)
        await controller.applyNow()
        #expect(!controller.bridgingClock)
        #expect(controller.presenting.isEmpty)
        #expect(hider.last?.hiddenApps == ["com.fx", "com.other", "com.hidden"])
        let press = controller.beginTemporaryItemReveal("com.fx:FX")
        controller.endTemporaryItemReveal("com.hidden:H", token: old)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.other", "com.hidden"])
        controller.endTemporaryItemReveal("com.fx:FX", token: press)
        await controller.applyNow()
        #expect(hider.last?.hiddenApps == ["com.fx", "com.other", "com.hidden"])
    }

    @Test("An unsuccessful Zen release retains the last plan for a retry without weakening a reveal lock")
    func zenFailedRelease() async throws {
        let (controller, hider, context, _) = try make(saved: ["visible": ["com.fx:FX"], "hidden": ["com.hidden:H"]])
        context.lockedSections = [.hidden]
        context.isAnyRevealLockOn = true
        controller.setZenConcealment(true)
        await controller.applyNow()
        hider.succeeds = false
        hider.retainsOldAssertion = true
        controller.setZenConcealment(false)
        await controller.applyNow()
        #expect(controller.roomState.lastActivationFailed)
        #expect(controller.appliedPlan.hiddenApps == ["com.fx", "com.hidden"])
        hider.succeeds = true
        await controller.applyNow()
        #expect(controller.appliedPlan.hiddenApps == ["com.hidden"])
        #expect(!controller.roomState.lastActivationFailed)
    }
}
