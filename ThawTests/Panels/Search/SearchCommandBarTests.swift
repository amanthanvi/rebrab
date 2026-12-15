//
//  SearchCommandBarTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import SwiftUI
import Testing
@testable import Thaw
import ThawUI

/// The search panel as a command bar, hosted off screen: profiles, actions and apps under their
/// headings beside the menu bar items, and the footer following the modifiers held.
///
/// Set TEST_RUNNER_SEARCH_SCREENSHOT_DIR when running xcodebuild test to also save a PNG of each look.
@MainActor
@Suite("Search command bar", .serialized, .scratchDefaults)
struct SearchCommandBarTests {
    private typealias World = LayoutEditorWorld

    @MainActor
    private final class Harness {
        let world: World
        let panel = MenuBarSearchPanel()
        let render: OffscreenRender<MenuBarSearchRootView>

        var model: MenuBarSearchModel {
            panel.model
        }

        init(
            _ presentation: SearchPresentation = .extended,
            world: World = World(),
            visible: [MenuBarItem] = [],
            hidden: [MenuBarItem] = [],
            alwaysHidden: [MenuBarItem] = [],
            commands: [SearchCommand] = []
        ) {
            self.world = world
            world.seat(visible, in: .visible)
            world.seat(hidden, in: .hidden)
            world.seat(alwaysHidden, in: .alwaysHidden)
            let all = visible + hidden + alwaysHidden
            // Items owned by the test process all take its name, so each gets its title as a custom name.
            Defaults.set(
                Dictionary(all.map { ($0.uniqueIdentifier, $0.title ?? "") }, uniquingKeysWith: { first, _ in first }),
                forKey: .menuBarItemCustomNames
            )
            panel.performSetup(with: world.appState, displayInvalidations: PassthroughSubject<Void, Never>())
            panel.model.isAccessibilityTrusted = { true }
            panel.model.commandSource = { commands }
            world.appState.navigationState.isSearchPresented = true
            let root = MenuBarSearchRootView(appState: world.appState, panel: panel, presentation: presentation)
            render = OffscreenRender(root, size: SearchPanelGeometry.windowSize(isCollapsed: false))
        }

        func settle(_ condition: () -> Bool) async {
            await render.settle(within: .seconds(10), until: condition)
        }

