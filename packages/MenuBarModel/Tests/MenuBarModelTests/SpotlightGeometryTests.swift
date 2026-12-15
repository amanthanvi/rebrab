//
//  SpotlightGeometryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
@testable import MenuBarModel
import Testing

@Suite("The spotlight outline sits over the real item")
struct SpotlightGeometryTests {
    @Test("An AX frame at the top of the primary display becomes a window frame at the top, a little larger")
    func flipsAndInsets() throws {
        let frame = try #require(SpotlightGeometry.windowFrame(
            forAXFrame: CGRect(x: 1000, y: 0, width: 32, height: 24), primaryHeight: 1117
        ))
        #expect(frame == CGRect(x: 997, y: 1117 - 24 - 3, width: 38, height: 30))
        // The window's top edge is above the display's top by the inset: it hugs the bar, so the outline isn't clipped inside.
        #expect(frame.maxY == 1120)
    }

    @Test("A frame that can't be an item gets no outline")
    func rejectsNonsense() {
        let primary: CGFloat = 1117
        for frame in [
            CGRect.zero, CGRect(x: 0, y: 0, width: 0, height: 24), CGRect(x: 0, y: 0, width: 32, height: 0),
            CGRect(x: 0, y: 0, width: 1728, height: 24), CGRect(x: 0, y: 0, width: 32, height: 500),
            CGRect(x: CGFloat.nan, y: 0, width: 32, height: 24), CGRect(x: 0, y: CGFloat.infinity, width: 32, height: 24),
        ] {
            #expect(SpotlightGeometry.windowFrame(forAXFrame: frame, primaryHeight: primary) == nil)
        }
        #expect(SpotlightGeometry.windowFrame(forAXFrame: CGRect(x: 0, y: 0, width: 32, height: 24), primaryHeight: 0) == nil)
        #expect(SpotlightGeometry.windowFrame(forAXFrame: CGRect(x: 0, y: 0, width: 32, height: 24), primaryHeight: CGFloat.nan) == nil)
    }

    private let primary: CGFloat = 1117
    /// The main display's bar, and a second display above, below, left and right of it, in AX coordinates (origin top left of
    /// the primary display, y down).
    private let main = CGRect(x: 0, y: 0, width: 1728, height: 37)

    @Test("The item with the identity is the one outlined, and an empty identity outlines nothing")
    func identityLookup() {
        let first = CGRect(x: 10, y: 0, width: 30, height: 24)
        let second = CGRect(x: 50, y: 0, width: 30, height: 24)
        // Two apps' first items share the title "Item-0", but not the identity.
        let items: [(identifier: String, frame: CGRect)] = [("com.a.app:Item-0", first), ("com.b.app:Item-0", second)]
        #expect(SpotlightGeometry.frame(forIdentifier: "com.b.app:Item-0", in: items) == second)
        #expect(SpotlightGeometry.frame(forIdentifier: "com.a.app:Item-0", in: items) == first)
        #expect(SpotlightGeometry.frame(forIdentifier: "com.c.app:Item-0", in: items) == nil)
        #expect(SpotlightGeometry.frame(forIdentifier: "", in: items) == nil)
    }

    @Test("An item whose title ticks is still the item that was outlined")
    func canonicalIdentity() {
        let frame = CGRect(x: 10, y: 0, width: 30, height: 24)
        let items: [(identifier: String, frame: CGRect)] = [("eu.exelban.Stats.CPU:CPU 31%", frame)]
        #expect(SpotlightGeometry.frame(forIdentifier: "eu.exelban.Stats.CPU:CPU 12%", in: items) == frame)
        #expect(SpotlightGeometry.frame(forIdentifier: "eu.exelban.Stats.RAM:RAM 12%", in: items) == nil)
    }

    @Test("An item that isn't drawn now gets no outline, even when an old frame is remembered for it")
    func concealedItem() {
        let drawn: [(identifier: String, frame: CGRect)] = [("com.a.app:Item-0", CGRect(x: 1000, y: 6, width: 30, height: 24))]
        #expect(SpotlightGeometry.outlineFrame(forIdentifier: "com.hidden.app:Item-0", among: drawn, menuBarBands: [main], primaryHeight: primary) == nil)
        #expect(SpotlightGeometry.outlineFrame(forIdentifier: "com.a.app:Item-0", among: drawn, menuBarBands: [main], primaryHeight: primary) != nil)
    }

    @Test("Two items with the same title outline their own frames")
    func sameTitle() throws {
        let one = CGRect(x: 900, y: 6, width: 30, height: 24)
        let two = CGRect(x: 1200, y: 6, width: 30, height: 24)
        let drawn: [(identifier: String, frame: CGRect)] = [("a:Item-0", one), ("b:Item-0", two)]
        let first = try #require(SpotlightGeometry.outlineFrame(forIdentifier: "a:Item-0", among: drawn, menuBarBands: [main], primaryHeight: primary))
        let second = try #require(SpotlightGeometry.outlineFrame(forIdentifier: "b:Item-0", among: drawn, menuBarBands: [main], primaryHeight: primary))
        #expect(first.midX == one.midX && second.midX == two.midX)
    }

    @Test("A stranded frame, one off the end of the bar, or one below the bar is refused", arguments: [
        CGRect(x: -1, y: 6, width: 30, height: 24), CGRect(x: -40, y: 6, width: 30, height: 24), CGRect(x: 1710, y: 6, width: 30, height: 24),
        CGRect(x: 900, y: 40, width: 30, height: 24), CGRect(x: 900, y: -30, width: 30, height: 24), CGRect(x: 9000, y: 6, width: 30, height: 24),
    ])
    func offBand(frame: CGRect) {
        #expect(SpotlightGeometry.windowFrame(forAXFrame: frame, primaryHeight: primary, menuBarBands: [main]) == nil)
        #expect(!SpotlightGeometry.isInsideAnyBand(frame, bands: [main]))
    }

    @Test("A frame on the bar is accepted, give or take half a point at the edge")
    func onBand() {
        #expect(SpotlightGeometry.windowFrame(forAXFrame: CGRect(x: 1000, y: 6, width: 30, height: 24), primaryHeight: primary, menuBarBands: [main]) != nil)
        #expect(SpotlightGeometry.isInsideAnyBand(CGRect(x: 0, y: 0, width: 30, height: 37), bands: [main]))
        #expect(SpotlightGeometry.isInsideAnyBand(CGRect(x: -0.5, y: 6, width: 30, height: 24), bands: [main]))
        #expect(!SpotlightGeometry.isInsideAnyBand(CGRect(x: 1000, y: 6, width: 30, height: 24), bands: []))
    }

    @Test("A second display above, below, left or right of the main one has its own band, and an item is only on its own")
    func otherDisplays() {
        let layouts: [(name: String, band: CGRect)] = [
            ("above", CGRect(x: 100, y: -1080, width: 1920, height: 37)),
            ("below", CGRect(x: 100, y: 1117, width: 1920, height: 37)),
            ("left", CGRect(x: -1920, y: 0, width: 1920, height: 37)),
            ("right", CGRect(x: 1728, y: 0, width: 1920, height: 37)),
        ]
        for layout in layouts {
            let onSecond = CGRect(x: layout.band.minX + 500, y: layout.band.minY + 6, width: 30, height: 24)
            #expect(SpotlightGeometry.isInsideAnyBand(onSecond, bands: [main, layout.band]), "\(layout.name): on its own bar")
            #expect(!SpotlightGeometry.isInsideAnyBand(onSecond, bands: [main]), "\(layout.name): not on the main bar")
            // An item between the displays, in neither bar, is refused.
            let between = CGRect(x: layout.band.minX + 500, y: layout.band.minY + 200, width: 30, height: 24)
            #expect(!SpotlightGeometry.isInsideAnyBand(between, bands: [main, layout.band]), "\(layout.name): between")
        }
    }
}
