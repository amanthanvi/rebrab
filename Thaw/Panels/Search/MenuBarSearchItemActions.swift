//
//  MenuBarSearchItemActions.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import ThawUI

// MARK: - MenuBarSearchItemActions

/// The organising verbs the search panel offers on its highlighted row.
///
/// These are the layout editor's verbs, not a second set: every decision comes
/// from the same gate, so a move search refuses is a move the editor refuses
/// with the same message. Only the call sequence is duplicated, because the
/// editor's copy lives in an NSView drag handler that needs a drop point.
@MainActor
enum MenuBarSearchItemActions {
    /// Builds the actions menu for item, or nil when the app state cannot
    /// answer for it.
    ///
    /// openSettings is handed in rather than performed here because the
    /// panel has to come down before the settings window comes up, and only
    /// the panel knows that.
    ///
    /// activate, when given, adds the click variants Return reaches with a modifier, so they are
    /// also in the menu for anyone who does not know the keys.
    /// A menu with Open Layout Settings… alone, for an item no action may change (an overflow tile matched only by its
    /// process, M2 S3).
    static func settingsOnlyMenu(openSettings: @escaping @MainActor () -> Void) -> NSMenu {
        let menu = NSMenu()
        let settingsEntry = ClosureMenuItem(title: String(localized: "Open Layout Settings…")) { openSettings() }
        settingsEntry.keyEquivalent = "l"
        settingsEntry.keyEquivalentModifierMask = .command
        menu.addItem(settingsEntry)
        return menu
    }

    static func menu(
        for item: MenuBarItem,
        appState: AppState,
        activate: (@MainActor (SearchActivation) -> Void)? = nil,
        openSettings: @escaping @MainActor () -> Void
    ) -> NSMenu {
        let menu = NSMenu()

        if let activate {
            for variant in SearchActivation.allCases {
                let entry = ClosureMenuItem(title: variant.menuTitle) { activate(variant) }
                entry.keyEquivalent = "\r"
                entry.keyEquivalentModifierMask = variant.returnKeyModifiers
                menu.addItem(entry)
            }
            menu.addItem(.separator())
        }

        let section = appState.menuBarManager.sectionController.section(for: item)
        if let built = LayoutBarItemMenu.menu(
            subject: .item(item),
            section: section,
            orderedItems: displayOrderedItems(in: section, appState: appState),
            appState: appState
        ) {
            // An NSMenuItem belongs to one menu at a time, so the editor's
            // entries are moved across, front first to keep their order.
            while let entry = built.items.first {
                built.removeItem(entry)
                menu.addItem(entry)
            }
        }

        menu.addItem(.separator())
        let settingsEntry = ClosureMenuItem(title: String(localized: "Open Layout Settings…")) {
            openSettings()
        }
        settingsEntry.keyEquivalent = "l"
        settingsEntry.keyEquivalentModifierMask = .command
        menu.addItem(settingsEntry)

        return menu
    }

    /// The sections a move can target, in the order their ⌘-number shortcuts
    /// are numbered. A section the user has switched off is not a destination,
    /// but it keeps its number so the remaining two never renumber under
    /// someone's fingers.
    static func moveDestinations(appState: AppState) -> [MenuBarSection.Name?] {
        MenuBarSection.Name.allCases.map { name in
            (appState.menuBarManager.section(withName: name)?.isEnabled ?? true) ? name : nil
        }
    }

    /// Registers undo for a landed move or group move whose caller asked for it, so ⌘Z carries it back.
    /// Only a move that landed is undoable; a refusal posts its own message instead.
    static func recordMoveUndo(
        of item: MenuBarItem,
        groupMembers: [MenuBarItem]?,
        from source: MenuBarSection.Name,
        to section: MenuBarSection.Name,
        committed: Bool?,
        recordsUndo: Bool,
        appState: AppState
    ) {
        guard recordsUndo, committed == true else { return }
        // Called after awaits, outside the event that asked (#320).
        if let groupMembers {
            LayoutDeferredUndo.groupMove(of: groupMembers, from: source, to: section, appState: appState)
        } else {
            LayoutDeferredUndo.sectionMove(of: item, from: source, to: section, appState: appState)
        }
    }

    #if DEBUG
        /// Set by a test to take the messages showMoveResult would put on screen, so a test of a landed move shows no
        /// panel. Only Debug builds, which tests run, have it.
        @TaskLocal static var resultsForTesting: MoveResultRecord?

        /// Main actor, so it is Sendable for the task local.
        final class MoveResultRecord {
            var shown: [MoveResultMessage] = []
        }
    #endif

