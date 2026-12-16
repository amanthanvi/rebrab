//
//  ThawBarMovingClickTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Testing
@testable import Thaw

@Suite("Stray clicks in the Rebrab Bar")
struct ThawBarMovingClickTests {
    private let point = CGPoint(x: 10, y: 10)

    private func tile(_ id: String = "one", offset: CGFloat = 0, time: Double = 1, trust: UInt64 = 1) -> ThawBarItemPress.Target {
        .init(id: id, frame: CGRect(x: offset, y: 0, width: 20, height: 20), timestamp: time, trust: trust)
    }

    @Test("Only a displaced target cancels a quick click, once")
    func displaced() {
        var press = ThawBarItemPress()
        for changed in [tile("replacement"), tile(offset: 20), tile(offset: -20)] {
            press.began(at: point, target: tile())
            let displaced = press.released(at: point, target: changed)
            #expect(!displaced)
            #expect(!press.isActive)
            press.began(at: point, target: tile())
            let nearby = press.released(at: point, target: tile(offset: 4))
            #expect(nearby)
        }
    }

    @Test("Switching the setting off or losing trust at either edge lets the click through")
    func noGuard() {
        var press = ThawBarItemPress()
        press.began(at: point)
        let unguardedStart = press.released(at: point, target: tile("replacement"))
        #expect(unguardedStart)
        press.began(at: point, target: tile())
        let unguardedEnd = press.released(at: point, target: nil)
        #expect(unguardedEnd)
        press.began(at: point, target: tile())
        let restoredTrust = press.released(at: point, target: tile("replacement", trust: 3))
        #expect(restoredTrust)
    }

    @Test("Long holds and reversed timestamps keep their original behavior", arguments: [0.9, 1.5, 30])
    func timeout(time: Double) {
        var press = ThawBarItemPress()
        press.began(at: point, target: tile())
        let timedOut = press.released(at: point, target: tile("replacement", time: time))
        #expect(timedOut)
    }

    @Test("Pointer drift alone is harmless, a drag or cancellation leaves no click")
    func pointerMovement() {
        var press = ThawBarItemPress()
        let edge = CGPoint(x: 18, y: 10)
        press.began(at: edge, target: tile())
        let drift = press.released(at: CGPoint(x: 21, y: 10), target: tile())
        #expect(drift)
        press.began(at: edge, target: tile())
        let drag = press.released(at: point, target: tile())
        #expect(!drag)
        press.began(at: point, target: tile())
        press.ended()
        let cancelled = press.released(at: point, target: tile())
        #expect(!cancelled)
    }
}
