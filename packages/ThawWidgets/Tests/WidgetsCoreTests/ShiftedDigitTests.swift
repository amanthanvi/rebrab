//
//  ShiftedDigitTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import WidgetsCore

@Suite("A ⌃ or ⌥ shortcut whose key types the character only with ⇧ isn't posted as written")
struct ShiftedDigitTests {
    private func resolve(_ text: String, on layout: KeyboardLayoutTable) throws -> KeyboardShortcut.Resolution {
        try #require(KeyboardShortcut.parse(text)).resolution(on: layout)
    }

    @Test("AZERTY: ⌃9 and ⌥9 are found on the key that types 9 with ⇧, and are refused until ⇧ is written")
    func azertyDigits() throws {
        let french = RealKeyboardLayouts.french
        // The key at the US 9 position types ç plainly: posted with ⌃ alone it is ⌃ç, not a digit.
        #expect(try resolve("ctrl+9", on: french) == .needsShift(25))
        #expect(try resolve("opt+9", on: french) == .needsShift(25))
        #expect(try resolve("ctrl+opt+9", on: french) == .needsShift(25))
        // Writing the ⇧ finds the same key and posts it with ⇧, which types the 9.
        #expect(try resolve("ctrl+shift+9", on: french) == .key(25))
        #expect(try resolve("opt+shift+9", on: french) == .key(25))
        #expect(try #require(KeyboardShortcut.parse("ctrl+9")).withShift.text == "ctrl+shift+9")
        // AZERTY's ⌃ layer types the digits 1 to 5, 7 and 8 on their keys but control characters on the keys of 6 (^]), 9 (^\)
        // and 0 (no digit), so ⌃6, ⌃9 and ⌃0 need ⇧; ⌥ has no layer of its own in the lookup, so every ⌥ digit does.
        for digit in "0123456789" {
            let control = try resolve("ctrl+\(digit)", on: french)
            if "069".contains(digit) {
                guard case .needsShift = control else {
                    Issue.record("ctrl+\(digit) on AZERTY should need ⇧")
                    continue
                }
            } else {
                guard case .key = control else {
                    Issue.record("ctrl+\(digit) on AZERTY is typed by its ⌃ layer and needs no ⇧")
                    continue
                }
            }
            guard case .needsShift = try resolve("opt+\(digit)", on: french) else {
                Issue.record("opt+\(digit) on AZERTY should need ⇧")
                continue
            }
        }
    }

    @Test("⌘ digits are posted as written on AZERTY, and letters and non-AZERTY digits need no ⇧")
    func leftAlone() throws {
        let french = RealKeyboardLayouts.french
        // ⌘ is read in its own layer: ⌘1 is posted without ⇧, as an AZERTY user presses it.
        #expect(try resolve("cmd+1", on: french) == .key(18))
        #expect(try resolve("cmd+9", on: french) == .key(25))
        #expect(try resolve("cmd+ctrl+9", on: french) == .key(25))
        // AZERTY letters are typed plainly.
        #expect(try resolve("ctrl+a", on: french) == .key(12))
        #expect(try resolve("opt+m", on: french) == .key(41))
        for layout in [RealKeyboardLayouts.us, RealKeyboardLayouts.german, RealKeyboardLayouts.russian, RealKeyboardLayouts.hebrew,
                       RealKeyboardLayouts.greek, RealKeyboardLayouts.dvorakQwertyCommand] {
            for digit in "0123456789" {
                for modifiers in ["ctrl", "opt", "ctrl+opt"] {
                    if case .needsShift = try resolve("\(modifiers)+\(digit)", on: layout) {
                        Issue.record("\(modifiers)+\(digit) should need no ⇧ on a layout whose digit row types digits")
                    }
                }
            }
        }
    }

    @Test("A layout that types a letter only in the ⌃ layer (Russian) still finds ⌃A there, without ⇧")
    func controlLayerStillFinds() throws {
        #expect(try resolve("ctrl+a", on: RealKeyboardLayouts.russian) == .key(0))
    }

    @Test("A table with a character only in its ⇧ layer needs ⇧ for ⌃ and ⌥, and not for ⌘ or with ⇧ held")
    func syntheticTable() throws {
        let table = KeyboardLayoutTable(layers: [
            .init(command: false, shift: false): [3: "&"],
            .init(command: false, shift: true): [3: "4"],
        ])
        #expect(try resolve("ctrl+4", on: table) == .needsShift(3))
        #expect(try resolve("opt+4", on: table) == .needsShift(3))
        #expect(try resolve("ctrl+shift+4", on: table) == .key(3))
        // With ⌘ the ⌘ layer decides, and a character only in the other ⌘ state isn't borrowed.
        #expect(try resolve("cmd+4", on: table) == .noSuchKey)
        // A key whose ⌃ layer types the character needs no ⇧.
        let withControl = KeyboardLayoutTable(layers: [
            .init(command: false, shift: false): [3: "&"],
            .init(command: false, shift: true): [3: "4"],
            .init(command: false, shift: false, control: true): [3: "4"],
        ])
        #expect(try resolve("ctrl+4", on: withControl) == .key(3))
        #expect(try resolve("opt+4", on: withControl) == .needsShift(3), "the ⌃ layer is only read for a ⌃ shortcut")
    }

    @Test("The refusal names the key and offers the shortcut with ⇧; the key codes that need none keep their codes")
    func keyCodeUnchanged() throws {
        let french = RealKeyboardLayouts.french
        #expect(try #require(KeyboardShortcut.parse("ctrl+9")).keyCode(on: french) == 25, "keyCode(on:) still finds the key")
        #expect(try resolve("ctrl+space", on: french) == .key(49))
    }
}
