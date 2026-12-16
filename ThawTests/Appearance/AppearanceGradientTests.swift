//
//  AppearanceGradientTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Testing
import ThawUI
@testable import Thaw

@MainActor
struct AppearanceGradientTests {
    private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5)

    @Test("A third color can be placed, edited and deleted without dragging")
    func editColors() {
        var gradient = ThawGradient(stops: [.black(location: 0), .white(location: 1)], angle: 40)
        gradient.insertStop()
        #expect(gradient.stops.map(\.location) == [0, 0.5, 1])
        gradient.editStop(at: 1, color: red, position: 0.3)
        #expect(gradient.stops[1].color == red)
        #expect(gradient.stops[1].location == 0.3)
        let painted = gradient.applyingOpacity(0.5)
        #expect(painted.stops[1].color.alpha == 0.25)
        #expect(painted.stops[0].color.alpha == 0.5)
        #expect(painted.angle == 40)
        gradient.insertStop()
        #expect(gradient.stops.map(\.location) == [0, 0.3, 0.65, 1])
        gradient.removeStop(at: 1)
        #expect(gradient.stops.map(\.location) == [0, 0.65, 1])
        gradient.editStop(at: 1, position: 5)
        #expect(gradient.stops[1].location == 1)
    }

    @Test("Stale editor bindings and repeated inserts stay within bounds")
    func bounds() {
        var gradient = ThawGradient.defaultMenuBarTint
        gradient.removeStop(at: 0)
        gradient.editStop(at: -1, color: red)
        gradient.editStop(at: 100, position: 0.7)
        gradient.removeStop(at: 500)
        #expect(gradient == .defaultMenuBarTint)
        for _ in 0 ..< 50 { gradient.insertStop() }
        #expect(gradient.stops.count == ThawGradient.editorStopLimit)
        #expect(gradient.stops.map(\.location) == gradient.stops.map(\.location).sorted())
        var empty = ThawGradient()
        empty.insertStop()
        #expect(empty.stops.count == 2)
    }
}
