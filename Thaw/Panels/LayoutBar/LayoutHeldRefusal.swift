//
//  LayoutHeldRefusal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// #474: while the saved layout is held, a Layout move changes nothing. Every Layout move entry asks this first, before
/// it writes the bar, registers an undo, asks for Touch ID or backs anything up: a drop on a bar (an item's, a group
/// handle's), Sort, the keyboard's moves, a tile's Move to and the selection's moves (the bars' menus and drags, the
/// Layout window's list). Layout's notice line says why, naming nothing. LayoutHoldScanTests pins each entry.
@MainActor
enum LayoutHeldRefusal {
    /// Whether the move stops here; when it does, Layout's line says why.
    static func refuses(_ appState: AppState?) -> Bool {
        guard let appState, appState.menuBarManager.layoutHold != nil else { return false }
        appState.layoutFeedback.post(HeldLayoutText.layoutRefusal)
        return true
    }
}
