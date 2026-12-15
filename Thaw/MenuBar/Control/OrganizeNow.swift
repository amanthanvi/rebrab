//
//  OrganizeNow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// MB-SEC-038: Layout's Organize puts each section's recorded order back on the bar, as one explicit edit and one
/// undo step (OrganizeRun, MenuBarItemManager.organizeNow). The pure rules live here: what's out of place, the order
/// to write, what one Organize wrote, and how its undo puts the table back. Identifiers are canonical throughout.
nonisolated enum OrganizeNow {
    /// The items a section has out of place: of the items both orders list, the fewest that, moved, give the recorded
    /// order (DriftCorrection.misplaced). An item only one order lists, such as one macOS folded into its overflow or
    /// one with no key in the table, isn't named, so the edit leaves it where it is.
    static func outOfPlace(recorded: [String], current: [String]) -> Set<String> {
        DriftCorrection.misplaced(recorded: recorded, drawn: current) ?? []
    }

    /// A section's current order by the table: its members that have a key, ordered by their values, higher values first
    /// (further left), ties by identifier. A member with no key is left out, so it isn't named.
    static func tableOrder(of members: [String], keyOf: (String) -> String?, values: [String: Double]) -> [String] {
        var placed: [(identifier: String, value: Double)] = []
        for identifier in members {
            guard let key = keyOf(identifier), let value = values[key] else { continue }
            placed.append((identifier, value))
        }
        placed.sort { first, second in
            first.value == second.value ? first.identifier < second.identifier : first.value > second.value
        }
        return placed.map(\.identifier)
    }

    /// The order to write: the section's current table order (so an item folded into macOS's overflow keeps its place)
    /// with each out-of-place item put back right after the nearest item before it in the recorded order that is drawn
    /// and in place (anchors), or right before the nearest such item after it. Everything else keeps its current place,
    /// so only the out-of-place items' keys need writing. A folded item is never an anchor: its table place says nothing
    /// about where the bar draws its neighbours (Opus, #141 round 1).
    ///
    /// An anchor needs a table place (Opus, #141 round 2): a drawn item with no key isn't in the order, so it can't hold
    /// one. An out-of-place item with no such anchor on either side is never put at the section's end: it stays at its
    /// table place, and is returned as unanchored, so the run reports it unmoved.
    static func target(
        recorded: [String],
        current: [String],
        outOfPlace: Set<String>,
        anchors: Set<String>
    ) -> (order: [String], unanchored: Set<String>) {
        var order = current.filter { !outOfPlace.contains($0) }
        var placed = anchors.subtracting(outOfPlace).intersection(current)
        var unanchored: Set<String> = []
        for (index, item) in recorded.enumerated() where outOfPlace.contains(item) {
            if let before = recorded[..<index].reversed().first(where: placed.contains), let at = order.firstIndex(of: before) {
                order.insert(item, at: at + 1)
                placed.insert(item)
            } else if let after = recorded[(index + 1)...].first(where: placed.contains), let at = order.firstIndex(of: after) {
                order.insert(item, at: at)
                placed.insert(item)
            } else {
                unanchored.insert(item)
            }
        }
        // Each unanchored item goes back where the table has it: after the nearest item before it in the current order.
        for item in current where unanchored.contains(item) {
            let earlier = current[..<(current.firstIndex(of: item) ?? 0)].reversed().first(where: order.contains)
            order.insert(item, at: earlier.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        return (order, unanchored)
    }

    /// The keys of a table, ordered by their values, higher first.
    static func ranked(_ values: [String: Double]) -> [String] {
        values.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key)
    }

    // MARK: What one Organize wrote, and its undo

    /// What one Organize wrote, from the writer's own ledger (LayoutApplyReport): each key it changed, with its raw
    /// value before its first change and after the run (nil before: Organize added it), plus the whole table's order
    /// before and after, for an undo after MenuBarAgent renumbered.
    struct Written: Equatable, Sendable {
        let changed: [String]
        /// The changed keys' values before Organize; a key it added has none.
        let before: [String: Double]
        /// The changed keys' values after Organize, read once its writes had settled.
        let after: [String: Double]
        /// The keys Organize added.
        let added: [String]
        let beforeOrder: [String]
        let afterOrder: [String]
        /// Each changed key's item, by canonical identifier, so a refusal counts items.
        let items: [String: String]

        init(firstFrom: [String: Double?], beforeTable: [String: Double], afterTable: [String: Double], items: [String: String] = [:]) {
            let changed = firstFrom.filter { afterTable[$0.key] != $0.value }.map(\.key)
            self.changed = changed.sorted()
            before = Dictionary(uniqueKeysWithValues: changed.compactMap { key in firstFrom[key].flatMap { $0 }.map { (key, $0) } })
            after = afterTable.filter { changed.contains($0.key) }
            added = changed.filter { firstFrom[$0].flatMap { $0 } == nil }.sorted()
            beforeOrder = OrganizeNow.ranked(beforeTable)
            afterOrder = OrganizeNow.ranked(afterTable)
            self.items = items.filter { changed.contains($0.key) }
        }
    }

    enum UndoPlan: Equatable {
        /// Every changed key still holds Organize's value: put the earlier values back, byte for byte.
        case exact
        /// MenuBarAgent renumbered the table since, keeping Organize's order: these values put the changed keys back in
        /// their earlier order among keys that keep theirs.
        case byOrder([String: Double])
        case refused(String)
    }

    /// How Undo puts the table back, or why it can't: an item Organize moved has moved again since, and the table's
    /// order isn't the one Organize left.
    static func undoPlan(_ written: Written, current: [String: Double]) -> UndoPlan {
        // A ledger with no read of what Organize left can't tell a later move from a renumbering (Opus, #141 round 3).
        guard !written.afterOrder.isEmpty else { return .refused(movedSince) }
        // Each changed key holds Organize's value, or is already back at its earlier one: a retry after a partial undo
        // is the same exact write again.
        if written.changed.allSatisfy({ current[$0] == written.after[$0] || current[$0] == written.before[$0] }) { return .exact }
        let present = written.afterOrder.filter { current[$0] != nil }
        let changedPresent = written.changed.allSatisfy { current[$0] != nil || written.after[$0] == nil }
        if changedPresent, ranked(current.filter { present.contains($0.key) }) == present,
           let values = restoringOrder(written, current: current)
        {
            return .byOrder(values)
        }
        return .refused(movedSince)
    }

    /// The values that put each changed key back in its earlier order: every other key keeps its current value, and
    /// each changed key goes between its nearest earlier neighbours that keep theirs, evenly spaced. Nil when a changed
    /// key had no earlier place (Organize added it), so there is no order to restore it to.
    static func restoringOrder(_ written: Written, current: [String: Double]) -> [String: Double]? {
        let changed = Set(written.changed)
        let restorable = written.changed.filter { written.before[$0] != nil }
        guard !restorable.isEmpty else { return nil }
        // The earlier order of the keys present now; a key added since keeps its current place among its neighbours.
        let earlier = written.beforeOrder.filter { current[$0] != nil }
        var values: [String: Double] = [:]
        var run: [String] = []
        var left: Double?
        func flush(right: Double?) {
            guard !run.isEmpty else { return }
            let high = left ?? (right.map { $0 + Double(run.count + 1) } ?? Double(run.count + 1))
            let low = right ?? (high - Double(run.count + 1))
            for (index, key) in run.enumerated() {
                values[key] = high - (high - low) * Double(index + 1) / Double(run.count + 1)
            }
            run = []
        }
        for key in earlier {
            if changed.contains(key), written.before[key] != nil {
                run.append(key)
            } else if let value = current[key] {
                flush(right: value)
                left = value
            }
        }
        flush(right: nil)
        return values
    }

    // MARK: What Layout says

    static var undoActionName: String {
        String(localized: "Organize", comment: "Undo action name for Layout's Organize")
    }

    /// "Already in order" only when every recorded member was compared; otherwise for the items on the bar, with the
    /// count it couldn't check.
    static func alreadyInOrder(unchecked: Int) -> LayoutBarFeedbackCenter.Refusal {
        guard unchecked > 0 else {
            return LayoutBarFeedbackCenter.Refusal(
                title: String(localized: "Already in order", comment: "Title shown when Organize finds nothing out of place"),
                message: String(
                    localized: "Every item on the menu bar is already where Layout has it.",
                    comment: "Explanation shown when Organize finds nothing out of place"
                )
            )
        }
        return LayoutBarFeedbackCenter.Refusal(
            title: String(
                localized: "Already in order, for the items on the bar",
                comment: "Title shown when Organize finds nothing out of place among the items it could check"
            ),
            message: String(
                localized: "Not checked: \(unchecked), because macOS folded them, their app isn't running, or \(Constants.displayName) can't read their place. Nothing was moved.",
                comment: "Explanation shown when Organize found nothing out of place but couldn't check some items; the argument is a count of items"
            )
        )
    }

    static func refusal(_ reason: String) -> LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(localized: "Couldn’t organize the menu bar", comment: "Title shown when Organize was refused"),
            message: reason
        )
    }

    static func partly(moved: Int, unmoved: Int) -> LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(localized: "Organized part of the menu bar", comment: "Title shown when Organize moved only some items"),
            message: String(
                localized: "Moved: \(moved). Not moved: \(unmoved), because putting them back would have moved other items, or \(Constants.displayName) can't read their place. Undo takes back what moved.",
                comment: "Explanation shown when Organize moved only some of the out-of-place items; the arguments are counts of items"
            )
        )
    }

    /// What Layout says when a section changed while Organize ran: its order is left to the newer edit (B1).
    static func sectionChanged(moved: Int) -> LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(
                localized: "Part of the menu bar wasn’t organized",
                comment: "Title shown when a section changed while Organize ran, so Organize left its order alone"
            ),
            message: String(
                localized: "A section changed while Organize ran, so its order stays as you set it. Moved in other sections: \(moved).",
                comment: "Explanation shown when a section changed while Organize ran; the argument is a count of items Organize moved in other sections"
            )
        )
    }

    /// Why an undo was refused because an item Organize moved has moved since.
    static var movedSince: String {
        String(localized: "Nothing was changed: an item it moved has moved again since.", comment: "Why undoing Organize was refused")
    }

    static var undoNotWritten: String {
        String(localized: "Nothing was changed: the menu bar didn't take the change. Try Undo again.", comment: "Why undoing Organize wrote nothing")
    }

    static var undoPartly: String {
        String(
            localized: "Only part of it was put back. Try Undo again to finish.",
            comment: "Why undoing Organize is kept on the undo stack after only some of its values were put back"
        )
    }

    /// A kept undo whose step can't go back on the stack, because a newer change came first.
    static var undoSuperseded: String {
        String(
            localized: "Nothing was changed, and a newer change has been made since, so this Organize can't be undone now.",
            comment: "Why undoing Organize was let go after a newer change took its place on the undo stack"
        )
    }

    static var recordBehind: String {
        String(
            localized: "Your last move in the menu bar hasn't been recorded yet, so nothing was moved. Try again in a moment.",
            comment: "Organize refused: a ⌘-drag isn't mirrored into the saved order yet"
        )
    }

    static var cancelled: String {
        String(localized: "Organize was cancelled, so nothing was moved.", comment: "Organize refused: its task was cancelled")
    }

    static var barUnreadable: String {
        String(localized: "The menu bar couldn't be read, so nothing was moved.", comment: "Organize refused: no fresh read of the bar or the table")
    }

    static var nothingMoved: String {
        String(
            localized: "Nothing could be moved: putting the out-of-place items back would have moved other items or passed one \(Constants.displayName) can't place.",
            comment: "Organize refused: it named items but the writer moved none"
        )
    }

    static var notInControl: String {
        String(
            localized: "\(Constants.displayName) can't arrange the menu bar right now, so nothing was moved.",
            comment: "Organize refused: not under Rebrab's controller, stood down, or no table grant"
        )
    }

    static var screenLocked: String {
        String(localized: "The screen is locked, so nothing was moved.", comment: "Organize refused: screen locked")
    }

    static var roomInForce: String {
        String(
            localized: "Hidden is open with room made; close it and try again.",
            comment: "Organize refused: a reveal of Hidden has hidden Shown items to make room for it"
        )
    }

    static var busy: String {
        String(localized: "Another change to the menu bar is still running. Try again in a moment.", comment: "Organize refused: lane busy")
    }

    /// The reason is a full sentence, whether only undo uses it or Organize shares it (Opus, #141 round 3).
    static func undoRefused(_ reason: String) -> LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(localized: "Couldn’t undo Organize", comment: "Title shown when undoing Organize was refused"),
            message: reason
        )
    }
}

