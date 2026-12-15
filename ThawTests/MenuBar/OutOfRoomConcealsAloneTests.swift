//
//  OutOfRoomConcealsAloneTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #180: Layout's out-of-room "Move to Hidden" moves a folded item only when that hides it and nothing else
/// (HidingPlan.concealsAlone), and never an item the section controller would drop (the experimental system-item switch).
@MainActor
@Suite
struct OutOfRoomConcealsAloneTests {
    private func item(_ bundle: String, _ title: String, x: CGFloat, pid: pid_t = 30) -> MenuBarItem {
        let namespace = MenuBarItemTag.Namespace.string(bundle)
        let windowID = MenuBarItemAXProvider.syntheticWindowID(namespace: namespace, title: title, instanceIndex: 0)
        return MenuBarItem(
            tag: MenuBarItemTag(namespace: namespace, title: title, windowID: windowID, instanceIndex: 0),
            windowID: windowID, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 32, height: 24), title: title, isOnScreen: true
        )
    }

    /// X's folded item C, the one Move to Hidden would move.
    private var folded: MenuBarItem { item("com.example.x", "C", x: 960) }
    /// Another app's item, assigned to Visible.
    private var other: MenuBarItem { item("com.example.y", "Y", x: 1400, pid: 31) }

    private func ids(_ items: [MenuBarItem]) -> Set<String> {
        Set(items.map(\.canonicalIdentifier))
    }

    private func split(_ items: [MenuBarItem], record: [String: MenuBarSectionName], live: [MenuBarItem]) -> (moved: [String], refused: [String]) {
        let (movable, refusals) = OutOfRoomWarning.movableToHidden(items, record: record, live: live) { _ in true }
        return (movable.map(\.canonicalIdentifier), refusals.map(\.title))
    }

    @Test("A drawn sibling that was never assigned: not moved, since the app's hiding would take it too, and the reason is given")
    func aDrawnUnassignedSiblingStays() {
        let drawn = item("com.example.x", "D", x: 1300)
        let record: [String: MenuBarSectionName] = [other.canonicalIdentifier: .visible]
        #expect(!HidingPlan.concealsAlone(folded.canonicalIdentifier, record: record, live: ids([folded, drawn, other])))
        let (moved, refused) = split([folded], record: record, live: [folded, drawn, other])
        #expect(moved.isEmpty)
        #expect(refused == [LayoutBarFeedbackCenter.hidesWithItsApp(itemName: folded.displayName, appName: "x").title])
    }

    @Test("A sibling assigned to Visible: not moved, since the app stays shown and the move would do nothing")
    func aVisibleSiblingStays() {
        let drawn = item("com.example.x", "D", x: 1300)
        let record: [String: MenuBarSectionName] = [drawn.canonicalIdentifier: .visible, folded.canonicalIdentifier: .visible]
        #expect(!HidingPlan.concealsAlone(folded.canonicalIdentifier, record: record, live: ids([folded, drawn])))
        let (moved, refused) = split([folded], record: record, live: [folded, drawn])
        #expect(moved.isEmpty)
        #expect(refused == [LayoutBarFeedbackCenter.hidesWithItsApp(itemName: folded.displayName, appName: "x").title])
    }

    @Test("Two folded items of one app: neither moved, since moving one hides the other")
    func twoFoldsOfOneAppStay() {
        let second = item("com.example.x", "C2", x: 940)
        let (moved, refused) = split([folded, second], record: [:], live: [folded, second])
        #expect(moved.isEmpty)
        #expect(refused.count == 2)
    }

    @Test("A single-item app: moved, and only that app is hidden")
    func aSingleItemAppMoves() {
        let record: [String: MenuBarSectionName] = [folded.canonicalIdentifier: .visible, other.canonicalIdentifier: .visible]
        #expect(HidingPlan.concealsAlone(folded.canonicalIdentifier, record: record, live: ids([folded, other])))
        let (moved, refused) = split([folded], record: record, live: [folded, other])
        #expect(moved == [folded.canonicalIdentifier])
        #expect(refused.isEmpty)
        var after = record
        after[folded.canonicalIdentifier] = .hidden
        #expect(HidingPlan.make(assignment: after, revealed: nil).hiddenApps == ["com.example.x"])
    }

    @Test("An item already concealed doesn't count against the move; a sibling in Hidden that the move would newly hide does")
    func onlyNewlyConcealedSiblingsCount() {
        let hiddenSibling = item("com.example.x", "D", x: 1300)
        // D is in Hidden but shown, because C keeps X split: moving C hides D too.
        let split: [String: MenuBarSectionName] = [hiddenSibling.canonicalIdentifier: .hidden, folded.canonicalIdentifier: .visible]
        #expect(!HidingPlan.concealsAlone(folded.canonicalIdentifier, record: split, live: ids([folded, hiddenSibling])))
        // Another app already hidden stays hidden: that's not this move's doing.
        let hiddenOther = item("com.example.z", "Z", x: 1200, pid: 32)
        let record: [String: MenuBarSectionName] = [folded.canonicalIdentifier: .visible, hiddenOther.canonicalIdentifier: .hidden]
        #expect(HidingPlan.concealsAlone(folded.canonicalIdentifier, record: record, live: ids([folded, hiddenOther])))
    }

    @Test("A protected system item with the experimental switch on: not moved, refused with a reason, as assignGroup would drop it")
    func aProtectedSystemItemIsRefused() throws {
        let clock = LayoutEditorWorld.item(.clock)
        try #require(!MenuBarBackendProvider.current.canAssign(clock, to: .hidden, experimentalSystemItemHiding: false))
        try #require(MenuBarBackendProvider.current.canAssign(clock, to: .hidden, experimentalSystemItemHiding: true))
        // The real check: the switch's setting isn't consulted.
        let (movable, refusals) = OutOfRoomWarning.movableToHidden([clock], record: [:], live: [clock])
        #expect(movable.isEmpty)
        #expect(refusals.map(\.title) == [LayoutBarFeedbackCenter.itemCannotMove(itemName: clock.displayName, section: .hidden).title])
    }

    @Test("An item already concealed gains nothing: false, whether by its own entry or because its app is hidden")
    func anAlreadyConcealedItemGainsNothing() {
        #expect(!HidingPlan.concealsAlone(folded.canonicalIdentifier, record: [folded.canonicalIdentifier: .hidden], live: ids([folded])))
        // C never assigned, and X hidden by its other item's Hidden entry: C is concealed with its app already.
        let sibling = item("com.example.x", "D", x: 1300)
        #expect(!HidingPlan.concealsAlone(folded.canonicalIdentifier, record: [sibling.canonicalIdentifier: .hidden], live: ids([folded, sibling])))
        #expect(!HidingPlan.concealsAlone(folded.canonicalIdentifier, record: [sibling.canonicalIdentifier: .hidden], live: []), "nor when live leaves the item out")
    }

    @Test("MenuBarAgent's items count by title only, never as an app: hiding one doesn't count the others")
    func menuBarAgentItemsCountByTitle() {
        let agent = SharedConstants.menuBarHostingBundleID
        let focus = "\(agent):Focus", battery = "\(agent):Battery"
        #expect(HidingPlan.concealsAlone(focus, record: [battery: .visible], live: [focus, battery]))
        #expect(HidingPlan.concealsAlone(focus, record: [:], live: [focus, battery]), "an unassigned MenuBarAgent item doesn't follow an app")
    }

    @Test("A plan that names MenuBarAgent as a hidden app still conceals its items only by title")
    func menuBarAgentIsNeverAHiddenApp() {
        let agent = SharedConstants.menuBarHostingBundleID
        let focus = "\(agent):Focus", battery = "\(agent):Battery"
        var plan = HidingPlan()
        plan.hiddenApps = [agent, "com.example.x"]
        plan.concealedIdentifiers = [focus]
        let c = folded.canonicalIdentifier
        #expect(HidingPlan.concealedLive([focus, battery, c], by: plan) == [focus, c])
    }
}
