//
//  ThawBarListingViewTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SB-011: what the Rebrab Bar draws of its two parts, as rules a test can read: the break, the heights, the keyboard across the
/// break and Hidden's message beside the Visible part. The drawing itself (the divider, the scroll anchor) needs a screen and is not run.
@MainActor
@Suite("Rebrab Bar's two parts, drawn")
struct ThawBarListingViewTests {
    typealias Metrics = ThawBarListingMetrics

    // MARK: Measures

    @Test("A divider is drawn only between two parts that both have items, and the grid breaks there")
    func theBreak() {
        #expect(Metrics.hasDivider(hidden: 5, visible: 4))
        #expect(!Metrics.hasDivider(hidden: 0, visible: 4))
        #expect(!Metrics.hasDivider(hidden: 5, visible: 0))
        #expect(Metrics.hasDivider(hidden: 0, visible: 4, hasMessage: true), "Hidden's message comes before the divider")
        #expect(!Metrics.hasDivider(hidden: 0, visible: 0, hasMessage: true), "nothing to divide from")
        #expect(!Metrics.hasDivider(hidden: 5, visible: 0, hasMessage: true))
        #expect(Metrics.breakIndex(hidden: 5, visible: 4) == 5)
        #expect(Metrics.breakIndex(hidden: 5, visible: 0) == 0)
        #expect(Metrics.breakIndex(hidden: 0, visible: 4) == 0)
    }

    @Test("A grid chunks each part into rows of its own, so a partial last row of Hidden doesn't share a row with Visible")
    func gridRows() {
        #expect(Metrics.gridRowCount(hidden: 5, visible: 4, columns: 3) == 4)
        #expect(Metrics.gridRowCount(hidden: 6, visible: 0, columns: 3) == 2)
        #expect(Metrics.gridRowCount(hidden: 0, visible: 1, columns: 4) == 1)
        #expect(Metrics.gridRowCount(hidden: 3, visible: 3, columns: 0) == 6, "a bad column count reads as one")
    }

    @Test("The vertical and grid heights count the rows of both parts and the divider; the horizontal bar keeps the menu bar's height")
    func heights() {
        let row: CGFloat = 24
        func height(_ layout: ThawBarLayout, _ hidden: Int, _ visible: Int, message: Bool = false) -> CGFloat {
            Metrics.height(layout: layout, hidden: hidden, visible: visible, columns: 3, rowHeight: row, contentHeight: 30, hasMessage: message)
        }
        #expect(height(.horizontal, 5, 4) == 30)
        #expect(height(.vertical, 5, 4) == 9 * row + Metrics.dividerExtent)
        #expect(height(.vertical, 5, 0) == 5 * row, "no divider without a Visible part")
        #expect(height(.grid, 5, 4) == 4 * row + Metrics.dividerExtent)
        #expect(height(.grid, 5, 0) == 2 * row)
    }

