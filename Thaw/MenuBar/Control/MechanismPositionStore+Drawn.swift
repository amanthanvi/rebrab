//
//  MechanismPositionStore+Drawn.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

extension MechanismPositionStore {
    /// The items drawn on MenuBarAgent's bar now, for the item spotlight, each with the frame MenuBarAgent itself gives it on
    /// the bar it read. Only what the bar read places `.bar` is in it, never an overflowed or hidden item, and the frame is the
    /// bar read's, not the walk's: the walk lists items mirrored on every bar in one display's space, and its frame for an item
    /// that just moved is the old seat until the next walk. Nil when there is no bar read (no live system, no Accessibility, an
    /// unreadable bar, or no table read, which needs the table grant), where every item counts as overflowed and nothing may be
    /// outlined (ADR 0014, M1 notes).
    ///
    /// The Accessibility walk of the bar runs off the main actor and its result is cached for the resolution that follows, so
    /// a read costs one walk, however many items are resolved. The resolution and the table read run on the main actor.
    func drawnFrames(among items: [MenuBarItem], peers: [MenuBarItem]) async -> [String: CGRect]? {
        guard mechanism.isLiveSystemAllowed else { return nil }
        let reader = mechanism.control.reader
        let snapshot = await Task.detached(priority: .userInitiated) { try? reader.snapshot() }.value
        // An empty read (an auto-hidden bar's) places nothing, and isn't kept for the resolution.
        guard let snapshot, !snapshot.items.isEmpty else { return nil }
        // The resolution reads the bar through barSnapshot(): give it this read, not a second walk on the main actor. Both
        // stamps are the read's end, so barSnapshot()'s 400 ms reuse counts from then and the resolution doesn't read again.
        let ended = ContinuousClock.now
        snapshotCache = (ended, snapshot, ended)
        guard let table = readTable() else { return nil }
        let resolved = ItemResolver.resolve(snapshot, table: table)
        let bar = BarOverflow(resolved, table: table, edge: Self.overflowEdge(of: snapshot), drawn: Self.barItems(of: snapshot))
        var frames: [String: CGRect] = [:]
        for item in items {
            // Resolved once: the key that is certain, from which the place key follows (a certain key is the place key).
            let certain = resolve(item, in: table, peers: peers, forWriting: false, snapshot: snapshot, bar: resolved)
            let key = placeKey(of: item, in: table, certain: certain, snapshot: snapshot)
            guard Self.place(of: item, key: key, on: bar) == .bar else { continue }
            // The frame is the bar's for a key that is certain; an uncertain key (an app with several Item-N items) can name the
            // wrong one of them, so it gives no frame.
            guard let frame = Self.drawnFrame(of: item, certainKey: certain, on: bar) else { continue }
            frames[item.uniqueIdentifier] = frames[item.uniqueIdentifier] ?? frame
        }
        return frames
    }

    /// The frame MenuBarAgent gives item on this bar: its resolved item's when its key is certain and on the bar. Without one:
    /// - a MenuBarAgent item (all of them share its process) is found by its AX identifier (for a pinned Control Center
    ///   control, the identifier without its instance UUID) when exactly one drawn entry has it, and it sits right of the
    ///   overflow edge. That covers a Live Activity pill, but a pill is outlined only while no chevron shows, because it sits
    ///   left of the chevron when one does (a pill is not in the overflow, so this is a limit and not a mistake);
    /// - an app's item is found by its process when the process draws exactly one item and that item sits right of the
    ///   overflow edge.
    /// Nil otherwise, so an item that can't be told apart from another is not outlined.
    nonisolated static func drawnFrame(of item: MenuBarItem, certainKey: ItemKey?, on bar: BarOverflow) -> CGRect? {
        if let certainKey, let frame = bar.visibleFrames[certainKey] { return frame }
        if item.tag.namespace == .menuBarAgent {
            // A pinned Control Center control's AX identifier ends in an instance UUID that its tag title drops, so the match is
            // on the identifier as it is or on its stable form.
            let wanted = item.tag.title
            let matches = bar.drawn.filter { entry in
                // Any entry but an app's status item or the chevron: a pinned control's kind is not known (it may read as a
                // system item, a pill or neither). The identifier, the exactly-one rule and the edge carry the identity.
                guard entry.kind != .statusItem, entry.kind != .overflowIndicator, let identifier = entry.identifier else { return false }
                return identifier == wanted || ChronoControlIdentity.stableIdentity(forAXIdentifier: identifier) == wanted
            }
            guard matches.count == 1, let match = matches.first, Self.isRightOfEdge(match.frame, bar.edge) else { return nil }
            return match.frame
        }
        let pid = item.sourcePID ?? item.ownerPID
        let own = bar.drawn.filter { $0.ownerPID == pid }
        guard own.count == 1, let lone = own.first, Self.isRightOfEdge(lone.frame, bar.edge) else { return nil }
        return lone.frame
    }

    /// Whether a drawn frame sits right of the overflow chevron's edge (no chevron: nothing is overflowed), with the same half
    /// point of slack as `ItemResolver.isInOverflow`.
    nonisolated static func isRightOfEdge(_ frame: CGRect, _ edge: CGFloat?) -> Bool {
        edge.map { frame.minX >= $0 - 0.5 } ?? true
    }
}
