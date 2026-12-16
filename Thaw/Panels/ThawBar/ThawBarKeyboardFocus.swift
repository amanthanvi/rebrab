//
//  ThawBarKeyboardFocus.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import Observation

/// Which Thaw Bar item the keyboard has highlighted, when a keyboard
/// shortcut opened the bar.
///
/// Focus follows logical item identity (`uniqueIdentifier`) rather than a list
/// slot so reorders keep focus on the same item, departures clear focus without
/// shifting onto a neighbor, and keyboard mode stays active across empty bars
/// and panel reopens (wringer 06#7).
@MainActor
@Observable
final class ThawBarKeyboardFocus {
    /// How the arrow keys map onto the layout.
    enum Arrangement: Equatable {
        /// One row: left and right move; up and down do nothing.
        case row
        /// One column: every arrow moves one item.
        case column
        /// Rows of this many items: left and right move one, up and down one row. `breakAt` is the flat index the second part of
        /// a two-part bar starts at (0 with one part): rows never mix the parts, and a vertical step across the break lands in the
        /// same column of the other part's nearest row (MB-SB-011).
        case grid(columns: Int, breakAt: Int = 0)
    }

    /// Key-down activation request capturing the exact focused item ID at key-down.
    struct Activation: Equatable {
        let token: UInt64
        let itemID: String
    }

    /// The highlighted item's stable logical identifier (`MenuBarItem.uniqueIdentifier`).
    private(set) var focusedID: String?

    /// Whether keyboard navigation is active for the current panel open.
    private(set) var isActive = false

    /// Pending Return/Space activation consumed once by the bar's stable view owner.
    private(set) var pendingActivation: Activation?

    /// Convenience slot index of `focusedID` inside the current renderable list.
    var index: Int? {
        guard let focusedID else { return nil }
        return itemIDs.firstIndex(of: focusedID)
    }

    private var itemIDs: [String] = []
    /// Spacers occupy grid cells but cannot be pressed.
    private var spacerIDs: Set<String> = []
    private var arrangement = Arrangement.row
    private var awaitingInitialItems = false
    private var nextActivationToken: UInt64 = 0

    /// Starts keyboard use for a new panel open. Keeps `awaitingInitialItems` true
    /// until the first non-empty list populates or the user interacts, so reusing the
    /// hosting view across opens highlights the new open's first item.
    func begin(initialItemIDs: [String]? = nil) {
        isActive = true
        pendingActivation = nil
        awaitingInitialItems = true
        if let initialItemIDs {
            itemIDs = initialItemIDs
            spacerIDs = []
        }
        focusedID = itemIDs.first { !spacerIDs.contains($0) }
    }

    /// A show that isn't a keyboard one ends the session a show it replaced had. The items stay known, unlike `end()`, whose close
    /// is followed by a new listing: a keyboard show after this one begins on the first of them.
    func endSession() {
        isActive = false
        focusedID = nil
        pendingActivation = nil
        awaitingInitialItems = false
    }

    /// Ends keyboard use and clears stale item IDs so the next open starts fresh.
    func end() {
        isActive = false
        focusedID = nil
        pendingActivation = nil
        awaitingInitialItems = false
        itemIDs = []
        spacerIDs = []
    }

    /// Reconciles focus against the current renderable item IDs and layout.
    func update(itemIDs: [String], arrangement: Arrangement, spacerIDs: Set<String> = []) {
        self.itemIDs = itemIDs
        self.arrangement = arrangement
        self.spacerIDs = spacerIDs
        if let pendingActivation, spacerIDs.contains(pendingActivation.itemID) {
            self.pendingActivation = nil
        }
        guard isActive else {
            focusedID = nil
            return
        }
        if let focusedID, !itemIDs.contains(focusedID) || spacerIDs.contains(focusedID) {
            self.focusedID = nil
        }
        if awaitingInitialItems {
            focusedID = focusedID ?? itemIDs.first { !spacerIDs.contains($0) }
            awaitingInitialItems = focusedID == nil
        }
    }

