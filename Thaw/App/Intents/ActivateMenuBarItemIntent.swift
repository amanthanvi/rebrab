//
//  ActivateMenuBarItemIntent.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppIntents

/// A menu bar item exposed to Shortcuts and Spotlight so a user can pick one
/// to open. The id is the item's stable uniqueIdentifier; the name is the
/// same display name shown throughout the app.
struct MenuBarItemEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Menu Bar Item"
    }

    /// AppEntity requires a nonisolated, mutable static var. The query
    /// holds no stored state, so there is nothing to race on, the same
    /// rationale as ProfileEntity.defaultQuery.
    static nonisolated(unsafe) var defaultQuery = MenuBarItemEntityQuery()

    var id: String
    @Property(title: "Name")
    var name: String
    /// The section the item is listed in, nil where it isn't said (SET-021, `MenuBarItemEntity.make`).
    @Property(title: "Section")
    var section: MenuBarSectionAppEnum?
    @Property(title: "Bundle Identifier")
    var bundleIdentifier: String?

    init(id: String, name: String, section: MenuBarSectionAppEnum? = nil, bundleIdentifier: String? = nil) {
        self.id = id
        self.name = name
        self.section = section
        self.bundleIdentifier = bundleIdentifier
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name))
    }
}

/// Lists the currently managed menu bar items. Unlike ProfileEntityQuery,
/// the item inventory lives only in the running app, so the query reads it off
/// the main actor rather than from disk; when Thaw is not ready it returns
/// nothing rather than failing.
struct MenuBarItemEntityQuery: EntityQuery {
    /// screened leaves a locked section's items out (MB-SEC-056), and during Zen Mode everything but Visible's, since
    /// any program can raise the picker (MB-REV-016). Only the suggestions are screened: a saved shortcut still resolves
    /// its item, and opening it asks, or is refused during Zen. The items are the ones every item list gives, in the order Layout shows
    /// (`DisplayedItemInventory.listedItems`, #390), so the suggestions are in Layout's order.
    @MainActor
    private func snapshot(screened: Bool) -> [MenuBarItemEntity] {
        guard let appState = thawAppState() else { return [] }
        // Shortcuts offers these for activation, so the question is the item
        // palette's: is there anything behind a click? A spacer or the
        // overflow chevron would be a shortcut that silently does nothing.
        let gate = appState.menuBarManager.revealGate
        let visibleOnly = screened && appState.menuBarManager.isZenModeActive
        return DisplayedItemInventory.listedItems(
            in: DisplayedItemInventory.cache(appState: appState),
            including: { !visibleOnly || $0 == .visible },
            unlocked: { screened ? gate.unlockedItems($0) : $0 }
        )
        // A saved shortcut's item behind a lock keeps its ID, for the gated open, but nothing else (MB-SEC-056).
        .map { MenuBarItemEntity.make($0.item, section: nil, screened: gate.isScreened($0.item.uniqueIdentifier)) }
    }

    func entities(for identifiers: [String]) async throws -> [MenuBarItemEntity] {
        try ThawIntentError.requireAccessibility()
        let wanted = Set(identifiers)
        return await snapshot(screened: false).filter { wanted.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MenuBarItemEntity] {
        try ThawIntentError.requireAccessibility()
        return await snapshot(screened: true)
    }
}

/// Opens a specific menu bar item's menu, revealing it first if it is hidden.
/// This is the automation counterpart of a per-item hotkey.
struct ActivateMenuBarItemIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    static nonisolated(unsafe) var title: LocalizedStringResource = "Open Menu Bar Item"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "Open a menu bar item's menu, revealing it first if it is hidden.",
        categoryName: "Menu Bar"
    )

    @Parameter(title: "Item")
    var item: MenuBarItemEntity

    static nonisolated(unsafe) var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$item)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let appState = thawAppState() else { throw ThawIntentError.appNotReady }
        try ThawIntentError.requireAccessibility()
        // During Zen only an item already on show opens: any program can run this action (MB-REV-016). Checked again
        // when the open runs.
        let manager = appState.menuBarManager
        let isShown = ZenTriggerRefusal.itemIsShown(item.id, items: appState.itemManager.managedItems, controller: manager.sectionController)
        try ThawIntentError.refuseDuringZen(.openItem, wouldOpen: !isShown, appState: appState)
        try await Self.performActivation(identifier: item.id) { identifier in
            if manager.zenRefusesOpen(identifier) { throw ThawIntentError.zenModeIsOn }
            let trusted: Bool
            #if DEBUG
            trusted = ThawIntentError.trustOverride ?? AXHelpers.isProcessTrusted()
            #else
            trusted = AXHelpers.isProcessTrusted()
            #endif
            return await appState.itemManager.activateItem(
                withIdentifier: identifier,
                hasAccessibilityPermission: trusted
            )
        }
        return .result()
    }

    /// Awaits item activation and maps non-completed outcomes to `ThawIntentError`
    /// without routing through `IntentDeputy` (ADR 0017 keeps Open Menu Bar Item outside
    /// `IntentDeputy`, relying on `RevealGate`).
    @MainActor
    static func performActivation(
        identifier: String,
        activate: @MainActor (String) async throws -> MenuBarItemActivationOutcome
    ) async throws {
        let outcome = try await activate(identifier)
        switch outcome {
        case .completed:
            return
        case .permissionMissing:
            throw ThawIntentError.accessibilityOff
        case .itemUnavailable:
            throw ThawIntentError.itemUnavailable
        case .identityUnverified:
            throw ThawIntentError.itemIdentityUnverified
        case .activationFailed:
            throw ThawIntentError.itemActivationFailed
        case .zenModeOn:
            throw ThawIntentError.zenModeIsOn
        }
    }
}
