//
//  ListMenuBarItemsIntent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents
import MenuBarModel

/// A menu bar section, as a Shortcuts value: the section of a listed item, and List Menu Bar Items' filter. The raw values
/// are `MenuBarSectionName`'s and must never change, since a saved shortcut stores them.
nonisolated enum MenuBarSectionAppEnum: String, AppEnum {
    case visible
    case hidden
    case alwaysHidden

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Menu Bar Section"
    }

    static var caseDisplayRepresentations: [MenuBarSectionAppEnum: DisplayRepresentation] {
        [
            .visible: "Visible",
            .hidden: "Hidden",
            .alwaysHidden: "Always Hidden",
        ]
    }

    init(_ name: MenuBarSectionName) {
        switch name {
        case .visible: self = .visible
        case .hidden: self = .hidden
        case .alwaysHidden: self = .alwaysHidden
        }
    }

    var name: MenuBarSectionName {
        switch self {
        case .visible: .visible
        case .hidden: .hidden
        case .alwaysHidden: .alwaysHidden
        }
    }
}

extension MenuBarItemEntity {
    /// The one place an item becomes an entity. A screened item (behind a reveal lock) keeps only its ID, for a saved
    /// shortcut's gated open, under a generic name, with no section and no app (MB-SEC-056).
    @MainActor
    static func make(_ item: MenuBarItem, section: MenuBarSectionName?, screened: Bool) -> MenuBarItemEntity {
        guard !screened else {
            return MenuBarItemEntity(id: item.uniqueIdentifier, name: String(localized: "A menu bar item in a locked section"))
        }
        return MenuBarItemEntity(
            id: item.uniqueIdentifier,
            name: MenuBarItemDisplayName.displayName(for: item),
            section: section.map(MenuBarSectionAppEnum.init),
            bundleIdentifier: SettingsURIHandler.itemBundleIdentifier(item)
        )
    }
}