    @Test("With one part and no message the height is #419's ThawBarLayout.contentHeight, so an empty bar keeps its status row")
    func heightWithoutADividerIsTheLayoutsOwn() {
        let row: CGFloat = 24
        for layout in ThawBarLayout.allCases {
            for (hidden, visible) in [(0, 0), (5, 0), (0, 4)] {
                #expect(
                    Metrics.height(layout: layout, hidden: hidden, visible: visible, columns: 3, rowHeight: row, contentHeight: 30)
                        == layout.contentHeight(itemCount: hidden + visible, columns: 3, rowHeight: row, statusHeight: 30),
                    "\(layout) \(hidden)+\(visible)"
                )
            }
            #expect(Metrics.height(layout: layout, hidden: 0, visible: 0, columns: 3, rowHeight: row, contentHeight: 30) == 30, "\(layout): both empty")
        }
    }

    @Test("Hidden's message beside the Visible part counts as a status row of its own, and the divider follows it")
    func heightWithAMessage() {
        let row: CGFloat = 24
        func height(_ layout: ThawBarLayout) -> CGFloat {
            Metrics.height(layout: layout, hidden: 0, visible: 4, columns: 3, rowHeight: row, contentHeight: 30, hasMessage: true)
        }
        #expect(height(.horizontal) == 30)
        #expect(height(.vertical) == 4 * row + Metrics.dividerExtent + 30, "the message is a status row: the full content height")
        #expect(height(.grid) == 2 * row + Metrics.dividerExtent + 30)
        #expect(Metrics.breakIndex(hidden: 0, visible: 4) == 0, "the message is not a tile")
    }

    @Test("Hidden's own message is drawn beside the Visible part, except the plain one the Visible part answers")
    func hiddenMessage() {
        #expect(Metrics.showsHiddenMessage(hidden: 0, visible: 3, isPlain: false))
        #expect(!Metrics.showsHiddenMessage(hidden: 0, visible: 3, isPlain: true))
        #expect(!Metrics.showsHiddenMessage(hidden: 2, visible: 3, isPlain: false), "Hidden has items to show")
        #expect(!Metrics.showsHiddenMessage(hidden: 0, visible: 0, isPlain: false), "nothing beside it")
    }

    @Test("Which message is the plain one: only Hidden's 'Nothing in Hidden yet.'")
    func plainMessage() {
        #expect(ThawBarItems.isPlainEmptyMessage(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false)))
        #expect(!ThawBarItems.isPlainEmptyMessage(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: true)))
        #expect(!ThawBarItems.isPlainEmptyMessage(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false, unnamedFolds: true)))
        #expect(!ThawBarItems.isPlainEmptyMessage(ThawBarItems.emptyMessage(for: .hidden, listingUnknown: false, membersAbsent: true)))
    }

    // MARK: The keyboard across the break

    /// Hidden has five items in rows of 3 and 2, Visible four in rows of 3 and 1: nine tiles, flat 0 to 8, broken at 5.
    private func ids(_ count: Int) -> [String] {
        (0 ..< count).map { "tile\($0)" }
    }

    private func move(from index: Int, dx: Int = 0, dy: Int = 0, breakAt: Int = 5, count: Int = 9) -> Int? {
        let focus = ThawBarKeyboardFocus()
        focus.update(itemIDs: ids(count), arrangement: .grid(columns: 3, breakAt: breakAt))
        focus.begin()
        for _ in 0 ..< index { focus.move(dx: 1, dy: 0) }
        focus.move(dx: dx, dy: dy)
        return focus.index
    }

    @Test("Down from Hidden's last row lands in the same column of Visible's first row, clamped to its length")
    func downAcrossTheBreak() {
        #expect(move(from: 3, dy: 1) == 5, "column 0")
        #expect(move(from: 4, dy: 1) == 6, "column 1")
        #expect(move(from: 4, dy: 1) != 4 + 3, "not the flat step, which would land two tiles further on")
        #expect(move(from: 6, dy: 1) == 8, "Visible's last row has one tile: clamped to its column 0")
        #expect(move(from: 8, dy: 1) == 8, "past the last row stays on the last tile")
    }

    @Test("Up from Visible's first row lands in the same column of Hidden's last row, clamped to its length")
    func upAcrossTheBreak() {
        #expect(move(from: 5, dy: -1) == 3)
        #expect(move(from: 7, dy: -1) == 4, "column 2, Hidden's last row has two: clamped to column 1")
        #expect(move(from: 0, dy: -1) == 0)
    }

    @Test("Within a part, up and down stay in the part, clamped to a partial last row")
    func withinAPart() {
        #expect(move(from: 2, dy: 1) == 4, "column 2 of Hidden's first row, its last row has two")
        #expect(move(from: 0, dy: 1) == 3)
        #expect(move(from: 4, dy: -1) == 1)
    }

    @Test("Left and right walk the flat order straight across the break")
    func sidewaysAcrossTheBreak() {
        #expect(move(from: 4, dx: 1) == 5)
        #expect(move(from: 5, dx: -1) == 4)
        #expect(move(from: 8, dx: 1) == 8)
    }

    @Test("With no break the grid moves as it always did, for every size")
    func noBreakIsTheOldGrid() {
        for count in 1 ... 12 {
            for columns in 2 ... 5 {
                for index in 0 ..< count {
                    for dy in [-1, 1] {
                        let old = min(count - 1, max(0, index + dy * columns))
                        let new = ThawBarKeyboardFocus.gridIndex(from: index, dy: dy, columns: columns, count: count, breakAt: 0)
                        #expect(new == old, "count \(count), columns \(columns), index \(index), dy \(dy)")
                    }
                }
            }
        }
    }

    @Test("The keyboard's layout key gives the arrangement of its layout, and a grid its break")
    func theLayoutKeyArrangement() {
        let ids = ["a", "b", "c"]
        #expect(ThawBarKeyboardLayoutKey(itemIDs: ids, layout: .grid, columns: 3, breakAt: 2, presentation: 0).arrangement == .grid(columns: 3, breakAt: 2))
        #expect(ThawBarKeyboardLayoutKey(itemIDs: ids, layout: .horizontal, columns: 3, breakAt: 2, presentation: 0).arrangement == .row)
        #expect(ThawBarKeyboardLayoutKey(itemIDs: ids, layout: .vertical, columns: 3, breakAt: 2, presentation: 0).arrangement == .column)
    }

    private func titles(_ items: [MenuBarItem]) -> [String] {
        items.map { $0.title ?? "" }
    }

    @Test("A listing without the tiles that have no picture keeps each part's order, and a part can empty")
    func filteringKeepsEachPart() {
        let listing = ThawBarListing(
            hidden: [listingTile("h1", x: 10), listingTile("h2", x: 40)],
            visible: [listingTile("v1", x: 70), listingTile("v2", x: 100)]
        )
        let kept = listing.filtering { $0.title != "H1" && $0.title != "V2" }
        #expect(titles(kept.hidden) == ["H2"] && titles(kept.visible) == ["V1"])
        #expect(titles(kept.all) == ["H2", "V1"])
        let none = listing.filtering { _ in false }
        #expect(none.all.isEmpty && none.hidden.isEmpty && none.visible.isEmpty)
    }

    // MARK: The scroll anchor

    @Test("The bar anchors once per presentation, when the first two-part listing is ready, not only on appear")
    func anchorWaitsForTheVisiblePart() {
        var anchor = ThawBarScrollAnchor()
        #expect(anchor.target(hasDivider: false, lastHidden: "h2", presentation: 1) == nil, "first render: Hidden only")
        #expect(anchor.target(hasDivider: false, lastHidden: "h2", presentation: 1) == nil)
        #expect(anchor.target(hasDivider: true, lastHidden: "h2", presentation: 1) == "h2", "the Visible part arrived after the first render")
        #expect(anchor.target(hasDivider: true, lastHidden: "h2", presentation: 1) == nil, "once: the user's own scrolling is left alone")
        #expect(anchor.target(hasDivider: true, lastHidden: "h3", presentation: 1) == nil)
    }

    @Test("A reopened bar, whose hosting graph is reused, anchors again; a refill after both parts emptied does not")
    func anchorStartsAgainOnlyOnANewPresentation() {
        var anchor = ThawBarScrollAnchor()
        #expect(anchor.target(hasDivider: true, lastHidden: "h", presentation: 1) == "h")
        #expect(anchor.target(hasDivider: false, lastHidden: nil, presentation: 1) == nil, "both parts went empty")
        #expect(anchor.target(hasDivider: true, lastHidden: "h", presentation: 1) == nil, "the same presentation refilled")
        #expect(anchor.target(hasDivider: true, lastHidden: "h", presentation: 2) == "h", "a replacement show, or a close and reopen")
        #expect(anchor.target(hasDivider: true, lastHidden: "h", presentation: 2) == nil)
    }

    @Test("A message and a Visible part with no Hidden tile has nothing to anchor to, and waits for one")
    func anchorWithNoHiddenTile() {
        var anchor = ThawBarScrollAnchor()
        #expect(anchor.target(hasDivider: true, lastHidden: nil, presentation: 1) == nil)
        #expect(anchor.target(hasDivider: true, lastHidden: "h", presentation: 1) == "h", "a Hidden tile arrives later")
    }

    // MARK: Keyboard sessions

    @Test("A keyboard-opened bar that is empty takes the first tile when the listing fills; a pointer-opened one never does")
    func keyboardSessionHighlightsTheFirstTileOnceItFills() {
        let focus = ThawBarKeyboardFocus()
        focus.update(itemIDs: [], arrangement: .row)
        focus.begin()
        #expect(focus.index == nil && focus.isActive)
        focus.update(itemIDs: ids(4), arrangement: .row)
        #expect(focus.index == 0, "the Visible part arrived after the open")
        focus.move(dx: 1, dy: 0)
        focus.update(itemIDs: ids(5), arrangement: .row)
        #expect(focus.index == 1, "an update that adds tiles leaves the highlight where it is")
        focus.end()
        focus.update(itemIDs: ids(6), arrangement: .row)
        #expect(focus.index == nil && !focus.isActive)
        let pointer = ThawBarKeyboardFocus()
        pointer.update(itemIDs: [], arrangement: .row)
        pointer.update(itemIDs: ids(3), arrangement: .row)
        #expect(pointer.index == nil, "opened by a click, the bar never takes the keyboard's highlight")
    }

    @Test("A pointer show that replaces a keyboard one ends its session but keeps the items, and a keyboard show begins one")
    func aPointerShowEndsTheKeyboardSession() {
        let focus = ThawBarKeyboardFocus()
        focus.update(itemIDs: ids(3), arrangement: .row)
        focus.begin()
        #expect(focus.isActive && focus.index == 0)
        focus.endSession()
        #expect(!focus.isActive && focus.index == nil)
        focus.update(itemIDs: ids(4), arrangement: .row)
        #expect(focus.index == nil, "the replaced show was opened by the pointer: no highlight when it fills")
        focus.begin()
        #expect(focus.index == 0, "the items are known, so a keyboard show on the same list highlights the first tile at once")
    }

    // MARK: The preview

    private let display = CGMainDisplayID()

    private func seatedAppState() -> AppState {
        let suites = ScratchSuites(prefix: "ThawBarListingView")
        let appState = AppState(defaultsStore: suites.store())
        var cache = MenuBarItemCache(displayID: display)
        cache[.hidden] = [listingTile("h", x: 900)]
        cache[.visible] = [listingTile("a", x: 100), listingTile("b", x: 140)]
        appState.itemManager.itemCache = cache
        appState.menuBarManager.sectionController = RecordingSectionController()
        appState.nativeOverflowPresence.refresh(displays: [display], state: { _ in .inactive })
        return appState
    }

    @Test("The preview lists the same parts as the bar for the same choice, and Hidden only for Hidden-only contents")
    func previewListsTheSameParts() {
        let appState = seatedAppState()
        let both = ThawBarPreview.listing(
            in: .hidden, itemManager: appState.itemManager, appState: appState, contents: .hiddenAndVisible, screens: [listingBar]
        )
        let barListing = ThawBarItems.items(
            in: .hidden, itemManager: appState.itemManager, menuBarManager: appState.menuBarManager,
            presence: appState.nativeOverflowPresence, on: display, contents: .hiddenAndVisible, screens: [listingBar]
        )
        #expect(both.all.map(\.uniqueIdentifier) == barListing.all.map(\.uniqueIdentifier))
        #expect(both.visible.map(\.title) == ["A", "B"])
        let hiddenOnly = ThawBarPreview.listing(in: .hidden, itemManager: appState.itemManager, appState: appState, contents: .hidden, screens: [listingBar])
        #expect(hiddenOnly.visible.isEmpty)
        #expect(hiddenOnly.hidden.map(\.title) == ["H"])
    }

    @Test("The preview's folds are those of the edited display, and none for the template or a display that isn't connected")
    func previewFoldScope() {
        let appState = seatedAppState()
        let other: CGDirectDisplayID = 424_242
        appState.nativeOverflowPresence.refresh(displays: [display, other], state: { $0 == display ? .active(controls: []) : .inactive })
        appState.nativeOverflowPresence.setFoldedForTesting([listingTile("a", x: 100).canonicalIdentifier], on: display)
        func parts(_ scope: CGDirectDisplayID?) -> (hidden: [String], visible: [String]) {
            let listed = ThawBarPreview.listing(
                in: .hidden, itemManager: appState.itemManager, appState: appState, contents: .hiddenAndVisible, on: scope, screens: [listingBar]
            )
            return (listed.hidden.map { $0.title ?? "" }, listed.visible.map { $0.title ?? "" })
        }
        #expect(parts(display) == (["H", "A"], ["B"]), "A is folded on the edited display: Hidden's part lists it")
        #expect(parts(other) == (["H"], ["B"]), "another display's folds don't enter this one's Hidden part")
        #expect(parts(nil) == (["H"], ["B"]), "the template has no folds")
    }

    @Test("The preview draws the edited display's folds, through the listing the view calls")
    func previewListingForTheEditedDisplay() {
        let appState = seatedAppState()
        let other: CGDirectDisplayID = 424_242
        appState.nativeOverflowPresence.refresh(displays: [display, other], state: { $0 == display ? .active(controls: []) : .inactive })
        appState.nativeOverflowPresence.setFoldedForTesting([listingTile("a", x: 100).canonicalIdentifier], on: display)
        func hidden(_ edited: CGDirectDisplayID?) -> [String] {
            ThawBarPreview.listing(
                in: .hidden, itemManager: appState.itemManager, appState: appState, contents: .hidden, editing: edited
            ).hidden.map { $0.title ?? "" }
        }
        #expect(hidden(display) == ["H", "A"], "a connected display's own folds")
        #expect(hidden(424_243) == ["H"], "a display that isn't connected has none")
        #expect(hidden(nil) == ["H"], "nor does the template")
    }

    @Test("The fold scope is the edited display only while it is connected")
    func foldScope() {
        #expect(ThawBarPreview.foldScope(of: display) == display)
        #expect(ThawBarPreview.foldScope(of: 424_242) == nil, "a display that isn't connected")
        #expect(ThawBarPreview.foldScope(of: nil) == nil, "the template")
    }

    @Test("The preview says it can differ from the bar only when it lists the Visible part")
    func previewNote() {
        #expect(ThawBarPreview.listsVisibleItems(in: .hidden, contents: .hiddenAndVisible, useThawBar: true))
        #expect(!ThawBarPreview.listsVisibleItems(in: .hidden, contents: .hiddenAndVisible, useThawBar: false), "the Bar is off: Hidden only")
        #expect(!ThawBarPreview.listsVisibleItems(in: .alwaysHidden, contents: .hiddenAndVisible, useThawBar: true))
        #expect(!ThawBarPreview.listsVisibleItems(in: .hidden, contents: .hidden, useThawBar: true))
    }
}
