//
//  ThawIntentTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppIntents
import AppKit
import SwiftUI
import Testing
@testable import Thaw

/// Runs body with the intents reading the given app state instead of the live one.
@MainActor
func withIntentAppState<T>(_ appState: AppState?, _ body: () async throws -> T) async rethrows -> T {
    let previous = IntentAppState.provider
    IntentAppState.provider = { appState }
    defer { IntentAppState.provider = previous }
    return try await body()
}

/// The intents run against an AppState that was never set up, so nothing they do reaches the real menu bar.
@MainActor
@Suite("App Intents", .serialized, .scratchDefaults)
struct ThawIntentTests {
    @Test("The provider reads the live app state by default")
    func defaultProviderIsLive() {
        #expect(thawAppState() === LiveApp.appState)
    }

    @Test("Every intent that needs Rebrab reports it is not ready when there is no app state")
    func notReadyWithoutAppState() async {
        await withIntentAppState(nil) {
            await #expect(throws: ThawIntentError.self) { try await HiddenMenuBarItemsSnippet().perform() }
            await #expect(throws: ThawIntentError.self) {
                try await RevealMenuBarItemIntent(itemIdentifier: "x").perform()
            }
            await #expect(throws: ThawIntentError.self) { try await RevealHiddenSectionIntent().perform() }
            await #expect(throws: ThawIntentError.self) { try await ConcealHiddenSectionIntent().perform() }
            let activate = ActivateMenuBarItemIntent()
            activate.item = MenuBarItemEntity(id: "x", name: "X")
            await #expect(throws: ThawIntentError.self) { try await activate.perform() }
            let show = ShowMenuBarItemIntent()
            show.item = activate.item
            await #expect(throws: ThawIntentError.appNotReady) { try await show.perform() }
            let apply = ApplyProfileIntent()
            apply.profile = ProfileEntity(id: UUID().uuidString, name: "Work")
            await #expect(throws: ThawIntentError.self) { try await apply.perform() }
        }
    }

    @Test("The toggle intents finish quietly when Rebrab has not launched yet")
    func togglesWithoutAppState() async throws {
        try await withIntentAppState(nil) {
            _ = try await ToggleHiddenSectionIntent().perform()
            _ = try await ToggleAlwaysHiddenSectionIntent().perform()
            _ = try await ToggleSwapIntent().perform()
            _ = try await ToggleZenModeIntent().perform()
            _ = try await ToggleApplicationMenusIntent().perform()
        }
    }

    @Test("A profile id that is not a UUID is reported as a missing profile")
    func malformedProfileID() async {
        let appState = AppState()
        await withIntentAppState(appState) {
            let intent = ApplyProfileIntent()
            intent.profile = ProfileEntity(id: "not-a-uuid", name: "Old")
            do {
                _ = try await intent.perform()
                Issue.record("Expected the intent to throw")
            } catch let error as ThawIntentError {
                #expect(error == .profileNotFound)
            } catch {
                Issue.record("Unexpected error \(error)")
            }
        }
    }

    @Test("The errors explain themselves to the user")
    func errorMessages() {
        #expect(String(localized: ThawIntentError.appNotReady.localizedStringResource).contains("isn't running"))
        #expect(String(localized: ThawIntentError.profileNotFound.localizedStringResource).contains("no longer exists"))
        #expect(String(localized: ThawIntentError.hidingUnavailable.localizedStringResource).contains("can't hide or show"))
        #expect(String(localized: ThawIntentError.accessibilityOff.localizedStringResource).contains("without Accessibility"))
    }

    @Test("Without Accessibility, listing and opening items answer why instead of what the cache held (ONB-016)")
    func accessibilityOff() async {
        let appState = AppState()
        let item = MenuBarItemEntity(id: "com.example.app:Item", name: "Item")
        await ThawIntentError.$trustOverride.withValue(false) {
            await withIntentAppState(appState) {
                await #expect(throws: ThawIntentError.accessibilityOff) { try await MenuBarItemEntityQuery().suggestedEntities() }
                await #expect(throws: ThawIntentError.accessibilityOff) { try await MenuBarItemEntityQuery().entities(for: [item.id]) }
                await #expect(throws: ThawIntentError.accessibilityOff) { try await HiddenMenuBarItemsSnippet().perform() }
                let activate = ActivateMenuBarItemIntent()
                activate.item = item
                await #expect(throws: ThawIntentError.accessibilityOff) { try await activate.perform() }
                let show = ShowMenuBarItemIntent()
                show.item = item
                await #expect(throws: ThawIntentError.accessibilityOff) { try await show.perform() }
            }
        }
        ThawIntentError.$trustOverride.withValue(true) {
            #expect(throws: Never.self) { try ThawIntentError.requireAccessibility() }
        }
    }

    @Test("While hiding is unavailable, revealing the hidden section fails and leaves hover alone")
    func revealWhileHidingIsUnavailable() async {
        let appState = AppState()
        appState.menuBarManager.showOnHoverAllowed = true
        await withIntentAppState(appState) {
            _ = await #expect(throws: ThawIntentError.hidingUnavailable) { try await RevealHiddenSectionIntent().perform() }
        }
        #expect(appState.menuBarManager.showOnHoverAllowed)
    }

    @Test("While hiding is unavailable, hiding the section and revealing one item fail and change nothing")
    func concealAndRevealItem() async {
        let appState = AppState()
        await withIntentAppState(appState) {
            await #expect(throws: ThawIntentError.hidingUnavailable) { try await ConcealHiddenSectionIntent().perform() }
            await #expect(throws: ThawIntentError.hidingUnavailable) {
                try await RevealMenuBarItemIntent(itemIdentifier: "com.example.item").perform()
            }
        }
        #expect(appState.menuBarManager.showOnHoverAllowed)
        #expect(!appState.menuBarManager.sectionController.isOperational)
    }

    @Test("While hiding is unavailable, the section, swap and Zen toggles fail and leave hover reveal on")
    func togglesWhileHidingIsUnavailable() async throws {
        let appState = AppState()
        await withIntentAppState(appState) {
            await #expect(throws: ThawIntentError.hidingUnavailable) { try await ToggleHiddenSectionIntent().perform() }
            await #expect(throws: ThawIntentError.hidingUnavailable) { try await ToggleAlwaysHiddenSectionIntent().perform() }
            await #expect(throws: ThawIntentError.hidingUnavailable) { try await ToggleSwapIntent().perform() }
            await #expect(throws: ThawIntentError.hidingUnavailable) { try await ToggleZenModeIntent().perform() }
        }
        try await withIntentAppState(appState) {
            _ = try await ToggleApplicationMenusIntent().perform()
        }
        #expect(appState.menuBarManager.showOnHoverAllowed)
        #expect(!appState.menuBarManager.isZenModeActive)
        #expect(!appState.menuBarManager.applicationMenuHider.isHidingApplicationMenus)
    }

    @Test("Opening an item the app does not know reports itemUnavailable")
    func activateUnknownItem() async throws {
        let appState = AppState()
        // Trusted by injection, not by whatever this host's grant is: an untrusted host refuses first (ONB-016).
        await ThawIntentError.$trustOverride.withValue(true) {
            await withIntentAppState(appState) {
                let intent = ActivateMenuBarItemIntent()
                intent.item = MenuBarItemEntity(id: "missing", name: "Missing")
                await #expect(throws: ThawIntentError.itemUnavailable) {
                    _ = try await intent.perform()
                }
            }
        }
        #expect(appState.itemManager.managedItems.isEmpty)
    }

    @Test("The item query lists nothing before launch or when no items are managed")
    func itemQuery() async throws {
        let query = MenuBarItemEntityQuery()
        // Trusted by injection: the query refuses without Accessibility before it looks for an app state (ONB-016).
        let (beforeLaunch, suggested, matched) = try await ThawIntentError.$trustOverride.withValue(true) {
            let beforeLaunch = try await withIntentAppState(nil) {
                try await query.suggestedEntities()
            }
            let (suggested, matched) = try await withIntentAppState(AppState()) {
                try await (query.suggestedEntities(), query.entities(for: ["a", "b"]))
            }
            return (beforeLaunch, suggested, matched)
        }
        #expect(beforeLaunch.isEmpty)
        #expect(suggested.isEmpty)
        #expect(matched.isEmpty)
    }

    @Test("The snippet builds from an empty hidden section")
    func snippetWithNoItems() async throws {
        try await ThawIntentError.$trustOverride.withValue(true) {
            try await withIntentAppState(AppState()) {
                _ = try await HiddenMenuBarItemsSnippet().perform()
                _ = try await ShowHiddenItemsIntent().perform()
            }
        }
    }

    @Test("Glyph widths stay between the icon height and the row budget")
    func glyphWidthClamp() {
        #expect(HiddenMenuBarItemsSnippetView.clampedGlyphWidth(4) == 18)
        #expect(HiddenMenuBarItemsSnippetView.clampedGlyphWidth(30) == 30)
        #expect(HiddenMenuBarItemsSnippetView.clampedGlyphWidth(400) == 60)
    }

    @Test("The snippet view draws rows, the overflow line and the empty state", .requiresDrawing)
    func snippetViewRenders() throws {
        let rows = [
            HiddenMenuBarItemRow(id: "a", name: "Wi-Fi", glyph: Image(systemName: "wifi"), glyphWidth: 18),
            HiddenMenuBarItemRow(id: "b", name: "Battery", glyph: nil, glyphWidth: 24),
        ]
        let full = OffscreenRender(
            HiddenMenuBarItemsSnippetView(rows: rows, overflowCount: 3, canRevealIndividually: true),
            size: CGSize(width: 360, height: 240)
        )
        let empty = OffscreenRender(
            HiddenMenuBarItemsSnippetView(rows: [], overflowCount: 0, canRevealIndividually: false),
            size: CGSize(width: 360, height: 240)
        )
        #expect(full.host.fittingSize.height > empty.host.fittingSize.height)
        #expect(try full.pixels() != empty.pixels())
    }

    @Test("The entities show their names")
    func entityRepresentation() {
        let entity = MenuBarItemEntity(id: "id", name: "Clock")
        #expect(String(localized: entity.displayRepresentation.title) == "Clock")
    }

    @Test("Rebrab publishes ten App Shortcuts with authenticated inventory and show actions")
    func shortcutsList() {
        #expect(ThawShortcuts.appShortcuts.count == 10)
        #expect(ListMenuBarItemsIntent.authenticationPolicy == .requiresAuthentication)
        #expect(ListMenuBarProfilesIntent.authenticationPolicy == .requiresAuthentication)
        #expect(ShowMenuBarItemIntent.authenticationPolicy == .requiresAuthentication)
        #expect(ThawShortcuts.shortcutTileColor == .blue)
    }

    @Test("Show Menu Bar Item takes the picker entity and the snippet buttons stay hidden")
    func discoverability() {
        #expect(ShowMenuBarItemIntent.isDiscoverable)
        #expect(ShowMenuBarItemIntent.authenticationPolicy == .requiresAuthentication)
        #expect(!RevealMenuBarItemIntent.isDiscoverable)
        #expect(!RevealHiddenSectionIntent.isDiscoverable)
        #expect(!ConcealHiddenSectionIntent.isDiscoverable)
        #expect(RevealMenuBarItemIntent(itemIdentifier: "abc").itemIdentifier == "abc")
    }
}
