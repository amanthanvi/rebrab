//
//  RevealGestureTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
@testable import MenuBarModel
import Testing

@Suite("The pointer path that reveals an auto-hidden menu bar")
struct RevealGestureTests {
    private let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    @Test("It goes up to the top edge, then moves against it")
    func reachesTheEdge() throws {
        let path = RevealGesture.path(from: CGPoint(x: 900, y: 400), in: display)
        #expect(path.count > RevealGesture.edgeMoves)
        let edge = path.suffix(RevealGesture.edgeMoves)
        #expect(edge.allSatisfy { $0.y == 0 })
        #expect(Set(edge.map(\.x)).count == 2)
        let approach = path.dropLast(RevealGesture.edgeMoves)
        #expect(zip(approach, approach.dropFirst()).allSatisfy { $0.y > $1.y })
        #expect(try #require(approach.first).y <= 60)
    }

    @Test("A pointer already at the top only moves against the edge")
    func alreadyThere() {
        let path = RevealGesture.path(from: CGPoint(x: 900, y: 0), in: display)
        #expect(path.count == RevealGesture.edgeMoves)
    }

    @Test("A display whose top is above the primary display's (y = -200) is judged by its own top, and the path stays inside it")
    func secondDisplay() {
        let second = CGRect(x: 1728, y: -200, width: 1920, height: 1080)
        let path = RevealGesture.path(from: CGPoint(x: 1730, y: 100), in: second)
        #expect(path.last?.y == -200)
        #expect(path.allSatisfy { second.contains($0) || $0.y == second.minY })
        #expect(path.allSatisfy { $0.x >= second.minX && $0.x <= second.maxX })
    }
}
