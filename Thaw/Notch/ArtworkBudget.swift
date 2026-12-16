//
//  ArtworkBudget.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchNowPlaying

/// Budget survives module restarts but contains no player, search or track data.
@MainActor
final class ArtworkBudget {
    private var searches: [TimeInterval] = []
    private var images: [TimeInterval] = []
    private(set) var blockedUntil: TimeInterval = 0

    func waitForSearch(at now: TimeInterval) -> TimeInterval? {
        guard now >= blockedUntil else { return nil }
        searches.removeAll { now - $0 >= 3600 }
        guard searches.count < 30 else { return nil }
        return max(0, (searches.last ?? -2) + 1.1 - now)
    }

    func beginSearch(at now: TimeInterval) -> Bool {
        guard waitForSearch(at: now) == 0 else { return false }
        searches.append(now)
        return true
    }

    func beginImage(at now: TimeInterval) -> Bool {
        guard now >= blockedUntil else { return false }
        images.removeAll { now - $0 >= 3600 }
        guard images.count < 60 else { return false }
        images.append(now)
        return true
    }

    func rateLimited(_ response: HTTPURLResponse, now: TimeInterval, date: Date = Date()) -> Bool {
        guard response.statusCode == 429 || response.statusCode == 503 else { return false }
        let retry = response.value(forHTTPHeaderField: "Retry-After").flatMap { value -> TimeInterval? in
            if let seconds = UInt32(value) { return Double(seconds) }
            let http = DateFormatter()
            http.locale = Locale(identifier: "en_US_POSIX")
            http.timeZone = TimeZone(secondsFromGMT: 0)
            http.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
            return http.date(from: value)?.timeIntervalSince(date)
        }
        blockedUntil = max(blockedUntil, now + max(retry ?? 0, 300))
        return true
    }
}

/// Only encoded thumbnails are cached. A miss has an expiry and no result payload.
struct ArtworkCache {
    struct Entry {
        let query: AlbumQuery
        let bytes: Data?
        let expires: TimeInterval
    }

    private(set) var covers: [Entry] = []
    private(set) var misses: [Entry] = []
    private(set) var byteCount = 0

    mutating func entry(for query: AlbumQuery, now: TimeInterval) -> Entry? {
        misses.removeAll { now >= $0.expires }
        return covers.first { $0.query == query } ?? misses.first { $0.query == query }
    }

    mutating func remember(_ bytes: Data?, for query: AlbumQuery, now: TimeInterval, failed: Bool = false) {
        if let previous = covers.firstIndex(where: { $0.query == query }) {
            byteCount -= covers.remove(at: previous).bytes?.count ?? 0
        }
        misses.removeAll { $0.query == query || now >= $0.expires }
        guard let bytes, !bytes.isEmpty, bytes.count <= 256 * 1024 else {
            if misses.count == 64 { misses.removeFirst() }
            misses.append(Entry(query: query, bytes: nil, expires: now + (failed ? 600 : 21600)))
            return
        }
        while byteCount + bytes.count > 1024 * 1024 || covers.count >= 64 {
            byteCount -= covers.removeFirst().bytes?.count ?? 0
        }
        byteCount += bytes.count
        covers.append(Entry(query: query, bytes: bytes, expires: .infinity))
    }
}
