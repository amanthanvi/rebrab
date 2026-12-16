//
//  MenuBarSearchPanel+Clipboard.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI

extension MenuBarSearchPanel {
    /// A control may outlive the row it described. Only admit the exact current
    /// selection while this showing owns the keyboard and the provider is live.
    func clipboardResult(for row: MenuBarSearchModel.ItemID) -> NotchSearchResult? {
        guard appState?.navigationState.isSearchPresented == true, canRunCommands,
              activationState.showing != nil, model.selection == row,
              model.notchScopes.clipboardProvider != nil,
              case let .notchResult(scope, id) = currentRow(for: row)?.command?.kind,
              model.notchScope == scope else { return nil }
        return model.notchScopes.results.first { $0.id == id }
    }

    func editClipboardResult(for row: MenuBarSearchModel.ItemID, change: NotchClipboardEdit) {
        guard activationEnvironment.isKeyWindow(self), let result = clipboardResult(for: row) else { return }
        let selection = model.notchScopes.editClipboard(result, change: change)
        if let selection, let refreshed = model.results.first(where: { row in
            guard case let .notchResult(_, id) = row.command?.kind else { return false }
            return id == selection
        }) {
            selectRow(refreshed.id)
        }
        if !model.notchScopes.actionFailed { announceSelection() }
    }

    func pasteClipboardResult(for row: MenuBarSearchModel.ItemID) {
        let admission = activationState
        guard let target = admission.pasteTarget, let result = clipboardResult(for: row) else { return }
        model.notchScopes.pasteClipboard(
            id: result.id,
            target: target,
            selected: { [weak self] in
                guard let self, activationState.showing == admission.showing,
                      activationEnvironment.isKeyWindow(self) else { return false }
                return clipboardResult(for: row) != nil
            },
            dismiss: { [weak self] in
                guard let self else { return false }
                close()
                return !isVisible && activationState.canFinishCommand(admittedIn: admission) && canRunCommands
            }
        )
    }
}
