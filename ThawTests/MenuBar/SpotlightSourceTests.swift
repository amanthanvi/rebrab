//
//  SpotlightSourceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Testing

@testable import MenuBarModel
@testable import Thaw

@Suite("The spotlight outlines only items MenuBarAgent's bar places on it and nothing says are hidden")
struct SpotlightSourceTests {
    private let bar = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private let otherBar = CGRect(x: 1728, y: 0, width: 1920, height: 1080)

    private static func item(_ name: String, x: CGFloat, width: CGFloat = 30, windowID: CGWindowID, tag: MenuBarItemTag? = nil) -> MenuBarItem {
        MenuBarItem(
            tag: tag ?? MenuBarItemTag(namespace: .string("com.example.\(name)"), title: "Item-0", instanceIndex: 0),
            windowID: windowID,
            ownerPID: pid_t(windowID),
            sourcePID: pid_t(windowID),
            bounds: CGRect(x: x, y: 3, width: width, height: 24),
            title: "Item-0",
            isOnScreen: true
        )
    }

    /// Everything given is placed on the bar, at its own frame, unless a test says otherwise (nil is no bar read).
    private func kept(
        _ items: [MenuBarItem],
        concealed: Set<String> = [],
        notShown: Set<MenuBarItemTag> = [],
        onBar: [String: CGRect]?? = .some(nil),
        bars: [CGRect]? = nil
    ) -> [String] {
        let placed: [String: CGRect]? = switch onBar {
        case let .some(value?): value
        case .some(nil): Dictionary(uniqueKeysWithValues: items.map { ($0.uniqueIdentifier, $0.bounds) })
        case .none: nil
        }
        return SpotlightSource.drawnItems(items, concealed: concealed, notShown: notShown, drawnOnBar: placed, drawnBars: bars ?? [bar])?
            .map(\.identifier) ?? []
    }

    @Test("A plain drawn item is outlined, at its own frame")
    func drawn() {
        let drawn = Self.item("a", x: 1500, windowID: 1)
        let result = SpotlightSource.drawnItems([drawn], concealed: [], notShown: [], drawnOnBar: [drawn.uniqueIdentifier: drawn.bounds], drawnBars: [bar])
        #expect(result?.map(\.identifier) == [drawn.uniqueIdentifier])
        #expect(result?.first?.frame == drawn.bounds)
    }

    @Test("With no bar read nothing is outlined, and the source says there was no read: every item counts as overflowed")
    func noBarRead() {
        let item = Self.item("a", x: 1500, windowID: 1)
        #expect(kept([item], onBar: .none).isEmpty)
        #expect(SpotlightSource.drawnItems([item], concealed: [], notShown: [], drawnOnBar: nil, drawnBars: [bar]) == nil)
        #expect(SpotlightSource.drawnItems([item], concealed: [], notShown: [], drawnOnBar: [:], drawnBars: [bar])?.isEmpty == true, "a read without it is not no read")
    }

    @Test("The outline is at the frame the bar read gives, not the walk's, which can be an old seat or another display's space")
    func barReadFrameWins() {
        let walked = Self.item("a", x: 1500, windowID: 1)
        let barReadFrame = CGRect(x: 1520, y: 3, width: 30, height: 24)
        let result = SpotlightSource.drawnItems(
            [walked], concealed: [], notShown: [], drawnOnBar: [walked.uniqueIdentifier: barReadFrame], drawnBars: [bar]
        )
        #expect(result?.first?.frame == barReadFrame)
        #expect(result?.first?.frame != walked.bounds)
    }

    @Test("A bar read that doesn't place an item on the bar, an overflowed or hidden one, refuses it however its frame looks")
    func notOnTheBar() {
        let overflowed = Self.item("a", x: 500, windowID: 1)
        let placed = Self.item("b", x: 1500, windowID: 2)
        let both = [overflowed, placed]
        #expect(kept(both, onBar: .some([placed.uniqueIdentifier: placed.bounds])) == [placed.uniqueIdentifier])
        // Even one whose frame sits right of everything: the bar read is what decides.
        let lookalike = Self.item("c", x: 1650, windowID: 3)
        #expect(kept([lookalike], onBar: .some([:])).isEmpty)
    }