/// MB-SEC-038: while Organize writes, the only keys any write may change are its named (out-of-place) items' keys (Opus,
/// #141 round 1, 6). An order write resolves them under the writer lock, as that write's own pairing gives them
/// (MechanismPositionStore.swapScoped); a patch or removal names its keys, which must be among the named items' keys as
/// the run resolved them from its read. A plan that would change any other key (a respace, Rebrab's dividers, an
/// unlisted live item, an Apple item the order doesn't name) is refused whole and writes nothing.
nonisolated enum OrganizeWriteScope {
    /// The named items, by canonical identifier; nil outside Organize.
    @TaskLocal static var named: Set<String>?
    /// The named items' keys as the run resolved them from its read.
    @TaskLocal static var resolved: Set<String> = []
    /// The named items' keys as the write running now resolved them under the writer lock; nil outside such a write.
    @TaskLocal static var locked: Set<String>?
    /// Each section's edit revision as the run read it with the record: a concealed write drops its target when a newer
    /// edit moved it, and that edit's own write lands (B1).
    @TaskLocal static var revisions: [MenuBarSectionName: UInt64] = [:]

    static var active: Bool {
        named != nil
    }

    /// Whether the writer running now may change key: any outside Organize, only a named item's inside it.
    static func allows(_ key: String) -> Bool {
        guard active else { return true }
        return (locked ?? resolved).contains(key)
    }

    /// Runs body outside Organize's scope: automatic work it starts writes as any automatic pass does
    /// (ExplicitLayoutEdit.automaticTask; Opus, #141 round 2).
    static func outside<Result>(_ body: () throws -> Result) rethrows -> Result {
        try $named.withValue(nil) { try $resolved.withValue([]) { try $locked.withValue(nil, operation: body) } }
    }

    static func isNamed(_ item: MenuBarItem) -> Bool {
        named?.contains(item.canonicalIdentifier) == true
    }

    /// An Organize write would have changed keys outside its named items'.
    struct Refused: Error, CustomStringConvertible {
        var keys: [String]
        var description: String {
            "Organize writes only the out-of-place items' keys; this plan changes \(keys.sorted())"
        }
    }

    /// Throws Refused when changes include a key Organize may not change.
    static func check(_ keys: some Sequence<String>) throws {
        let outside = keys.filter { !allows($0) }
        guard outside.isEmpty else { throw Refused(keys: outside) }
    }
}
