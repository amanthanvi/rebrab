//
//  MenuBarSpacerPlacement.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension MenuBarSpacerManager {
    /// A capture cannot turn an unreadable descriptor list into an empty list that would erase every spacer.
    func capturedSpacers() throws -> [MenuBarSpacer] {
        guard lastPersistenceFailure == nil else { throw CocoaError(.coderReadCorrupt) }
        return spacers
    }

    func spacer(for item: MenuBarItem) -> MenuBarSpacer? {
        guard let id = spacerID(for: item) else { return nil }
        return spacers.first { $0.id == id }
    }

    /// A spacer is a status item we can withdraw individually. The app-level hiding mechanism never targets its owner.
    func displayedSpacers() -> [MenuBarSpacer] {
        guard let controller else { return spacers }
        let reveal: MenuBarSectionName?
        if let active = controller as? RebrabSectionController {
            reveal = active.unlockedReveal
        } else {
            reveal = controller.revealedSection
        }
        let concealed = HidingPlan.concealedSections(revealed: reveal)
        let zen = (controller as? RebrabSectionController)?.zenRequested == true
        return spacers.filter {
            let section = controller.authoredSection(for: $0.identifier)
            return !concealed.contains(section) && !(zen && section == .visible)
        }
    }

    /// Adds only missing descriptors and drops stale copies between removal and the next walk. The scan cache itself
    /// must remain a record of what the walk found, for order writes, new-item detection and window geometry.
    func listing(_ cache: MenuBarItemCache, hider: any HidingStateProviding, allowsAlwaysHidden: Bool) -> MenuBarItemCache {
        guard controller != nil, !unreadable else { return cache }
        let known = Set(spacers.map(\.id))
        var result = cache
        var present = Set<UUID>()
        for section in MenuBarSectionName.allCases {
            let filtered = cache[section].filter { item in
                guard item.tag.isThawOwnedNamespace, item.tag.instanceIndex == 0, let id = MenuBarSpacerIdentity.currentID(in: item.tag.title) else { return true }
                return known.contains(id) && present.insert(id).inserted
            }
            if filtered.count != cache[section].count { result[section] = filtered }
        }
        var changed = Set<MenuBarSectionName>()
        for spacer in spacers where !present.contains(spacer.id) {
            let item = spacer.layoutItem
            let assigned = hider.section(for: item)
            let section = assigned == .alwaysHidden && !allowsAlwaysHidden ? .hidden : assigned
            result[section].append(item)
            changed.insert(section)
        }
        for section in changed { result[section] = hider.ordered(result[section], in: section) }
        return result
    }
}

extension MenuBarItemManager {
    /// Undo resolves the live tag first, then a withdrawn descriptor. No menu bar read is needed.
    func itemForLayoutUndo(withTag tag: MenuBarItemTag) -> MenuBarItem? {
        let cached = managedItem(withTag: tag)
        guard tag.isThawOwnedNamespace, tag.instanceIndex == 0, let id = MenuBarSpacerIdentity.currentID(in: tag.title),
              let manager = appState?.spacerManager, manager.controller != nil
        else { return cached }
        guard let spacer = manager.spacers.first(where: { $0.id == id }) else { return nil }
        return cached ?? spacer.layoutItem
    }
}

extension RebrabSectionController {
    /// A removed spacer can come back through Undo with its exact authored position and previous sections.
    func removeSpacerSlot(_ identifier: String) -> SectionLayoutRecord.Forgotten? {
        var slot: SectionLayoutRecord.Forgotten?
        _ = ExplicitLayoutEdit.perform {
            commit(reapply: true, explicit: true) { record in
                slot = record.forget([identifier]).first
                return slot != nil
            }
        }
        return slot
    }

    func restoreSpacerSlot(_ slot: SectionLayoutRecord.Forgotten) {
        _ = ExplicitLayoutEdit.perform {
            commit(reapply: true, explicit: true) { record in
                record.restore([slot])
                return true
            }
        }
    }
}

// MARK: - A Spacer's Tile

extension MenuBarSpacerManager {
    /// The spacer an item is, for its tile's menu (GRP-010), or nil: by its tag alone, Rebrab's own spacer autosave name
    /// with the id of a spacer still here. Any other tag is no spacer: another app's, a control's, a folder's, a removed
    /// spacer's, and Rebrab's own untitled tile (`Item-N`) before the spacer's window title lands. Layout's tiles carry
    /// synthetic window IDs, so a window can't say which spacer an untitled tile is; it stays editable in Layout › Spacers.
    func spacerID(for item: MenuBarItem) -> UUID? {
        let tag = item.tag
        guard tag.isThawOwnedNamespace, tag.instanceIndex == 0, Self.isSpacerTag(tag),
              let id = UUID(uuidString: String(tag.title.dropFirst(Self.autosavePrefix.count))),
              spacers.contains(where: { $0.id == id })
        else { return nil }
        return id
    }
}
