//
//  SenderTextTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// What a sender can write into the approval dialog, and that nothing it writes can trap, wrap, hide or look trusted.
@Suite("Sender text")
struct SenderTextTests {
    @Test("Control and format characters, bidi controls and line separators are removed")
    func stripsInvisibles() {
        #expect(SenderText.display("Ex\u{202E}ample\u{200B}App\u{2028}Two\u{2029}\u{0007}!") == "ExampleAppTwo!")
        #expect(SenderText.display("line one\nline two\r\n") == "line one line two")
        #expect(SenderText.display("a\u{2066}b\u{2069}c\u{E000}d\u{FFFF}e") == "abcde", "isolates, a private-use and an unassigned code point")
    }

    @Test("Quotes of every kind are removed, including the CJK ones and a quote that joins a mark", arguments: [
        "Bad” app", "Bad\" app", "Bad「app」", "Bad『app』", "Bad\"\u{FE0F}app", "Bad”\u{0301}app", "Bad\u{02EE}app", "Bad\u{05F4}app",
        "Bad\u{275E}app", "Bad\u{FF02}app", "Bad\u{301E}app", "Bad‹app›", "Bad`app`", "Bad‘app’",
    ])
    func stripsQuotes(raw: String) {
        let shown = SenderText.display(raw)
        #expect(shown.hasPrefix("Bad") && shown.hasSuffix("app"), "\(shown)")
        for scalar in shown.unicodeScalars {
            #expect(!scalar.properties.isQuotationMark, "\(shown) kept \(String(scalar.value, radix: 16))")
            #expect(![0x22, 0x27, 0x60, 0x300C, 0x300D, 0x300E, 0x300F, 0x2EE, 0x5F4, 0x275E, 0xFF02, 0x301E].contains(scalar.value))
        }
    }

    @Test("Blank-looking letters leave an empty name, which says so")
    func blanks() {
        #expect(SenderText.display("\u{2800}\u{3164}\u{FFA0}\u{115F}\u{1160}") == "(no name)")
        #expect(SenderText.display("a\u{3164}b") == "ab")
    }

    @Test("Default-ignorable marks that are not format characters are removed and the letter stays", arguments: [
        0x034F, 0x180B, 0xFE00, 0xE0100,
    ] as [UInt32])
    func dropsIgnorableMarks(value: UInt32) throws {
        let mark = try #require(Unicode.Scalar(value))
        let properties = mark.properties
        #expect(properties.isDefaultIgnorableCodePoint && properties.generalCategory != .format, "U+\(String(value, radix: 16)) is the kind this proves")
        let raw = "a\(mark)b"
        #expect(SenderText.display(raw) == "ab")
        #expect(SenderText.full(raw) == "ab")
        #expect(SenderText.identifier(raw) == "a?b")
    }

    @Test("A variation selector after an emoji is kept, one after a letter is not")
    func variationSelectorAfterEmoji() {
        #expect(SenderText.display("\u{263A}\u{FE0F}") == "\u{263A}\u{FE0F}")
        #expect(SenderText.display("a\u{FE0F}") == "a")
    }

    @Test("The whole name is cut at the scalar limit, and a path at its own, whatever the characters")
    func totalScalarCap() {
        let long = String(repeating: "a", count: SenderText.maximumScalars * 3)
        #expect(SenderText.full(long).unicodeScalars.count == SenderText.maximumScalars)
        #expect(SenderText.full(long, scalarLimit: 10).unicodeScalars.count == 10)
        let longPath = "/" + String(repeating: "b", count: SenderText.maximumPathScalars + 500)
        #expect(SenderText.fullPath(longPath).unicodeScalars.count == SenderText.maximumPathScalars)
    }

    @Test("Whitespace collapses and an empty or all-invisible name says so")
    func collapsesWhitespace() {
        #expect(SenderText.display("  a \t  b\u{00A0}\u{3000}c  ") == "a b c")
        #expect(SenderText.display("\u{200B}\u{202E}") == "(no name)")
        #expect(SenderText.display("") == "(no name)")
    }

