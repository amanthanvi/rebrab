//
//  ArtworkBudgetTests.swift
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
struct ArtworkBudgetTests {
    @Test("The search and image budgets are separate rolling hours, with at least 1.1 seconds between searches")
    func budget() {
        let budget = ArtworkBudget()
        #expect(budget.beginSearch(at: 0))
        #expect(!budget.beginSearch(at: 1))
        #expect(budget.beginSearch(at: 1.1))
        for index in 2 ..< 30 { #expect(budget.beginSearch(at: Double(2 * index))) }
        #expect(budget.waitForSearch(at: 3599) == nil)
        #expect(budget.beginSearch(at: 3600))
        for index in 0 ..< 60 { #expect(budget.beginImage(at: Double(index))) }
        #expect(!budget.beginImage(at: 3599))
        #expect(budget.beginImage(at: 3600))
    }

    @Test("Any service can pause both budgets. A longer Retry-After date or interval is respected.")
    func serviceThrottle() throws {
        func response(_ status: Int, retry: String) throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: status, httpVersion: nil,
                                        headerFields: ["Retry-After": retry]))
        }
        let budget = ArtworkBudget()
        let ordinary = try response(404, retry: "999")
        #expect(!budget.rateLimited(ordinary, now: 0))
        let temporary = try response(503, retry: "10")
        #expect(budget.rateLimited(temporary, now: 10))
        #expect(budget.blockedUntil == 310)
        let busy = try response(429, retry: "750")
        #expect(budget.rateLimited(busy, now: 10))
        #expect(budget.blockedUntil == 760)
        let longer = try response(429, retry: "Thu, 01 Jan 1970 00:20:00 GMT")
        #expect(budget.rateLimited(longer, now: 10, date: Date(timeIntervalSince1970: 0)))
        #expect(budget.blockedUntil == 1210)
        #expect(!budget.beginSearch(at: 1209))
        #expect(!budget.beginImage(at: 1209))
        #expect(budget.beginSearch(at: 1210))
    }

    @Test("Oldest covers are evicted at one MiB and only 64 negative results can survive")
    func cache() throws {
        var cache = ArtworkCache()
        let queries = try (0 ..< 75).map { index in try #require(AlbumQuery(artist: "Artist", album: "Album \(index)")) }
        for query in queries.prefix(5) { cache.remember(Data(count: 256 * 1024), for: query, now: 0) }
        #expect(cache.covers.count == 4)
        #expect(cache.covers.first?.query == queries[1])
        #expect(cache.byteCount == 1024 * 1024)
        for query in queries.dropFirst(5) { cache.remember(nil, for: query, now: 0) }
        #expect(cache.misses.count == 64)
        cache.remember(nil, for: queries[0], now: 10, failed: true)
        let transient = cache.entry(for: queries[0], now: 609)
        #expect(transient?.expires == 610)
        let expired = cache.entry(for: queries[0], now: 610)
        #expect(expired == nil)
        let missing = cache.entry(for: queries[74], now: 21599)
        #expect(missing?.expires == 21600)
        let cleared = cache.entry(for: queries[74], now: 21600)
        #expect(cleared == nil)
        #expect(cache.misses.isEmpty)
        #expect(cache.covers.count == 4)
    }

    @Test("A wake while still locked must keep the lookup suspended")
    func sessionBlockers() {
        var blocked = false
        let observer = ArtworkSession { blocked = $0 }
        defer { observer.stop() }
        observer.observe(NSWorkspace.willSleepNotification)
        observer.observe(Notification.Name("com.apple.screenIsLocked"))
        observer.observe(NSWorkspace.didWakeNotification)
        #expect(blocked)
        observer.observe(Notification.Name("com.apple.screenIsUnlocked"))
        #expect(!blocked)
    }
}
