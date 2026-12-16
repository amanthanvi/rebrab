//
//  ArtworkLookupTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import NotchNowPlaying
import Testing
@testable import Thaw

@MainActor
private final class CoverFixture {
    let suite = "ArtworkLookupTests.\(UUID().uuidString)"
    let player = "org.example.Player"
    let now = ProcessInfo.processInfo.systemUptime
    let budget = ArtworkBudget()
    lazy var store = UserDefaults(suiteName: suite)!
    var current: ArtworkLookup.Track? = .init(revision: 1, player: "org.example.Player", artist: "Artist", album: "Album")
    var visible = true
    var unlocked = true
    var gate: (() -> Void)?
    var delay: Duration = .zero
    var invalidate: (@MainActor () -> Void)?
    var calls: [URL] = []
    var shown: [(NSImage?, UInt64)] = []
    var status = 200
    var invalid = false
    var missOn: String?
    var lease: NotchNetworkAccess.ArtworkPermit?

    private lazy var client = ArtworkClient(budget: budget, fetch: { [unowned self] permission in
        let url = permission.origin
        calls.append(url)
        lease = permission
        let search = url.host == "musicbrainz.org"
        let mime = search ? "application/json" : "image/jpeg"
        var responder = url
        var result = status
        if let host = missOn, url.lastPathComponent == "front-250" {
            responder = URL(string: "https://\(host)/")!
            result = 404
        }
        if delay > .zero { try await Task.sleep(for: delay) }
        if let invalidate {
            self.invalidate = nil
            invalidate()
        }
        let data = try (search ? Self.match : Self.image(type: invalid ? .png : .jpeg))
        let response = HTTPURLResponse(url: responder, statusCode: result, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime])!
        return (data, response)
    }, wait: { _ in try Task.checkCancellation() })

    lazy var lookup = ArtworkLookup(store: store, client: client, input: .init(
        track: { [unowned self] in current },
        isVisible: { [unowned self] in visible },
        unlocked: { [unowned self] in unlocked },
        show: { [unowned self] in shown.append(($0, $1)) }
    ))

    static let match = Data("""
    {"count":1,"release-groups":[{"id":"11111111-1111-4111-8111-111111111111","title":"Album",
    "primary-type":"Album","artist-credit":[{"name":"Artist"}]}]}
    """.utf8)

    static func image(type: NSBitmapImageRep.FileType, width: Int = 48) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 48,
                                                   bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try #require(bitmap.bitmapData)
        memset(bytes, 145, bitmap.bytesPerRow * bitmap.pixelsHigh)
        return try #require(bitmap.representation(using: type, properties: [:]))
    }

    func allow() {
        store.set(true, forKey: ArtworkConsent.lookupKey)
        NotchNetworkAccess.setAllowed(true, for: ArtworkConsent.module, store: store)
        ArtworkConsent.set(true, for: player, in: store)
    }

    func finish() {
        lookup.stop()
        store.removePersistentDomain(forName: suite)
    }
}

@MainActor
struct ArtworkLookupTests {
    @Test("A visible track waits for consent. Cached art stays local, and disabling lookup removes it.")
    func lookupAndClear() async throws {
        let fixture = CoverFixture()
        defer { fixture.finish() }
        let lookup = fixture.lookup
        lookup.start()
        #expect(lookup.task == nil)
        #expect(lookup.seen.isEmpty)
        fixture.allow()
        lookup.consentChanged()
        await lookup.task?.value
        #expect(fixture.calls.map(\.host) == ["musicbrainz.org", "coverartarchive.org"])
        #expect(fixture.shown.last?.0?.size == NSSize(width: 48, height: 48))
        #expect(lookup.cache.covers.count == 1)
        #expect(lookup.cache.byteCount > 0)
        fixture.current = .init(revision: 2, player: fixture.player, artist: "Artist", album: "Album")
        lookup.update()
        await lookup.task?.value
        #expect(fixture.calls.count == 2, "a second song on the same album uses the cached thumbnail")
        #expect(fixture.shown.last?.1 == 2)
        #expect(fixture.shown.last?.0 != nil)
        let other = try #require(UserDefaults(suiteName: fixture.suite))
        ArtworkConsent.set(false, for: fixture.player, in: other)
        for _ in 0 ..< 150 where !lookup.selected.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(lookup.selected.isEmpty)
        #expect(fixture.shown.last?.0 == nil)
        #expect(lookup.cache.covers.isEmpty)
        #expect(lookup.cache.misses.isEmpty)
    }

    @Test("Only an archive storage miss can request the larger thumbnail")
    func imageMiss() async {
        for host in ["coverartarchive.org", "archive.org", "ia100.us.archive.org"] {
            let fixture = CoverFixture()
            defer { fixture.finish() }
            fixture.missOn = host
            fixture.allow()
            fixture.lookup.start()
            await fixture.lookup.task?.value
            let names = fixture.calls.dropFirst().map(\.lastPathComponent)
            if host == "coverartarchive.org" {
                #expect(names == ["front-250"])
                #expect(fixture.shown.isEmpty)
                #expect(fixture.lookup.cache.misses.count == 1)
            } else {
                #expect(names == ["front-250", "front-500"])
                #expect(fixture.shown.last?.0 != nil)
            }
        }
    }

