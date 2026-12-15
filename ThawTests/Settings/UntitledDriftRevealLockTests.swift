//
//  UntitledDriftRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, #501: Layout's untitled-drift notice names no app with an item behind a lock, and its Forget Missing Items
/// is refused for one. Pal has an unnamed item in Hidden, which is locked, and one in Visible; Sol's are both in Visible.
/// The notice's rows are worked out without drawing it, and nothing is shown.
@MainActor
@Suite("Reveal lock: the untitled-drift notice", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct UntitledDriftRevealLockTests {
    private static let pal = "com.example.Pal"
    private static let palHidden = RevealLockListsWorld.item(app: "Pal", "Item-1")
    private static let palVisible = RevealLockListsWorld.item(app: "Pal", "Item-2")
    private static let solItems = ["Item-1", "Item-2"].map { RevealLockListsWorld.item(app: "Sol", $0) }
    private static let drifted = [
        LayoutBarFeedbackCenter.UntitledDrift(bundleID: pal, name: "Pal"),
        LayoutBarFeedbackCenter.UntitledDrift(bundleID: "com.example.Sol", name: "Sol"),
    ]

    private func world() throws -> (RevealLockListsWorld, RebrabSectionController) {
        let lists = try RevealLockListsWorld()
        let controller = lists.installLive([
            (Self.palHidden.uniqueIdentifier, .hidden), (Self.palVisible.uniqueIdentifier, .visible),
            (Self.solItems[0].uniqueIdentifier, .visible), (Self.solItems[1].uniqueIdentifier, .visible),
        ])
        return (lists, controller)
    }

    @Test("An app with an item behind a lock isn't named: it folds into one pill, and is named again under a grant")
    func rowsAreScreened() throws {
        let (lists, _) = try world()
        let locked = UntitledDriftNotice.rows(Self.drifted, gate: lists.gate)
        #expect(locked.named.map(\.name) == ["Sol"], "Pal has an item in the locked Hidden")
        #expect(locked.screened, "the pill that names no app is shown")

        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let open = UntitledDriftNotice.rows(Self.drifted, gate: lists.gate)
        #expect(open == UntitledDriftNotice.Rows(named: Self.drifted, screened: false))

        lists.gate.relockAndHide(because: "a test relocks")
        #expect(UntitledDriftNotice.rows(Self.drifted, gate: lists.gate) == locked)
    }

    @Test("Forget Missing Items is refused at the click for an app with an item behind a lock, and runs under a grant")
    func forgetIsRefusedWhileScreened() throws {
        let (lists, controller) = try world()
        let unworn = SectionLayoutRecord.key(Self.palVisible.uniqueIdentifier)
        for _ in 0 ..< UntitledKeyDrift.passes {
            controller.untitledDrift.note([Self.pal: [unworn]])
        }
        try #require(controller.untitledDrift.drifted[Self.pal] == [unworn])

        UntitledDriftNotice.forget(Self.pal, appState: lists.appState)
        #expect(controller.sectionAssignment[unworn] == .visible, "nothing is forgotten")
        #expect(!lists.appState.layoutUndo.canUndo, "and no step is registered")

        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        UntitledDriftNotice.forget(Self.pal, appState: lists.appState)
        #expect(controller.sectionAssignment[unworn] == nil, "under a grant the unworn key is forgotten")
    }

    @Test("Forget's undo after a relock puts the key back, and its redo forgets nothing and says to unlock first")
    func forgetRedoIsRefusedAfterARelock() throws {
        let (lists, controller) = try world()
        let unworn = SectionLayoutRecord.key(Self.palVisible.uniqueIdentifier)
        for _ in 0 ..< UntitledKeyDrift.passes {
            controller.untitledDrift.note([Self.pal: [unworn]])
        }
        let undo = lists.appState.layoutUndo
        undo.groupsByEvent = false
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        UntitledDriftNotice.forget(Self.pal, appState: lists.appState)
        try #require(controller.sectionAssignment[unworn] == nil)

        lists.gate.relockAndHide(because: "a test relocks")
        undo.undo()
        #expect(controller.sectionAssignment[unworn] == .visible, "the undo puts the key back")
        undo.redo()
        #expect(controller.sectionAssignment[unworn] == .visible, "the redo, with Pal's item behind the lock, forgets nothing")
        #expect(lists.appState.layoutFeedback.refusal?.message == String(localized: "Unlock your locked sections first to forget missing items."))
    }
}
