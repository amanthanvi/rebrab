//
//  StandInTableIdentity.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControlCore
import MenuBarModel

/// The key a folded single-item app's stand-in is listed by.
///
/// macOS gives no Accessibility items for an app whose only item it has folded behind its », so the walk records MenuBarAgent's
/// entry for it as a stand-in (DrawnOnlyItems) named `Item-0`, unless Layout's saved order holds a title for the app. An app
/// that arrived folded on a full bar was never drawn, so nothing was saved, and `Item-0` names no key: the store can't key it,
/// the Rebrab Bar lists it by its process only, and Layout's out-of-room warning, which names and moves fresh keyed matches
/// only, leaves it out.
///
/// `listingKey` gives such a stand-in the app's one key, `status:<location>::<name>`, for the folded listing only, as a
/// fallback after the store's own resolve (`resolve(…, forWriting: false)`). It applies when all of these hold, on the read
/// and table the listing was given (the scan pass's `BarObservation` read, or the action's fresh read):
/// - the item is the walk's stand-in: titled `Item-N`, instance 0, on the walk's `Item-0` synthetic window, another app's
///   (not Rebrab's, not MenuBarAgent's), and not a multiline-status app's (the OneDrive class, whose placeholders take saved
///   titles of their own);
/// - it is its app's only item among the listed items;
/// - the read draws exactly one entry for its process, folded behind the »;
/// - the table holds exactly one key at any of that entry's location candidates, not itself named `Item-N`, and the store's
///   identity check finds no conflict for it (ItemResolver.identityConflicts: no other drawn process at its location).
///
/// The item keeps its identity (`<bundle>:Item-0`): the listing renames, records and writes nothing with this key (the stand-in
/// merge, StandInMergeProof, forgets a recorded `Item-N` key on a count proof of its own, never with this key). It lets the listing
/// match the item by key, so Layout's warning can name the app, and "Move to Hidden" can move it, which hides by app. A folded
/// tile is still never pressed (MenuBarItemManager.refusesFoldedClick).
///
/// A learned volatile-title app's stand-in is titled `Item` (MenuBarItemTag.volatileTitlePlaceholder), not `Item-0`, so it is
/// never keyed here and stays process-only.
///
/// Known limit: an app that isn't drawn (not running, or hidden by Rebrab) and left a key at an executable-name location
/// another app shares can't be seen by the identity check; the key is still at most this app's one key at its own location
/// candidates.
nonisolated enum StandInTableIdentity {
    /// The title the walk gives a stand-in without a saved one (DrawnOnlyItems).
    private static let standInTitle = "Item-0"

    /// The key item is listed by when it is a folded single-item app's stand-in and the rule above holds; nil otherwise.
    static func listingKey(for item: MenuBarItem, among items: [MenuBarItem], in snapshot: MenuBarSnapshot, table: PositionTable) -> ItemKey? {
        guard isStandIn(item), let bundleID = item.tag.namespace.bundleIdentifier,
              items.filter({ $0.tag.namespace.bundleIdentifier == bundleID }).count == 1
        else { return nil }
        let pid = item.sourcePID ?? item.ownerPID
        let own = snapshot.items.filter { $0.kind == .statusItem && $0.ownerPID == pid }
        guard own.count == 1, let entry = own.first, ItemResolver.isInOverflow(entry, of: snapshot),
              entry.bundleID.map({ $0 == bundleID }) ?? true
        else { return nil }
        let candidates = entry.locationCandidates
        let atLocation = table.keys.filter { key in
            if case let .status(location, _) = key { candidates.contains(location) } else { false }
        }
        guard atLocation.count == 1, let key = atLocation.first, case let .status(_, name) = key,
              !name.isEmpty, !MenuBarItemTag.isGenericItemTitle(name),
              // Another drawn process at the key's location (any of its candidates) could own it.
              ItemResolver.identityConflicts(of: key, table: table, snapshot: snapshot).isEmpty
        else { return nil }
        return key
    }

    /// Whether item is the walk's stand-in for another app's one folded item: `Item-N`, instance 0, on the `Item-0`
    /// synthetic window, not a multiline-status app's.
    static func isStandIn(_ item: MenuBarItem) -> Bool {
        guard !item.isControlItem, item.tag.namespace != .thaw, item.tag.namespace != .menuBarAgent,
              MenuBarItemTag.isGenericItemTitle(item.tag.title), item.tag.instanceIndex == 0,
              let bundleID = item.tag.namespace.bundleIdentifier, !MenuBarItemTag.hasMultilineStatusTitles(bundleID)
        else { return false }
        return item.windowID == MenuBarItemAXProvider.syntheticWindowID(namespace: item.tag.namespace, title: standInTitle, instanceIndex: 0)
    }
}
