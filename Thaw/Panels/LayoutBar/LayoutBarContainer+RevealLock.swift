//
//  LayoutBarContainer+RevealLock.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// What a Layout bar leaves out while a section is locked for its host (MB-SEC-056; 01#5, 06#1).
extension LayoutBarContainer {
    /// The Layout or preview host this bar draws for: its bar's selection's, nil (the global answer) outside one.
    var presentationID: UUID? {
        RevealLockPresentationScope.id(of: self)
    }

    /// Every item of the bar's section, screened or not, for its tile and group menus: a group edit takes its members
    /// from these, never from the screened tiles, and the menu names and refuses for this bar's host (02#2).
    var groupEditItems: [MenuBarItem] {
        appState.map { LayoutDisplayedItems.items(in: section, appState: $0) } ?? []
    }

    /// Read inside the bar's observation, so a switch, a grant (this host's own included), a relock or a commit behind a
    /// lock reaches it. The value means nothing; reading it is what counts.
    var screeningKey: Int {
        guard let gate = appState?.menuBarManager.revealGate else { return 0 }
        return gate.lockedSections(for: presentationID).count &+ gate.screeningRevision
    }

    /// Whether view's item, a tile's or the one a stand-in slot stands in for, is behind a lock for this bar's host now.
    func screens(_ view: LayoutBarArrangedView) -> Bool {
        guard let gate = appState?.menuBarManager.revealGate else { return false }
        switch view.kind {
        case let .item(item): return gate.isScreened(item.uniqueIdentifier, for: presentationID)
        case let .opaqueSlot(slot): return slot.itemIdentifier.map { gate.isScreened($0, for: presentationID) } ?? false
        case .newItemsBadge, .collapsedGroup: return false
        }
    }

    /// What a screening change does: an item this bar's host may no longer list leaves at once. If one is still drawn, a
    /// tile or a stand-in slot (its label, picture and tooltip), while an inspector or a drag holds the bar, every
    /// inspector closes and the bar thaws, so it redraws screened now, not when the hold ends.
    func screeningChanged() {
        if !acceptsViewUpdates, arrangedViews.contains(where: screens) {
            arrangedViews.compactMap { $0 as? LayoutBarItemView }.forEach { $0.closeInspector() }
            acceptsViewUpdates = true
            return
        }
        rebuildViews()
    }

    /// The stand-in slots for governable extras assigned to section that no live item shows, without any behind a lock
    /// for the bar's host: a slot's title names its item, so it is screened before it is made.
    static func opaqueSlots(
        in section: MenuBarSectionName,
        assignment: [String: MenuBarSectionName],
        live: Set<String>,
        isScreened: (String) -> Bool,
        title: (String) -> String? = { MenuBarModuleDirectoryProvider.current.governableMenuExtraTitle(forItemIdentifier: $0) }
    ) -> [LayoutOpaqueSlotDescriptor] {
        assignment
            .filter { $0.value == section }
            .keys
            .compactMap { identifier -> LayoutOpaqueSlotDescriptor? in
                let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
                guard !live.contains(canonical), !isScreened(identifier), let title = title(canonical) else { return nil }
                return .governableExtra(
                    menuExtraTitle: title,
                    displayName: LayoutOpaqueSlotDescriptor.governableExtraDisplayName(forMenuExtraTitle: title),
                    itemIdentifier: identifier
                )
            }
            .sorted { $0.title < $1.title }
    }
}
