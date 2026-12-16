//
//  ThawActionIntents.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

// App Intents surface for the rebrab:// control plane.
//
// Thin clients like rebrabctl: perform() forwards to HotkeyAction. An
// intent needing more than one line of dispatch belongs in HotkeyAction first.
//
// Interactive actions require an unlocked device, including the buttons in a
// hidden-items result. The system Focus filter is independent. ThawShortcuts
// below keeps the ten spoken actions together.

import AppIntents
import AppKit

/// Shared lookup of the live AppState for every intent file in this folder.
/// Nil only before the app has finished launching. See LiveApp for why NSApp.delegate is not used.
@MainActor
func thawAppState() -> AppState? {
    IntentAppState.provider()
}

/// Where the intents find the app state. The app never changes it; tests point
/// it at a scratch AppState so an intent's perform runs without the live one.
@MainActor
enum IntentAppState {
    static var provider: () -> AppState? = { LiveApp.appState }
}

// MARK: - Actions

struct ToggleHiddenSectionIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    static nonisolated(unsafe) var title: LocalizedStringResource = "Toggle Hidden Menu Bar Items"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "Show or hide the Hidden section of the menu bar.",
        categoryName: "Menu Bar"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let appState = thawAppState() else { return .result() }
        guard appState.menuBarManager.sectionController.isHidingAvailable else {
            throw ThawIntentError.hidingUnavailable
        }
        let hidden = appState.menuBarManager.section(withName: .hidden)?.isHidden ?? false
        try ThawIntentError.refuseDuringZen(.toggleHidden, wouldOpen: hidden, appState: appState)
        HotkeyAction.toggleHiddenSection.perform(appState: appState)
        return .result()
    }
}

struct ToggleAlwaysHiddenSectionIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    static nonisolated(unsafe) var title: LocalizedStringResource = "Toggle Always Hidden Menu Bar Items"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "Show or hide the Always Hidden section of the menu bar.",
        categoryName: "Menu Bar"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let appState = thawAppState() else { return .result() }
        guard appState.menuBarManager.sectionController.isHidingAvailable else {
            throw ThawIntentError.hidingUnavailable
        }
        let hidden = appState.menuBarManager.section(withName: .alwaysHidden)?.isHidden ?? false
        try ThawIntentError.refuseDuringZen(.toggleAlwaysHidden, wouldOpen: hidden, appState: appState)
        HotkeyAction.toggleAlwaysHiddenSection.perform(appState: appState)
        return .result()
    }
}

struct ToggleSwapIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    static nonisolated(unsafe) var title: LocalizedStringResource = "Swap Shown and Hidden Items"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "Trade the shown and hidden menu bar items, or trade them back.",
        categoryName: "Menu Bar"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let appState = thawAppState() else { return .result() }
        guard appState.menuBarManager.sectionController.isHidingAvailable else {
            throw ThawIntentError.hidingUnavailable
        }
        HotkeyAction.toggleSwap.perform(appState: appState)
        return .result()
    }
}

struct ToggleZenModeIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    static nonisolated(unsafe) var title: LocalizedStringResource = "Toggle Zen Mode"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "Hide every managed menu bar item until toggled again.",
        categoryName: "Menu Bar"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let appState = thawAppState() else { return .result() }
        guard appState.menuBarManager.sectionController.isHidingAvailable else {
            throw ThawIntentError.hidingUnavailable
        }
        HotkeyAction.toggleZenMode.perform(appState: appState)
        return .result()
    }
}

struct ToggleApplicationMenusIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    static nonisolated(unsafe) var title: LocalizedStringResource = "Toggle Application Menus"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "Show or hide the frontmost application's menus.",
        categoryName: "Menu Bar"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let appState = thawAppState() else { return .result() }
        HotkeyAction.toggleApplicationMenus.perform(appState: appState)
        return .result()
    }
}

struct OpenThawSettingsIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    static nonisolated(unsafe) var title: LocalizedStringResource = "Open Rebrab Settings"
    static nonisolated(unsafe) var description: IntentDescription? = IntentDescription(
        "Open the Rebrab settings window.",
        categoryName: "Menu Bar"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        LiveApp.delegate?.openSettingsWindow()
        return .result()
    }
}

// MARK: - Shortcut phrases