    @Test("A switch change, skip, missing surface, session lock or stop after search cannot start an image request")
    func retireSearch() async {
        for reason in 0 ..< 9 {
            let fixture = CoverFixture()
            defer { fixture.finish() }
            fixture.allow()
            let lookup = fixture.lookup
            fixture.invalidate = {
                switch reason {
                case 0: fixture.store.set(false, forKey: ArtworkConsent.lookupKey)
                case 1: ArtworkConsent.set(false, for: fixture.player, in: fixture.store)
                case 2: NotchNetworkAccess.setAllowed(false, for: ArtworkConsent.module, store: fixture.store)
                case 3: fixture.visible = false
                case 4: fixture.unlocked = false
                case 5: fixture.current = nil
                case 6: lookup.setSuspended(true)
                case 7: lookup.stop()
                default: fixture.current = .init(revision: 2, player: fixture.player, artist: "B", album: "Else")
                }
            }
            lookup.start()
            await lookup.task?.value
            #expect(fixture.calls.count == 1)
            #expect(!fixture.shown.contains { $0.0 != nil })
            #expect(lookup.cache.covers.isEmpty)
            #expect(lookup.cache.misses.isEmpty)
        }
    }

    @Test("A paused or hidden track is never sent to the catalogue twice")
    func interruptedSearch() async {
        let fixture = CoverFixture()
        defer { fixture.finish() }
        fixture.allow()
        let lookup = fixture.lookup
        fixture.invalidate = {
            fixture.visible = false
            lookup.update()
        }
        lookup.start()
        await lookup.task?.value
        #expect(fixture.calls.count == 1)
        fixture.visible = true
        lookup.update()
        await lookup.task?.value
        #expect(fixture.calls.count == 1)
        #expect(lookup.cache.covers.isEmpty)
        #expect(lookup.cache.misses.isEmpty)
        #expect(!fixture.shown.contains { $0.0 != nil })
    }

    @Test("A hidden surface during grace does not use up the track’s one search")
    func interruptedGrace() async {
        let fixture = CoverFixture()
        defer { fixture.finish() }
        fixture.allow()
        let lookup = fixture.lookup
        lookup.start()
        fixture.visible = false
        lookup.update()
        #expect(fixture.calls.isEmpty)
        fixture.visible = true
        lookup.update()
        await lookup.task?.value
        #expect(fixture.calls.count == 2)
        #expect(fixture.shown.last?.0 != nil)
    }

    @Test("Stale image bytes are discarded before caching or display")
    func retireImage() async {
        let fixture = CoverFixture()
        defer { fixture.finish() }
        fixture.allow()
        fixture.invalidate = {
            fixture.invalidate = {
                fixture.current = nil
                fixture.lookup.update()
            }
        }
        fixture.lookup.start()
        await fixture.lookup.task?.value
        #expect(fixture.calls.count == 2)
        #expect(fixture.lookup.cache.covers.isEmpty)
        #expect(!fixture.shown.contains { $0.0 != nil })
    }

    @Test("A blocked or empty session has no timer and makes no request. Showing the player again can resume.")
    func displayAndSession() async {
        let fixture = CoverFixture()
        defer { fixture.finish() }
        fixture.visible = false
        fixture.allow()
        let lookup = fixture.lookup
        lookup.start()
        #expect(lookup.task == nil)
        fixture.visible = true
        fixture.unlocked = false
        lookup.update()
        #expect(lookup.task == nil)
        fixture.unlocked = true
        lookup.setSuspended(true)
        #expect(lookup.task == nil)
        lookup.setSuspended(false)
        await lookup.task?.value
        #expect(fixture.calls.count == 2)
        #expect(fixture.shown.last?.0 != nil)
        lookup.setSuspended(true)
        #expect(fixture.shown.last?.0 == nil)
        lookup.stop()
        #expect(lookup.cache.byteCount == 0)
    }

    @Test("A slow response is cancelled and the temporary failure is cached")
    func deadline() async {
        let fixture = CoverFixture()
        defer { fixture.finish() }
        fixture.allow()
        fixture.delay = .seconds(2)
        fixture.lookup.deadline = .milliseconds(40)
        fixture.lookup.start()
        await fixture.lookup.task?.value
        #expect(fixture.calls.count == 1)
        #expect(fixture.lookup.cache.misses.count == 1)
        #expect(fixture.lookup.cache.covers.isEmpty)
        #expect(fixture.shown.isEmpty)
    }

    @Test("A MIME type cannot turn PNG data, oversized images or corrupt data into a JPEG thumbnail")
    func boundedDecode() async throws {
        let fixture = CoverFixture()
        defer { fixture.finish() }
        fixture.invalid = true
        fixture.allow()
        fixture.lookup.start()
        await fixture.lookup.task?.value
        #expect(fixture.calls.count == 2)
        #expect(fixture.shown.isEmpty)
        #expect(fixture.lookup.cache.misses.count == 1)
        let wide = try CoverFixture.image(type: .jpeg, width: 501)
        #expect(ArtworkThumbnail(wide) == nil)
        #expect(ArtworkThumbnail(Data(count: 256 * 1024 + 1)) == nil)
        #expect(ArtworkThumbnail(Data([0xFF, 0xD8])) == nil)
    }

    @Test("A rate-limited search makes no image request")
    func throttledSearch() async {
        let fixture = CoverFixture()
        defer { fixture.finish() }
        fixture.status = 503
        fixture.allow()
        fixture.lookup.start()
        await fixture.lookup.task?.value
        #expect(fixture.calls.count == 1)
        #expect(fixture.budget.blockedUntil >= fixture.now + 300)
        #expect(fixture.shown.isEmpty)
    }
}
