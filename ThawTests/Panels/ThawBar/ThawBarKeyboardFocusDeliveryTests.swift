//
//  ThawBarKeyboardFocusDeliveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// ID-based focus tracking, panel reopen reset, stable-owner activation delivery,
/// pre-chunk renderable filtering, and reorder scroll triggers (wringer 06#7, Carbon 8).
@MainActor
@Suite("Rebrab Bar keyboard focus delivery", .serialized)
struct ThawBarKeyboardFocusDeliveryTests {
    private static func item(_ title: String) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(title)"), title: title, windowID: 1, instanceIndex: 0),
            windowID: 1,
            ownerPID: 100,
            sourcePID: 100,
            bounds: CGRect(x: 100, y: 0, width: 24, height: 24),
            title: title,
            isOnScreen: true
        )
    }

    // MARK: Reorder, departure, empty -> repopulate, reopen (M12)

    @Test("Focus tracks item ID across reorder, departure, empty -> repopulate, and reopen")
    func focusTracksIDAcrossReorderDepartureEmptyAndReopen() {
        let focus = ThawBarKeyboardFocus()
        let idA = "com.example.A:A"
        let idB = "com.example.B:B"
        let idC = "com.example.C:C"

        focus.update(itemIDs: [idA, idB, idC], arrangement: .row)
        focus.begin()
        focus.move(dx: 1, dy: 0)
        #expect(focus.focusedID == idB)
        #expect(focus.index == 1)

        // 1. Reorder keeps focus on exact same item ID (slot moves 1 -> 2).
        focus.update(itemIDs: [idC, idA, idB], arrangement: .row)
        #expect(focus.focusedID == idB)
        #expect(focus.index == 2)

        // 2. Focused item departs -> focus clears to nil (never shifts to neighbor), keyboard mode stays active.
        focus.update(itemIDs: [idC, idA], arrangement: .row)
        #expect(focus.focusedID == nil)
        #expect(focus.isActive)
        focus.activate()
        #expect(focus.pendingActivation == nil, "Return while unfocused must not activate a neighbor")

        // 3. Empty -> repopulate does NOT re-arm Return automatically; next arrow re-enters focus cleanly.
        focus.update(itemIDs: [], arrangement: .row)
        focus.update(itemIDs: [idC, idA], arrangement: .row)
        #expect(focus.focusedID == nil, "repopulating after empty must not auto-arm Return")
        focus.activate()
        #expect(focus.pendingActivation == nil)
        focus.move(dx: 1, dy: 0)
        #expect(focus.focusedID == idC)

        // 4. Panel closes and reopens on a different list (reused hosting view): end() -> begin() -> update([X, Y]).
        focus.end()
        #expect(!focus.isActive)
        #expect(focus.focusedID == nil)
        focus.begin()
        #expect(focus.focusedID == nil, "itemIDs were cleared on end()")
        let idX = "com.example.X:X"
        let idY = "com.example.Y:Y"
        focus.update(itemIDs: [idX, idY], arrangement: .row)
        #expect(focus.focusedID == idX, "reopening must highlight the new open's first item")
    }

    // MARK: Stable-owner activation & scroll trigger (M12, Carbon 8)

    @Test("Moving the divider scrolls the same focused tile into view even when the item order stays the same")
    func focusScrollFollowsTheGridBreak() {
        let items = ["Hidden", "Folded", "Visible", "Last"].map(Self.item)
        let focus = ThawBarKeyboardFocus()
        func key(hiddenCount: Int) -> ThawBarKeyboardScrollKey {
            let listing = ThawBarListing(hidden: Array(items.prefix(hiddenCount)), visible: Array(items.dropFirst(hiddenCount)))
            let layout = ThawBarKeyboardLayoutKey(renderable: listing, layout: .grid, columns: 2, presentation: 1)
            focus.update(itemIDs: layout.itemIDs, arrangement: layout.arrangement)
            return ThawBarKeyboardScrollKey(focusedID: focus.focusedID, layoutKey: layout)
        }
        focus.begin()
        _ = key(hiddenCount: 2)
        focus.move(dx: 1, dy: 0)
        let folded = key(hiddenCount: 2)
        let unfolded = key(hiddenCount: 1)
        #expect(folded.targetID == items[1].uniqueIdentifier)
        #expect(unfolded.targetID == folded.targetID)
        #expect(unfolded != folded, "the second tile moved from the end of the first row to the start of the second")
        #expect(key(hiddenCount: 1) == unfolded, "an unchanged redraw leaves manual scrolling alone")
    }

    @Test("Stable owner delivers captured activation across grid regrouping, drops departed items, and scrolls on reorder")
    func stableOwnerDeliversActivationAcrossGridRowRebuildAndScrollsOnReorder() {
        let items = ["A", "B", "C", "D", "E"].map(Self.item)
        let ids = items.map(\.uniqueIdentifier)
        let focus = ThawBarKeyboardFocus()

        // Move focus to C (index 2 in 2-column grid).
        focus.update(itemIDs: ids, arrangement: .grid(columns: 2))
        focus.begin()
        focus.move(dx: 0, dy: 1)
        #expect(focus.focusedID == ids[2])

        // Press Return (captures C's ID at key-down while C is at slot index 2).
        focus.activate()
        let activation = focus.pendingActivation
        #expect(activation?.itemID == ids[2])

        // Grid regroups (columns 2 -> 3) AND items reorder BEFORE focus.update reconciles indices:
        // slot index 2 now holds B, while captured item C moved to slot index 3.
        let reordered = [items[4], items[0], items[1], items[2], items[3]]
        let resolved = ThawBarKeyboardFocus.consumeAndResolve(
            activation,
            in: reordered,
            focus: focus
        )
        #expect(resolved?.uniqueIdentifier == ids[2], "stable owner delivers exact captured item C even when slot index 2 now holds B")
        focus.update(itemIDs: reordered.map(\.uniqueIdentifier), arrangement: .grid(columns: 3))
        // Second consumption of same token is a no-op.
        #expect(ThawBarKeyboardFocus.consumeAndResolve(activation, in: reordered, focus: focus) == nil)

        // Departed item drops activation cleanly rather than pressing a neighbor.
        focus.activate()
        let departedActivation = focus.pendingActivation
        let withoutC = reordered.filter { $0.uniqueIdentifier != ids[2] }
        let departedResolved = ThawBarKeyboardFocus.consumeAndResolve(
            departedActivation,
            in: withoutC,
            focus: focus
        )
        #expect(departedResolved == nil)

        // Scroll key changes when a reorder moves the focused item even though focusedID itself is unchanged.
        let scrollBefore = ThawBarKeyboardScrollKey(
            focusedID: ids[2],
            layoutKey: ThawBarKeyboardLayoutKey(itemIDs: ids, layout: .grid, columns: 2, breakAt: 0, presentation: 1)
        )
        let scrollAfterReorder = ThawBarKeyboardScrollKey(
            focusedID: ids[2],
            layoutKey: ThawBarKeyboardLayoutKey(itemIDs: reordered.map(\.uniqueIdentifier), layout: .grid, columns: 2, breakAt: 0, presentation: 1)
        )
        #expect(scrollBefore != scrollAfterReorder)
        #expect(scrollAfterReorder.targetID == ids[2])
    }
}

