//
//  SwapSections+Verification.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Positive evidence for what a swap's commit did, read from the sections (wringer 01#3). A swap memory goes only on
/// such evidence: a trade-back whose record was read back with the expected membership and order, or sections that
/// show the swap fully landed or fully undone. Missing or partial evidence keeps the memory.
nonisolated extension SwapSections {
    /// A layout in the section record's own form: what `SectionLayoutRecord.applyProfile` keeps of it, as a swap's commit
    /// (`commitProfileLayout`, no spacer correction) saves it.
    static func normalizedRecord(sectionMap: [String: String], order: [String: [String]]) -> SectionLayoutRecord {
        var record = SectionLayoutRecord()
        record.applyProfile(sectionMap: sectionMap, itemOrder: order)
        return record
    }

    /// Whether the saved record holds expected, membership and order alike. No saved record matches only an empty
    /// expected layout.
    static func matches(expected: TradeBack, saved: SectionLayoutRecord?) -> Bool {
        let wanted = normalizedRecord(sectionMap: expected.sectionMap, order: expected.order)
        guard let saved else { return wanted.assignment.isEmpty && wanted.order.values.allSatisfy(\.isEmpty) }
        return saved.assignment == wanted.assignment && saved.order == wanted.order
    }

    /// Whether actual holds expected, membership and order alike, both in the section record's form.
    static func matches(expected: TradeBack, actual: SwapLayout) -> Bool {
        matches(expected: expected, saved: normalizedRecord(sectionMap: actual.sectionMap, order: actual.order))
    }

    /// The items the swap moved, each with the section it put the item in.
    static func changedBySwap(_ memory: SwapMemory) -> [String: String] {
        memory.sectionsSwapped.filter { memory.sectionsBefore[$0.key] != $0.value }
    }

    /// Whether an item the swap moved, and the user didn't, is still where the swap put it: a trade back has work to do.
    static func unprotectedStillSwapped(_ memory: SwapMemory, sectionMap: [String: String]) -> Bool {
        changedBySwap(memory).contains { item, section in
            !isProtected(item, in: memory) && sectionMap[item] == section
        }
    }

    /// The items the swap moved that are still the swap's to judge: not the user's since, nor an unnamed app's.
    static func judged(_ memory: SwapMemory) -> [String: String] {
        changedBySwap(memory).filter { !isProtected($0.key, in: memory) }
    }

    /// Whether every item the swap moved, and the user didn't, is where it put it: the swap's commit landed. False when
    /// there is none (R462 S4).
    static func fullySwapped(_ memory: SwapMemory, layout: SwapLayout) -> Bool {
        let changed = judged(memory)
        return !changed.isEmpty && changed.allSatisfy { layout.sectionMap[$0.key] == $0.value }
    }

    /// Whether every item the swap moved, and the user didn't, is in its section from before the swap, and Visible and
    /// Hidden list their members from before in the order from before: the swap's commit never landed. False when there
    /// is none.
    static func fullyBefore(_ memory: SwapMemory, layout: SwapLayout) -> Bool {
        let changed = judged(memory)
        guard !changed.isEmpty, changed.keys.allSatisfy({ layout.sectionMap[$0] == memory.sectionsBefore[$0] }) else { return false }
        let before = normalizedRecord(sectionMap: memory.sectionsBefore, order: memory.orderBefore)
        let now = normalizedRecord(sectionMap: layout.sectionMap, order: layout.order)
        return [MenuBarSectionName.visible, .hidden].allSatisfy { section in
            let members = (before.order[section] ?? []).filter { !isProtected($0, in: memory) }
            return (now.order[section] ?? []).filter(members.contains) == members
        }
    }

    /// For a swap back's memory saved without its whole layout: whether each item it traded back that is listed is
    /// where it put it, at least one is, and no item the swap moved, and the user didn't, is still where the swap put it.
    static func tradedBackLanded(_ memory: SwapMemory, sectionMap: [String: String]) -> Bool {
        let listed = memory.tradedBack.filter { sectionMap[$0.key] != nil }
        return !listed.isEmpty && listed.allSatisfy { sectionMap[$0.key] == $0.value }
            && !unprotectedStillSwapped(memory, sectionMap: sectionMap)
    }
}
