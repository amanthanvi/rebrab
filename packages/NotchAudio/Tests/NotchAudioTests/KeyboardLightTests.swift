//
//  KeyboardLightTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import KeyboardLight
import Testing

private final class OneKeyboard: NSObject {
    var identifiers: [Any] = [NSNumber(value: 42)]
    var level: Float = 0.5
    var requests: [UInt64] = []

    @objc func copyKeyboardBacklightIDs() -> NSArray {
        identifiers as NSArray
    }

    @objc func brightnessForKeyboard(_ key: UInt64) -> Float {
        requests.append(key)
        return level
    }
}

private final class UnknownABI: NSObject {
    @objc func copyKeyboardBacklightIDs() -> NSArray {
        Issue.record("Never send a message when a signature has changed")
        return []
    }

    @objc func brightnessForKeyboard(_: String) -> Double { 0.5 }
}

@Suite("Keyboard backlight adapter")
struct KeyboardLightTests {
    @Test("The declared interface accepts exactly one numeric keyboard and a finite level")
    func acceptedClient() {
        let keyboard = OneKeyboard()
        #expect(RebrabKeyboardLightFromClient(keyboard) == 0.5)
        #expect(keyboard.requests == [42])
        for invalid in [Float.nan, .infinity, -1, 1.5] {
            keyboard.level = invalid
            #expect(RebrabKeyboardLightFromClient(keyboard) < 0)
        }
    }

    @Test("An unsupported client, changed signature or ambiguous keyboard is never queried")
    func refusedClient() {
        #expect(RebrabKeyboardLightFromClient(NSObject()) < 0)
        #expect(RebrabKeyboardLightFromClient(UnknownABI()) < 0)
        let keyboard = OneKeyboard()
        for ids: [Any] in [[], [1, 2], ["1"], [-1], [0.25], [true]] {
            keyboard.identifiers = ids
            #expect(RebrabKeyboardLightFromClient(keyboard) < 0)
        }
        #expect(keyboard.requests.isEmpty)
    }
}