/// The App Shortcuts Rebrab publishes to Siri, Spotlight and the Shortcuts app.
///
/// Only spoken-worthy actions get one; each costs Spotlight and Siri space.
/// Siri matches literally, hence several phrasings. A phrase without
/// \(.applicationName) is dropped at build time.
struct ThawShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor {
        .blue
    }

    static var appShortcuts: [AppShortcut] {
        // Presents the interactive snippet, so it is phrased as both a
        // command and a question.
        AppShortcut(
            intent: ShowHiddenItemsIntent(),
            phrases: [
                "Show hidden menu bar items in \(.applicationName)",
                "What is \(.applicationName) hiding",
                "List \(.applicationName) hidden items",
            ],
            shortTitle: "Show Hidden Items",
            systemImageName: "eye"
        )
        // Without parameterPresentation, an unspoken profile has no options
        // to suggest and the phrase dead-ends.
        AppShortcut(
            intent: ApplyProfileIntent(),
            phrases: [
                "Apply \(\.$profile) profile in \(.applicationName)",
                "Switch \(.applicationName) to \(\.$profile)",
                "Use \(\.$profile) in \(.applicationName)",
            ],
            shortTitle: "Apply Profile",
            systemImageName: "square.stack.3d.up",
            parameterPresentation: ParameterPresentation(
                for: \.$profile,
                summary: Summary("Apply \(\.$profile)"),
                optionsCollections: {
                    OptionsCollection(
                        ProfileEntityQuery(),
                        title: "Menu Bar Profiles",
                        systemImageName: "square.stack.3d.up"
                    )
                }
            )
        )
        AppShortcut(
            intent: ToggleHiddenSectionIntent(),
            phrases: [
                "Toggle hidden menu bar items in \(.applicationName)",
                "Reveal the menu bar with \(.applicationName)",
            ],
            shortTitle: "Toggle Hidden Items",
            systemImageName: "menubar.dock.rectangle"
        )
        AppShortcut(
            intent: ToggleSwapIntent(),
            phrases: [
                "Swap menu bar items in \(.applicationName)",
                "Swap the menu bar with \(.applicationName)",
            ],
            shortTitle: "Swap Items",
            systemImageName: "arrow.left.arrow.right"
        )
        AppShortcut(
            intent: ToggleZenModeIntent(),
            phrases: [
                "Toggle zen mode in \(.applicationName)",
                "Turn on zen mode in \(.applicationName)",
            ],
            shortTitle: "Toggle Zen Mode",
            systemImageName: "leaf"
        )
        AppShortcut(
            intent: ActivateMenuBarItemIntent(),
            phrases: [
                "Open \(\.$item) in \(.applicationName)",
                "Open the \(\.$item) menu bar item with \(.applicationName)",
            ],
            shortTitle: "Open Menu Bar Item",
            systemImageName: "cursorarrow.rays",
            parameterPresentation: ParameterPresentation(
                for: \.$item,
                summary: Summary("Open \(\.$item)"),
                optionsCollections: {
                    OptionsCollection(
                        MenuBarItemEntityQuery(),
                        title: "Menu Bar Items",
                        systemImageName: "menubar.rectangle"
                    )
                }
            )
        )
        AppShortcut(
            intent: ShowMenuBarItemIntent(),
            phrases: [
                "Show \(\.$item) with \(.applicationName)",
                "Reveal \(\.$item) in \(.applicationName)",
            ],
            shortTitle: "Show Menu Bar Item",
            systemImageName: "menubar.rectangle",
            parameterPresentation: ParameterPresentation(
                for: \.$item,
                summary: Summary("Show \(\.$item)"),
                optionsCollections: {
                    OptionsCollection(
                        MenuBarItemEntityQuery(),
                        title: "Menu Bar Items",
                        systemImageName: "menubar.rectangle"
                    )
                }
            )
        )
        AppShortcut(
            intent: ListMenuBarItemsIntent(),
            phrases: [
                "List menu bar items in \(.applicationName)",
                "Get menu bar items with \(.applicationName)",
            ],
            shortTitle: "List Menu Bar Items",
            systemImageName: "list.bullet"
        )
        AppShortcut(
            intent: ListMenuBarProfilesIntent(),
            phrases: [
                "List my profiles in \(.applicationName)",
                "Show my \(.applicationName) profiles",
            ],
            shortTitle: "List Menu Bar Profiles",
            systemImageName: "square.stack.3d.up"
        )
        AppShortcut(
            intent: OpenThawSettingsIntent(),
            phrases: [
                "Open \(.applicationName) settings",
                "Configure \(.applicationName)",
            ],
            shortTitle: "Open Settings",
            systemImageName: "gearshape"
        )
    }
}
