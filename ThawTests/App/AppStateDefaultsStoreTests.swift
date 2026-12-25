//
//  AppStateDefaultsStoreTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #217: the store a test hands AppState, MenuBarItemManager, AppNavigationState and DisplaySettingsManager is the one
/// their records land in (the failure ledger, the saved order and pins, the navigation keys, the display settings), so a
/// suite with its own store needn't hold the scratch gate for them.
@MainActor
@Suite("A test's own defaults store")
struct AppStateDefaultsStoreTests {
    private let suites = ScratchSuites(prefix: "AppStateDefaultsStore")

    private static let item = MenuBarItem(
        tag: MenuBarItemTag(namespace: .string("com.example.Weatherly"), title: "Forecast"),
        windowID: 9,
        ownerPID: 300,
        sourcePID: 300,
        bounds: CGRect(x: 900, y: 0, width: 24, height: 24),
        title: "Forecast",
        isOnScreen: true
    )

    private static let strandedKey = Defaults.Key.strandedMenuBarItems.rawValue

    @Test("The failure ledger loads from and saves to the store it is given")
    func ledgerUsesItsStore() {
        let store = suites.store()
        let ledger = MenuBarItemFailureLedger(store: store)
        ledger.recordStrand(for: Self.item)
        let saved = store.dictionary(forKey: Self.strandedKey) as? [String: Double]
        #expect(saved?[Self.item.uniqueIdentifier] != nil, "the strand is saved in the given store")
        #expect(store.string(forKey: Defaults.Key.menuBarFailureLedgerVersion.rawValue) != nil)
        // A second ledger on the same store reads the mark back.
        #expect(MenuBarItemFailureLedger(store: store).strandedMarked(Self.item))
        #expect(!MenuBarItemFailureLedger(store: suites.store()).strandedMarked(Self.item), "another store has none")
    }

    @Test("An item manager hands its store to its ledger")
    func managerPassesItsStore() {
        let store = suites.store()
        MenuBarItemManager(defaultsStore: store).failureLedger.recordStrand(for: Self.item)
        #expect((store.dictionary(forKey: Self.strandedKey) as? [String: Double])?[Self.item.uniqueIdentifier] != nil)
    }

    @Test("An item manager saves and loads its order, pins, known items and New Items placement in its store")
    func managerRecordsUseItsStore() {
        let store = suites.store()
        let writer = MenuBarItemManager(defaultsStore: store)
        writer.savedSectionOrder = ["visible": ["com.example.a:A"], "hidden": ["com.example.b:B"]]
        writer.persistSavedSectionOrder()
        writer.pinnedHiddenBundleIDs = ["com.example.b"]
        writer.persistPinnedBundleIDs()
        writer.knownItemIdentifiers = ["com.example.a:A"]
        writer.persistKnownItemIdentifiers()
        writer.newItemsPlacement = .init(sectionKey: "visible", anchorIdentifier: nil, relation: .sectionDefault)
        writer.persistNewItemsPlacementPreference()
        #expect(SavedSectionOrderDefaults.read(from: store) == writer.savedSectionOrder, "the order is in the given store")
        #expect(store.object(forKey: Defaults.Key.newItemsSection.rawValue) as? String == "visible")

        let reader = MenuBarItemManager(defaultsStore: store)
        reader.loadSavedSectionOrder()
        reader.loadPinnedBundleIDs()
        reader.loadKnownItemIdentifiers()
        reader.loadNewItemsPlacementPreference()
        #expect(reader.savedSectionOrder == writer.savedSectionOrder)
        #expect(reader.pinnedHiddenBundleIDs == ["com.example.b"])
        #expect(reader.knownItemIdentifiers == ["com.example.a:A"])
        #expect(reader.newItemsPlacement.sectionKey == "visible")

        let other = MenuBarItemManager(defaultsStore: suites.store())
        other.loadSavedSectionOrder()
        other.loadPinnedBundleIDs()
        #expect(other.savedSectionOrder.isEmpty && other.pinnedHiddenBundleIDs.isEmpty, "another store has none")
    }

    @Test("Display settings load from and save to the store they are given")
    func displaySettingsUseTheirStore() {
        let store = suites.store()
        let writer = DisplaySettingsManager(store: store)
        let configuration = DisplayThawBarConfiguration.defaultConfiguration.withUseThawBar(false)
        writer.configurations = ["display": configuration]
        writer.globalConfiguration = configuration
        writer.knownDisplays = ["display": KnownDisplay(name: "Desk", hasNotch: false)]
        writer.spacingApplyMode = .writeOnly
        #expect(store.data(forKey: Defaults.Key.displayThawBarConfigurations.rawValue) != nil)
        #expect(store.data(forKey: Defaults.Key.globalDisplayConfiguration.rawValue) != nil)

        let reader = DisplaySettingsManager(store: store)
        #expect(reader.configurations["display"] == configuration)
        #expect(reader.globalConfiguration == configuration)
        #expect(reader.knownDisplays["display"]?.name == "Desk")
        #expect(reader.spacingApplyMode == .writeOnly)
        #expect(DisplaySettingsManager(store: suites.store()).configurations["display"] == nil, "another store has none")
    }

    @Test("Navigation state restores, keeps and clears its keys in the store it is given")
    func navigationUsesItsStore() {
        let store = suites.store()
        store.set(SettingsNavigationIdentifier.hotkeys.rawValue, forKey: Defaults.Key.lastSettingsPane.rawValue)
        store.set(["Hotkeys"], forKey: Defaults.Key.hiddenSidebarPanes.rawValue)
        let navigation = AppNavigationState(store: store)
        #expect(navigation.settingsNavigationIdentifier == .hotkeys, "the last pane is read from the given store")
        #expect(store.object(forKey: Defaults.Key.hiddenSidebarPanes.rawValue) == nil, "and the old hidden panes are cleared there")
        navigation.settingsNavigationIdentifier = .general
        #expect(store.string(forKey: Defaults.Key.lastSettingsPane.rawValue) == SettingsNavigationIdentifier.general.rawValue)
    }

    @Test("AppState gives its item manager, navigation state and display settings the same store", .scratchDefaults)
    func appStateThreadsItsStore() {
        let store = suites.store()
        let appState = AppState(defaultsStore: store)
        appState.itemManager.failureLedger.recordStrand(for: Self.item)
        appState.navigationState.settingsNavigationIdentifier = .hotkeys
        appState.itemManager.savedSectionOrder = ["visible": ["com.example.a:A"]]
        appState.itemManager.persistSavedSectionOrder()
        appState.settings.displaySettings.configurations = ["display": .defaultConfiguration.withUseThawBar(true)]
        #expect(SavedSectionOrderDefaults.read(from: store) == ["visible": ["com.example.a:A"]])
        #expect(store.data(forKey: Defaults.Key.displayThawBarConfigurations.rawValue) != nil)
        #expect(SavedSectionOrderDefaults.read(from: Defaults.store).isEmpty)
        #expect(Defaults.store.data(forKey: Defaults.Key.displayThawBarConfigurations.rawValue) == nil)
        #expect((store.dictionary(forKey: Self.strandedKey) as? [String: Double])?[Self.item.uniqueIdentifier] != nil)
        #expect(store.string(forKey: Defaults.Key.lastSettingsPane.rawValue) == SettingsNavigationIdentifier.hotkeys.rawValue)
        // Neither landed in the scratch store this test holds, which is where Defaults.store points now.
        #expect(Defaults.store.dictionary(forKey: Self.strandedKey) == nil)
        #expect(Defaults.store.string(forKey: Defaults.Key.lastSettingsPane.rawValue) == nil)
    }
}
