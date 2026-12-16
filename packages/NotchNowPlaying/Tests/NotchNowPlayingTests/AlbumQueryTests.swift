//
//  AlbumQueryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchNowPlaying
import Testing

@Suite("MusicBrainz album queries")
struct AlbumQueryTests {
    private let first = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
    private let second = "11111111-2222-4333-8444-555555555555"

    @Test func searchSendsOnlyTheNormalizedAlbumAndArtist() throws {
        let query = try #require(AlbumQuery(artist: "  Ártist\nfeat. Guest ", album: "Álbum (Deluxe Edition) - EP"))
        #expect(query.searchURL.absoluteString == "https://musicbrainz.org/ws/2/release-group?query=releasegroup%3A%22album%22%20AND%20artist%3A%22artist%22&limit=25&fmt=json")
        #expect(AlbumQuery.acceptsSearch(query.searchURL))
    }

    @Test func allLuceneOperatorsRoundTripThroughAFormDecoder() throws {
        let syntax = #"+ - && || ! ( ) { } [ ] ^ " ~ * ? : \ /"#
        let query = try #require(AlbumQuery(artist: "砂 \(syntax) a", album: "b \(syntax) c"))
        let escaped = #"\+ \- \&\& \|\| \! \( \) \{ \} \[ \] \^ \" \~ \* \? \: \\ \/"#
        let raw = try #require(query.searchURL.query())
        let field = try #require(raw.split(separator: "&").first)
        #expect(field.wholeMatch(of: #/query=(?:[A-Za-z0-9_.~-]|%[A-F0-9]{2})+/#) != nil)
        let decoded = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        #expect(decoded == "query=releasegroup:\"b \(escaped) c\" AND artist:\"砂 \(escaped) a\"&limit=25&fmt=json")
        #expect(AlbumQuery.acceptsSearch(query.searchURL))
    }

    @Test func blankOrOversizedMetadataCannotMakeAQuery() {
        for invalid in ["", "\t\n", " ... ", "feat. Guest", String(repeating: "a", count: 101)] {
            #expect(AlbumQuery(artist: invalid, album: "Album") == nil)
            #expect(AlbumQuery(artist: "Artist", album: invalid) == nil)
        }
        let limit = String(repeating: "砂", count: 100)
        #expect(AlbumQuery(artist: limit, album: limit) != nil)
        #expect(AlbumQuery(artist: "Artist ft. " + limit, album: "Album") == nil)
    }

    @Test func gateAcceptsOnlyCanonicalSearchRequests() throws {
        let url = try #require(AlbumQuery(artist: "Artist", album: "Album")?.searchURL.absoluteString)
        for authority in ["MUSICBRAINZ.org", "musicbrainz.org:443"] {
            let valid = try #require(URL(string: url.replacingOccurrences(of: "musicbrainz.org", with: authority)))
            #expect(AlbumQuery.acceptsSearch(valid))
        }
        for (original, replacement) in [
            ("https", "http"), ("musicbrainz.org", "musicbrainz.org:80"), ("musicbrainz.org", "user@musicbrainz.org"),
            (".org", ".org.example"), (".org", "%2Eorg"), ("ws/2", "ws/3"), ("ws/2", "WS/2"),
            ("album", "ALBUM"), ("album", "%61lbum"), ("album", ""), ("album", "%22%20OR%20%22"),
            ("album", "a%2Bb"), ("album", "a%5Cxb"), ("album", String(repeating: "b", count: 101)),
            ("25", "26"), ("25", "25&limit=25"), ("json", "json&extra=y"), ("json", "json&"),
            ("json", "json#"), ("%20", "+"), ("json", "xml"), ("AND", "OR"),
        ] {
            let invalid = try #require(URL(string: url.replacingOccurrences(of: original, with: replacement)))
            #expect(!AlbumQuery.acceptsSearch(invalid))
        }
    }

