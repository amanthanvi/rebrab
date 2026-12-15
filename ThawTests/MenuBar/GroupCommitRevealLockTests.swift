//
//  GroupCommitRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 01#7: the controller's own commits ask the reveal lock about every key they move, stranded keys
/// included, before anything else they do, and say when it refused: a group (`.lockedSection`), one item (`setSection`'s
/// Bool), an order (RC5), an arrival's join to its app, a stand-in's placement and a ⌘-drag's adoption (RC6).
@MainActor
@Suite("Group commits under the reveal lock", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct GroupCommitRevealLockTests {
    private typealias World = FolderRestoreWorld

    /// Every section's edit revision: a commit bumps its sections', which drops Organize's queued write there.
    private func revisions(_ world: World) -> [UInt64] {
        MenuBarSectionName.allCases.map { world.controller.sectionEditRevision(for: $0) }
    }

    // MARK: assignGroup

    @Test("A group move that takes a key out of a locked section, its own or stranded, is refused before anything it does")
    func assignGroupAtomicallyRefusesLockedAndStrandedKeysBeforeSideEffects() async throws {
        let world = try World()
        let locked = World.item("Oscar", "O"), open = World.item("Papa", "P")
        world.run([locked, open])
        world.place(.hidden, locked)
        world.place(.visible, open)
        try world.lock([.hidden], answering: [])
        let before = revisions(world)

        #expect(world.controller.assignGroup([locked, open], to: .alwaysHidden, atomically: true) == .lockedSection)
        #expect(world.section(locked) == .hidden)
        #expect(world.section(open) == .visible, "atomically, nothing moves")
        #expect(world.controller.snapshot(for: open.uniqueIdentifier) == nil, "no snapshot is kept for a refused move")
        #expect(revisions(world) == before, "and nothing is committed")

        // Its own items unlocked, an absent item of the same app it would strand in Hidden refuses it the same way.
        let shown = World.item("Quebec", "D"), listed = World.item("Quebec", "Item-1")
        world.run([locked, open, shown, listed])
        world.place(.visible, shown, listed)
        world.controller.setSection(.hidden, identifier: "com.example.Quebec:Gone")
        try world.lock([.hidden], answering: [])
        let stranded = revisions(world)
        TableListedIDs.$scoped.withValue(TableListedIDs()) {
            MenuBarItemAXProvider.tableListedWindowIDs.withLock { $0 = ([listed.windowID: listed.bounds], []) }
            #expect(world.controller.assignGroup([shown, listed], to: .alwaysHidden, atomically: true) == .lockedSection)
        }
        #expect(world.section(shown) == .visible)
        #expect(world.controller.authoredSection(for: "com.example.Quebec:Gone") == .hidden)
        #expect(revisions(world) == stranded)
    }

    @Test("A group move that may move part of the group skips the locked items and moves the rest; all locked, it's refused")
    func assignGroupNonAtomicSkipsLockedKeysAndMovesUnlockedKeys() throws {
        let world = try World()
        let locked = World.item("Romeo", "R"), open = World.item("Sierra", "S")
        world.run([locked, open])
        world.place(.hidden, locked)
        world.place(.visible, open)
        try world.lock([.hidden], answering: [])

        #expect(world.controller.assignGroup([locked, open], to: .alwaysHidden, atomically: false) == nil)
        #expect(world.section(locked) == .hidden)
        #expect(world.section(open) == .alwaysHidden)

        let before = revisions(world)
        #expect(world.controller.assignGroup([locked], to: .alwaysHidden, atomically: false) == .lockedSection)
        #expect(revisions(world) == before)
    }

    @Test("One item's assignment says whether the record holds it there afterwards")
    func setSectionReportsWhetherItLanded() throws {
        let world = try World()
        let locked = World.item("Tango", "T")
        world.run([locked])
        world.place(.hidden, locked)
        try world.lock([.hidden], answering: [])
        let before = revisions(world)
        #expect(!world.controller.setSection(.visible, item: locked))
        #expect(world.controller.snapshot(for: locked.uniqueIdentifier) == nil, "a refused move keeps no snapshot")
        #expect(!world.controller.setSection(.visible, identifier: locked.uniqueIdentifier))
        #expect(world.section(locked) == .hidden)
        #expect(revisions(world) == before)
        #expect(world.controller.setSection(.alwaysHidden, item: World.item("Uniform", "U")), "an unlocked one lands")
        #expect(!InertSectionController().setSection(.visible, identifier: "com.example.Inert:I"), "the inert controller holds nothing")
    }

    // MARK: Orders (RC5)

    @Test("An order holds out only a never-assigned item the lock keeps; the rest of it, and Sort, still land")
    func setSectionOrderHoldsOutOnlyNeverAssignedLockedKeys() throws {
        let world = try World()
        let kept = World.item("Victor", "V"), shown = World.item("Whiskey", "W")
        world.run([kept, shown])
        world.place(.hidden, kept)
        world.place(.visible, shown)
        try world.lock([.hidden], answering: [])
        // An unassigned item of Victor's app: the lock reads its app's section, Hidden, for it.
        let unassigned = "com.example.Victor:New"
        world.controller.setSectionOrder([unassigned, shown.uniqueIdentifier], for: .visible)
        #expect(world.controller.sectionItemOrder[.visible]?.contains(shown.uniqueIdentifier) == true, "the order landed")
        #expect(world.controller.sectionItemOrder[.visible]?.contains(unassigned) != true, "without the item the lock keeps")
        #expect(world.controller.sectionAssignment[unassigned] == nil, "which stays unassigned")
        #expect(world.section(kept) == .hidden)
    }

    // MARK: Feedback

    @Test("A group move the lock refused names no group or item, whoever reports it")
    func blockedGroupMoveRedactsLockedGroupNameAtSink() {
        let locked = LayoutBarFeedbackCenter.blockedGroupMove(groupName: "Secret Ledger", section: .visible, refusal: .lockedSection)
        #expect(!locked.title.contains("Secret Ledger"))
        #expect(!locked.message.contains("Secret Ledger"))
        #expect(locked.message.contains(MenuBarGroupMoveRefusal.lockedSection.localizedReason))
        let other = LayoutBarFeedbackCenter.blockedGroupMove(groupName: "Secret Ledger", section: .visible, refusal: .hidingUnavailable)
        #expect(other.title.contains("Secret Ledger"), "another refusal still names its group")
    }

    // MARK: Automatic callers

    @Test("A new item whose join to its app needs a locked section is refused once, remembered, and not asked again")
    func automaticNewItemRelocationRecordsRefusalWithoutSpinning() throws {
        let world = try World()
        let sibling = World.item("Xray", "Old"), arrival = World.item("Xray", "New")
        world.run([sibling, arrival])
        world.place(.visible, sibling)
        // Placed by New Items in Hidden, which is locked; its app's other item is in Visible.
        world.place(.hidden, arrival)
        try world.lock([.hidden], answering: [])
        let manager = world.appState.itemManager
        // A pass that lists neither forgets the refusal, so no later test inherits it.
        defer { _ = manager.joinAppSiblings(arrival, among: [], newItemsSection: .hidden) }

        #expect(manager.joinAppSiblings(arrival, among: [sibling, arrival], newItemsSection: .hidden) == false)
        #expect(world.section(arrival) == .hidden)
        let checks = world.context.moveChecks, before = revisions(world)
        #expect(checks > 0, "the first pass asked the controller")
        #expect(manager.joinAppSiblings(arrival, among: [sibling, arrival], newItemsSection: .hidden) == false)
        #expect(world.context.moveChecks == checks, "the refusal is remembered: the next pass asks nothing")
        #expect(revisions(world) == before)
    }

    @Test("A stand-in the controller won't place hasn't taken its original's slot")
    func refusedStandInPlacementIsNotPlaced() async throws {
        let system = FakeStandInSystem()
        let sections = FakeStandInSections()
        sections.refusesSections = true
        sections.sectionItemOrder[.hidden] = ["a", "com.apple.menuextra.timer", "b"]
        let launcher = SystemExtraStandInLauncher(system: system.system, now: { .now }, sleep: { _ in })
        launcher.controller = sections
        try await launcher.launch(.timer, replacing: "com.apple.menuextra.timer", in: .hidden)
        #expect(launcher.placed.isEmpty)
        #expect(sections.writes.isEmpty, "nor written the original's slot")
        launcher.stop(.timer)
    }

    // MARK: ⌘-drag adoption (RC6)

    /// An item in Hidden, Hidden locked, the gate's answers scripted.
    private func lockedHidden(_ world: World, _ items: MenuBarItem...) throws -> RevealGate {
        world.run(items)
        for item in items {
            world.place(.hidden, item)
        }
        try world.lock([.hidden], answering: [.granted])
        return world.appState.menuBarManager.revealGate
    }

    @Test("A ⌘-drag's adoption keeps the move its grab unlocked after a benign rehide, and only that one")
    func observedDragAdoptionAllowsAuthenticatedGrabAfterBenignRehideAndRefusesLockedOrHardRelockedGrab() async throws {
        let world = try World()
        let grabbed = World.item("Yankee", "Y"), other = World.item("Zulu", "Z")
        let gate = try lockedHidden(world, grabbed, other)
        #expect(await gate.unlocking([.hidden], origin: .request))
        let proof = try #require(gate.dragUnlockProof())
        gate.relock()
        try #require(gate.isLocked(.hidden))

        let moved = gate.withDragAdoptionCapability([(grabbed.uniqueIdentifier, .visible, proof)]) {
            (world.controller.setSection(.visible, item: grabbed), world.controller.setSection(.visible, item: other))
        }
        #expect(moved.0, "the grabbed item's own grab proves its way out")
        #expect(!moved.1, "an item it didn't grab gets nothing")

        // A hard relock since the grab ends its proof.
        world.place(.hidden, grabbed)
        gate.relockAndHide()
        let afterHard = gate.withDragAdoptionCapability([(grabbed.uniqueIdentifier, .visible, proof)]) {
            world.controller.setSection(.visible, item: grabbed)
        }
        #expect(!afterHard)
        #expect(gate.dragUnlockProof() == nil, "a grab while locked has no proof")
    }

    @Test("A grant's deadline ends a grab's proof, and a later grab never takes an earlier one's")
    func dragProofEndsAtItsDeadlineAndIsPerGrab() async throws {
        let world = try World()
        let first = World.item("Alfa", "A1"), second = World.item("Bravo", "B1")
        let gate = try lockedHidden(world, first, second)
        #expect(await gate.unlocking([.hidden], origin: .request))
        let baseline = world.appState.itemManager.dragMembership
        baseline.dragStarted(pressing: first.tag, proof: gate.dragUnlockProof())
        gate.relock()
        baseline.dragStarted(pressing: second.tag, proof: gate.dragUnlockProof())
        #expect(baseline.unlockProofs[first.tag] != nil)
        #expect(baseline.unlockProofs[second.tag] == nil, "grabbed after the rehide, it proves nothing")

        ObservedMembershipAdoption.commit(
            [(section: .visible, items: [first, second])], reason: "test", afterUserDrag: true, appState: world.appState,
            showRefusal: { _ in /* Counted by section. */ }
        )
        #expect(world.section(first) == .visible)
        #expect(world.section(second) == .hidden)

        world.place(.hidden, first)
        world.clock.advance(RevealGate.longestUnlock)
        ObservedMembershipAdoption.commit(
            [(section: .visible, items: [first])], reason: "test", afterUserDrag: true, appState: world.appState,
            showRefusal: { _ in /* Counted by section. */ }
        )
        #expect(world.section(first) == .hidden, "past its grant's deadline")
        baseline.clear()
        #expect(baseline.unlockProofs.isEmpty)
    }

    @Test("The same item grabbed again after a rehide keeps nothing of its earlier grab's proof")
    func regrabAfterRehideDropsTheEarlierProof() async throws {
        let world = try World()
        let item = World.item("Charlie", "C1")
        let gate = try lockedHidden(world, item)
        #expect(await gate.unlocking([.hidden], origin: .request))
        let baseline = world.appState.itemManager.dragMembership
        defer { baseline.clear() }
        baseline.dragStarted(pressing: item.tag, proof: gate.dragUnlockProof())
        try #require(baseline.unlockProofs[item.tag] != nil)
        gate.relock()
        // Still drawn under per-app hiding, so it can be ⌘-dragged again, now with nothing unlocked.
        baseline.dragStarted(pressing: item.tag, proof: gate.dragUnlockProof())
        #expect(baseline.unlockProofs[item.tag] == nil, "the new grab proves nothing")

        ObservedMembershipAdoption.commit(
            [(section: .visible, items: [item])], reason: "test", afterUserDrag: true, appState: world.appState,
            showRefusal: { _ in /* Counted by section. */ }
        )
        #expect(world.section(item) == .hidden)
    }

    // MARK: Carry

    @Test("A move of several that the controller partly skipped carries only the landed items' apps' absent items")
    func partialLandingCarriesOnlyLandedItemsSiblings() throws {
        let world = try World()
        let xray = World.item("Xray", "X1"), bravo = World.item("Bravo", "B1")
        world.run([xray, bravo])
        world.place(.visible, xray, bravo)
        // Xray's other item isn't on the bar.
        world.controller.setSection(.visible, identifier: "com.example.Xray:X3")
        world.context.refusesKeys = [xray.canonicalIdentifier]
        let landed = world.appState.itemManager.commitKeepingAppsTogether([xray, bravo], to: .hidden, carrying: true) {
            world.appState.menuBarManager.setSection(.hidden, items: [xray, bravo]) == nil
        }
        #expect(landed, "a move of several that moved any item landed")
        #expect(world.section(bravo) == .hidden)
        #expect(world.section(xray) == .visible, "skipped")
        #expect(world.controller.authoredSection(for: "com.example.Xray:X3") == .visible, "its app's absent item stays with it")
    }
}
