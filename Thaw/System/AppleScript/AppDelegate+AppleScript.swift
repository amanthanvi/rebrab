//
//  AppDelegate+AppleScript.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension AppDelegate {
    /// Cocoa installs its own handlers when the registry first loads. Load it before installing our handlers
    /// so a later unrecognized event cannot replace them. The dictionary declares no scriptable objects.
    func installScriptCommands() {
        _ = NSScriptSuiteRegistry.shared()
        for event in RebrabScriptCommand.Event.allCases {
            NSAppleEventManager.shared().setEventHandler(
                self,
                andSelector: #selector(handleScriptEvent(_:withReply:)),
                forEventClass: RebrabScriptCommand.suite,
                andEventID: event.code
            )
        }
    }

    @objc private func handleScriptEvent(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        let manager = NSAppleEventManager.shared()
        let access = RebrabScriptAccess(zen: { self.appState.menuBarManager.isZenModeActive })
        let actions = RebrabScriptActions.live(appState, openSettings: openSettingsWindow)
        do {
            let command = try RebrabScriptCommand.parse(event)
            guard let sender = SettingsURISender.identify(from: event) else { throw RebrabScriptError.denied }
            try actions.checkReadiness(command)
            let admission = try access.admit(command, sender: sender)
            guard let suspension = manager.suspendCurrentAppleEvent() else { throw RebrabScriptError.failed }

            // AppKit owns the descriptors. Only the suspension ID survives this handler, and every path resumes it.
            Task { @MainActor in
                defer { manager.resume(withSuspensionID: suspension) }
                let result: RebrabScriptReply
                do {
                    result = try await actions.run(command, access: access, admission: admission)
                } catch {
                    result = .failure(error as? RebrabScriptError ?? .failed)
                }
                result.write(to: manager.replyAppleEvent(forSuspensionID: suspension))
            }
        } catch {
            RebrabScriptReply.failure(error as? RebrabScriptError ?? .failed).write(to: reply)
        }
    }
}

extension RebrabScriptActions {
    static func live(_ state: AppState, openSettings: @escaping () -> Void) -> Self {
        let manager = state.menuBarManager
        let launcher = SettingsURIHandler.LauncherEnvironment(appState: state)
        let trusted = launcher.hasAccessibilityPermission
        return Self(
            launcher: launcher,
            engineReady: { state.engineLaunchRequested && state.profileManager.appState != nil && !ReducedModeController.shared.isRunning },
            hasReadItems: { !state.itemManager.itemCache.managedItems.isEmpty },
            section: { try await changeSection($0, in: state) },
            search: { text in
                manager.searchPanel.show(query: text)
                guard manager.searchPanel.isVisible else { throw RebrabScriptError.failed }
            },
            settings: openSettings,
            show: { try await showItem($0, admission: $1, in: state, trusted: trusted) },
            press: { await clickItem($0, click: $1, admission: $2, in: state, trusted: trusted()) }
        )
    }

    private static func changeSection(_ action: RebrabScriptCommand.SectionAction, in state: AppState) async throws {
        let manager = state.menuBarManager
        guard let section = manager.section(withName: action == .toggleAlways ? .alwaysHidden : .hidden) else {
            throw RebrabScriptError.unavailable
        }
        guard try action.needsToggle(isHidden: section.isHidden, zen: manager.isZenModeActive) else { return }
        guard section.isToggleEnabled, !section.isRevealUnavailable else { throw RebrabScriptError.unavailable }

        // After the idempotent cases above, a toggle does exactly the requested action. Wait through
        // any reveal-lock prompt so cancellation is a script error, never a successful reveal.
        let changed = await withCheckedContinuation { continuation in
            section.toggle(triggeredByHotkey: .section, origin: .request) { changed in
                continuation.resume(returning: changed)
            }
        }
        guard changed else { throw RebrabScriptError.failed }
        if !section.isHidden { manager.showOnHoverAllowed = false }
    }

    private static func clickItem(
        _ id: String, click: RebrabScriptCommand.Click, admission: DeputyAdmission, in state: AppState, trusted: Bool
    ) async -> MenuBarItemActivationOutcome {
        let items = state.itemManager
        guard !state.menuBarManager.zenRefusesOpen(id) else { return .zenModeOn }
        if click == .left {
            return await items.activateItem(withIdentifier: id, deputy: admission, hasAccessibilityPermission: trusted)
        }
        return await items.activateItem(withIdentifier: id, hasAccessibilityPermission: trusted) { item in
            guard let display = NSScreen.activeMenuBarScreenOrMain?.displayID else { return .activationFailed }
            return await items.clickConcealedItem(
                item: item,
                with: click == .optionLeft ? .left : .right,
                on: display,
                modifiers: click == .right ? [] : .option,
                deputy: admission,
                trigger: .external
            )
        }
    }

    private static func showItem(_ id: String, admission: DeputyAdmission, in state: AppState, trusted: () -> Bool) async throws {
        let manager = state.menuBarManager
        let controller = manager.sectionController
        guard controller.isOperational, let item = state.itemManager.externallyActionableItem(withIdentifier: id) else {
            throw RebrabScriptError.unavailable
        }
        guard controller.section(for: item) != .visible || controller.isEffectivelyConcealed(item) else { return }
        let gate = manager.revealGate
        guard let admitted = await gate.admitItemPress(id, origin: .request, isConcealed: true, deputy: admission, trigger: .external) else {
            throw RebrabScriptError.denied
        }
        guard admitted.authorization.isStillAuthorized, !manager.isZenModeActive, trusted(),
              controller.isOperational, state.itemManager.externallyActionableItem(withIdentifier: id) != nil
        else {
            if let minted = admitted.mintedItemGrantID { gate.endItemGrant(SectionLayoutRecord.key(id), id: minted) }
            throw RebrabScriptError.denied
        }
        let token = controller.beginTemporaryItemReveal(id, grantID: admitted.mintedItemGrantID)
        controller.scheduleTemporaryItemConceal(id, token: token)
    }
}
