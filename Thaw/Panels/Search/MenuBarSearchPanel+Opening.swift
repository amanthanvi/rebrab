//
//  MenuBarSearchPanel+Opening.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension MenuBarSearchPanel {
    /// Closes the panel first: a key panel over the menu bar would swallow the
    /// item's own menu. activation picks the button, or just shows the item.
    @discardableResult
    func activate(_ item: MenuBarItem, as activation: SearchActivation = .click) -> Task<Void, Never>? {
        // A row for an item behind a lock now does nothing: no close, no recent, no announcement naming it (06#3).
        guard let appState, !model.isBarUnreachable, model.notchScope == nil, !ScreenLock.isLocked,
              !appState.menuBarManager.revealGate.isScreened(item.uniqueIdentifier) else { return nil }
        guard model.renameSession?.targets(item) != true, let showing = activationState.showing else { return nil }
        let route = SearchPanelActivationState.Route(activation) {
            guard let display = activationEnvironment.readWindowDisplay(self), activationEnvironment.displayIsAttached(display) else { return nil }
            return display
        }
        guard let route, let admission = activationState.admit(route), admission.showing == showing else { return nil }
        close()
        return Task {
            await activationEnvironment.waitUntilClosed(self)
            guard canFinishActivation(item, admission: admission), !appState.menuBarManager.revealGate.isScreened(item.uniqueIdentifier) else { return }
            model.recents.record(item)
            let name = MenuBarItemDisplayName.displayName(for: item)
            let isPlainAction = activation.clickModifiers.isEmpty
            if isPlainAction { activationEnvironment.announce(activation.announcement(itemName: name)) }
            let outcome = await dispatchActivation(route, item: item, appState: appState)
            // Checked again: a relock while the click went through names nothing in the HUD or to VoiceOver.
            if !isPlainAction, !appState.menuBarManager.revealGate.isScreened(item.uniqueIdentifier) {
                announceModifiedActivation(activation, itemName: name, outcome: outcome)
            }
        }
    }

    private func canFinishActivation(_ item: MenuBarItem, admission: SearchPanelActivationState.Admission) -> Bool {
        !ScreenLock.isLocked && activationState.canFinish(admission, displayIsAttached: activationEnvironment.displayIsAttached)
    }

    private func dispatchActivation(
        _ route: SearchPanelActivationState.Route,
        item: MenuBarItem,
        appState: AppState
    ) async -> MenuBarItemActivationOutcome {
        switch route {
        case let .activate(display):
            return await appState.itemManager.activate(item: item, on: display)
        case let .concealed(display, button, modifiers):
            return await appState.itemManager.clickConcealedItem(item: item, with: button, on: display, modifiers: modifiers)
        case .showOnly:
            activationEnvironment.showWithoutClicking(item, appState)
            return .completed(reactionObserved: false)
        }
    }

    /// A refused ⌥-click isn't tried as a plain one, so say so. When positive identity already showed its own HUD
    /// (.identityUnverified), or the click didn't go through, nothing overwrites it or announces success.
    private func announceModifiedActivation(_ activation: SearchActivation, itemName: String, outcome: MenuBarItemActivationOutcome) {
        if outcome == .activationFailed, let notice = activation.failureNotice(itemName: itemName) {
            RebrabHUD.show(symbol: "exclamationmark.triangle", text: "\(notice)", displayDuration: .seconds(4))
        } else if case .completed = outcome {
            activationEnvironment.announce(activation.announcement(itemName: itemName))
        }
    }

    /// Runs what a command row stands for. Closes the panel first, as for an item: a profile's layout
    /// and an opened app both want the screen to themselves. A notch scope's row keeps it open.
    func run(_ command: SearchCommand) {
        guard let appState, appState.navigationState.isSearchPresented, canRunCommands else {
            return
        }
        switch command.kind {
        case let .notchScope(scopeID):
            guard model.notchScope == nil, currentRow(for: .command(command.id))?.command == command else { return }
            enterNotchScope(scopeID)
            return
        case let .notchResult(scope, id):
            guard model.notchScope == scope else { return }
            openNotchResult(scope: scope, id: id)
            return
        default:
            break
        }
        guard model.notchScope == nil, activationState.showing != nil,
              currentRow(for: .command(command.id))?.command == command else { return }
        let admission = activationState
        close()
        Task {
            await activationEnvironment.waitUntilClosed(self)
            guard !isVisible, activationState.canFinishCommand(admittedIn: admission), canRunCommands else { return }
            await SearchCommandRunner.run(command, appState: appState)
        }
    }

    /// Opens the row a double click or Return chose: an item as for activation, or a command.
    func activate(_ result: MenuBarSearchResult, as activation: SearchActivation = .click) {
        if model.notchScopes.requiresExplicitSearch {
            // Only a dedicated command may act on this selection.
            selectRow(result.id)
        } else if let item = result.item {
            activate(item, as: activation)
        } else if let command = result.command, activation == .click {
            run(command)
        }
    }
}
