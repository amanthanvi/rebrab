//
//  MechanismPositionStore+OwnIcon.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// Rebrab's own icon on a full notched bar (ADR 0014, M1 notes): when the icon
/// is in macOS's overflow or not drawn, its key goes right of the leftmost
/// drawn item, so the icon takes that slot and at most that one user item
/// goes into the overflow. Only the icon's key is written.
extension MechanismPositionStore {
    /// The names of Rebrab's own keys, the icon first, then the dividers.
    nonisolated static let ownKeyNames = ["Thaw.ControlItem.Visible", "Thaw.ControlItem.Hidden", "Thaw.ControlItem.AlwaysHidden"]

    func ownIconPlacement() -> [String: Double]? {
        guard mechanism.canWriteTable, let snapshot = barSnapshot(), let table = readTable() else { return nil }
        // This app's own keys only: another Rebrab build's keys under its executable name are not its.
        guard let location = Self.ownLocation(
            bundleID: Bundle.main.bundleIdentifier,
            bundlePath: Bundle.main.bundlePath,
            executableName: Bundle.main.executableURL?.lastPathComponent
        ) else { return nil }
        let own = Self.placementKeys(location: location, table: table)
        guard !own.isEmpty else { return nil }
        let edge = Self.overflowEdge(of: snapshot)
        let pid = ProcessInfo.processInfo.processIdentifier
        let iconOnBar = Self.barItems(of: snapshot).contains { item in
            Self.isOwnIcon(item, pid: pid) && item.frame.width > 4 && (edge.map { item.frame.minX >= $0 } ?? true)
        }
        // Nothing to do while the icon is drawn, or with no overflow to bring it out of.
        guard !iconOnBar, edge != nil else { return nil }
        let drawn = ItemResolver.resolve(snapshot, table: table).items
            .filter { $0.region == .visible }
            .compactMap(\.key)
            .filter { !own.contains($0) }
            .compactMap { table[$0] }
        let taken = Set(table.raw.values.compactMap(\.number))
        let values = Self.ownIconValues(drawn: drawn, own: own, taken: taken, floor: table.floor)
        return values.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) }
    }

    /// The keys a placement writes: the icon's alone. The dividers stay where they are, so placing the
    /// icon never puts one among the user's items (where the structural re-lay would read it as misplaced).
    nonisolated static func placementKeys(location: String, table: PositionTable) -> [ItemKey] {
        [ItemKey.status(location: location, name: ownKeyNames[0])].filter { table[$0] != nil }
    }

    /// Whether this app's own controls are registered with MenuBarAgent but macOS has folded them into its overflow: the bar read
    /// lists an entry of this process (the icon or a divider) and none of them is drawn right of the chevron. An app whose items
    /// are all folded has no Accessibility extras bar, so no walk of the apps lists them; this read of the agent's own window does.
    /// False before the agent lists any of ours (startup), while the icon is drawn, and with no overflow chevron on the bar.
    nonisolated static func ownControlsFolded(in snapshot: MenuBarSnapshot, pid: pid_t) -> Bool {
        guard let edge = overflowEdge(of: snapshot) else { return false }
        let own = barItems(of: snapshot).filter { $0.ownerPID == pid && ownKeyNames.contains($0.identifier ?? "") }
        guard !own.isEmpty else { return false }
        return !own.contains { isOwnIcon($0, pid: pid) && $0.frame.width > 4 && $0.frame.minX >= edge }
    }

    /// Where MenuBarAgent keys this app: its bundle ID when it runs from /Applications, else its executable name
    /// (ItemLocation's rule, on the standardized path).
    nonisolated static func ownLocation(bundleID: String?, bundlePath: String, executableName: String?) -> String? {
        ItemLocation.isUnderApplications(bundlePath) ? bundleID : executableName
    }

    /// Whether item is this app's icon: its own item, by the icon's identifier (its dividers are its own too).
    nonisolated static func isOwnIcon(_ item: DrawnItem, pid: pid_t) -> Bool {
        item.ownerPID == pid && item.identifier == ownKeyNames[0]
    }

    /// Values for own (the icon first) between the leftmost drawn value and the one right of it: the icon
    /// in the middle, the dividers left of it. Only the icon when the dividers don't fit; nil when nothing does.
    nonisolated static func ownIconValues(drawn: [Double], own: [ItemKey], taken: Set<Double>, floor: Double) -> [ItemKey: Double]? {
        let sorted = drawn.sorted()
        guard let icon = own.first, let leftmost = sorted.last else { return nil }
        let right = max(sorted.dropLast().last ?? floor, floor)
        let free = stride(from: right.rounded(.down) + 1, to: leftmost, by: 1).filter { !taken.contains($0) }
        guard !free.isEmpty else { return nil }
        let middle = free.count / 2
        let slots = Array(free[middle...])
        var values = [icon: slots[0]]
        if slots.count >= own.count {
            for (key, value) in zip(own.dropFirst(), slots.dropFirst()) {
                values[key] = value
            }
        }
        return values
    }
}
