//
//  SettingsSearchAnchorTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import SwiftUI
import Testing
@testable import Thaw

/// Every search result scrolls to a row: each row entry's id is an anchor in the panes.
@MainActor
@Suite("Settings search anchors")
struct SettingsSearchAnchorTests {
    /// Rows drawn inside ThawUI's About page, which Thaw can't mark.
    private static let unanchored = Set(["about.releases", "about.replayOnboarding"])

    private static let scanned = [
        "Thaw/Settings/SettingsPanes", "Thaw/Panels/Appearance/Editor", "Thaw/Notch",
        "Thaw/Settings/Sync", "Thaw/Settings/Backup",
    ]

    private static func sourceText() throws -> String {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent() // Settings
            .deletingLastPathComponent() // ThawTests
            .deletingLastPathComponent() // <root>
        var text = ""
        for directory in scanned {
            let enumerator = FileManager.default.enumerator(at: root.appending(path: directory), includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                text += try String(contentsOf: url, encoding: .utf8)
            }
        }
        try #require(!text.isEmpty, "pane sources not found from \(#filePath)")
        return text
    }

    private static var rowEntries: [SearchEntry] {
        SearchIndex.entries.filter { !$0.id.hasPrefix("pane.") }
    }

    /// Anchors a pane builds from a value instead of spelling them out, with the ids each one makes. The Shortcuts pane
    /// anchors each action it shows, those with a title, as `hotkeys.<case name>` (HotkeysSettingsPane.hotkeyRecorder).
    private static let interpolated: [String: [String]] = [
        #"hotkeys.\(action)"#: HotkeyAction.allCases.filter { $0.title != nil }.map { "hotkeys.\($0)" },
        #"notch.module.\(entry.id.rawValue)"#: NotchModuleRegistry.offered.map { "notch.module.\($0.id.rawValue)" },
        #"notch.shortcut.\(item.key)"#: NotchSettingsShortcut.offered(for: NotchModuleRegistry.offered.map(\.id)).map { "notch.shortcut.\($0.key)" },
        #"privacy.notchNetwork.\(module.entry.id.rawValue)"#: NotchModuleRegistry.offered
            .filter { !$0.type.networkHosts.isEmpty }
            .map { "privacy.notchNetwork.\($0.id.rawValue)" },
    ]

