//
//  ClickMemory.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// Which way each item's next click goes, from what its last ones showed this session: a press through Accessibility or a
/// real click.
///
/// Nothing may follow a press or click the app took, so one the app ignored shows only in what the person does next:
/// clicking the same item again right away. That click goes the other way. After a pause the item goes back to the way
/// last seen working, or the one it started with, since a toggle never shows anything.
nonisolated struct ClickMemory {
    /// Long enough to open Search again and pick the same result.
    static let repeatWindow: Duration = .seconds(10)

    struct Key: Hashable {
        let item: OpenMethodIdentity
        var isRightClick = false
    }

    private enum Way {
        case press, click

        init(_ method: ConcealedItemOpenMethod) { self = method.isPress ? .press : .click }
        var other: Self { self == .press ? .click : .press }
    }

    private struct Record {
        /// The method a click after a pause uses.
        var preferred: ConcealedItemOpenMethod
        var last: ConcealedItemOpenMethod
        var time: ContinuousClock.Instant
        /// The app lists a menu, so a press that shows nothing didn't work.
        var listsMenu = false
        /// Clicks in a row the last way that showed nothing.
        var unseen = 0
        /// Ways seen working. Closing a panel shows nothing, so such a way gets one more click before the other is tried.
        var working = Set<Way>()
        /// Ways that took over and were repeated right away, so the other one gets one more click.
        var failed = Set<Way>()

        /// Whether the last way should have shown a menu, so that seeing none counts however long the person waits.
        func awaitsMenu(isRightClick: Bool) -> Bool {
            last.isPress && !working.contains(.press) && (listsMenu || isRightClick)
        }
    }

    private var records = [Key: Record]()

    /// The method for a click on key now, or nil for an item nothing is known about.
    func method(for key: Key, now: ContinuousClock.Instant) -> ConcealedItemOpenMethod? {
        guard let record = records[key] else { return nil }
        let way = Way(record.last), isRepeat = now - record.time < Self.repeatWindow
        let limit = 1 + (record.working.contains(way) ? 1 : 0) + (record.failed.contains(way.other) ? 1 : 0)
        guard record.unseen >= limit, isRepeat || record.awaitsMenu(isRightClick: key.isRightClick) else {
            return isRepeat ? record.last : record.preferred
        }
        guard way == .click else { return .revealAndClick }
        return key.isRightClick ? .showMenuInPlace : .pressInPlace
    }

    /// Starts an item off with a press because its app lists a menu for it.
    mutating func expectMenu(for key: Key, now: ContinuousClock.Instant) {
        records[key] = Record(preferred: .pressInPlace, last: .pressInPlace, time: now, listsMenu: true)
    }

    func listsMenu(for key: Key) -> Bool {
        records[key]?.listsMenu == true
    }

    /// Records a click the app took by the method planned for it. One that only stood in for a method that couldn't be
    /// sent says nothing about either, so it isn't noted. isLearned says the method opened the item in an earlier session.
    mutating func note(
        _ method: ConcealedItemOpenMethod,
        seen: Bool,
        isLearned: Bool,
        for key: Key,
        now: ContinuousClock.Instant
    ) {
        let way = Way(method)
        var record = records[key] ?? Record(preferred: method, last: method, time: now)
        let isRepeat = now - record.time < Self.repeatWindow
        if way != Way(record.last) {
            if isRepeat, !record.working.contains(way.other), way == Way(record.preferred) { record.failed.insert(way.other) }
            record.unseen = 0
        } else if !isRepeat, !record.awaitsMenu(isRightClick: key.isRightClick) {
            record.unseen = 0
        }
        record.unseen += 1
        if seen || isLearned {
            record.working.insert(way)
            record.failed.remove(way)
        }
        if seen {
            record.preferred = method
            record.unseen = 0
        }
        record.last = method
        record.time = now
        records[key] = record
    }
}

nonisolated extension ConcealedItemOpenMethod {
    /// Whether the method asks the app through Accessibility rather than posting a click.
    var isPress: Bool { self != .revealAndClick }
}
