//
//  LayoutBackups+Rebuild.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

/// Where items are on the bar, decided as the store decides it, for Rebuild's moved set and a restore's report
/// (council round 2 on #33: the item walk never lists macOS's overflow chevron, so a chevron looked for among the
/// items was never found and nothing counted as overflowed).
extension LayoutBackups {
    typealias BarPlace = MechanismPositionStore.BarPlace

    /// Rebuild's edit, pins and record, worked out only when the profile apply holds the lane
    /// (ProfileEdit.InLane.resolve), from that moment's items, bar read (places), pins and record: the pins and the
    /// record as they are then, so a pin or a Layout edit changed while Rebuild waited is kept; the items it may move
    /// (rebuildMoved); and Apple's items, none listed, so Rebuild writes no Apple key. Without a bar read, nil: the
    /// apply refuses.
    @MainActor
    static func rebuildEdit(appState: AppState, places: @escaping Places) -> ProfileEdit.Deferred {
        { [appState] in
            let controller = appState.menuBarManager.sectionController
            let manager = appState.itemManager
            let live = manager.managedItems
            guard let places = places(live) else { return nil }
            let moved = rebuildMoved(
                shown: Dictionary(uniqueKeysWithValues: MenuBarSectionName.allCases.map { ($0, manager.itemCache[$0]) }),
                places: places,
                record: controller.sectionItemOrder,
                recordSection: Dictionary(controller.sectionAssignment.map { (MenuBarItemTag.canonicalPersistentIdentifier($0.key), $0.value) }) { first, _ in first },
                listedOnly: MenuBarItemAXProvider.listedOnly(in: live)
            )
            let store = MenuBarPositionStoreProvider.current
            let positions = store.currentPositions()
            let apple = ProfileEdit.appleScope(listed: [], items: live) {
                store.resolveKey(for: $0, existingKeys: Array(positions.keys), positions: positions, liveItems: live)
            }
            let record = backup(
                itemSectionMap: controller.sectionAssignment.mapValues(\.rawValue),
                itemOrder: Dictionary(uniqueKeysWithValues: controller.sectionItemOrder.map { ($0.key.rawValue, $0.value) }),
                pinnedHidden: [],
                pinnedAlwaysHidden: [],
                table: nil,
                reason: .beforeRebuild,
                build: ""
            )
            return ProfileEdit.InLane(
                edit: ProfileEdit(moved: moved, apple: apple),
                pinnedHidden: manager.pinnedHiddenBundleIDs,
                pinnedAlwaysHidden: manager.pinnedAlwaysHiddenBundleIDs,
                itemSectionMap: record.itemSectionMap,
                itemOrder: record.itemOrder
            )
        }
    }

    /// A restore's layout, the backup's own, given to the apply once it holds the lane, unless the bar can't be read
    /// then (nil: the apply refuses). The edit is the profile's own, read against the record.
    @MainActor
    static func restoreLayout(_ backup: LayoutBackup, appState: AppState, places: @escaping Places) -> ProfileEdit.Deferred {
        { [appState] in
            guard places(appState.itemManager.managedItems) != nil else { return nil }
            let knownIDs = MenuBarSpacerIdentity.storedIDs()
            guard validate(backup, knownSpacerIDs: knownIDs) else {
                LayoutApplyReport.current?.noteUnprovedBackupAlias()
                return nil
            }
            return ProfileEdit.InLane(
                edit: nil,
                pinnedHidden: Set(backup.pinnedHiddenBundleIDs),
                pinnedAlwaysHidden: Set(backup.pinnedAlwaysHiddenBundleIDs),
                itemSectionMap: backup.itemSectionMap,
                itemOrder: backup.itemOrder,
                input: backup.spacers.map { .snapshot($0, imported: true) } ?? .backup(knownIDs: knownIDs)
            )
        }
    }