    @Test("A chain of Indic conjuncts does not trap, and stays text")
    func conjunctChain() {
        // Cutting marks from this one cluster would split it, and making a Character of the pieces traps.
        let conjuncts = "\u{0915}\u{094D}\u{0915}\u{094D}\u{0915}\u{094D}\u{0915}"
        let shown = SenderText.display(conjuncts)
        #expect(!shown.isEmpty)
        #expect(String(shown).unicodeScalars.count <= SenderText.maximumScalarsPerCluster + 1)
        let long = String(repeating: conjuncts, count: 200)
        #expect(SenderText.display(long).unicodeScalars.count <= SenderText.maximumScalars + 1)
    }

    @Test("One visible character can't carry hundreds of scalars", arguments: [
        ("A", "\u{E0061}"), ("A", "\u{200D}"), ("A", "\u{200C}"), ("A", "\u{0E33}"),
        ("A", "\u{1F3FB}"), ("A", "\u{FF9E}"), ("Rebrab", "\u{1100}"), ("A", "\u{0301}"),
    ] as [(String, String)])
    func boundedClusters(base: String, repeated: String) {
        let raw: String = base + String(repeating: repeated, count: 500)
        let shown = SenderText.display(raw)
        #expect(shown.unicodeScalars.count <= SenderText.maximumScalars + 1)
        #expect(shown.utf16.count <= SenderText.maximumScalars * 2 + 2)
        // Compared by scalar: a letter with marks attached is one character that String.hasPrefix would not match.
        #expect(shown.unicodeScalars.starts(with: base.unicodeScalars))
    }

    @Test("A family emoji, which is joined by zero-width joiners, survives")
    func emojiSurvives() {
        let family = "👨‍👩‍👧‍👦"
        #expect(SenderText.display(family) == family)
        #expect(SenderText.display("Notes " + family).hasSuffix(family))
        // The same joiners after a letter are dropped.
        #expect(SenderText.display("a\u{200D}b") == "ab")
    }

    @Test("The length is capped by visible character, not by scalar, and stacked marks are limited")
    func capsByGrapheme() {
        let long = String(repeating: "a", count: 200)
        #expect(SenderText.display(long) == String(repeating: "a", count: 80) + "…")
        let family = String(repeating: "👨‍👩‍👧‍👦", count: 90)
        #expect(SenderText.display(family).count <= 81)
        let zalgo = "a" + String(repeating: "\u{0301}", count: 50)
        #expect(SenderText.display(zalgo).unicodeScalars.count == 3)
    }

    @Test("An identifier shows only letters, digits, dot, dash and underscore; anything else is a question mark")
    func identifiers() {
        #expect(SenderText.identifier("com.example.App_1-x") == "com.example.App_1-x")
        #expect(SenderText.identifier("a b:c\u{202E}d“e") == "a?b?c?d?e")
        let long = SenderText.identifier("com." + String(repeating: "a", count: 300) + " Signed by: TEAMFAKE")
        #expect(!long.contains(" "))
        #expect(!long.contains(":"))
        #expect(long.count <= 121)
        #expect(SenderText.identifier("") == "(no identifier)")
    }

    @Test("A path abbreviates the home folder and is cleaned too")
    func pathDisplay() {
        #expect(SenderText.displayPath("/Users/someone/bin/tool", home: "/Users/someone") == "~/bin/tool")
        #expect(SenderText.displayPath("/opt/tool\n\u{202E}x", home: "/Users/someone") == "/opt/tool ?x")
        #expect(SenderText.displayPath("/Users/someone2/tool", home: "/Users/someone") == "/Users/someone2/tool")
    }

    @Test("A path of 400 and of 600 characters keeps its end, and the tooltip text holds the whole path")
    func longPathsKeepTheirEnd() {
        let four = "/Users/someone/" + String(repeating: "x", count: 395) + "/Evil.app"
        let shownFour = SenderText.displayPath(four, home: "/Users/someone")
        #expect(shownFour.hasSuffix("Evil.app"))
        #expect(shownFour.count <= SenderText.maximumPathCharacters)
        #expect(SenderText.fullPath(four, home: "/Users/someone").hasSuffix("Evil.app"))
        let six = "/opt/" + String(repeating: "dir/", count: 150) + "Tool.app"
        #expect(SenderText.displayPath(six, home: "/Users/someone").hasSuffix("Tool.app"))
        #expect(SenderText.fullPath(six, home: "/Users/someone").count == six.count, "nothing is cut from the tooltip text")
        let huge = String(repeating: "a/", count: 5000) + "Last.app"
        #expect(SenderText.displayPath(huge, home: "/Users/someone").count <= SenderText.maximumPathCharacters)
    }