    /// Says where a menu move left the item, since the menu has closed by then.
    ///
    /// Success requires the settled item and every key written to agree with the destination (#520).
    /// If the wait expires or the listing leaves the identity in doubt, name neither possible item.
    static func showMoveResult(
        for item: MenuBarItem,
        to section: MenuBarSection.Name,
        committed: Bool,
        snapshot: MoveSnapshot? = nil,
        settled: Bool = true,
        appState: AppState
    ) {
        let manager = appState.itemManager
        let controller = appState.menuBarManager.sectionController
        let saved = controller.sectionAssignment
        let listed = manager.managedItems
        if committed, !settled || snapshot?.listing.hasConflict(in: listed, saved: saved, target: section) == true {
            moveLog.info("move result: unconfirmed, apply settled \(settled ? "yes" : "no")")
            let message = MoveResultMessage.unconfirmed
            show(message, refusal: message.refusal, appState: appState)
            return
        }
        let current = listed.first(matching: item.tag) ?? item
        // Where sections are assignments (Rebrab's controller), the assignment alone says where the item went.
        let observed = MenuBarItemManager.judgesMoveLandingByPosition(under: controller)
            ? MoveLanding.observedSection(of: current, liveItems: listed, dividers: manager.cacheDividers())
            : nil
        let keys = snapshot?.keys ?? []
        let landed = MoveLanding.landed(in: section, assigned: controller.section(for: current), observed: observed)
            && keys.allSatisfy { saved[SectionLayoutRecord.key($0)] == section }
        moveLog.info("move result: committed \(committed ? "yes" : "no"), landed \(landed ? "yes" : "no"), \(keys.count) key(s) assigned")
        let message = MoveResultMessage.make(
            // Screened as it posts, like announceMissingItem: a move into a locked section names nothing (MB-SEC-056).
            itemName: appState.menuBarManager.revealGate.isScreened(item.uniqueIdentifier) ? nil : item.displayName,
            sectionTitle: section.localizedName,
            committed: committed,
            landed: landed
        )
        // Layout's notice outlasts the HUD, so it carries what it names (MB-SEC-056).
        show(message, refusal: message.refusal?.naming(items: [item.uniqueIdentifier]), appState: appState)
    }

    /// A move while the saved layout is held (#474): the held line shows where its result would, naming nothing, and
    /// nothing is asked or noted.
    static func refusesWhileLayoutHeld(appState: AppState) -> Bool {
        guard let hold = appState.menuBarManager.layoutHold else { return false }
        show(MoveResultMessage(symbol: "exclamationmark.triangle", text: HeldLayoutText.moveRefused(newer: hold.newerVersion)), refusal: nil, appState: appState)
        return true
    }

    private static func show(_ message: MoveResultMessage, refusal: LayoutBarFeedbackCenter.Refusal?, appState: AppState) {
        #if DEBUG
            if let record = resultsForTesting {
                record.shown.append(message)
                if let refusal { appState.layoutFeedback.post(refusal) }
                return
            }
        #endif
        RebrabHUD.show(symbol: message.symbol, text: "\(message.text)", displayDuration: message.displayDuration)
        // The HUD reads its text to VoiceOver itself (RebrabHUD.announce), so it isn't posted a second time.
        if let refusal { appState.layoutFeedback.post(refusal) }
    }

    /// Opens the pane the item's placement is edited in.
    static func openSettings(appState: AppState) {
        SettingsSearchNavigation.selectSidebarPane(.menuBarLayout, navigationState: appState.navigationState)
        appState.activate(withPolicy: appState.userWindowActivationPolicy)
        appState.openWindow(.settings)
    }

    // MARK: Move policy

    /// The items that travel with item across a section boundary, or nil
    /// when it belongs to no group.
    ///
    /// "One section per group": the whole group moves together even when its
    /// members are not currently adjacent. Resolution goes through the shared
    /// resolver over display order, the same sequence the layout editor
    /// resolves against.
    static func crossSectionGroupMembers(
        for item: MenuBarItem,
        in sourceSection: MenuBarSection.Name,
        appState: AppState
    ) -> [MenuBarItem]? {
        let sourceItems = displayOrderedItems(in: sourceSection, appState: appState)
        guard let group = appState.itemGroupManager.resolvedGroup(containing: item, in: sourceItems),
              group.count >= 2
        else {
            return nil
        }
        return group.memberIndices.compactMap { sourceItems.indices.contains($0) ? sourceItems[$0] : nil }
    }

    /// A user-facing name for the group these members belong to, for use in
    /// refusal copy.
    static func groupDisplayName(
        for members: [MenuBarItem],
        in sourceItems: [MenuBarItem],
        appState: AppState
    ) -> String {
        guard let first = members.first,
              let group = appState.itemGroupManager.resolvedGroup(containing: first, in: sourceItems)
        else {
            return members.first?.displayName ?? ""
        }
        return appState.itemGroupManager.displayName(for: group, in: sourceItems, isScreened: appState.menuBarManager.revealGate.isScreened)
    }

    private static func displayOrderedItems(
        in section: MenuBarSection.Name,
        appState: AppState
    ) -> [MenuBarItem] {
        let managed = appState.itemManager.managedItems(for: section)
        return appState.menuBarManager.sectionController.displayOrdered(managed, in: section)
    }
}

extension MenuBarSearchItemActions {
    /// Brings a concealed item into the menu bar for the usual interval and does not click it, the
    /// same reveal rebrab://reveal-item makes. An item that is already on the bar stays as it is.
    static func showWithoutClicking(_ item: MenuBarItem, appState: AppState) {
        let controller = appState.menuBarManager.sectionController
        guard controller.isOperational else {
            return
        }
        guard controller.section(for: item) != .visible || controller.isEffectivelyConcealed(item) else {
            RebrabHUD.show(symbol: "menubar.rectangle", text: "\(item.displayName) is already in the menu bar")
            return
        }
        // A locked section's item asks first (MB-SEC-056), binding its grant to this temporary reveal.
        Task {
            guard let admitted = await appState.menuBarManager.revealGate.admitItemPress(
                item.uniqueIdentifier,
                origin: .request,
                isConcealed: true
            ) else { return }
            let token = controller.beginTemporaryItemReveal(item.uniqueIdentifier, grantID: admitted.mintedItemGrantID)
            controller.scheduleTemporaryItemConceal(item.uniqueIdentifier, token: token)
        }
    }
}