    /// Where each of items is on MenuBarAgent's bar, by uniqueIdentifier, as the store places it
    /// (MechanismPositionStore.place(of:key:on:)): its key in the overflow or on the bar on this read first, then a
    /// process with an overflowed item the read couldn't key, then whether its process draws an item at its place,
    /// left of the read's own chevron or not.
    nonisolated static func places(
        of items: [MenuBarItem],
        on snapshot: MenuBarSnapshot,
        table: PositionTable,
        key: (MenuBarItem) -> ItemKey?
    ) -> [String: BarPlace] {
        let bar = MechanismPositionStore.BarOverflow(
            ItemResolver.resolve(snapshot, table: table),
            table: table,
            edge: MechanismPositionStore.overflowEdge(of: snapshot),
            drawn: MechanismPositionStore.barItems(of: snapshot)
        )
        return Dictionary(items.map { ($0.uniqueIdentifier, MechanismPositionStore.place(of: $0, key: key($0), on: bar)) }) { first, _ in first }
    }

    /// The items Rebuild Saved Layout names as moved, by canonical identifier:
    /// - stuck ones it exists to bring back (not on screen, or parked where macOS parks an item it has no room for),
    ///   unless their app is switched off in System Settings, or the bar read places them in macOS's overflow (an
    ///   item parked at the sentinel can still be one of the overflow's);
    /// - with a bar read (places), items it places on the bar whose section or order among the section's drawn items
    ///   differs from the record's.
    ///
    /// An item in macOS's overflow, or listed only from the order table, stays an anchor. Without a bar read nothing
    /// is named: a parked item may be one of the overflow's, and naming it could write it. Rebrab's controls are
    /// never named.
    nonisolated static func rebuildMoved(
        shown: [MenuBarSectionName: [MenuBarItem]],
        places: [String: BarPlace]?,
        record: [MenuBarSectionName: [String]],
        recordSection: [String: MenuBarSectionName],
        listedOnly: (listed: Set<String>, switchedOff: Set<String>)
    ) -> Set<String> {
        guard let places else { return [] }
        var moved = Set<String>()
        for (section, items) in shown {
            let candidates = items.filter { !$0.isControlItem && !$0.isNativeOverflowControl && !listedOnly.listed.contains($0.canonicalIdentifier) }
            for item in candidates where !item.isOnScreen || item.bounds.minX == MenuBarItemGeometry.transientSentinelX {
                guard !listedOnly.switchedOff.contains(item.canonicalIdentifier), places[item.uniqueIdentifier] != .overflow else { continue }
                moved.insert(item.canonicalIdentifier)
            }
            let onBar = MenuBarItem.sortByLeadingEdge(candidates.filter { places[$0.uniqueIdentifier] == .bar && !moved.contains($0.canonicalIdentifier) })
            let ids = onBar.map(\.canonicalIdentifier)
            moved.formUnion(ids.filter { (recordSection[$0] ?? section) != section })
            // Of the items the record orders in this section, those not where the record has them among the others.
            let drawnHere = Set(ids)
            let recorded = (record[section] ?? []).map(MenuBarItemTag.canonicalPersistentIdentifier).filter(drawnHere.contains)
            let recordedSet = Set(recorded)
            let barOrder = ids.filter(recordedSet.contains)
            for (wanted, now) in zip(recorded, barOrder) where wanted != now {
                moved.insert(wanted)
                moved.insert(now)
            }
        }
        return moved
    }

    /// Of backup's Visible items that were on the bar when it was saved, those the bar lists now (live) that this
    /// read places in macOS's overflow, and those it doesn't draw at all. An item the bar doesn't list now isn't
    /// either: its app is gone (absent). Older backups recorded every drawn item; only Visible ones count.
    nonisolated static func offBar(
        of backup: LayoutBackup,
        live: [MenuBarItem],
        places: [String: BarPlace]
    ) -> (inOverflow: [MenuBarItem], offBar: [MenuBarItem]) {
        let visible = Set(backup.itemSectionMap.filter { $0.value == MenuBarSectionName.visible.rawValue }.keys.map(MenuBarItemTag.canonicalPersistentIdentifier))
        var inOverflow: [MenuBarItem] = [], offBar: [MenuBarItem] = []
        for id in backup.drawn ?? [] where visible.contains(id) {
            guard let item = live.first(where: { $0.canonicalIdentifier == id }) else { continue }
            switch places[item.uniqueIdentifier] {
            case .overflow: inOverflow.append(item)
            case .hidden: offBar.append(item)
            case .bar, nil: break
            }
        }
        return (inOverflow, offBar)
    }
}