/// Lists the menu bar's items as entities Open Menu Bar Item takes (SET-021). Reading them uses Rebrab's Accessibility for
/// whichever shortcut runs it, so it needs Menu Bar Access in this launch, as `list-items` does (`IntentDeputy`).
struct ListMenuBarItemsIntent: AppIntent {
    static nonisolated(unsafe) var title: LocalizedStringResource = "List Menu Bar Items"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "List the items in your menu bar, in the order Rebrab's Layout shows them. Items in a locked section aren't listed. The first run after Rebrab starts or your Mac locks or sleeps asks you to allow it at the Mac.",
        categoryName: "Menu Bar"
    )

    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Section", description: "Only this section's items. Leave it empty for every section.")
    var section: MenuBarSectionAppEnum?

    static nonisolated(unsafe) var parameterSummary: some ParameterSummary {
        Summary("List menu bar items in \(\.$section)")
    }

    private static let diagLog = DiagLog(category: "AppIntents")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[MenuBarItemEntity]> {
        let section = section
        // Its dialog runs from the run loop, as a URL's does, so Off or End from Settings can withdraw it (#414).
        return try .result(value: await Self.listFromRunLoop { try Self.listing(only: section) })
    }

    /// What one run read, and the Menu Bar Access epoch its yes stood under when it read it.
    struct Listing {
        let entities: [MenuBarItemEntity]
        let epoch: Int
    }

    /// Reads from the run loop (`IntentDeputy.onRunLoop`), then hands the items over only if Menu Bar Access hasn't ended
    /// since the read. This job resumes behind whatever is already on the main queue, and an End or Off from Settings
    /// may be there: it commits, and Settings confirms it, before the items would leave. A URL delivery is checked the
    /// same way (#414, §2.2).
    @MainActor
    static func listFromRunLoop(
        grants: SettingsURIDeputyGrants = .shared,
        _ read: @escaping @MainActor @Sendable () throws -> Listing
    ) async throws -> [MenuBarItemEntity] {
        let listing = try await IntentDeputy.onRunLoop(read)
        guard grants.epoch == listing.epoch else {
            diagLog.info("List Menu Bar Items: not delivered: Menu Bar Access ended after the read")
            throw ThawIntentError.allowAtTheMac
        }
        return listing.entities
    }

    /// The order of `perform` (the closure's D1g): the app, Accessibility and a published bar, then whether anyone could
    /// answer at the Mac, then the yes, then the first three again, since a dialog may have been up a while. No dialog is
    /// raised once a step before it has failed.
    /// The dialog is asked through the same gate, grants and session `IntentDeputy.admit` checks (#414); only the dialog
    /// runner below it, run, is a stand-in in a test. ask replaces the whole question.
    @MainActor
    static func list(
        only section: MenuBarSectionAppEnum?,
        gate: SettingsURIApprovalGate = .shared,
        grants: SettingsURIDeputyGrants = .shared,
        session: IntentDeputy.Session = .live,
        ask: (() -> Bool)? = nil,
        run: @escaping IntentDeputy.DialogRunner = { SettingsURIApprovalAlert.runBounded($0, timeout: $1, shouldClose: $2) }
    ) throws -> [MenuBarItemEntity] {
        try listing(only: section, gate: gate, grants: grants, session: session, ask: ask, run: run).entities
    }

    /// `list`, with the epoch the run's yes stood under when it read the items, for `listFromRunLoop` to check.
    @MainActor
    static func listing(
        only section: MenuBarSectionAppEnum?,
        gate: SettingsURIApprovalGate = .shared,
        grants: SettingsURIDeputyGrants = .shared,
        session: IntentDeputy.Session = .live,
        ask: (() -> Bool)? = nil,
        run: @escaping IntentDeputy.DialogRunner = { SettingsURIApprovalAlert.runBounded($0, timeout: $1, shouldClose: $2) }
    ) throws -> Listing {
        let ready = try readyAppState()
        let isZen: @MainActor () -> Bool = { ready.menuBarManager.isZenModeActive }
        let ask = ask ?? { IntentDeputy.ask(gate: gate, grants: grants, session: session, isZenModeActive: isZen, run: run) }
        let admission = IntentDeputy.admit(.read, grants: grants, session: session, isZenModeActive: isZen, ask: ask)
        if case let .stop(reason, code) = admission {
            diagLog.info("List Menu Bar Items: not run: \(reason)")
            // During Zen nothing is asked, and Shortcuts says why (MB-REV-016b).
            throw code == .zenActive ? ThawIntentError.zenModeIsOn : ThawIntentError.allowAtTheMac
        }
        let epoch = grants.epoch
        let entities = try listed(appState: readyAppState(), only: section)
        diagLog.info("List Menu Bar Items: listed \(entities.count) item(s)")
        return Listing(entities: entities, epoch: epoch)
    }

    /// The app state, once Accessibility is on and a read of the bar has been published.
    @MainActor
    private static func readyAppState() throws -> AppState {
        guard let appState = thawAppState() else { throw ThawIntentError.appNotReady }
        try ThawIntentError.requireAccessibility()
        // The published cache is empty until the first read is published, and then a list would be empty for that reason.
        guard !appState.itemManager.itemCache.managedItems.isEmpty else { throw ThawIntentError.menuBarNotReadYet }
        return appState
    }

    /// The items, section by section, in the order Layout shows (`DisplayedItemInventory`, which is
    /// `MenuBarItemManager.publishedListing` as Layout asks for it). Each item's section is the listing's bucket: while
    /// Always Hidden is off, an item assigned to it is listed as Hidden. `list-items` lists the same items, order and sections
    /// (`SettingsURIHandler.launcherItems(fromListing:unlocked:)`, #394).
    ///
    /// The screen is by assignment (`RevealGate.unlockedItems`): an item in a locked section isn't listed, nor is its count
    /// given, even while a per-item reveal shows it. That's on purpose, so don't "fix" it. Only items a press can act on
    /// are listed, each once, with no cap.
    @MainActor
    static func listed(appState: AppState, only section: MenuBarSectionAppEnum?) -> [MenuBarItemEntity] {
        let gate = appState.menuBarManager.revealGate
        return DisplayedItemInventory.listedItems(
            in: DisplayedItemInventory.cache(appState: appState),
            including: { name in section.map { $0.name == name } ?? true },
            unlocked: { gate.unlockedItems($0) }
        ).map { .make($0.item, section: $0.section, screened: false) }
    }
}
