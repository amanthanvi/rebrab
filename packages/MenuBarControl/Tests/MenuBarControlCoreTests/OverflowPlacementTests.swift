//
//  OverflowPlacementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Testing
@testable import MenuBarControlCore

@Suite struct OverflowPlacementTests {
    private let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let target = CGRect(x: 1020, y: 4, width: 30, height: 24)
    private let indicator = DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 978, y: 0, width: 18, height: 33), ownerPID: 1)

    private func snapshot(x: CGFloat = 1020, extras: [DrawnItem] = []) -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1512, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: x, y: 0, width: 30, height: 33), ownerPID: 42),
        ] + extras)
    }

    @Test("A fresh, unambiguous seat fits to the right of both the protected area and overflow")
    func clearSeat() {
        let bar = snapshot(extras: [indicator])
        #expect(OverflowPlacement.hasSeat(owner: 42, frame: target, on: display, after: 1018, in: bar))
        #expect(!OverflowPlacement.hasSeat(owner: 42, frame: target, on: display, after: 1021, in: bar))
        #expect(!OverflowPlacement.hasSeat(owner: 41, frame: target, on: display, after: 1018, in: bar))
        #expect(!OverflowPlacement.hasSeat(owner: 42, frame: target, on: display.offsetBy(dx: 0, dy: 982), after: 0, in: bar))
        #expect(!OverflowPlacement.hasSeat(owner: 42, frame: target, on: display, after: 0, in: snapshot(x: 960, extras: [indicator])))
        #expect(!OverflowPlacement.hasSeat(owner: 42, frame: target.offsetBy(dx: -60, dy: 0), on: display, after: 0, in: snapshot(x: 960, extras: [indicator])))
    }

    @Test("A sibling overlapping the same AX seat, a stale frame or a departing child refuses a press")
    func uncertainSeat() {
        let sibling = DrawnItem(kind: .statusItem, frame: target.offsetBy(dx: 4, dy: 0), ownerPID: 42)
        let stale = DrawnItem(kind: .statusItem, frame: .zero, ownerPID: 5)
        for bar in [snapshot(x: 1100), snapshot(extras: [sibling]), snapshot(extras: [stale])] {
            #expect(!OverflowPlacement.hasSeat(owner: 42, frame: target, on: display, after: 0, in: bar))
        }
        #expect(!OverflowPlacement.hasSeat(owner: 42, frame: .null, on: display, after: 0, in: snapshot()))
    }

    @Test("Folded items share a stack but each requires real space")
    func stack() {
        let folded = DrawnItem(kind: .statusItem, frame: CGRect(x: 950, y: 0, width: 2, height: 33), ownerPID: 3)
        let bar = snapshot(x: 950, extras: [indicator, folded])
        #expect(OverflowPlacement.foldedWidths(in: bar, on: display) == [30, 2])
        #expect(OverflowPlacement.foldedWidths(in: bar, on: display.offsetBy(dx: -1512, dy: 0)) == nil)
        #expect(OverflowPlacement.foldedWidths(in: snapshot(), on: display) == [])
    }

    @Test("Choose the smallest leading prefix of eligible, drawn items and reserve whole groups")
    func room() {
        let row: [OverflowPlacement.Item] = [
            .init(key: "a", width: 32),
            .init(key: "b", width: 25),
            .init(key: "c", width: 40),
            .init(key: "d", width: 24),
        ]
        #expect(OverflowPlacement.room(for: 32, in: row, groups: []) == ["a"])
        #expect(OverflowPlacement.room(for: 33, in: row, groups: []) == ["a", "b"])
        #expect(OverflowPlacement.room(for: 33, in: row, groups: [["a", "c"]]) == ["a", "c"])
        #expect(OverflowPlacement.room(for: 33, in: row, groups: [["a", "missing"]]) == ["b", "c"])
        #expect(OverflowPlacement.room(for: 33, in: row, groups: [["a", "c"], ["b", "c"]]) == ["d"])
        #expect(OverflowPlacement.room(for: 33, in: row + [row[0]], groups: []) == ["b", "c"])
        #expect(OverflowPlacement.room(for: 0, in: row, groups: []).isEmpty)
        #expect(OverflowPlacement.room(for: .nan, in: row, groups: []).isEmpty)
    }
}
