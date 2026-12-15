//
//  ThawBarScrollAnchorFocusTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// #446 item 1: the two-part bar's scroll anchor and the keyboard's scroll-to-focus never leave a highlighted tile off screen.
/// The anchor takes the bar to Hidden's last tile once per presentation. A shortcut show's highlight can already be set when the
/// bar first appears (`begin()` runs before the view exists), and scroll-to-focus fires only on a change of focus, so when the
/// anchor ran first and went to Hidden's last tile on a screen-wide bar, the highlight (the first tile) stayed off screen until
/// the next arrow key. With a highlight, the anchor goes to it. (The scroll itself needs drawing, which a headless run doesn't do.)
@Suite("The scroll anchor yields to the keyboard's highlight")
struct ThawBarScrollAnchorFocusTests {
    private func scroll(
        _ anchor: inout ThawBarScrollAnchor, hasDivider: Bool = true, focused: String?, presentation: Int = 1
    ) -> ThawBarScrollAnchor.Scroll? {
        anchor.scroll(hasDivider: hasDivider, lastHidden: "h3", presentation: presentation, focusedID: focused)
    }

    @Test("With no keyboard highlight the bar opens on Hidden's last tile, as before")
    func noHighlightAnchorsToHiddensLastTile() {
        var anchor = ThawBarScrollAnchor()
        #expect(scroll(&anchor, focused: nil) == .lastHidden("h3"))
    }

    @Test("With a highlighted tile the bar scrolls to it, not to Hidden's last tile")
    func aHighlightIsWhereTheBarLooks() {
        var anchor = ThawBarScrollAnchor()
        #expect(scroll(&anchor, focused: "h0") == .focused("h0"))
    }

    @Test("The anchor is used up by its presentation whichever tile it chose, and a new presentation anchors again")
    func oncePerPresentation() {
        var anchor = ThawBarScrollAnchor()
        #expect(scroll(&anchor, focused: "h0") == .focused("h0"))
        #expect(scroll(&anchor, focused: "h0") == nil, "the same presentation does not anchor twice")
        #expect(scroll(&anchor, focused: nil) == nil, "nor does a highlight that goes away give it back")
        #expect(scroll(&anchor, focused: nil, presentation: 2) == .lastHidden("h3"), "a reopen anchors again")
    }

    @Test("A bar with one part, or none yet, anchors nothing, with or without a highlight")
    func nothingToAnchorWithoutTwoParts() {
        var anchor = ThawBarScrollAnchor()
        #expect(scroll(&anchor, hasDivider: false, focused: "h0") == nil)
        #expect(scroll(&anchor, focused: "h0") == .focused("h0"), "the Visible part arrives later: the anchor is still there")
    }
}
