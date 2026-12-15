//
//  NowPlayingTintTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchNowPlaying
import Testing

@Suite("The artwork's tint, Vivid and the glow")
struct NowPlayingTintTests {
    typealias RGB = NowPlayingTint.RGB
    private let teal = RGB(red: 0.1, green: 0.5, blue: 0.5)

    private func decide(
        _ average: RGB?, enabled: Bool = true, vivid: Bool = false, onCapsule: Bool = false,
        reduceTransparency: Bool = false, increaseContrast: Bool = false
    ) -> NowPlayingTint {
        NowPlayingTint.decide(
            average: average, enabled: enabled, vivid: vivid, onCapsule: onCapsule,
            reduceTransparency: reduceTransparency, increaseContrast: increaseContrast
        )
    }

    @Test("A wash from the artwork's colour, and a glow only on the Capsule")
    func tintAndGlow() {
        #expect(decide(teal) == NowPlayingTint(fill: .gradient(teal), glow: nil))
        #expect(decide(teal, onCapsule: true) == NowPlayingTint(fill: .gradient(teal), glow: teal))
    }

    @Test("Off, or with no artwork yet, nothing is drawn")
    func nothingToDraw() {
        #expect(decide(teal, enabled: false) == .none)
        #expect(decide(nil) == .none)
        #expect(decide(nil, onCapsule: true) == .none)
    }

    @Test("Increase Contrast keeps the plain black: no tint, no glow")
    func increaseContrast() {
        #expect(decide(teal, onCapsule: true, increaseContrast: true) == .none)
        #expect(decide(teal, vivid: true, onCapsule: true, reduceTransparency: true, increaseContrast: true) == .none)
    }

    @Test("Reduce Transparency draws the tint solid and darker, with no glow")
    func reduceTransparency() throws {
        let tint = decide(teal, onCapsule: true, reduceTransparency: true)
        #expect(tint.glow == nil)
        guard case let .solid(rgb) = tint.fill else {
            Issue.record("expected a solid fill, got \(tint.fill)")
            return
        }
        #expect(NowPlayingTint.luminance(rgb) < NowPlayingTint.luminance(teal))
    }

    @Test("Vivid raises the saturation and keeps the hue")
    func vivid() {
        let muted = RGB(red: 0.5, green: 0.4, blue: 0.4)
        let deep = NowPlayingTint.vivid(muted)
        func saturation(_ c: RGB) -> Double {
            let high = max(c.red, c.green, c.blue)
            return high == 0 ? 0 : (high - min(c.red, c.green, c.blue)) / high
        }
        #expect(saturation(deep) > saturation(muted))
        #expect(deep.red >= deep.green && deep.green == deep.blue, "red stays the strongest; the hue holds")
        #expect(NowPlayingTint.vivid(RGB(red: 0, green: 0, blue: 0)) == RGB(red: 0, green: 0, blue: 0))
        #expect(decide(muted, vivid: true).fill != decide(muted).fill)
    }

    @Test("A bright colour is darkened until white text on it stays readable")
    func readable() {
        for bright in [RGB(red: 1, green: 1, blue: 1), RGB(red: 1, green: 0.9, blue: 0.2), RGB(red: 0.6, green: 0.9, blue: 1)] {
            #expect(NowPlayingTint.luminance(NowPlayingTint.readable(bright)) <= NowPlayingTint.maxLuminance + 0.001)
        }
        #expect(NowPlayingTint.readable(teal) == teal, "a dark colour is left alone")
        #expect(NowPlayingTint.luminance(RGB(red: 1, green: 1, blue: 1)) > 0.99)
    }

    @Test("The preview's bar is the position over the duration, kept within 0 to 1")
    func previewFraction() {
        #expect(NowPlayingPreviewView.fraction(30, of: 120) == 0.25)
        #expect(NowPlayingPreviewView.fraction(nil, of: 120) == 0)
        #expect(NowPlayingPreviewView.fraction(500, of: 120) == 1)
        #expect(NowPlayingPreviewView.fraction(-5, of: 120) == 0)
        #expect(NowPlayingPreviewView.fraction(.nan, of: 120) == 0)
        #expect(NowPlayingPreviewView.fraction(30, of: 0) == 0)
    }
}
