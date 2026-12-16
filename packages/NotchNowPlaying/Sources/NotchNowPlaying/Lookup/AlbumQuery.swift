//
//  AlbumQuery.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A MusicBrainz search and its cache key. Different credits and release types can share a search.
public nonisolated struct AlbumQuery: Hashable, Sendable {
    private static let fieldLength = 1 ... 100
    private static let origin = "https://musicbrainz.org/"
    private static let lucene = CharacterSet(charactersIn: #"+-&|!(){}[]^"~*?:\/"#)
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    let artist: String
    let album: String
    let type: String
    public let searchURL: URL

    /// Refuse empty or oversized fields. Sending a prefix would search for a different album.
    public init?(artist: String, album: String) {
        let credit = Self.fold(artist)
        let title = Self.title(album)
        self.artist = Self.words(credit)
        self.album = Self.words(title.name)
        type = title.type ?? "Album"
        // Removing a guest credit can expose an edition suffix at the end of the search title.
        let searchTitle = Self.title(Self.lead(title.name))
        guard Self.fieldLength.contains(self.artist.count), Self.fieldLength.contains(self.album.count),
              let artistField = Self.searchField(Self.lead(credit)),
              let albumField = Self.searchField(searchTitle.name) else { return nil }

        let query = "releasegroup:\"\(albumField)\" AND artist:\"\(artistField)\""
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: Self.unreserved),
              let url = URL(string: "\(Self.origin)ws/2/release-group?query=\(encoded)&limit=25&fmt=json") else { return nil }
        searchURL = url
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.artist == rhs.artist && lhs.album == rhs.album && lhs.type == rhs.type
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(artist)
        hasher.combine(album)
        hasher.combine(type)
    }

    /// Accept only requests this search would produce. Rebuilding also checks escaping, field
    /// lengths, query parameter order and the absence of any extra parameters or fragment.
    public static func acceptsSearch(_ url: URL) -> Bool {
        let authority = #/https://musicbrainz\.org(?::443)?//#.ignoresCase()
        let expression = #/query=releasegroup:"((?:\\.|[^"\\])+)" AND artist:"((?:\\.|[^"\\])+)"&limit=25&fmt=json/#
        guard let prefix = url.absoluteString.prefixMatch(of: authority),
              let fields = url.query(percentEncoded: false)?.wholeMatch(of: expression),
              let query = Self(artist: unescaped(fields.2), album: unescaped(fields.1)) else { return false }
        return url.absoluteString[prefix.range.upperBound...] == query.searchURL.absoluteString.dropFirst(origin.count)
    }

    private static func unescaped(_ field: Substring) -> String {
        String(field).replacing(#/\\(.)/#) { String($0.1) }
    }

    private static func lead(_ value: String) -> String {
        let guests = #/(?:^| )[(\[]?(?:feat|ft) .+$/#
        guard let marker = value.firstMatch(of: guests) else { return value }
        return String(value[..<marker.range.lowerBound])
    }

    private static func searchField(_ field: String) -> String? {
        // Retain Lucene operators as literals in the search, including each half of && and ||.
        guard fieldLength.contains(field.count), !words(field).isEmpty else { return nil }
        var escaped = ""
        for scalar in field.unicodeScalars {
            if lucene.contains(scalar) { escaped.append("\\") }
            escaped.unicodeScalars.append(scalar)
        }
        return escaped
    }

    static func fold(_ value: String) -> String {
        let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return words(folded, preserving: lucene.union(CharacterSet(charactersIn: "–—")))
    }

    static func words(_ value: String, preserving literals: CharacterSet = []) -> String {
        let separators = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
            .union(.controlCharacters).subtracting(literals)
        return value.unicodeScalars.split(whereSeparator: separators.contains).map(String.init).joined(separator: " ")
    }

    static func title(_ value: String) -> (name: String, type: String?) {
        var name = fold(value)[...]
        var type: String?
        let suffix = #/
        (?:^|\s)
        (?:
            [-–—]\s(single|ep)
          | (?:[-–—]\s)?[(\[]?
            (?:
                (?:[0-9]{4}\s)?remaster(?:ed)?(?:\s[0-9]{4})?
              | (?:[0-9]{1,3}(?:st|nd|rd|th)\s)?anniversary\sedition
              | (?:deluxe|expanded)\sedition
            )[)\]]?
        )$
        /#
        // Every recognized suffix fits within one field. Repeated suffixes in a long response
        // should never cause us to scan the entire string again.
        while let match = name.suffix(fieldLength.upperBound).firstMatch(of: suffix) {
            if let qualifier = match.1 {
                guard type == nil else { return ("", nil) }
                type = qualifier == "single" ? "Single" : "EP"
            }
            name = name[..<match.range.lowerBound]
        }
        return (String(name), type)
    }
}
