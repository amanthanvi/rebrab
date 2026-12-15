//
//  IslandShapeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import Testing
@testable import NotchIsland

struct IslandShapeTests {
    @Test("The silhouette fills its rect from the top edge down")
    func fillsTheRect() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 40)
        let path = IslandShape(shoulderRadius: 6, bottomRadius: 8).path(in: rect)
        #expect(path.boundingRect.minY == 0)
        #expect(path.boundingRect.maxY == 40)
        #expect(path.boundingRect.width == 200)
        // The shoulders curve in, so the body's middle is filled and the bottom corners aren't.
        #expect(path.contains(CGPoint(x: 100, y: 20)))
        #expect(!path.contains(CGPoint(x: 6.5, y: 39.5)))
    }

    @Test("A rect too small to draw gives an empty path")
    func tooSmall() {
        #expect(IslandShape(shoulderRadius: 6, bottomRadius: 8).path(in: CGRect(x: 0, y: 0, width: 10, height: 0.2)).isEmpty)
    }

    @Test("Reduce Motion leaves nothing to wait for and no spring")
    func reduceMotion() {
        #expect(IslandMetrics.transitionWait(reduceMotion: true) == .zero)
        #expect(IslandMetrics.transitionWait(reduceMotion: false) > .zero)
        #expect(IslandMetrics.animation(reduceMotion: true) == nil)
    }

    @Test("With a neck, the bar band beside it is outside the shape and the tray below is inside")
    func neck() {
        let rect = CGRect(x: 0, y: 0, width: 600, height: 200)
        let shape = IslandShape(neckLeft: 200, neckRight: 200, neckHeight: 38, shoulderRadius: 6, bottomRadius: 22)
        let path = shape.path(in: rect)
        #expect(!path.contains(CGPoint(x: 100, y: 10)))
        #expect(!path.contains(CGPoint(x: 500, y: 10)))
        #expect(path.contains(CGPoint(x: 300, y: 10)))
        #expect(path.contains(CGPoint(x: 100, y: 120)))
        // The rounded bottom corners let clicks through.
        #expect(!path.contains(CGPoint(x: 7, y: 199)))
    }
}
