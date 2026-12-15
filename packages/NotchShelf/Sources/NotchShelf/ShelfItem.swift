//
//  ShelfItem.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// One file on the shelf.
///
/// A file dropped from disk is kept as a bookmark to the original, never a copy, so Rebrab never
/// moves or deletes it. A file an app offered only as a promise was written into Rebrab's own shelf
/// folder; that copy is Rebrab's, and goes when the item does (ADR 0016 §3).
public struct ShelfItem: Codable, Hashable, Identifiable, Sendable {
    public enum Source: Codable, Hashable, Sendable {
        /// A bookmark to the user's file. `scoped` says whether it was made with a security scope.
        case bookmark(Data, scoped: Bool)
        /// A promised file written into the shelf folder, by its path relative to that folder.
        case stored(String)
    }

    public var id: UUID
    public var name: String
    public var addedAt: Date
    public var source: Source
    /// A stored copy's SHA-256, in hex, so the same file promised again refreshes this item
    /// instead of adding another. Nil for bookmarks, and for copies stored before it was kept.
    public var contentHash: String?

    public init(id: UUID = UUID(), name: String, addedAt: Date, source: Source, contentHash: String? = nil) {
        self.id = id
        self.name = name
        self.addedAt = addedAt
        self.source = source
        self.contentHash = contentHash
    }

    /// Whether the shelf owns the file itself, a promised copy, rather than a bookmark to the user's.
    public var isOwnedCopy: Bool {
        if case .stored = source { return true }
        return false
    }
}

/// How long a file stays on the shelf (NS-SHELF-004). Stored by raw value; never rename one.
public enum ShelfRetention: String, CaseIterable, Codable, Sendable {
    case hour
    case day
    case week
    case month

    /// A day, as Bartender's and NotchDrop's shelves keep files.
    public static let `default` = ShelfRetention.day

    public var duration: TimeInterval {
        switch self {
        case .hour: 3600
        case .day: 86400
        case .week: 7 * 86400
        case .month: 30 * 86400
        }
    }
}

/// The shelf's list, newest last, and its rules: at most six files, each kept for the retention
/// period. Pure: every change returns the items it dropped, so the caller can delete what the
/// shelf owned of them.
public struct ShelfContents: Codable, Equatable, Sendable {
    /// Bartender's and NotchDrop's limit (NS-SHELF-003).
    public static let capacity = 6

    public private(set) var items: [ShelfItem] = []

    public init(items: [ShelfItem] = []) {
        self.items = Array(items.suffix(Self.capacity))
    }

    /// Adds an item at the end. A full shelf lets its oldest item go; that item is returned.
    @discardableResult
    public mutating func add(_ item: ShelfItem) -> [ShelfItem] {
        items.append(item)
        let overflow = max(0, items.count - Self.capacity)
        let dropped = Array(items.prefix(overflow))
        items.removeFirst(overflow)
        return dropped
    }

    /// Brings an item that is already on the shelf back as if just added: it moves to the newest
    /// place and its retention starts again from `now`, with a fresh source when one is given.
    /// Returns whether the item was there. Nothing is dropped: the count doesn't change.
    @discardableResult
    public mutating func refresh(_ id: UUID, at now: Date, source: ShelfItem.Source? = nil) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        var item = items.remove(at: index)
        item.addedAt = now
        if let source {
            item.source = source
        }
        items.append(item)
        return true
    }

    /// Removes one item; returns it if it was there.
    @discardableResult
    public mutating func remove(_ id: UUID) -> ShelfItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: index)
    }

    /// Removes the items older than the retention period at `now`, and returns them.
    @discardableResult
    public mutating func expire(at now: Date, retention: ShelfRetention) -> [ShelfItem] {
        let expired = items.filter { now.timeIntervalSince($0.addedAt) >= retention.duration }
        items.removeAll { now.timeIntervalSince($0.addedAt) >= retention.duration }
        return expired
    }

    /// When the next item expires, or nil with an empty shelf.
    public func nextExpiry(retention: ShelfRetention) -> Date? {
        items.map { $0.addedAt.addingTimeInterval(retention.duration) }.min()
    }

    /// The stored form, for the module's defaults.
    public func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// Reads the stored form; anything unreadable is an empty shelf.
    public static func decoded(_ data: Data?) -> ShelfContents {
        guard let data, let contents = try? JSONDecoder().decode(ShelfContents.self, from: data) else { return ShelfContents() }
        return ShelfContents(items: contents.items)
    }
}
