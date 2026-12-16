//
//  MenuBarSearchPanel+NotchScope.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// Entering and leaving a notch module's search scope. NotchSearchScopes keeps the scope; the
/// panel only empties the field and relists the rows around it.
extension MenuBarSearchPanel {
    /// Enters a notch module's scope: the field empties and the list shows only what it finds.
    func enterNotchScope(_ scopeID: String) {
        guard canRunCommands, model.notchScopes.enter(scopeID) else {
            return
        }
        // No menu bar item is listed in a scope, so nothing is left to rename.
        model.renameSession = nil
        showRowsAfterScopeChange()
    }

    /// An explicit submission can also request recent copies with an empty field.
    func submitNotchSearch() {
        guard appState?.navigationState.isSearchPresented == true, canRunCommands,
              model.notchScopes.requiresExplicitSearch else { return }
        if !model.notchScopes.search(model.trimmedQuery, submitted: true) {
            model.searchText = ""
        }
        relistResults()
    }

    /// A row may have changed after the button appeared. A stale button never copies
    /// the replacement row or the current selection under another query.
    func performExplicitAction(for row: MenuBarSearchModel.ItemID) {
        guard appState?.navigationState.isSearchPresented == true, canRunCommands, model.selection == row,
              model.notchScopes.clipboardProvider == nil || activationEnvironment.isKeyWindow(self),
              case let .notchResult(scope, id) = currentRow(for: row)?.command?.kind,
              model.notchScopes.performExplicitAction(scope: scope, id: id, query: model.trimmedQuery)
        else { return }
        close()
    }

    /// Back to the menu bar search, with the field emptied, since what was typed was for the scope.
    /// False when no scope was entered.
    @discardableResult
    func leaveNotchScope() -> Bool {
        guard model.notchScope != nil else {
            return false
        }
        model.notchScopes.leave()
        showRowsAfterScopeChange()
        return true
    }

    /// Opens a result of the entered scope once the panel has closed, as for any command.
    func openNotchResult(scope: String, id: String) {
        guard let open = model.notchScopes.takeActivation(scope: scope, id: id, query: model.trimmedQuery) else {
            // A stale row does nothing. A stopped module's scope has ended: show the menu bar again.
            if model.notchScope == nil {
                showRowsAfterScopeChange()
            }
            return
        }
        // Not kept for next time, even with Remember last search on: it was typed for the scope.
        model.searchText = ""
        let admission = activationState
        close()
        Task {
            await activationEnvironment.waitUntilClosed(self)
            open(!isVisible && activationState.canFinishCommand(admittedIn: admission) && canRunCommands)
        }
    }

    private func showRowsAfterScopeChange() {
        model.announcedRow = nil
        model.searchText = ""
        relistResults()
        model.selectFirstRow()
    }
}

/// The entered scope's name at the end of the field, with a button that leaves it, as Escape does.
struct NotchScopeBadge: View {
    let title: String
    let leave: () -> Void

    var body: some View {
        Button(action: leave) {
            HStack(spacing: 4) {
                Text(verbatim: title)
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .font(ThawType.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.quaternary, in: Capsule())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Back to your menu bar items. Escape does this too.", comment: "Tooltip on the badge that ends a search of one notch module."))
        .accessibilityLabel(Text(verbatim: String(localized: "Stop searching \(title)", comment: "VoiceOver label for the badge that ends a search of one notch module, such as Stop searching Clipboard.")))
    }
}