    @Test func guestAndTypeSurviveInTheCacheKey() throws {
        let plain = try #require(AlbumQuery(artist: "Artist", album: "Two Words"))
        let same = try #require(AlbumQuery(artist: "ARTÍST", album: "Two, \t  Words (2024 Remaster)"))
        #expect(Set([plain, same]).count == 1)
        let variants = try [
            ("Artist feat. Guest", "Two Words"), ("Artist feat. Other", "Two Words"),
            ("Artist", "Two Words (ft. Guest)"), ("Artist", "Two Words - EP"), ("Artist", "Two Words - Single"),
        ].map { artist, album in try #require(AlbumQuery(artist: artist, album: album)) }
        #expect(variants.allSatisfy { $0.searchURL == plain.searchURL })
        #expect(Set([plain] + variants).count == 6)
    }

    @Test func cleanedFieldsRoundTripWhenPunctuationMeetsAQualifier() throws {
        let plain = try #require(AlbumQuery(artist: "Artist", album: "Album"))
        for (artist, title) in [
            ("Artist feat.Guest", "Album, Deluxe Edition."),
            ("Artist, ft. Guest", "Album (Deluxe Edition) feat. Guest"),
            ("Artist", "Album - EP (Remastered)"),
            ("Artist", "Album (Deluxe Edition) (Expanded Edition)"),
        ] {
            let query = try #require(AlbumQuery(artist: artist, album: title))
            #expect(query.searchURL == plain.searchURL)
            #expect(AlbumQuery.acceptsSearch(query.searchURL))
        }
        #expect(AlbumQuery(artist: "Artist", album: "Album - Single - EP") == nil)
    }

    @Test func joinsCreditNamesInOrderAndIgnoresScore() throws {
        let query = try #require(AlbumQuery(artist: "One & Twó", album: "Album"))
        let joined = #"[{"name":"One","joinphrase":" & "},{"name":"Two","artist":{"name":"Other"}}]"#
        for score in ["0", #""100""#] {
            let result = group(credit: joined, score: score)
            #expect(query.match(page([result, group(id: second)])) == UUID(uuidString: first))
        }
        #expect(query.match(page([group(credit: #"[{"name":"One"}]"#)])) == nil)
        #expect(query.match(page([group(credit: #"[{"name":"Two & One"}]"#)])) == nil)
    }

    @Test func soloAndGuestCreditsNeverMatchEachOther() throws {
        let solo = try #require(AlbumQuery(artist: "Artist", album: "Album"))
        let guest = try #require(AlbumQuery(artist: "Artist feat. Guest", album: "Album"))
        let joint = group(credit: #"[{"name":"Artist","joinphrase":" feat. "},{"name":"Guest"}]"#)
        #expect(solo.match(page([joint])) == nil)
        #expect(guest.match(page([group()])) == nil)
        #expect(guest.match(page([joint])) == UUID(uuidString: first))
    }

    @Test func onlyExplicitEditionSuffixesAreDropped() throws {
        let query = try #require(AlbumQuery(artist: "Artist", album: "Album"))
        for suffix in [
            "Remaster", "Remastered", "Remastered 2020", "2019 Remaster", "Anniversary Edition",
            "20th Anniversary Edition", "Deluxe Edition", "Expanded Edition",
        ] {
            let edition = "Álbum (\(suffix))"
            #expect(AlbumQuery(artist: "Artist", album: edition) == query)
            #expect(query.match(page([group(title: edition)])) == UUID(uuidString: first))
        }
        for suffix in ["Live", "Acoustic", "Instrumental", "Demo", "Remix", "Bonus", "Super Deluxe Edition"] {
            let variant = "Album (\(suffix))"
            #expect(AlbumQuery(artist: "Artist", album: variant) != query)
            #expect(query.match(page([group(title: variant)])) == nil)
        }
    }

    @Test func singleAndEPRequireTheCorrespondingExplicitSuffix() throws {
        for (title, required) in [("Album", "Album"), ("Album - Single", "Single"), ("Album - EP", "EP")] {
            let query = try #require(AlbumQuery(artist: "Artist", album: title))
            for type in ["Album", "Single", "EP", "Broadcast", "Other"] {
                let match = query.match(page([group(type: type)]))
                #expect(match == (type == required ? UUID(uuidString: first) : nil))
            }
        }
        let literal = try #require(AlbumQuery(artist: "Artist", album: "Album Single"))
        #expect(literal.match(page([group(type: "Single")])) == nil)
    }

    @Test func aLiteralTypeSuffixCannotContradictTheReleaseType() throws {
        let album = try #require(AlbumQuery(artist: "Artist", album: "Album"))
        let single = try #require(AlbumQuery(artist: "Artist", album: "Album - Single"))
        #expect(album.match(page([group(title: "Album - EP")])) == nil)
        #expect(single.match(page([group(title: "Album - EP", type: "Single")])) == nil)
        #expect(single.match(page([group(title: "Album - Single", type: "Single")])) == UUID(uuidString: first))
    }

    @Test func everyTypeAndEditionCountsTowardAmbiguity() throws {
        let query = try #require(AlbumQuery(artist: "Artist", album: "Album"))
        for other in [
            group(id: second), group(id: second, title: "Album (Deluxe Edition)"),
            group(id: second, type: "Single"), group(id: second, type: "EP"),
            group(id: second, type: "Other"), group(id: second, secondary: ["Live"]),
        ] {
            #expect(query.match(page([group(), other])) == nil)
            #expect(query.match(page([other, group()])) == nil)
        }
        #expect(query.match(page([group(), group()])) == UUID(uuidString: first))
        #expect(query.match(page([group(secondary: [])])) == UUID(uuidString: first))
        for type in ["Live", "Compilation", "Soundtrack", "Remix", "Unknown"] {
            #expect(query.match(page([group(secondary: [type])])) == nil)
        }
    }

    @Test func malformedOrPartialResultsCannotEstablishUniqueness() throws {
        let query = try #require(AlbumQuery(artist: "Artist", album: "Album"))
        let full = [group()] + Array(repeating: group(id: second, title: "Other"), count: 24)
        #expect(query.match(page(full)) == UUID(uuidString: first))
        for data in [
            Data(), Data("{}".utf8), page([]), page(full, count: 26), page(full + [group(id: second, title: "Other")]),
            page([group()], count: 0), page([group()], count: 2), page([group()], offset: 1),
            page([group(), "{}"]), page([group(id: "not-a-uuid")]), page([group(credit: "[]")]),
            page([group(), group(id: second, credit: "[]")]),
            page([group(credit: #"[{"name":"","joinphrase":"Artist"}]"#)]),
            Data(#"{"release-groups":[\#(group())]}"#.utf8),
        ] {
            #expect(query.match(data) == nil)
        }
    }

    private func group(
        id: String? = nil,
        title: String = "Album",
        type: String = "Album",
        secondary: [String]? = nil,
        credit: String = #"[{"name":"Artist"}]"#,
        score: String = "100"
    ) -> String {
        let details = secondary.map { #","secondary-types":\#($0)"# } ?? ""
        return """
        {"id":"\(id ?? first)","title":"\(title)","primary-type":"\(type)","artist-credit":\(credit),"score":\(score)\(details)}
        """
    }

    private func page(_ groups: [String], count: Int? = nil, offset: Int = 0) -> Data {
        Data("""
        {"count":\(count ?? groups.count),"offset":\(offset),"release-groups":[\(groups.joined(separator: ","))]}
        """.utf8)
    }
}
