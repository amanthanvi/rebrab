//
//  MenuBarItemManager+ArrivalSiblings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension MenuBarItemManager {
    /// Arrivals whose join to their app's other items the reveal lock refused, by namespace and hosting PID (as the
    /// mover's own refusals are kept, MenuBarItemManager+ControlItemOrder): kept apart from those, so a mover's refusal
    /// never stops a later item's join. Forgotten once the item leaves the bar or its owner relaunches.
    private static var lockRefusedSiblingJoins = [String: Date]()

    /// A later item of an app already on the bar joins its siblings: macOS 27 hides an app as a whole, so placing it
    /// apart would hide them all, or none of it. Nil when the app has no items in another section; else whether it
    /// joined. A join the reveal lock refuses (MB-SEC-056) is remembered, so the next pass doesn't ask again.
    func joinAppSiblings(_ candidate: MenuBarItem, among items: [MenuBarItem], newItemsSection: MenuBarSectionName) -> Bool? {
        if !Self.lockRefusedSiblingJoins.isEmpty {
            let live = Set(items.map(Self.siblingJoinIdentity))
            Self.lockRefusedSiblingJoins = Self.lockRefusedSiblingJoins.filter { live.contains($0.key) }
        }
        guard let appState,
              let section = AppSiblingSections.sectionOfAppSiblings(
                  of: candidate,
                  among: items,
                  section: { appState.menuBarManager.sectionController.authoredSection(for: $0.uniqueIdentifier) }
              ),
              section != newItemsSection
        else { return nil }
        let identity = Self.siblingJoinIdentity(for: candidate)
        guard Self.lockRefusedSiblingJoins[identity] == nil else { return false }
        // The item isn't named: a public log line names none (#420).
        MenuBarItemManager.diagLog.info("A new item joins its app's other items in \(section.logString)")
        guard appState.menuBarManager.setSection(section, items: [candidate]) != .lockedSection else {
            Self.lockRefusedSiblingJoins[identity] = Date()
            MenuBarItemManager.diagLog.info("A new item's join to its app's other items was refused by the reveal lock")
            return false
        }
        return true
    }

    private static func siblingJoinIdentity(for item: MenuBarItem) -> String {
        "\(item.tag.namespace):\(item.sourcePID ?? item.ownerPID)"
    }
}
