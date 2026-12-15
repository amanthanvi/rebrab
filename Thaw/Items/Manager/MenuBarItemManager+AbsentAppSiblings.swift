//
//  MenuBarItemManager+AbsentAppSiblings.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

@MainActor
extension MenuBarItemManager {
    /// Runs a section change's commit, then under Native hiding moves the same apps'
    /// undrawn items to that section, so none left behind keeps an app on the bar. The siblings go only when the commit
    /// says it landed, and only those of the items it put there: a refused move carries nothing, nor does an item a move
    /// of several skipped (wringer 02#10). Returns what the commit returned.
    /// - Parameter carrying: whether the siblings go along; nil reads Native hiding. Folders pass their own reading of it.
    @discardableResult
    func commitKeepingAppsTogether(
        _ items: [MenuBarItem],
        to section: MenuBarSection.Name,
        carrying: Bool? = nil,
        _ commit: () -> Bool
    ) -> Bool {
        guard commit() else { return false }
        guard let menuBarManager = appState?.menuBarManager, carrying ?? menuBarManager.nativeAppHidingExperiment.isActive else { return true }
        let controller = menuBarManager.sectionController
        let landed = items.filter { controller.section(for: $0) == section }
        let siblings = AbsentAppSiblings.carry(landed, to: section, in: controller, liveIdentifiers: Set(managedItems.map(\.uniqueIdentifier)))
        if !siblings.isEmpty {
            MenuBarItemManager.diagLog.info("Moved \(siblings.count) item(s) with their app to \(section.logString); they aren't on the bar")
        }
        return true
    }
}