    @Test("A concealed item is refused, found by its canonical identity")
    func concealed() {
        let hidden = Self.item("a", x: 1500, windowID: 1)
        let shown = Self.item("b", x: 1600, windowID: 2)
        let concealed: Set = [MenuBarItemTag.canonicalPersistentIdentifier(hidden.uniqueIdentifier)]
        #expect(kept([hidden, shown], concealed: concealed) == [shown.uniqueIdentifier])
    }

    @Test("An item macOS was seen leaving off the bar is refused")
    func notShown() {
        let left = Self.item("a", x: 1500, windowID: 1)
        let shown = Self.item("b", x: 1600, windowID: 2)
        #expect(kept([left, shown], notShown: [left.tag]) == [shown.uniqueIdentifier])
    }

    @Test("An item on another item's seat, parked at the sentinel, or off the bar is refused")
    func parkedOrPhantom() {
        let owner = Self.item("a", x: 1500, windowID: 1)
        let phantom = Self.item("b", x: 1500.2, windowID: 2)
        let parked = Self.item("c", x: -1, windowID: 3)
        let beyond = Self.item("d", x: 5000, windowID: 4)
        let result = kept([owner, phantom, parked, beyond])
        #expect(!result.contains(phantom.uniqueIdentifier))
        #expect(!result.contains(parked.uniqueIdentifier))
        #expect(!result.contains(beyond.uniqueIdentifier))
    }

    @Test("A sliver of a frame is refused, except for a system item that is narrow by design")
    func sliver() {
        let sliver = Self.item("a", x: 1500, width: 8, windowID: 1)
        let glyph = Self.item("b", x: 1600, width: 15, windowID: 2)
        #expect(kept([sliver, glyph]) == [glyph.uniqueIdentifier])
        let narrowSystem = Self.item("clock", x: 1400, width: 10, windowID: 3, tag: .clock)
        #expect(kept([narrowSystem]) == [narrowSystem.uniqueIdentifier])
    }

    @Test("Control items and system clones are never outlined")
    func controlItemsAndClones() {
        let control = Self.item("ctl", x: 1500, windowID: 1, tag: .visibleControlItem)
        let divider = Self.item("div", x: 1560, windowID: 2, tag: .hiddenControlItem)
        let clone = Self.item("clone", x: 1600, windowID: 3, tag: MenuBarItemTag(namespace: .string("com.example.clone"), title: "System Status Item Clone"))
        let real = Self.item("real", x: 1650, windowID: 4)
        #expect(kept([control, divider, clone, real]) == [real.uniqueIdentifier])
    }

    @Test("The bar read's frame has to be on a display whose bar is drawn, not just the walk's")
    func barReadFrameOnADrawnDisplay() {
        let walked = Self.item("a", x: 1500, windowID: 1)
        // The walk has it on the first display, but the bar read puts it on the second, whose bar isn't drawn.
        let elsewhere = CGRect(x: 2500, y: 3, width: 30, height: 24)
        let result = SpotlightSource.drawnItems(
            [walked], concealed: [], notShown: [], drawnOnBar: [walked.uniqueIdentifier: elsewhere], drawnBars: [bar]
        )
        #expect(result?.isEmpty == true)
        let drawn = SpotlightSource.drawnItems(
            [walked], concealed: [], notShown: [], drawnOnBar: [walked.uniqueIdentifier: elsewhere], drawnBars: [bar, otherBar]
        )
        #expect(drawn?.count == 1)
    }

    @Test("Nothing is outlined on a display whose bar isn't drawn, or when no bar is")
    func barNotDrawn() {
        let first = Self.item("a", x: 1500, windowID: 1)
        let second = Self.item("b", x: 2500, windowID: 2)
        #expect(kept([first, second], bars: [bar]) == [first.uniqueIdentifier])
        #expect(kept([first, second], bars: []).isEmpty)
        #expect(kept([first, second], bars: [bar, otherBar]).count == 2)
    }
}