        /// The shortcut follows the title in the button's accessibility label.
        func footerButton(_ titles: String...) throws -> NSObject {
            try #require(render.elements().last {
                guard OffscreenAccessibility.role(of: $0) == .button, let label = OffscreenAccessibility.label(of: $0) else { return false }
                return titles.contains(where: label.hasPrefix)
            })
        }

        /// Wait for the field to draw the edit even when the result list stays the same.
        func waitForField(_ text: String) async throws {
            let drawn = await render.settle(within: .seconds(10)) {
                render.views(NSTextField.self).contains { $0.stringValue == text }
            }
            try #require(drawn)
        }
    }

    /// Writes the render as a PNG when a screenshot folder is given; otherwise does nothing.
    private static func save(_ render: OffscreenRender<some View>, as name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["SEARCH_SCREENSHOT_DIR"] else {
            return
        }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try render.png().write(to: directory.appending(path: "\(name).png"))
    }

    private static func profile(_ name: String, active: Bool = false) -> [SearchCommand] {
        let profile = ProfileMetadata(id: UUID(), name: name, createdAt: Date(), modifiedAt: Date())
        return SearchCommand.profileCommands([profile], activeID: active ? profile.id : nil)
    }

    private static func app(_ name: String) -> SearchCommand {
        SearchAppCatalog.command(named: name, at: URL(fileURLWithPath: "/Applications/\(name).app"))
    }

    // MARK: Results

    @Test("Matching commands list under their headings after the items, which gain a heading of their own", .requiresDrawing)
    func commandsFollowItems() async throws {
        let zen = World.item("Zenith Clock")
        let commands = Self.profile("Zen Desk") + SearchCommand.actionCommands + [Self.app("Zenmap"), Self.app("Notes")]
        let harness = Harness(visible: [zen, World.item("Wi-Fi")], commands: commands)
        await harness.settle { harness.model.results.count == 2 }

        harness.model.searchText = "zen"
        await harness.settle { harness.model.results.count > 2 }
        let results = harness.model.results

        #expect(results.first?.item != nil, "the item match leads")
        #expect(results.first?.section == MenuBarSearchModel.itemsHeading)
        let headings = results.compactMap(\.section).reduce(into: [String]()) { if $1 != $0.last { $0.append($1) } }
        #expect(headings == [
            MenuBarSearchModel.itemsHeading, SearchCommand.Group.profiles.title, SearchCommand.Group.actions.title, SearchCommand.Group.apps.title,
        ])
        #expect(results.compactMap(\.command).map(\.title).contains("Zenmap"))
        #expect(!results.compactMap(\.command).map(\.title).contains("Notes"), "an unrelated app is not listed")
        #expect(Set(results.map(\.id)).count == results.count)
        try Self.save(harness.render, as: "qs010-command-bar-profiles-actions")
    }

    @Test("Items that match alone keep their rows free of headings", .requiresDrawing)
    func itemsAloneHaveNoHeading() async {
        let beta = World.item("Beta")
        let harness = Harness(visible: [World.item("Alpha"), beta], commands: SearchCommand.actionCommands)
        await harness.settle { harness.model.results.count == 2 }

        harness.model.searchText = "Beta"
        await harness.settle { harness.model.results.first?.section == nil && !harness.model.results.isEmpty }
        #expect(harness.model.results.first?.id == MenuBarSearchModel.ItemID(beta))
        #expect(
            harness.model.results.allSatisfy { $0.section == nil && $0.item != nil },
            "\(harness.model.results.map { ($0.section ?? "-", $0.command?.title ?? "item") })"
        )
    }

    @Test("Nothing typed lists items only, and commands wait for two letters", .requiresDrawing)
    func commandsNeedAQuery() async {
        let harness = Harness(visible: [World.item("Alpha")], commands: SearchCommand.actionCommands)
        await harness.settle { harness.model.results.count == 1 }
        #expect(harness.model.results.allSatisfy { $0.command == nil })

        harness.model.searchText = "z"
        await harness.settle { harness.model.searchText == "z" }
        #expect(harness.model.results.allSatisfy { $0.command == nil }, "one letter finds no commands")
    }

    @Test("A command row can be highlighted and walked to, but offers no rename or item menu", .requiresDrawing)
    func commandRowKeyboard() async {
        let harness = Harness(visible: [World.item("Zenith Clock")], commands: SearchCommand.actionCommands)
        await harness.settle { harness.model.results.count == 1 }
        harness.model.searchText = "zen"
        await harness.settle { harness.model.results.count > 1 }

        harness.model.selectFirstRow()
        harness.model.moveSelection(by: 1)
        let selected = harness.model.selectedResult
        #expect(selected?.command?.kind == .run(.toggleZenMode))
        #expect(harness.panel.selectedItem == nil, "no item behind it, so the item shortcuts have nothing to act on")

        harness.panel.beginRenamingSelection()
        #expect(harness.model.renameSession == nil)

        harness.model.moveSelection(by: -1)
        #expect(harness.model.selectedResult?.item != nil)
        #expect(harness.model.moveSelection(toSectionFromCurrentBy: 1, wraps: false), "Tab reaches the commands' heading")
        #expect(harness.model.selectedResult?.command != nil)
    }

    @Test("Clear Search restores the item list and the shortcut bar offers only useful jumps", .requiresDrawing)
    func clearSearch() async throws {
        Defaults.set(true, forKey: .showSearchShortcutBar)
        let harness = Harness(visible: [World.item("Calendar"), World.item("Clock")], commands: [Self.app("Calendar")])
        await harness.settle { harness.model.results.count == 2 }
        harness.model.searchText = "cal"
        await harness.settle { harness.model.canJumpBetweenSections }
        let next = try harness.footerButton("Next Section")
        var spoken = [String]()
        harness.panel.activationEnvironment.announce = { spoken.append($0()) }
        OffscreenAccessibility.press(next)
        await harness.settle { harness.model.selectedResult?.command != nil }
        let app = try #require(harness.model.selectedResult)
        #expect(app.command?.group == .apps && spoken == [MenuBarSearchAnnouncement.row(app)])
        try harness.render.press("Clear Search")
        await harness.settle { harness.model.searchText.isEmpty && harness.model.results.allSatisfy { $0.item != nil } }
        #expect(harness.model.results.count == 2)
        #expect(harness.model.selection == harness.model.results.first?.id)
        #expect(!harness.render.texts().contains { $0.hasPrefix("Next Section") })
        #expect(harness.render.elements(role: .button, label: "Clear Search").isEmpty)
    }

    @Test("A nonempty field always has one clear button, even when a message covers the list", .requiresDrawing, arguments: [
        ("unknown", true, true), ("unknown", false, true), ("unknown", true, false), ("   ", true, false),
    ])
    func clearWhenCovered(query: String, access: Bool, hasItems: Bool) async throws {
        let harness = Harness(visible: hasItems ? [World.item("Calendar")] : [])
        harness.model.isAccessibilityTrusted = { access }
        harness.model.searchText = query
        try await harness.waitForField(query)
        #expect(harness.render.elements(role: .button, label: "Clear Search").count == 1)
        try harness.render.press("Clear Search")
        try await harness.waitForField("")
        #expect(harness.model.searchText.isEmpty)
    }

    @Test("Reverting an edit before redraw restores the list even if a key already searched the edit", .requiresDrawing, arguments: ["", "cal"])
    func revertAfterKey(original: String) async throws {
        let harness = Harness(visible: [World.item("Calendar"), World.item("Clock")])
        harness.model.searchText = original
        await harness.settle { !harness.model.needsQueryRefresh && !harness.model.results.isEmpty }
        let originalRows = harness.model.results.map(\.id)
        var spoken = [String]()
        harness.panel.activationEnvironment.announce = { spoken.append($0()) }
        harness.model.searchText = "clock"
        #expect(try harness.panel.handleKeyDown(harness.panel.testKey(.upArrow)) == nil)
        let clock = try #require(harness.model.selectedResult)
        try #require(clock.title == "Clock")
        harness.model.searchText = original
        await harness.settle { !harness.model.needsQueryRefresh }
        #expect(harness.model.results.map(\.id) == originalRows)
        #expect(harness.model.selection == originalRows.first)
        var expected = [MenuBarSearchAnnouncement.row(clock)]
        if !original.isEmpty { expected.append(MenuBarSearchAnnouncement.results(harness.model.results)) }
        #expect(spoken == expected)
    }

    @Test("An edit during a result announcement can return to the same query before the next draw", .requiresDrawing)
    func consecutiveEdits() async throws {
        let harness = Harness(visible: [World.item("Notes"), World.item("Clock")])
        await harness.settle { harness.model.results.count == 2 }
        let key = try harness.panel.testKey(.upArrow)
        var spoken = [String]()
        harness.panel.activationEnvironment.announce = { [weak panel = harness.panel] message in
            spoken.append(message())
            guard spoken.count == 1, let panel else { return }
            // Interrupt the first refresh before SwiftUI observes the list it just built.
            panel.model.searchText = "clock"
            #expect(panel.handleKeyDown(key) == nil)
            #expect(panel.model.selectedResult?.title == "Clock")
            panel.model.searchText = "notes"
        }

        harness.model.searchText = "notes"
        await harness.settle { spoken.count == 3 }
        #expect(harness.model.results.map(\.title) == ["Notes"])
        #expect(!harness.model.needsQueryRefresh)
        #expect(spoken.count == 3 && spoken.first == spoken.last)
    }

    @Test("Next Section jumps within the latest query even when the button predates the edit", .requiresDrawing)
    func jumpAfterEdit() async throws {
        Defaults.set(true, forKey: .showSearchShortcutBar)
        let harness = Harness(visible: [World.item("Calendar"), World.item("Clock")], commands: [Self.app("Calendar"), Self.app("Clock")])
        harness.model.searchText = "cal"
        await harness.settle { harness.model.canJumpBetweenSections }
        let next = try harness.footerButton("Next Section")
        var spoken = [String]()
        harness.panel.activationEnvironment.announce = { spoken.append($0()) }
        harness.model.searchText = "clock"
        OffscreenAccessibility.press(next)
        try await harness.waitForField("clock")
        let result = try #require(harness.model.selectedResult)
        #expect(result.command?.title == "Clock")
        #expect(spoken == [MenuBarSearchAnnouncement.row(result)])
    }

    @Test("An old footer button cannot open or retarget a row after an edit", .requiresDrawing, arguments: [false, true])
    func footerTargetAfterEdit(navigate: Bool) async throws {
        Defaults.set(true, forKey: .showSearchShortcutBar)
        let harness = Harness(visible: [World.item("Calendar"), World.item("Clock")])
        let panel = harness.panel
        _ = panel.activationState.beginShowing()
        var attempts = 0
        panel.activationEnvironment.readWindowDisplay = { _ in
            attempts += 1
            return nil
        }
        harness.model.searchText = "cal"
        await harness.settle { harness.model.selectedResult?.title == "Calendar" }
        let open = try harness.footerButton("Click Item", "Show Item")
        harness.model.searchText = "clock"
        if navigate { #expect(try panel.handleKeyDown(panel.testKey(.upArrow)) == nil) }
        OffscreenAccessibility.press(open)
        try await harness.waitForField("clock")
        #expect(attempts == 0)
        #expect(harness.model.selectedResult?.title == "Clock")
    }

    @Test("Returning to an empty result speaks once if a key announced an intervening match", .requiresDrawing)
    func emptyAfterTwoKeys() async throws {
        let harness = Harness(visible: [World.item("Clock")])
        harness.model.searchText = "notes"
        try await harness.waitForField("notes")
        let key = try harness.panel.testKey(.upArrow)
        var spoken = [String]()
        harness.panel.activationEnvironment.announce = { spoken.append($0()) }
        harness.model.searchText = "clock"
        #expect(harness.panel.handleKeyDown(key) == nil)
        let clock = try #require(harness.model.selectedResult)
        harness.model.searchText = "notes"
        #expect(harness.panel.handleKeyDown(key) == nil)
        await harness.settle { spoken.count == 2 }
        #expect(harness.model.results.isEmpty)
        #expect(spoken == [MenuBarSearchAnnouncement.row(clock), MenuBarSearchAnnouncement.results([])])
    }

    @Test("VoiceOver ignores trailing space but still reports no matches after Down before redraw", .requiresDrawing)
    func announceEmptyAfterNavigation() async throws {
        let harness = Harness(visible: [World.item("Calendar")], commands: [Self.app("Clock")])
        harness.model.searchText = "cal"
        await harness.settle { harness.model.selectedResult?.title == "Calendar" && !harness.model.needsQueryRefresh }
        var spoken = [String]()
        harness.panel.activationEnvironment.announce = { spoken.append($0()) }
        harness.model.searchText = "cal "
        try await harness.waitForField("cal ")
        #expect(spoken.isEmpty)

        harness.model.searchText = "zzzzqq"
        #expect(try harness.panel.handleKeyDown(harness.panel.testKey(.downArrow)) == nil)
        #expect(harness.model.results.isEmpty)
        await harness.settle { !spoken.isEmpty }
        #expect(spoken == [MenuBarSearchAnnouncement.results([])])
    }

    @Test("Rename on an app result leaves the query announcement to the list", .requiresDrawing)
    func renameOnCommandBeforeRedraw() async throws {
        let harness = Harness(visible: [World.item("Calendar")], commands: [Self.app("Clock")])
        await harness.settle { harness.model.results.count == 1 }
        var spoken = [String]()
        harness.panel.activationEnvironment.announce = { spoken.append($0()) }

        harness.model.searchText = "clock"
        #expect(try harness.panel.handleKeyDown(harness.panel.testKey(.e, .command)) == nil)
        try #require(harness.model.selectedResult?.command?.title == "Clock")
        try await harness.waitForField("clock")
        #expect(harness.model.renameSession == nil)
        #expect(spoken == [MenuBarSearchAnnouncement.results(harness.model.results)])
    }

    @Test("A relock before redraw corrects a spoken selection only when the row disappears", .requiresDrawing, arguments: [
        ("cal", KeyCode.upArrow), ("cal", KeyCode.tab), ("cal", KeyCode.downArrow), ("notes", KeyCode.upArrow),
    ])
    func grantExpiresBeforeRedraw(query: String, code: KeyCode) async throws {
        let lists = try RevealLockListsWorld()
        let calendar = World.item("Calendar")
        let notes = World.item("Calendar Notes")
        lists.installLive([(calendar.uniqueIdentifier, .visible), (notes.uniqueIdentifier, .hidden)])
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let harness = Harness(world: lists.world, visible: [calendar], hidden: [notes])
        await harness.settle { harness.model.results.count == 2 }

        var spoken = [String]()
        harness.panel.activationEnvironment.announce = { spoken.append($0()) }
        harness.model.searchText = query
        let key = try harness.panel.testKey(code)
        #expect((harness.panel.handleKeyDown(key) == nil) == (code != .tab))
        let matches = harness.model.results
        try #require(matches.compactMap(\.item) == (query == "cal" ? [calendar, notes] : [notes]))
        let selected = try #require(harness.model.selectedResult)
        try #require(selected.item == (code == .downArrow || query == "notes" ? notes : calendar))
        // Tab passes through in a single group. The arrows speak the selected row immediately.
        var expected = code == .tab ? [] : [MenuBarSearchAnnouncement.row(selected)]
        #expect(spoken == expected)

        lists.clock.advance(RevealGate.longestUnlock)
        try #require(lists.gate.isScreened(notes.uniqueIdentifier))
        try await harness.waitForField(query)
        let remaining = matches.filter { $0.item == calendar }
        #expect(harness.model.results.map(\.id) == remaining.map(\.id))
        if code == .tab || selected.item == notes {
            expected.append(MenuBarSearchAnnouncement.results(remaining))
        }
        #expect(spoken == expected)
    }

    @Test("Clearing Extended Search stays quiet unless a relock removes a spoken browse row", .requiresDrawing, arguments: [true, false], [true, false])
    func relockAfterClearingField(navigateAfterClearing: Bool, keepsPublicItem: Bool) async throws {
        let lists = try RevealLockListsWorld()
        let notes = World.item("Notes")
        let visible = keepsPublicItem ? [World.item("Calendar")] : []
        lists.installLive(visible.map { ($0.uniqueIdentifier, .visible) } + [(notes.uniqueIdentifier, .hidden)])
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let harness = Harness(.extended, world: lists.world, visible: visible, hidden: [notes])
        harness.model.searchText = "notes"
        try await harness.waitForField("notes")
        let row = try #require(harness.model.selectedResult)
        let key = try harness.panel.testKey(keepsPublicItem && navigateAfterClearing ? .downArrow : .upArrow)
        var spoken = [String]()
        harness.panel.activationEnvironment.announce = { spoken.append($0()) }

        // A key before clearing spoke for the old query. Only a key after clearing spoke for the browse list.
        if !navigateAfterClearing { #expect(harness.panel.handleKeyDown(key) == nil) }
        harness.model.searchText = ""
        if navigateAfterClearing { #expect(harness.panel.handleKeyDown(key) == nil) }
        let announcement = MenuBarSearchAnnouncement.row(row)
        #expect(spoken == [announcement])
        lists.clock.advance(RevealGate.longestUnlock)
        await harness.settle { harness.model.results.compactMap(\.item) == visible }
        #expect(harness.model.results.compactMap(\.item) == visible)
        let expected = navigateAfterClearing ? [announcement, MenuBarSearchAnnouncement.results(harness.model.results)] : [announcement]
        #expect(spoken == expected)
    }

    @Test("The announcement for a command row names it and its group")
    func commandAnnouncement() {
        let command = SearchCommand.actionCommands[0]
        let result = MenuBarSearchResult(command: command, section: SearchCommand.Group.actions.title)
        #expect(MenuBarSearchAnnouncement.row(result) == "\(command.title), \(SearchCommand.Group.actions.title)")
    }

    @Test("While the list is covered, no command is listed or can run", .requiresDrawing)
    func commandsWaitForTheList() async {
        let harness = Harness(visible: [World.item("Zenith Clock")], commands: SearchCommand.actionCommands)
        await harness.settle { harness.model.results.count == 1 }
        #expect(harness.panel.canRunCommands)

        harness.model.isAccessibilityTrusted = { false }
        #expect(!harness.panel.canRunCommands, "Accessibility is off")
        harness.model.searchText = "zen"
        harness.model.refresh(from: harness.world.appState.itemManager.itemCache, includesCommands: harness.panel.canRunCommands)
        #expect(harness.model.results.allSatisfy { $0.command == nil }, "the rows an empty state covers are not listed")

        harness.model.isAccessibilityTrusted = { true }
        harness.model.refresh(from: harness.world.appState.itemManager.itemCache, includesCommands: harness.panel.canRunCommands)
        #expect(harness.model.results.contains { $0.command != nil })
    }

    @Test("Commands are not offered before the bar has been read")
    func commandsNeedItems() {
        let world = World()
        let panel = MenuBarSearchPanel()
        panel.performSetup(with: world.appState, displayInvalidations: PassthroughSubject<Void, Never>())
        panel.model.isAccessibilityTrusted = { true }
        #expect(world.appState.itemManager.hasNoManagedItems)
        #expect(!panel.canRunCommands)
    }

    @Test("A link with no text opens an empty field even when the last query is remembered")
    func startingText() {
        #expect(MenuBarSearchPanel.startingText(query: "", keepsQuery: true, current: "wifi") == "")
        #expect(MenuBarSearchPanel.startingText(query: "mail", keepsQuery: true, current: "wifi") == "mail")
        #expect(MenuBarSearchPanel.startingText(query: nil, keepsQuery: true, current: "wifi") == "wifi")
        #expect(MenuBarSearchPanel.startingText(query: nil, keepsQuery: false, current: "wifi") == "")
    }

    @Test("Command and Shift Return do nothing on a command row, and are not passed on", .requiresDrawing)
    func modifiedReturnOnACommand() async throws {
        let harness = Harness(visible: [World.item("Zenith Clock")], commands: SearchCommand.actionCommands)
        await harness.settle { harness.model.results.count == 1 }
        harness.model.searchText = "zen"
        await harness.settle { harness.model.results.count > 1 }
        harness.model.selectFirstRow()
        harness.model.moveSelection(by: 1)
        #expect(harness.model.selectedResult?.command != nil)

        for flags: NSEvent.ModifierFlags in [.command, .shift] {
            let event = try harness.panel.testKey(.returnKey, flags)
            #expect(harness.panel.handleKeyDown(event) == nil, "consumed, so it can't reach the field")
        }
        #expect(harness.model.selectedResult?.command != nil, "and nothing ran or closed")
    }

    // MARK: Looks

    @Test("Apps are found by name, with their own icons", .requiresDrawing)
    func appSearchLook() async throws {
        let apps = SearchAppCatalog.scan(SearchAppCatalog.standardDirectories)
        let harness = Harness(visible: [World.item("Notes Widget")], commands: SearchCommand.actionCommands + apps)
        await harness.settle { harness.model.results.count == 1 }

        harness.model.searchText = "notes"
        await harness.settle { harness.model.results.count > 1 }
        #expect(harness.model.results.contains { $0.command?.group == .apps })
        try await Task.sleep(for: .milliseconds(300))
        try Self.save(harness.render, as: "qs012-app-search")
    }

    @Test("A prefilled query opens with its matches already listed", .requiresDrawing)
    func prefilledLook() async throws {
        let harness = Harness(visible: [World.item("Wi-Fi"), World.item("Wired Network"), World.item("Battery")])
        await harness.settle { harness.model.results.count == 3 }

        harness.model.searchText = "wi"
        await harness.settle { harness.model.results.count == 2 }
        #expect(harness.model.results.count == 2)
        try Self.save(harness.render, as: "qs013-prefilled-query")
    }

    @Test("The footer follows the modifier held, saying what Return will do", .requiresDrawing)
    func returnVariantsLook() async throws {
        let harness = Harness(visible: [World.item("Alpha")], hidden: [World.item("Beta")])
        await harness.settle { harness.model.results.count == 2 }
        harness.model.selection = harness.model.results.last?.id

        harness.model.returnActivation = .rightClick
        await harness.settle { false }
        try Self.save(harness.render, as: "qs005-return-right-click")

        harness.model.returnActivation = .showOnly
        try await Task.sleep(for: .milliseconds(300))
        try Self.save(harness.render, as: "qs005-return-show-only")
    }

    @Test("The palette lists every item under Visible, Hidden and Always Hidden, whichever layout is saved", .requiresDrawing)
    func paletteLook() async throws {
        let clock = World.item("Clock")
        let control = World.item("Control Center")
        let dropbox = World.item("Dropbox")
        let password = World.item("1Password")
        let backup = World.item("Backup Tool")
        let harness = Harness(visible: [clock, control], hidden: [dropbox, password], alwaysHidden: [backup])
        await harness.settle { harness.model.results.count == 5 }

        // The test world has no section engine, so every item reads as Visible; list the sections as the live cache does.
        var cache = MenuBarItemCache(displayID: nil)
        cache[.visible] = [clock, control]
        cache[.hidden] = [dropbox, password]
        cache[.alwaysHidden] = [backup]
        let rows = MenuBarSearchInventory(cache).grouped([], sections: MenuBarSection.Name.allCases)
        #expect(Set(rows.compactMap(\.section)).count == 3)
        harness.model.results = rows
        harness.model.selectFirstRow()
        try await Task.sleep(for: .milliseconds(300))
        try Self.save(harness.render, as: "qs018-item-palette")
    }

    @Test("A rebrab://search layout maps onto the panel's two layouts by name")
    func layoutNamesMatch() {
        for layout in SettingsURISearchLayout.allCases {
            #expect(SearchPresentation(rawValue: layout.rawValue) != nil, "\(layout.rawValue) has no panel layout")
        }
        #expect(SettingsURISearchLayout.allCases.count == SearchPresentation.allCases.count)
    }
}
