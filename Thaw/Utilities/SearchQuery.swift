//
//  SearchQuery.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Searchable text lives as long as its source row. The original spelling stays with the row for display.
nonisolated struct SearchFields: Hashable {
    let title: String
    let aliases: [String]
    /// A command's invisible synonyms require a word or a substantial literal match.
    let keywords: [String]
    let detail: String?

    init(_ title: String, aliases: [String] = [], keywords: [String] = [], detail: String? = nil) {
        self.title = title.searchFolded
        self.aliases = aliases.map(\.searchFolded)
        self.keywords = keywords.map(\.searchFolded)
        self.detail = detail?.searchFolded
    }
}

private nonisolated extension String {
    var searchFolded: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// The same ranking for menu bar items, commands and settings. An exact title wins even when a
/// longer name or an alias with the same prefix comes first in the list.
nonisolated struct SearchQuery {
    private enum Rank: Int {
        case exact, titlePrefix, aliasPrefix, titleMatch, aliasMatch, abbreviation, typo, detail
    }

    private let text: String
    private let letters: [Character]
    let length: Int

    init(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        length = trimmed.count
        text = trimmed.searchFolded
        letters = length <= 32 ? Array(text.filter { !$0.isWhitespace }) : []
    }

    /// Swift's stable sort preserves menu bar order, catalog order or settings order within each rank.
    func ranked<Row>(in rows: [Row], by fields: (Row) -> SearchFields) -> [Row] {
        guard !text.isEmpty else { return [] }
        return rows.compactMap { row in
            rank(fields(row)).map { (row: row, rank: $0) }
        }
        .sorted { $0.rank.rawValue < $1.rank.rawValue }
        .map(\.row)
    }

    private func rank(_ fields: SearchFields) -> Rank? {
        if fields.title == text { return .exact }
        if fields.title.hasPrefix(text) { return .titlePrefix }
        if fields.aliases.contains(where: { $0.hasPrefix(text) }) { return .aliasPrefix }
        if fields.title.contains(text) { return .titleMatch }
        if fields.aliases.contains(where: { $0.contains(text) }) { return .aliasMatch }
        // A short prefix of "calm" should never put Toggle Zen Mode ahead of Calendar.
        if fields.keywords.contains(where: { $0 == text || (length >= 4 && $0.contains(text)) }) { return .aliasMatch }
        // A long pasted query is a literal search. Short queries never guess a missing letter.
        if (2 ... 32).contains(length) {
            if isAbbreviation(of: fields.title) || fields.aliases.contains(where: isAbbreviation) { return .abbreviation }
            if length >= 4, hasTypo(in: fields.title) || fields.aliases.contains(where: hasTypo) { return .typo }
        }
        // A bundle identifier or explanatory paragraph is a last resort. Never guess from it.
        if length >= 4, fields.detail?.contains(text) == true { return .detail }
        return nil
    }

    /// Letters in order, e.g. "btry" in "Battery". Limit gaps so unrelated words in a long name don't match.
    private func isAbbreviation(of field: String) -> Bool {
        guard let first = letters.first else { return false }
        var rest = field[...]
        // Try each possible start. The entire abbreviation must fit within twice its length.
        starts: while let index = rest.firstIndex(of: first) {
            rest = rest[rest.index(after: index)...]
            var window = rest.prefix(letters.count * 2 - 1)
            for letter in letters.dropFirst() {
                guard let match = window.firstIndex(of: letter) else { continue starts }
                window = window[window.index(after: match)...]
            }
            return true
        }
        return false
    }

    /// Allow one edit across the whole phrase, starting at any word boundary.
    private func hasTypo(in field: String) -> Bool {
        field.split(whereSeparator: \.isWhitespace).contains { word in
            var typed = text[...]
            var name = field[word.startIndex...]
            while let first = typed.first, name.first == first {
                typed.removeFirst()
                name.removeFirst()
            }
            guard let letter = typed.popFirst() else { return true }
            if name.hasPrefix(typed) { return true }
            guard let actual = name.popFirst() else { return false }
            if name.hasPrefix(typed) { return true }
            if actual == typed.first, name.first == letter, name.dropFirst().hasPrefix(typed.dropFirst()) { return true }
            return false
        }
    }
}
