//
//  SearchQueryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

@Suite("Search query ranking")
struct SearchQueryTests {
    private func matches(_ query: String, in fields: [SearchFields]) -> [String] {
        SearchQuery(query).ranked(in: fields, by: { $0 }).map(\.title)
    }

    @Test("Title, alias and detail matches have a consistent order")
    func relevance() {
        let rows = [
            SearchFields("One", detail: "com.example.calendar"),
            SearchFields("Two", aliases: ["My Calendar"]),
            SearchFields("Work Calendar"),
            SearchFields("Three", aliases: ["Calendar Services"]),
            SearchFields("Calendar Notes"),
            SearchFields("Calendar"),
        ]
        #expect(matches("calendar", in: rows) == ["calendar", "calendar notes", "three", "work calendar", "two", "one"])
    }

    @Test("A tie preserves the order of the source across repeated searches")
    func ties() {
        let rows = (0 ..< 32).map { SearchFields("Item \($0)") }
        for _ in 0 ..< 8 {
            #expect(matches("ITEM", in: rows) == rows.map(\.title))
        }
    }

    @Test("Empty and pasted queries never turn into guesses")
    func literalQueries() {
        let long = String(repeating: "echo ", count: 200) + "end"
        let rows = [SearchFields(long), SearchFields(long + "ing")]
        #expect(matches("  ", in: rows).isEmpty)
        #expect(matches("echo", in: []).isEmpty)
        #expect(matches(long, in: rows) == [long, long + "ing"])
        #expect(matches(long + "x", in: rows).isEmpty)
    }

    @Test("Search handles case, accents, wide characters and composed letters")
    func spelling() {
        let rows = [SearchFields("CAFÉ"), SearchFields("Ｂａｒ"), SearchFields("音楽")]
        #expect(matches("cafe\u{301}", in: rows) == ["cafe"])
        #expect(matches("bar", in: rows) == ["bar"])
        #expect(matches("音", in: rows) == ["音楽"])
    }

    @Test("A short query needs every letter in order. A longer word can have one edit.")
    func tolerance() {
        let rows = [SearchFields("Open Settings")]
        for query in ["set", "stng", "setings", "setttings", "setxings", "settigns"] {
            #expect(matches(query, in: rows) == ["open settings"])
        }
        for query in ["sx", "tse", "sxttixgs", "xyzzy"] {
            #expect(matches(query, in: rows).isEmpty)
        }
    }

    @Test("A phrase starting at a word boundary can have one typo across all its words")
    func phraseTolerance() {
        let rows = [SearchFields("Open Settings"), SearchFields("Please Open Settings")]
        #expect(matches("open settigns", in: rows) == rows.map(\.title))
        #expect(matches("opne settigns", in: rows).isEmpty)
    }

    @Test("An abbreviation can start again at the next word")
    func laterAbbreviation() {
        let rows = [SearchFields("Backup Battery"), SearchFields("Background Tasks Run Yearly")]
        #expect(matches("btry", in: rows) == ["backup battery"])
    }

    @Test("A single typed character stays a single character after folding")
    func foldedLength() {
        #expect(SearchQuery(" ß ").length == 1)
        #expect(matches("ß", in: [SearchFields("Straße")]) == ["strasse"])
    }
}