@MainActor
@Suite("Spacers in the Rebrab Bar", .scratchDefaults)
struct ThawBarSpacerTests {
    @Test("Bar and preview draw the saved spacer and keep a borrowed title actionable")
    func spacerIdentityAndImage() throws {
        let gap = MenuBarSpacer(width: 74, content: .divider)
        Defaults.set(try JSONEncoder().encode([gap]), forKey: .menuBarSpacers)
        let title = MenuBarSpacerIdentity.autosavePrefix + gap.id.uuidString
        let item = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: title))
        let other = LayoutEditorWorld.item(MenuBarItemTag(namespace: .string("com.example.app"), title: title))
        let app = AppState()
        let image = try #require(ThawBarItems.spacerImage(for: item, appState: app))
        #expect(image.size.width == 74)
        #expect(image.isTemplate)
        #expect(ThawBarItems.spacerImage(for: other, appState: app) == nil)
        let listing = ThawBarListing(hidden: [item, other], visible: [])
        let key = ThawBarKeyboardLayoutKey(renderable: listing, layout: .horizontal, columns: 2, presentation: 0)
        #expect(key.spacerIDs == [item.uniqueIdentifier])
        let focus = ThawBarKeyboardFocus()
        focus.update(itemIDs: key.itemIDs, arrangement: key.arrangement, spacerIDs: key.spacerIDs)
        focus.begin()
        #expect(focus.focusedID == other.uniqueIdentifier)
        focus.pointerEntered(item.uniqueIdentifier)
        focus.activate()
        #expect(focus.pendingActivation?.itemID == other.uniqueIdentifier)
    }

    @Test("A row or column skips leading, adjacent and trailing gaps in either direction")
    func arrowStops() {
        for layout in [ThawBarKeyboardFocus.Arrangement.row, .column] {
            let focus = ThawBarKeyboardFocus()
            focus.begin()
            focus.update(itemIDs: ["1", "2"], arrangement: layout, spacerIDs: ["1", "2"])
            focus.activate()
            #expect(focus.focusedID == nil && focus.pendingActivation == nil)
            focus.update(itemIDs: ["1", "a", "2", "3", "b", "4"], arrangement: layout, spacerIDs: ["1", "2", "3", "4"])
            #expect(focus.focusedID == "a")
            focus.move(dx: 1, dy: 0)
            #expect(focus.focusedID == "b")
            focus.move(dx: 1, dy: 0)
            #expect(focus.focusedID == "b")
            focus.move(dx: -1, dy: 0)
            #expect(focus.focusedID == "a")
            focus.activate()
            focus.update(itemIDs: ["a", "b"], arrangement: layout, spacerIDs: ["a"])
            #expect(focus.focusedID == nil)
            #expect(focus.pendingActivation == nil)
        }
    }

    @Test("A short row made only of spacers preserves the column across the Visible break")
    func shortSpacerRow() {
        let focus = ThawBarKeyboardFocus()
        focus.update(
            itemIDs: ["a", "b", "c", "spacer", "d", "e", "f"],
            arrangement: .grid(columns: 3, breakAt: 4),
            spacerIDs: ["spacer"]
        )
        focus.begin()
        focus.pointerEntered("c")
        focus.move(dx: 0, dy: 1)
        #expect(focus.focusedID == "f")
        focus.move(dx: 0, dy: -1)
        #expect(focus.focusedID == "c")
    }

    @Test("A grid keeps spacers in their columns and skips gap-only rows across the Visible break")
    func gridRows() {
        let focus = ThawBarKeyboardFocus()
        focus.update(
            itemIDs: ["1", "a", "b", "c", "2", "3", "4", "5", "d", "e", "6"],
            arrangement: .grid(columns: 3, breakAt: 8),
            spacerIDs: ["1", "2", "3", "4", "5", "6"]
        )
        focus.begin()
        #expect(focus.focusedID == "a" && focus.index == 1)
        focus.move(dx: 0, dy: 1)
        #expect(focus.focusedID == "c")
        focus.move(dx: 0, dy: 1)
        #expect(focus.focusedID == "d")
        focus.move(dx: 1, dy: 0)
        #expect(focus.focusedID == "e")
        focus.move(dx: 0, dy: -1)
        #expect(focus.focusedID == "c")
        focus.move(dx: 0, dy: -1)
        #expect(focus.focusedID == "a")
        focus.end()
        focus.begin(initialItemIDs: ["1"])
        #expect(focus.focusedID == "1")
    }
}