    /// Every anchor the pane sources set, an interpolated one as the ids it makes.
    private static func anchors(in text: String) -> [String] {
        let direct = text.matches(of: /settingsSearchAnchor\("([^"]+)"\)/).flatMap { match in
            let anchor = String(match.output.1)
            return interpolated[anchor] ?? [anchor]
        }
        // The delay sliders and side pickers pass their IDs into a shared row builder.
        return direct + text.matches(of: /anchor: "(notch\.[^"]+)"/).map { String($0.output.1) }
    }

    @Test("Every row entry has an anchor in the panes")
    func everyRowIsAnchored() throws {
        let text = try Self.sourceText()
        let anchored = Set(Self.anchors(in: text))
        let missing = Self.rowEntries.map(\.id).filter { !Self.unanchored.contains($0) && !text.contains("\"\($0)\"") && !anchored.contains($0) }
        #expect(missing.isEmpty, "Add .settingsSearchAnchor for: \(missing.sorted())")
    }

    /// Anchors on rows the pane hides while layout writes are unavailable, whose entries are left out of search.
    private static let layoutWriteAnchors: Set<String> = ["tools.resetMenuBarLayoutPositions", "tools.layoutBackups"]

    @Test("Every anchor names a search entry")
    func noStaleAnchors() throws {
        let text = try Self.sourceText()
        let ids = Set(SearchIndex.entries.map(\.id))
        // The per-Space rows aren't offered while macOS can't do them per Space; their anchors stay in the pane's source.
        let hidden = (MaintenanceTools.layoutWritesAreAvailable ? [] : Self.layoutWriteAnchors)
            .union(PresentationController.supportsPerSpace ? [] : SearchIndex.perSpaceEntryIDs)
            .union(NotchModuleRegistry.offersPermissions ? [] : ["privacy.notchPermissions"])
            .union(NotchModuleRegistry.current.underTheNotch ? [] : ["notch.showsUnderTheNotch"])
            .union(NotchModuleRegistry.entry("shelf") == nil ? ["notch.filesHold"] : [])
            .union(NotchModuleRegistry.entry("clipboard") == nil ? ["notch.clipboardHold"] : [])
        let stale = Self.anchors(in: text).filter { !ids.contains($0) && !hidden.contains($0) }
        #expect(stale.isEmpty, "Anchors without an entry: \(stale)")
    }

    @Test("Every shipped module and its network permission lead to the matching visible control", .scratchDefaults)
    func notchModules() throws {
        let model = SearchModel()
        let navigation = AppNavigationState()
        let anchored = Set(Self.anchors(in: try Self.sourceText()))
        let entries = SearchIndex.notchEntries
        #expect(Set(entries.map(\.id)).count == entries.count)
        #expect(Set(entries.map(\.id)).isSubset(of: anchored))
        for module in NotchModuleRegistry.offered {
            let id = "notch.module.\(module.id.rawValue)"
            model.searchText = String(localized: module.name)
            #expect(model.openResult(id, in: navigation))
            #expect(navigation.settingsNavigationIdentifier == .notch)
            #expect(navigation.requestedSettingsSection == "Modules")
            #expect(navigation.requestedSettingsRow == id)
            #expect(model.searchText.isEmpty)
            let network = "privacy.notchNetwork.\(module.id.rawValue)"
            #expect((SearchIndex.entry(withID: network) != nil) == !module.type.networkHosts.isEmpty)
        }
    }

    @Test("Notch shortcuts, timeout overrides and module options are searchable before activation", .scratchDefaults)
    func notchSearches() {
        let model = SearchModel()
        let navigation = AppNavigationState()
        for (query, id) in [
            ("Open Notch Tray", "notch.shortcut.suite.openTray"),
            ("Open Files", "notch.shortcut.shelf.openFiles"),
            ("Open Clipboard History", "notch.shortcut.clipboard.openClipboard"),
            ("Files shortcut timeout", "notch.filesHold"),
            ("Clipboard shortcut timeout", "notch.clipboardHold"),
            ("gradient", "notch.trayLeading"),
            ("title only", "notch.trayTrailing"),
            ("retention", "notch.module.clipboard"),
            ("agent hooks", "notch.module.agents"),
            ("Weather network", "privacy.notchNetwork.weather"),
        ] {
            model.searchText = query
            #expect(model.openResult(id, in: navigation), "Search for \(query) should open \(id)")
            #expect(navigation.requestedSettingsRow == id)
            #expect(navigation.settingsNavigationIdentifier == (id.hasPrefix("privacy.") ? .privacy : .notch))
        }
        #expect(!SearchIndex.offers("privacy.notchNetwork.weather", notch: false, notchPermissions: true))
    }

    @Test("A build without a module omits its rows, shortcut and network switch")
    func notchBuildInventory() {
        let none = NotchModuleRegistry(modules: [], underTheNotch: false)
        #expect(SearchIndex.notchEntries(in: none).isEmpty)
        let justShelf = NotchModuleRegistry(modules: NotchModuleRegistry.all.filter { $0.id == "shelf" }, underTheNotch: false)
        let ids = Set(SearchIndex.notchEntries(in: justShelf).map(\.id))
        #expect(ids.contains("notch.filesHold"))
        #expect(ids.contains("notch.shortcut.shelf.openFiles"))
        #expect(!ids.contains("notch.clipboardHold"))
        #expect(!ids.contains("notch.shortcut.clipboard.openClipboard"))
        #expect(!ids.contains("notch.showsUnderTheNotch"))
        #expect(!ids.contains("notch.module.weather"))
        #expect(!ids.contains("privacy.notchNetwork.weather"))
    }

    @Test("Shortcut rows match the bindings the shipped modules declare", .scratchDefaults)
    func notchShortcutBindings() {
        let modules = NotchModuleRegistry.offered
        let declared = modules.flatMap { entry in
            // Constructing a module is inert. Never start it or invoke an action here.
            entry.make().hotkeyActions.map { "\(entry.id.rawValue).\($0.id)" }
        }
        let keys = NotchSettingsShortcut.offered(for: modules.map(\.id)).map(\.key)
        #expect(Set(keys) == Set([NotchSuiteController.openTrayActionKey] + declared))
    }

    @Test("A row hidden while layout writes are unavailable has no search entry")
    func hiddenLayoutWriteRowsAreNotSearchable() {
        let ids = Set(SearchIndex.entries.map(\.id))
        #expect(ids.isDisjoint(with: Self.layoutWriteAnchors) == !MaintenanceTools.layoutWritesAreAvailable)
    }

    @Test("Search offers manual releases and only available notch controls")
    func buildFeatures() {
        let ids = Set(SearchIndex.entries.map(\.id))
        #expect(ids.contains("about.releases"))
        #expect(ids.contains("pane.notch") == NotchModuleRegistry.offersSuite)
        #expect(ids.contains("privacy.notchPermissions") == NotchModuleRegistry.offersPermissions)
        for id in ["about.updateChannel", "privacy.automaticUpdates", "privacy.fetchReleaseNotes", "privacy.showReleaseNotesAfterUpdate"] {
            #expect(!ids.contains(id))
        }
        for id in ["pane.notch", "notch.enabled", "privacy.notchPermissions"] {
            #expect(!SearchIndex.offers(id, notch: false, notchPermissions: false))
            #expect(SearchIndex.offers(id, notch: true, notchPermissions: true))
        }
        #expect(SearchIndex.offers("privacy.widgetsNetworkAccess", notch: false, notchPermissions: false))
    }

    @Test("The documented exceptions are still entries")
    func exceptionsStillExist() {
        let ids = Set(SearchIndex.entries.map(\.id))
        #expect(Self.unanchored.isSubset(of: ids))
    }

    @Test("Under Reduce Motion the flash shows and hides without animating")
    func flashRespectsReduceMotion() {
        #expect(SettingsSearchFlash.animation(reduceMotion: true, appearing: true) == nil)
        #expect(SettingsSearchFlash.animation(reduceMotion: true, appearing: false) == nil)
        #expect(SettingsSearchFlash.animation(reduceMotion: false, appearing: true) != nil)
    }

    @Test("Choosing a result requests its row; a whole page requests none, and a sidebar click clears it", .scratchDefaults)
    func requestsTheRow() throws {
        let navigation = AppNavigationState()
        let row = try #require(Self.rowEntries.first { $0.pane != .general })
        var query = "x"
        SettingsSearchNavigation.selectSearchResult(row, navigationState: navigation, query: &query)
        #expect(navigation.requestedSettingsRow == row.id)
        #expect(navigation.settingsNavigationIdentifier == row.pane)
        #expect(query.isEmpty)

        SettingsSearchNavigation.selectSidebarPane(.general, navigationState: navigation)
        #expect(navigation.requestedSettingsRow == nil)

        let page = try #require(SearchIndex.entries.first { $0.id.hasPrefix("pane.") })
        SettingsSearchNavigation.selectSearchResult(page, navigationState: navigation, query: &query)
        #expect(navigation.requestedSettingsRow == nil)
    }

    @Test("A row is found by its entry id")
    func lookup() throws {
        let row = try #require(Self.rowEntries.first)
        #expect(SearchIndex.entry(withID: row.id)?.titleText == row.titleText)
        #expect(SearchIndex.entry(withID: "nowhere") == nil)
    }

    @Test("A second jump to the same row cancels the first jump's pending clear", .scratchDefaults)
    func newerJumpKeepsItsHighlight() async throws {
        let navigation = AppNavigationState()
        let disarm = SettingsSearchDisarm()
        navigation.highlightedSettingsRow = "row"
        disarm.schedule("row", on: navigation, after: .milliseconds(20))
        // The second jump arms the same row again before the first clear is due.
        navigation.highlightedSettingsRow = "row"
        disarm.schedule("row", on: navigation, after: .seconds(30))
        try await Task.sleep(for: .milliseconds(300))
        #expect(navigation.highlightedSettingsRow == "row", "the first jump's clear was cancelled")
    }

    @Test("A jump's highlight clears once the flash is over", .scratchDefaults)
    func highlightClears() async throws {
        let navigation = AppNavigationState()
        let disarm = SettingsSearchDisarm()
        navigation.highlightedSettingsRow = "row"
        disarm.schedule("row", on: navigation, after: .milliseconds(10))
        for _ in 0 ..< 200 where navigation.highlightedSettingsRow != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(navigation.highlightedSettingsRow == nil)
    }
}
