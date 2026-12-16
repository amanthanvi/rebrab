//
//  ArtworkRouteTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchNowPlaying
import Testing
@testable import Thaw

struct ArtworkRouteTests {
    private let group = "11111111-abcd-4111-8111-111111111111"
    private let release = "22222222-abcd-4222-8222-222222222222"

    private func item(_ size: Int) -> String {
        "mbid-\(release)/mbid-\(release)-37_thumb\(size).jpg"
    }

    private func cover(_ size: Int) -> String {
        "https://coverartarchive.org/release-group/\(group)/front-\(size)"
    }

    private func download(_ size: Int) -> String {
        "https://archive.org/download/\(item(size))"
    }

    private func storage(_ size: Int) -> String {
        "https://ia12.us.archive.org/8/items/\(item(size))"
    }

    private func request(_ text: String) throws -> URLRequest {
        try ArtworkRoute.request(for: #require(URL(string: text)))
    }

    @Test("Only canonical album searches and front thumbnails can start a lookup")
    func origins() throws {
        let search = try #require(AlbumQuery(artist: "Artist", album: "Album")?.searchURL)
        let lookup = ArtworkRoute.request(for: search)
        #expect(ArtworkRoute.acceptsOrigin(lookup))
        #expect(lookup.value(forHTTPHeaderField: "Accept") == "application/json")
        let id = try #require(UUID(uuidString: group))
        #expect(ArtworkRoute.imageURL(group: id, size: 1024) == nil)
        for size in [250, 500] {
            let image = try #require(ArtworkRoute.imageURL(group: id, size: size))
            #expect(image.absoluteString == cover(size))
            #expect(ArtworkRoute.acceptsOrigin(ArtworkRoute.request(for: image)))
        }

        let query = search.absoluteString
        for bad in [
            query + "&extra=1", query + "&limit=25", query + "#",
            query.replacing("limit=25", with: "limit=50"),
            query.replacing("/release-group", with: "/release"),
            query.replacing("artist%3A", with: "title%3A"),
            query.replacing("album", with: String(repeating: "a", count: 101)),
            query.replacing("album", with: ""),
            "https://musicbrainz.org/ws/2/release-group", download(250), storage(250),
            cover(250).replacing("release-group", with: "release"),
            cover(250).replacing("release-group", with: "%72elease-group"),
            cover(250).replacing("https://", with: "https://@"),
            cover(250).replacing(".org/", with: ".org.example/"),
            cover(250).replacing(group, with: group.uppercased()),
            cover(250).replacing(group, with: "invalid"), cover(1024), cover(250) + "?",
        ] {
            #expect(try !ArtworkRoute.acceptsOrigin(request(bad)), "\(bad)")
        }
    }

    @Test("Every origin uses exactly the fixed headers and an empty GET")
    func fixedRequests() throws {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0"
        let valid = try request(cover(250))
        #expect(valid.httpMethod == "GET")
        #expect(valid.timeoutInterval == 10)
        #expect(!valid.httpShouldHandleCookies)
        #expect(valid.allHTTPHeaderFields == [
            "User-Agent": "Rebrab/\(version) ( https://github.com/amanthanvi/rebrab )",
            "Accept-Language": "en",
            "Accept": "image/jpeg",
        ])
        for name in ["Cookie", "Referer", "Authorization", "X-Extra", "Accept", "User-Agent", "Accept-Language"] {
            var bad = valid
            bad.setValue("unexpected", forHTTPHeaderField: name)
            #expect(!ArtworkRoute.acceptsOrigin(bad), "\(name)")
        }
        var missing = valid
        missing.setValue(nil, forHTTPHeaderField: "Accept-Language")
        #expect(!ArtworkRoute.acceptsOrigin(missing))
        let previous = try #require(valid.url)
        let next = try request(download(250))
        for original in [valid, next] {
            var bad = original
            bad.httpMethod = "HEAD"
            #expect(!ArtworkRoute.acceptsOrigin(bad))
            #expect(!ArtworkRoute.allowsRedirect(from: previous, to: bad))
            bad = original
            bad.httpBody = Data([1])
            #expect(!ArtworkRoute.acceptsOrigin(bad))
            #expect(!ArtworkRoute.allowsRedirect(from: previous, to: bad))
            bad.httpBodyStream = InputStream(data: Data([1]))
            #expect(!ArtworkRoute.acceptsOrigin(bad))
            #expect(!ArtworkRoute.allowsRedirect(from: previous, to: bad))
        }
    }

    @Test("Every module reserves the entire archive.org domain for redirects")
    func archiveDomain() {
        for host in ["archive.org", "ARCHIVE.ORG.", "ia1.us.archive.org", "s3.us.archive.org", "a.%61rchive.org"] {
            #expect(ArtworkRoute.isArchiveHost(host))
        }
        for host in ["notarchive.org", "archive.org.example", "coverartarchive.org", ""] {
            #expect(!ArtworkRoute.isArchiveHost(host))
        }
    }

    @Test("A group can select a different release, but the thumbnail size, item and file stay pinned")
    func archiveChain() throws {
        for size in [250, 500] {
            let origin = try request(cover(size).replacing(".org/", with: ".ORG:443/"))
            let archive = try request(download(size))
            #expect(ArtworkRoute.acceptsOrigin(origin))
            #expect(ArtworkRoute.allowsRedirect(from: origin.url, to: archive))
            for host in ["ia12.us.archive.org", "DN3.CA.ARCHIVE.ORG:443"] {
                let target = try request(storage(size).replacing("ia12.us.archive.org", with: host))
                #expect(ArtworkRoute.allowsRedirect(from: archive.url, to: target))
            }
        }
        let origin = try request(cover(250))
        let archive = try request(download(250))
        let target = try request(storage(250))
        let relative = try #require(URL(string: "//archive.org/download/\(item(250))", relativeTo: origin.url))
        #expect(ArtworkRoute.allowsRedirect(from: origin.url, to: URLRequest(url: relative)))
        let other = try request(download(250).replacing("-37_", with: "-43_"))
        #expect(ArtworkRoute.allowsRedirect(from: origin.url, to: other))
        #expect(!ArtworkRoute.allowsRedirect(from: other.url, to: target))
        #expect(ArtworkRoute.allowsRedirect(from: archive.url, to: target))
        #expect(try !ArtworkRoute.allowsRedirect(from: archive.url, to: request(storage(250).replacing(release, with: group))))
        #expect(try !ArtworkRoute.allowsRedirect(from: archive.url, to: request(storage(500))))
    }

    @Test("No search redirect, skipped hop, loop or third redirect")
    func redirectOrder() throws {
        let origin = try request(cover(250))
        let archive = try request(download(250))
        let target = try request(storage(250))
        let search = try #require(AlbumQuery(artist: "Artist", album: "Album")?.searchURL)
        #expect(!ArtworkRoute.allowsRedirect(from: nil, to: archive))
        #expect(!ArtworkRoute.allowsRedirect(from: search, to: archive))
        #expect(!ArtworkRoute.allowsRedirect(from: origin.url, to: target))
        #expect(!ArtworkRoute.allowsRedirect(from: archive.url, to: archive))
        #expect(!ArtworkRoute.allowsRedirect(from: archive.url, to: origin))
        #expect(!ArtworkRoute.allowsRedirect(from: target.url, to: target))
        #expect(!ArtworkRoute.allowsRedirect(from: target.url, to: archive))
    }

    @Test("Only numbered storage hosts and the literal thumbnail paths can be followed")
    func badDestinations() throws {
        let origin = try request(cover(250))
        let archive = try request(download(250))
        let target = try request(storage(250))
        for host in [
            "s3.us.archive.org", "ia1.ca.archive.org", "dn2.us.archive.org", "ia.us.archive.org",
            "evilus.archive.org", "us.archive.org", "archive.org.evil.example", "ia1.us.archive.org.example",
        ] {
            let bad = try request(storage(250).replacing("ia12.us.archive.org", with: host))
            #expect(!ArtworkRoute.allowsRedirect(from: archive.url, to: bad), "\(host)")
        }
        for directory in ["items", "abc/items", "١/items", "1/download", "1//items"] {
            let bad = try request(storage(250).replacing("8/items", with: directory))
            #expect(!ArtworkRoute.allowsRedirect(from: archive.url, to: bad), "\(directory)")
        }
        for path in [
            item(500), item(250) + "/", item(250).replacing("-37_", with: "-٣٧_"),
            item(250).replacing("_thumb250", with: ""), item(250).replacing("250.jpg", with: "250.png"),
            item(250).replacing("mbid-\(release)/", with: "mbid-\(group)/"),
            item(250).replacing(release, with: release.uppercased()),
            "mbid-\(release)/mbid-\(release)_files.xml", "mbid-\(release)/index.json",
        ] {
            let bad = try request("https://archive.org/download/\(path)")
            #expect(!ArtworkRoute.allowsRedirect(from: origin.url, to: bad), "\(path)")
        }
        for (before, after) in [
            ("https://", "http://"), ("https://", "https://user:pass@"), (".org/", ".org:8080/"),
            (".org/", ".org:/"), (".org/", ".org./"), (".org/", ".org/%2F"),
            ("archive.org", "%61rchive.org"), ("/download/", "/%64ownload/"),
        ] {
            let bad = try request(download(250).replacing(before, with: after))
            #expect(!ArtworkRoute.allowsRedirect(from: origin.url, to: bad))
            #expect(!ArtworkRoute.allowsRedirect(from: bad.url, to: target))
        }
        for suffix in ["?", "?foo", "#", "#foo"] {
            let bad = try request(download(250) + suffix)
            #expect(!ArtworkRoute.allowsRedirect(from: origin.url, to: bad))
            #expect(!ArtworkRoute.allowsRedirect(from: bad.url, to: target))
        }
    }
}
