//
//  PositionTableKeys.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// What Rebrab knows about the keys and values of MenuBarAgent's layout table
/// without reading it. ADR 0014 records the observations behind each rule.
nonisolated enum PositionTableKeys {
    /// The key an item would be stored under when nothing in the table
    /// disambiguates it: status:<owner>::<identifier>.
    static func statusKey(for item: MenuBarItem) -> String {
        "status:\(item.tag.namespace)::\(item.tag.title)"
    }

    /// Whether weights grow from left to right. They don't: each value is the
    /// item's distance from the trailing edge, so the leftmost item has the
    /// largest. Optional so callers can chain it after a vote that may abstain.
    static func axisAscends(in _: [String: Int]) -> Bool? {
        false
    }
}
