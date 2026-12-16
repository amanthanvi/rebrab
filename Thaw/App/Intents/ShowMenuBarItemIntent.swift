//
//  ShowMenuBarItemIntent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents
import MenuBarModel

/// The picker and a preceding List action supply the same entity as Open Menu Bar Item.
/// Showing returns no item information and presses nothing, so only the reveal lock asks (ADR 0017).
struct ShowMenuBarItemIntent: AppIntent {
    static nonisolated(unsafe) var title: LocalizedStringResource = "Show Menu Bar Item"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "Temporarily show a menu bar item without clicking it.",
        categoryName: "Menu Bar"
    )

    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Item")
    var item: MenuBarItemEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$item)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let appState = thawAppState() else { throw ThawIntentError.appNotReady }
        try await show(in: appState, requireAccessibility: ThawIntentError.requireAccessibility)
        return .result()
    }

    /// A lock prompt can outlive the item, the controller or the permission to show it.
    /// Check again before handing the new grant to its own timed presentation.
    @MainActor
    func show(in appState: AppState, requireAccessibility: () throws -> Void) async throws {
        let manager = appState.menuBarManager
        let controller = manager.sectionController
        let generation = manager.sectionControllerGeneration
        let gate = manager.revealGate
        let selection = item

        func currentItem() throws -> MenuBarItem {
            try Task.checkCancellation()
            try requireAccessibility()
            try ThawIntentError.refuseDuringZen(.revealItem, wouldOpen: true, appState: appState)
            guard manager.sectionControllerGeneration == generation, manager.revealGate === gate,
                  controller.isOperational, controller.isHidingAvailable,
                  !gate.isAnyLockOn || gate.unheldAssignment != nil
            else { throw ThawIntentError.hidingUnavailable }
            guard let current = appState.itemManager.externallyActionableItem(withIdentifier: selection.id),
                  selection.bundleIdentifier == nil || selection.bundleIdentifier == SettingsURIHandler.itemBundleIdentifier(current)
            else { throw ThawIntentError.itemUnavailable }
            return current
        }

        let original = try currentItem()
        let section = controller.section(for: original)
        guard section != .visible || controller.isEffectivelyConcealed(original) else { return }
        let admitted = await gate.admitItemPress(selection.id, origin: .request, isConcealed: true, trigger: .external)
        var pendingGrant = admitted?.mintedItemGrantID
        defer {
            if let pendingGrant { gate.endItemGrant(SectionLayoutRecord.key(selection.id), id: pendingGrant) }
        }
        let current = try currentItem()
        guard current.ownerPID == original.ownerPID, current.sourcePID == original.sourcePID,
              current.windowID == original.windowID, controller.section(for: current) == section
        else { throw ThawIntentError.itemUnavailable }
        guard admitted?.authorization.isStillAuthorized == true else { throw ThawIntentError.allowAtTheMac }
        guard section != .visible || controller.isEffectivelyConcealed(current) else { return }
        let token = controller.beginTemporaryItemReveal(selection.id, grantID: pendingGrant)
        pendingGrant = nil
        controller.scheduleTemporaryItemConceal(selection.id, token: token)
    }
}
