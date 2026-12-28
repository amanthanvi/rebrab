//
//  MenuBarAgentReaderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
@testable import MenuBarControl
import Testing

@Suite("Menu bar window selection")
struct MenuBarAgentReaderTests {
    private let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let bar = CGRect(x: 0, y: 0, width: 1440, height: 24)
    private let other = CGRect(x: 1440, y: 0, width: 1440, height: 24)

    @Test("Stop at the first matching midpoint, even if another bar follows")
    func firstMatch() throws {
        try check([bar, other], selected: 0, reads: [0])
        try check([nil, bar, bar], selected: 1, reads: [0, 1])
        try check([other, nil, bar], selected: 2, reads: [0, 1, 2])
        let straddling = CGRect(x: 1430, y: 0, width: 20, height: 24)
        try check([straddling, .zero, bar], selected: 1, reads: [0, 1])
    }

    @Test("No match keeps the first window and its original frame, even when unreadable")
    func fallback() throws {
        try check([other, nil], selected: 0, reads: [0, 1])
        try check([nil, other], selected: 0, reads: [0, 1])
        try check([nil], selected: 0, reads: [0])
    }

    @Test("An empty window list has no bar")
    func noWindows() {
        #expect(throws: AXReadError.noBarWindow) {
            try MenuBarAgentReader.selectBarWindow([Int](), mainDisplay: {
                Issue.record("No display lookup is needed without windows")
                return main
            }) { _ in nil }
        }
    }

    private func check(_ frames: [CGRect?], selected: Int, reads: [Int]) throws {
        var visited = [Int]()
        let result = try MenuBarAgentReader.selectBarWindow(Array(frames.indices), mainDisplay: { main }) { index in
            visited.append(index)
            return frames[index]
        }
        #expect(result.window == selected)
        #expect(result.frame == frames[selected])
        #expect(visited == reads)
    }
}
