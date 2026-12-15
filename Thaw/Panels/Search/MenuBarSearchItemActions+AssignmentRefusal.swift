//
//  MenuBarSearchItemActions+AssignmentRefusal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

extension MenuBarSearchItemActions {
    static func postSpacerRefusal(for items: [MenuBarItem], to section: MenuBarSection.Name, appState: AppState) -> Bool {
        guard let refusal = LayoutBarFeedbackCenter.spacerRefusal(for: items, to: section) else { return false }
        if appState.navigationState.isSearchPresented {
            RebrabHUD.show(symbol: "exclamationmark.triangle", text: "\(refusal.message)")
        } else {
            appState.layoutFeedback.post(refusal)
        }
        return true
    }

    /// Explains a refused move rather than letting it fail in silence.
    ///
    /// Asking the same question again with system item hiding switched on
    /// separates the two cases exactly: if the move would then be allowed, the
    /// refusal is a setting the user owns and the message names it. If it would
    /// be refused either way, the message says the item stays put instead of
    /// sending someone to a switch that would not have helped. The wording is
    /// the layout editor's, from LayoutBarFeedbackCenter.
    static func postAssignmentRefusal(
        for item: MenuBarItem,
        to section: MenuBarSection.Name,
        experimentalSystemItemHiding: Bool,
        appState: AppState
    ) {
        guard !postSpacerRefusal(for: [item], to: section, appState: appState) else { return }
        let wouldBeAllowedWithSystemItemHiding = !experimentalSystemItemHiding
            && MenuBarBackendProvider.current.canAssign(
                item,
                to: section,
                experimentalSystemItemHiding: true
            )

        appState.layoutFeedback.post(
            (wouldBeAllowedWithSystemItemHiding
                ? LayoutBarFeedbackCenter.systemItemHidingDisabled(
                    itemName: item.displayName,
                    section: section
                )
                : LayoutBarFeedbackCenter.itemCannotMove(
                    itemName: item.displayName,
                    section: section
                )).naming(items: [item.uniqueIdentifier])
        )
    }
}
