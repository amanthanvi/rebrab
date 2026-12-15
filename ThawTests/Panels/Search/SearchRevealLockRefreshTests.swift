//
//  SearchRevealLockRefreshTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#3: Search lists, renames and opens nothing behind a lock, including an item a move put behind
/// an existing lock with no switch, grant or item changing. The panel is set up and "shown" with its window calls stubbed,
/// so nothing reaches a screen.
@MainActor
@Suite("Reveal lock: Search follows a move behind a lock", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct SearchRevealLockRefreshTests {
    private static let palHidden = RevealLockListsWorld.item(app: "Pal", "PalHidden")
    private static let palLoose = RevealLockListsWorld.item(app: "Pal", "PalLoose")
    private static let other = RevealLockListsWorld.item(app: "Other", "Other")

    private static func ids(_ model: MenuBarSearchModel) -> Set<String> {
        Set(model.results.compactMap(\.item?.uniqueIdentifier))
    }

    @Test("A query change screens an item moved behind a lock before the layout notification arrives")
    func keystrokeDuringMove() throws {
        let lists = try RevealLockListsWorld()
        lists.name([Self.palLoose, Self.other])
        lists.world.seat([Self.palLoose, Self.other])
        let controller = lists.installLive([(Self.palLoose.uniqueIdentifier, .visible), (Self.other.uniqueIdentifier, .visible)])
        let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())
        panel.performSetup(with: lists.appState, displayInvalidations: PassthroughSubject<Void, Never>(), workspaceNotifications: NotificationCenter())
        panel.model.isAccessibilityTrusted = { true }
        panel.relistResults()
        #expect(Self.ids(panel.model).contains(Self.palLoose.uniqueIdentifier))

        let revision = lists.gate.screeningRevision
        _ = ExplicitLayoutEdit.perform { controller.setSection(.hidden, identifier: Self.palLoose.uniqueIdentifier) }
        #expect(lists.gate.screeningRevision == revision)
        panel.model.searchText = "Pal"
        panel.relistResults(reusingInventory: true)
        #expect(!Self.ids(panel.model).contains(Self.palLoose.uniqueIdentifier))
        #expect(!panel.model.candidates.contains { $0.item == Self.palLoose })

        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        panel.relistResults(reusingInventory: true)
        #expect(panel.model.selectedResult?.location == MenuBarSection.Name.hidden.localizedName)
        lists.gate.relock()
        panel.relistResults(reusingInventory: true)
        #expect(Self.ids(panel.model).isEmpty)
        #expect(panel.model.selection == nil)
    }

    @Test("Navigation cannot speak a newly locked item before Search redraws", arguments: [false, true])
    func relockBeforeNavigation(tab: Bool) throws {
        let lists = try RevealLockListsWorld()
        lists.name([Self.other, Self.palHidden])
        lists.world.seat([Self.other, Self.palHidden])
        lists.installLive([(Self.other.uniqueIdentifier, .visible), (Self.palHidden.uniqueIdentifier, .hidden)])
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())
        panel.performSetup(with: lists.appState, displayInvalidations: PassthroughSubject<Void, Never>(), workspaceNotifications: NotificationCenter())
        var spoken = [String]()
        panel.activationEnvironment.announce = { spoken.append($0()) }
        panel.relistResults()
        let key = try panel.testKey(tab ? .tab : .downArrow)
        #expect(panel.handleKeyDown(key) == nil)
        let selected = try #require(panel.model.selectedResult)
        try #require(selected.item == Self.palHidden)
        #expect(spoken == [MenuBarSearchAnnouncement.row(selected)])

        panel.model.selectFirstRow()
        spoken.removeAll()
        lists.gate.relock()
        _ = panel.handleKeyDown(key)
        #expect(spoken.isEmpty)
    }

    @Test("A blocked arrow cannot erase the last spoken row or repeat a surviving one", arguments: ["", "notes"], [false, true])
    func relockBetweenArrows(query: String, keepsPublicItem: Bool) throws {
        let lists = try RevealLockListsWorld()
        let hidden = [LayoutEditorWorld.item("Notes A"), LayoutEditorWorld.item("Notes B")]
        let visible = keepsPublicItem ? [LayoutEditorWorld.item("Notes")] : []
        lists.name(visible + hidden)
        lists.world.seat(visible)
        lists.world.seat(hidden, in: .hidden)
        lists.installLive(visible.map { ($0.uniqueIdentifier, .visible) } + hidden.map { ($0.uniqueIdentifier, .hidden) })
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())
        panel.performSetup(with: lists.appState, displayInvalidations: PassthroughSubject<Void, Never>(), workspaceNotifications: NotificationCenter())
        var spoken = [String]()
        panel.activationEnvironment.announce = { spoken.append($0()) }
        panel.model.searchText = query
        panel.relistResults()

        let down = try panel.testKey(.downArrow)
        #expect(try panel.handleKeyDown(panel.testKey(.upArrow)) == nil)
        let heard = try #require(panel.model.selectedResult)
        lists.gate.relock()
        #expect(panel.handleKeyDown(down) == nil)
        #expect(panel.model.selection == heard.id, "a blocked step never highlights its locked target")
        #expect(spoken == [MenuBarSearchAnnouncement.row(heard)])
        panel.relistResults()
        #expect(panel.model.results.compactMap(\.item) == visible)
        // An already displayed query has no pending summary. A surviving row must also
        // suppress a summary the view would otherwise request after an edit.
        #expect(panel.model.takeResultAnnouncement(requested: false) == !keepsPublicItem)
        if keepsPublicItem { #expect(!panel.model.takeResultAnnouncement(requested: true)) }
        #expect(!panel.model.takeResultAnnouncement(requested: false))
    }

    @Test("Relocking the next row leaves Return on the public middle row VoiceOver just read", arguments: ["", "notes"])
    func keepMiddleSelection(query: String) throws {
        let lists = try RevealLockListsWorld()
        let visible = [LayoutEditorWorld.item("Notes 1"), LayoutEditorWorld.item("Notes 2")]
        let hidden = LayoutEditorWorld.item("Notes 3")
        lists.name(visible + [hidden])
        lists.world.seat(visible)
        lists.world.seat([hidden], in: .hidden)
        lists.installLive(visible.map { ($0.uniqueIdentifier, .visible) } + [(hidden.uniqueIdentifier, .hidden)])
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())
        panel.performSetup(with: lists.appState, displayInvalidations: PassthroughSubject<Void, Never>(), workspaceNotifications: NotificationCenter())
        var spoken = [String]()
        panel.activationEnvironment.announce = { spoken.append($0()) }
        panel.model.searchText = query
        panel.relistResults()
        let down = try panel.testKey(.downArrow)
        #expect(panel.handleKeyDown(down) == nil)
        let heard = try #require(panel.model.selectedResult)
        try #require(panel.model.selectedIndex == 1 && panel.model.results.last?.item == hidden)

        lists.clock.advance(RevealGate.longestUnlock)
        #expect(panel.handleKeyDown(down) == nil)
        if query.isEmpty {
            _ = try panel.handleKeyDown(panel.testKey(.tab))
            panel.jumpToNextSection()
        }
        #expect(panel.model.selection == heard.id)
        panel.relistResults()
        #expect(panel.model.results.count == 2)
        #expect(panel.selectedItem == heard.item)
        #expect(spoken == [MenuBarSearchAnnouncement.row(heard)])
    }

    @Test("Section jumps skip a relocked section before redraw and still pass Tab through at each end")
    func skipRelockedSection() throws {
        let lists = try RevealLockListsWorld()
        let last = RevealLockListsWorld.item(app: "Last", "Last")
        let state = lists.appState
        state.settings.layout.enableAlwaysHiddenSection = true
        state.menuBarManager.section(withName: .alwaysHidden)?.attachForTesting(state)
        lists.name([Self.other, Self.palHidden, last])
        lists.world.seat([Self.other, Self.palHidden, last])
        lists.installLive([(Self.other.uniqueIdentifier, .visible), (Self.palHidden.uniqueIdentifier, .hidden), (last.uniqueIdentifier, .alwaysHidden)])
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())
        panel.performSetup(with: state, displayInvalidations: PassthroughSubject<Void, Never>(), workspaceNotifications: NotificationCenter())
        var spoken = [String]()
        panel.activationEnvironment.announce = { spoken.append($0()) }
        panel.relistResults()
        let rows = panel.model.results
        try #require(rows.compactMap(\.item) == [Self.other, Self.palHidden, last])

        lists.gate.relock()
        let tab = try panel.testKey(.tab)
        let back = try panel.testKey(.tab, .shift)
        #expect(panel.handleKeyDown(tab) == nil)
        #expect(panel.model.selection == rows[2].id)
        #expect(panel.handleKeyDown(tab) === tab)
        #expect(panel.handleKeyDown(back) == nil)
        #expect(panel.model.selection == rows[0].id)
        #expect(panel.handleKeyDown(back) === back)
        panel.jumpToNextSection()
        #expect(panel.model.selection == rows[2].id)
        #expect(spoken == [rows[2], rows[0], rows[2]].map(MenuBarSearchAnnouncement.row))
    }

    @Test("A move behind an existing lock takes the item out of the candidates, the results and a rename on it")
    func moveBehindAnExistingLockRelistsCandidatesResultsAndRename() throws {
        let lists = try RevealLockListsWorld()
        lists.name([Self.palLoose, Self.other])
        lists.world.seat([Self.palLoose, Self.other], in: .visible)
        lists.assign([:])
        let model = MenuBarSearchModel()
        model.isAccessibilityTrusted = { true }
        model.searchText = "PalLoose"
        model.refresh(from: DisplayedItemInventory.screenedCache(appState: lists.appState))
        #expect(Self.ids(model).contains(Self.palLoose.uniqueIdentifier))
        model.renameSession = MenuBarSearchModel.RenameSession(tag: Self.palLoose.tag, windowID: Self.palLoose.windowID, draft: "Sec")

        // Pal's other item goes behind Hidden's lock: no item and no lock changed, only the record.
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden])
        model.refresh(from: DisplayedItemInventory.screenedCache(appState: lists.appState))
        #expect(!Self.ids(model).contains(Self.palLoose.uniqueIdentifier), "the cached candidates were built again from the screened inventory")
        #expect(!model.candidates.contains { $0.item.uniqueIdentifier == Self.palLoose.uniqueIdentifier })
        #expect(model.renameSession == nil, "the rename on it ended")

        model.searchText = ""
        model.refresh(from: DisplayedItemInventory.screenedCache(appState: lists.appState))
        #expect(Self.ids(model) == [Self.other.uniqueIdentifier])
    }

    /// The activation fixture of `MenuBarSearchPanelActivationTests`, on a gate that locks Hidden.
    @MainActor
    private final class Fixture {
        let lists: RevealLockListsWorld
        let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())
        let displayInvalidations = PassthroughSubject<Void, Never>()
        let workspace = NotificationCenter()
        /// The item menus' anchor, which the panel holds weakly.
        let anchor = NSView()
        var routes = 0
        var announced = [String]()
        /// Runs as the click goes through, after the panel closed.
        var duringClick: () -> Void = {}

        init() throws {
            lists = try RevealLockListsWorld()
            lists.world.seat([SearchRevealLockRefreshTests.palLoose, SearchRevealLockRefreshTests.other], in: .visible)
            lists.assign([:])
            panel.performSetup(with: lists.appState, displayInvalidations: displayInvalidations, workspaceNotifications: workspace)
            panel.activationEnvironment.readWindowDisplay = { _ in 1 }
            panel.activationEnvironment.displayIsAttached = { _ in true }
            panel.activationEnvironment.waitUntilClosed = { _ in }
            panel.activationEnvironment.presentWindow = { _ in }
            panel.activationEnvironment.isKeyWindow = { _ in false }
            panel.activationEnvironment.announce = { [weak self] in self?.announced.append($0()) }
            panel.activationEnvironment.showWithoutClicking = { [weak self] _, _ in self?.routes += 1 }
            MenuBarItemActivationTesting.intercept = { [weak self] manager, _, _, _, _ in
                guard let self, manager === lists.appState.itemManager else { return nil }
                routes += 1
                duringClick()
                return .completed(reactionObserved: true)
            }
            panel.show()
            panel.itemActionsAnchor = anchor
        }

        func screenLoose() {
            lists.assign([SearchRevealLockRefreshTests.palHidden.uniqueIdentifier: .hidden])
        }

        func finish() {
            panel.close()
            MenuBarItemActivationTesting.intercept = nil
        }
    }

    @Test("Opening a row whose item is behind a lock now does nothing: before the close, after it, or after the click")
    func activatingANewlyScreenedRowDoesNothing() async throws {
        // Screened before the open: no close, no recent, no announcement, no click.
        let before = try Fixture()
        defer { before.finish() }
        before.screenLoose()
        let showing = before.panel.activationState.showing
        #expect(before.panel.activate(Self.palLoose) == nil)
        #expect(before.panel.activationState.showing == showing && showing != nil, "the panel stayed open")
        #expect(before.panel.model.recents.identifiers.isEmpty && before.announced.isEmpty && before.routes == 0)

        // Screened while the panel closed: the click and everything naming the item stop there.
        let during = try Fixture()
        defer { during.finish() }
        during.panel.activationEnvironment.waitUntilClosed = { [weak during] _ in during?.screenLoose() }
        let closing = try #require(during.panel.activate(Self.palLoose))
        await closing.value
        #expect(during.panel.model.recents.identifiers.isEmpty && during.announced.isEmpty && during.routes == 0)

        // Screened while an ⌥-click went through: nothing names it afterwards.
        let after = try Fixture()
        defer { after.finish() }
        after.duringClick = { [weak after] in after?.screenLoose() }
        let clicking = try #require(after.panel.activate(Self.palLoose, as: .optionClick))
        await clicking.value
        #expect(after.routes == 1, "the click itself was admitted before the move")
        #expect(after.announced.isEmpty, "no announcement names the item once it is behind the lock")

        // An item not behind the lock opens as before.
        let open = try Fixture()
        defer { open.finish() }
        // The ⌥-click above recorded its item before the move: recents are listed from the screened inventory.
        let recents = open.panel.model.recents.identifiers.count
        let opening = try #require(open.panel.activate(Self.other))
        await opening.value
        #expect(open.routes == 1 && open.panel.model.recents.identifiers.count == recents + 1 && open.announced.count == 1)
    }
}