    @Test("Random text of every awkward kind comes out bounded and clean, at any seed")
    func randomInput() {
        let pool: [UInt32] = [
            0x41, 0x7A, 0x30, 0x20, 0x0A, 0x22, 0x27, 0x300, 0x301, 0x200B, 0x200D, 0x200C, 0xFE0F, 0x202E, 0x2028, 0xE0061, 0x1100, 0x1160,
            0xAC00, 0x915, 0x94D, 0xE33, 0x1F468, 0x1F3FB, 0x1F9B0, 0xFF9E, 0x300C, 0x300D, 0xFF02, 0x2800, 0x3164, 0xE000, 0xFFFF, 0x10FFFF, 0x5F4, 0x275E,
        ]
        var generator = SeededGenerator(seed: 0x5EED)
        for _ in 0 ..< 3000 {
            var raw = String.UnicodeScalarView()
            for _ in 0 ..< Int.random(in: 0 ... 600, using: &generator) {
                if let scalar = Unicode.Scalar(pool.randomElement(using: &generator) ?? 0x41) { raw.append(scalar) }
            }
            let text = String(raw)
            for shown in [SenderText.display(text), SenderText.displayPath(text), SenderText.full(text)] {
                #expect(shown.unicodeScalars.count <= SenderText.maximumPathScalars + 1)
                #expect(shown.count <= SenderText.maximumPathScalars)
                // One expectation per text, not per scalar: recording millions of passing ones took most of the test's time.
                let crowded = shown.first { $0 != "…" && $0.unicodeScalars.count > SenderText.maximumScalarsPerCluster + 1 }
                #expect(crowded == nil)
                // Only an emoji's own joiner and variation selector are left of the invisibles.
                let unclean = shown.unicodeScalars.first { scalar in
                    guard scalar != "…" else { return false }
                    let invisible = scalar.properties.isDefaultIgnorableCodePoint && scalar.value != 0x200D && scalar.value != 0xFE0F
                    return scalar.properties.isQuotationMark || invisible || [0x0A, 0x2028, 0x202E].contains(scalar.value)
                }
                #expect(unclean == nil)
            }
            #expect(SenderText.display(text).count <= SenderText.maximumCharacters + 1)
        }
    }

    @Test("A path shows a question mark where something invisible was removed, and a name drops it silently")
    func pathsMarkWhatWasRemoved() {
        #expect(SenderText.displayPath("/opt/a\u{200B}b/Evil\u{202E}.app", home: "/Users/someone") == "/opt/a?b/Evil?.app")
        #expect(SenderText.fullPath("/opt/\u{0007}tool", home: "/Users/someone") == "/opt/?tool")
        #expect(SenderText.displayPath("/opt/clean/Tool.app", home: "/Users/someone") == "/opt/clean/Tool.app", "a clean path is untouched")
        #expect(SenderText.display("a\u{200B}b") == "ab", "a name drops it silently")
        #expect(SenderText.displayPath("/opt/\u{202E}\u{2066}x", home: "/Users/someone").hasPrefix("/opt/??"))
    }

    @Test("A short path, and the full text, are held to the scalars per character too")
    func recapsEverywhere() {
        // The pieces are separate characters until the zero-width spaces between them go, and then they join into one.
        let chain = String(repeating: "\u{0915}\u{094D}\u{200B}", count: 10) + "\u{0915}"
        for shown in [SenderText.displayPath("/x/" + chain), SenderText.fullPath("/x/" + chain), SenderText.full(chain), SenderText.display(chain)] {
            for character in shown {
                #expect(character.unicodeScalars.count <= SenderText.maximumScalarsPerCluster, "\(shown.unicodeScalars.count) scalars")
            }
        }
    }

    @Test("A long path is cut in the middle and keeps its end")
    func pathMiddleTruncation() {
        let path = "/Users/someone/" + String(repeating: "folder/", count: 40) + "Programs/Tool.app"
        let shown = SenderText.displayPath(path, home: "/Users/someone")
        #expect(shown.count <= SenderText.maximumPathCharacters)
        #expect(shown.hasSuffix("Programs/Tool.app"))
        #expect(shown.hasPrefix("~/folder"))
        #expect(shown.contains("…"))
    }
}

/// The same numbers every run, so a failure can be reproduced.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
