//
//  ThawBarCallSiteScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// #446 items 1 and 6, pinned where no headless test can reach them: the arguments the Bar's views pass. A SwiftUI `onChange` and
/// a `ScrollViewReader` don't run in a headless test (`DrawingAvailability`), so nothing else goes red if the call site passes a
/// constant show number (a shortcut reopen on an unchanged listing then has no highlight and dead arrows) or no highlighted tile
/// (the scroll anchor then looks at Hidden's last tile on a screen-wide bar, away from the highlight). Each pin is a source scan
/// of the one call, like `ZenDeputyStandDownTests.producersReadTheHoldOff`. A drawing test of the two-part listing (#446 item 5)
/// supersedes them.
@Suite("The Bar's views pass the show number and the highlighted tile")
struct ThawBarCallSiteScanTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The file with every run of whitespace made one space, so a reformatted call still reads the same.
    private static func source(_ path: String) throws -> String {
        let text = try String(contentsOf: root.appending(path: path), encoding: .utf8)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    /// The text from the one occurrence of `start` up to the first `end` after it.
    private static func span(_ text: String, from start: String, to end: String) throws -> String {
        try #require(occurrences(of: start, in: text) == 1, "\(start) occurs once")
        let from = try #require(text.range(of: start))
        let rest = text[from.upperBound...]
        let upTo = try #require(rest.range(of: end), "\(end) follows \(start)")
        return String(text[from.lowerBound ..< upTo.upperBound])
    }

    @Test("The content view gives the keyboard bridge the number of this show")
    func contentViewPassesThePresentation() throws {
        let text = try Self.source("Thaw/Panels/ThawBar/ThawBarContentView.swift")
        let call = try Self.span(text, from: ".thawBarKeyboardBridge(", to: ") {")
        #expect(Self.occurrences(of: "presentation: appState.navigationState.thawBarPresentationID", in: call) == 1)
    }

    @Test("The bridge puts that number in the layout key it watches")
    func bridgeKeysOnThePresentation() throws {
        let text = try Self.source("Thaw/Panels/ThawBar/ThawBarKeyboardFocus+View.swift")
        let key = try Self.span(text, from: "let layoutKey = ThawBarKeyboardLayoutKey(", to: "return self")
        #expect(Self.occurrences(of: "presentation: presentation", in: key) == 1)
        #expect(Self.occurrences(of: ".onChange(of: layoutKey, initial: true)", in: text) == 1, "update runs on a change of that key")
    }

    @Test("The scroll anchor is told which tile the keyboard highlights")
    func anchorIsToldTheHighlight() throws {
        let text = try Self.source("Thaw/Panels/ThawBar/ThawBarListingView.swift")
        let anchor = try Self.span(text, from: "private func anchorIfReady(", to: "case nil: break")
        #expect(Self.occurrences(of: "focusedID: scrollKey.targetID", in: anchor) == 1)
        #expect(Self.occurrences(of: "case let .focused(id): proxy.scrollTo(id)", in: anchor) == 1, "the highlight is scrolled to")
    }
}