    /// Moves the highlight. dx is -1 or 1 for left and right, dy for up and down.
    /// If focus was cleared by a departure or empty bar while keyboard mode stayed active,
    /// the next arrow selects the first item (positive step) or last item (negative step).
    func move(dx: Int, dy: Int) {
        guard isActive, !itemIDs.isEmpty else { return }
        var step: Int
        if case let .grid(columns, breakAt) = arrangement, dy != 0, let current = index {
            // A vertical step is by rows of the part the highlight is in, and crosses the break by column.
            awaitingInitialItems = false
            focusedID = itemIDs[gridStop(from: current, dy: dy, columns: columns, breakAt: breakAt)]
            if dx == 0 { return }
            step = dx
        } else {
            step = switch arrangement {
            case .row: dx
            case .column: dx + dy
            case let .grid(columns, _): dx + dy * max(1, columns)
            }
        }
        guard step != 0 else { return }
        awaitingInitialItems = false
        let stops = spacerIDs.isEmpty ? itemIDs : itemIDs.filter { !spacerIDs.contains($0) }
        guard let currentID = focusedID, let currentIndex = stops.firstIndex(of: currentID) else {
            focusedID = step > 0 ? stops.first : stops.last
            return
        }
        let targetIndex = min(stops.count - 1, max(0, currentIndex + step))
        focusedID = stops[targetIndex]
    }

    /// Prefer the same physical column, then its closest neighbor. A row made entirely of
    /// spacers is skipped, including a short row immediately before the section divider.
    private func gridStop(from index: Int, dy: Int, columns: Int, breakAt: Int) -> Int {
        let width = max(1, columns)
        let count = itemIDs.count
        let split = (1 ..< count).contains(breakAt) ? breakAt : count
        let column = (index < split ? index : index - split) % width
        var target = Self.gridIndex(from: index, dy: dy, columns: width, count: count, breakAt: split)
        while spacerIDs.contains(itemIDs[target]) {
            let start = target < split ? 0 : split
            let end = target < split ? split : count
            let first = start + (target - start) / width * width
            let row = first ..< min(end, first + width)
            let stops = row.filter { !spacerIDs.contains(itemIDs[$0]) }
            if let closest = stops.min(by: { abs($0 - target) < abs($1 - target) }) {
                return closest
            }
            let next = Self.gridIndex(from: target, dy: dy.signum(), columns: width, count: count, breakAt: split)
            guard !row.contains(next) else { return index }
            let nextPart = next < split ? 0 : split
            let nextStart = next - (next - nextPart) % width
            let nextEnd = min(next < split ? split : count, nextStart + width)
            target = min(nextStart + column, nextEnd - 1)
        }
        return target
    }

    /// Where one row up or down lands in a grid: the same column of the next row, and across the break (the first item of the
    /// second block), the same column of the other block's first or last row, clamped to that row's length. Past the first or
    /// last row it lands on the first or last item, as a single block always has.
    nonisolated static func gridIndex(from index: Int, dy: Int, columns: Int, count: Int, breakAt: Int) -> Int {
        let width = max(1, columns)
        let split = breakAt > 0 && breakAt < count ? breakAt : count
        var current = index
        for _ in 0 ..< abs(dy) {
            let inFirst = current < split
            let start = inFirst ? 0 : split
            let size = inFirst ? split : count - split
            let offset = current - start
            let row = offset / width, column = offset % width
            let lastRow = (size - 1) / width
            let target = row + (dy > 0 ? 1 : -1)
            if (0 ... lastRow).contains(target) {
                let rowLength = min(width, size - target * width)
                current = start + target * width + min(column, rowLength - 1)
            } else if dy > 0 {
                guard inFirst, split < count else { return count - 1 }
                current = split + min(column, min(width, count - split) - 1)
            } else {
                guard !inFirst else { return 0 }
                let lastStart = (split - 1) / width * width
                current = lastStart + min(column, min(width, split - lastStart) - 1)
            }
        }
        return current
    }

    /// The pointer moved onto an item: the highlight follows it while keyboard mode is active.
    func pointerEntered(_ itemID: String) {
        guard isActive, itemIDs.contains(itemID), !spacerIDs.contains(itemID) else { return }
        awaitingInitialItems = false
        focusedID = itemID
    }

    /// Captures the currently focused item ID at key-down for one-shot consumption.
    func activate() {
        guard isActive, let focusedID, itemIDs.contains(focusedID) else { return }
        awaitingInitialItems = false
        nextActivationToken &+= 1
        pendingActivation = Activation(token: nextActivationToken, itemID: focusedID)
    }

    /// Consumes a pending activation token once, returning its captured item ID.
    func consumeActivation(token: UInt64) -> String? {
        guard let pending = pendingActivation, pending.token == token else { return nil }
        pendingActivation = nil
        return pending.itemID
    }

    /// Stable-owner delivery helper: consumes `activation` once and resolves the matching
    /// item from `renderableItems` (returning nil if it departed or is not renderable).
    static func consumeAndResolve(
        _ activation: Activation?,
        in renderableItems: [MenuBarItem],
        focus: ThawBarKeyboardFocus
    ) -> MenuBarItem? {
        guard let activation, let itemID = focus.consumeActivation(token: activation.token) else {
            return nil
        }
        return renderableItems.first { $0.uniqueIdentifier == itemID }
    }
}
