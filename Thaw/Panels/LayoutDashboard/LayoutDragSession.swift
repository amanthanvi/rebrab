//
//  LayoutDragSession.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The Layout drags this process started, each behind a one-use token on the drag's pasteboard (06#4, Q4=A).
///
/// A drag of a Layout selection, from a bar or the Layout window's list, writes only `rebrab-drag-v1:<UUID>`. The drop
/// takes the dragged items from here, never from the pasteboard or the live selection: exactly the items dragged, from
/// the selection model they were dragged in, in the units they were in, once. A payload from another process, another
/// Layout host, a drag already dropped, or one whose items or groups changed since it began moves nothing.
///
/// The list writes its token for this process alone (`.ownProcess`). A bar's goes on the system drag pasteboard, which
/// other processes can read, so a target that sees the drag's source takes a bar's token only from the bar that made it.
@MainActor
final class LayoutDragSessionRegistry {
    static let shared = LayoutDragSessionRegistry()
    /// At most this many drags are held; a new one drops the oldest.
    nonisolated static let capacity = 8
    /// A drag no drop took within this is gone.
    nonisolated static let lifetime: Duration = .seconds(30)
    /// After its drag session ends, a token still serves one late drop for this long: a list's item provider can
    /// deliver its data just after AppKit ends the session.
    nonisolated static let endGrace: Duration = .seconds(2)
    nonisolated static let wirePrefix = "rebrab-drag-v1:"

    /// What a drop target knows of the drag's source.
    enum Source {
        /// AppKit's `draggingSource`: the object that started the drag, or nil for a drag from another process.
        case seen(Any?)
        /// The target can't see it: a SwiftUI drop, such as the Layout window's list.
        case unseen
    }

    private struct Session {
        let token: UUID
        let itemIDs: [String]
        /// The members of each dragged item's unit when the drag began.
        let units: [String: [String]]
        weak var selection: LayoutSelectionModel?
        /// Whether a bar made it, with its token on the system drag pasteboard, rather than the list.
        let fromBar: Bool
        weak var producer: AnyObject?
        let began: ContinuousClock.Instant
        var ended: ContinuousClock.Instant?
    }

    /// Oldest first.
    private var sessions: [Session] = []
    private let now: @MainActor () -> ContinuousClock.Instant

    init(now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    /// Starts a drag of itemIDs, in order, from selection. Returns the payload to write, or nil when there is nothing
    /// to drag: no items, a repeat, or an item the selection's bars don't show. bar is the bar that drags them, nil for
    /// the list.
    func begin(_ itemIDs: [String], from selection: LayoutSelectionModel, bar: AnyObject? = nil) -> Data? {
        prune()
        guard !itemIDs.isEmpty, Set(itemIDs).count == itemIDs.count, let units = Self.units(of: itemIDs, in: selection) else {
            return nil
        }
        if sessions.count >= Self.capacity {
            sessions.removeFirst(sessions.count - Self.capacity + 1)
        }
        let token = UUID()
        sessions.append(Session(
            token: token, itemIDs: itemIDs, units: units, selection: selection, fromBar: bar != nil, producer: bar, began: now(), ended: nil
        ))
        return Self.encode(token)
    }

    /// The drag session ended: its token serves at most one drop, within `endGrace`.
    func end(_ payload: Data?) {
        guard let token = Self.decode(payload), let index = sessions.firstIndex(where: { $0.token == token }) else { return }
        if sessions[index].ended == nil {
            sessions[index].ended = now()
        }
    }

    /// The items payload's drag would drop into selection, without taking them: for a drop target's highlight.
    func peek(_ payload: Data?, into selection: LayoutSelectionModel, source: Source) -> [String]? {
        valid(payload, into: selection, source: source).map { sessions[$0].itemIDs }
    }

    /// Takes the items payload's drag drops into selection, once. Nil, and nothing taken, when the drag isn't one of
    /// selection's own, is gone, comes from another source than the bar that made it, or its items or their groups
    /// changed since it began.
    func consume(_ payload: Data?, into selection: LayoutSelectionModel, source: Source) -> [String]? {
        guard let index = valid(payload, into: selection, source: source) else { return nil }
        return sessions.remove(at: index).itemIDs
    }

    private func valid(_ payload: Data?, into selection: LayoutSelectionModel, source: Source) -> Int? {
        prune()
        guard let token = Self.decode(payload), let index = sessions.firstIndex(where: { $0.token == token }) else { return nil }
        let session = sessions[index]
        guard session.selection === selection, Self.carries(session, from: source),
              Self.units(of: session.itemIDs, in: selection) == session.units
        else {
            return nil
        }
        return index
    }

    /// Whether a drag from source may carry session's token. Another process can read a bar's token off the system drag
    /// pasteboard, so a target that sees the source takes it only from the bar that made it. The list's is this
    /// process's alone. A target that can't see the source (the list) takes either: a known limit.
    private static func carries(_ session: Session, from source: Source) -> Bool {
        guard session.fromBar, case let .seen(source) = source else { return true }
        guard let producer = session.producer, let source else { return false }
        return (source as AnyObject) === producer
    }

    /// Drops drags whose selection is gone, that outlived `lifetime`, that ended more than `endGrace` ago, or whose bar
    /// is gone: a bar freed before AppKit ended its drag would otherwise leave its token for the list until `lifetime`.
    private func prune() {
        let instant = now()
        sessions.removeAll { session in
            session.selection == nil
                || session.began.duration(to: instant) >= Self.lifetime
                || session.ended.map { $0.duration(to: instant) >= Self.endGrace } == true
                || session.fromBar && session.producer == nil
        }
    }

    /// Each item's unit members as selection's bars list them now; nil when any item isn't listed.
    private static func units(of itemIDs: [String], in selection: LayoutSelectionModel) -> [String: [String]]? {
        var units: [String: [String]] = [:]
        for itemID in itemIDs {
            let unit = MenuBarSectionName.allCases.lazy
                .compactMap { selection.units(in: $0).first { $0.memberIDs.contains(itemID) } }
                .first
            guard let unit else { return nil }
            units[itemID] = unit.memberIDs
        }
        return units
    }

    nonisolated static func encode(_ token: UUID) -> Data {
        Data((wirePrefix + token.uuidString).utf8)
    }

    /// The token in payload; nil for anything else, such as item IDs, text from another app or no data.
    nonisolated static func decode(_ payload: Data?) -> UUID? {
        guard let payload, let text = String(data: payload, encoding: .utf8), text.hasPrefix(wirePrefix) else { return nil }
        return UUID(uuidString: String(text.dropFirst(wirePrefix.count)))
    }
}
