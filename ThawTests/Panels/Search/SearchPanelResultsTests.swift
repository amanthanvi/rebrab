//
//  SearchPanelResultsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Testing
@testable import Thaw

/// Feed the panel the same successive values SwiftUI observes, without ordering a window.
/// Intermediate keystrokes run synchronously, before the next observation.
@MainActor
@Suite("Search result updates", .serialized, .scratchDefaults)
struct SearchPanelResultsTests {
    private let world = LayoutEditorWorld()
    private let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())

    private var model: MenuBarSearchModel { panel.model }

    init() {
        panel.performSetup(with: world.appState, displayInvalidations: PassthroughSubject<Void, Never>(), workspaceNotifications: NotificationCenter())
        panel.model.isAccessibilityTrusted = { true }
        world.appState.navigationState.isSearchPresented = true
        panel.activationEnvironment.announce = { _ in }
    }

    private func seat(_ names: String...) {
        let items = names.map { LayoutEditorWorld.item($0) }
        Defaults.set(Dictionary(uniqueKeysWithValues: items.map { ($0.uniqueIdentifier, $0.title ?? "") }), forKey: .menuBarItemCustomNames)
        world.seat(items)
    }

    @Test("A retained panel observes no listing while closed, and explains missing results when opened")
    func lifecycle() throws {
        panel.model.isAccessibilityTrusted = { false }
        #expect(panel.listCover == .needsAccess)
        panel.model.isAccessibilityTrusted = { true }
        #expect(panel.listCover == .reading)
        let initial = try #require(panel.listInput)
        #expect(panel.updateResults(from: initial, to: initial))
        seat("Clock")
        model.searchText = "notes"
        let edited = try #require(panel.listInput)
        #expect(!panel.updateResults(from: initial, to: edited))
        #expect(panel.listCover == .noMatches)
        seat("Clock", "Notes")
        let loaded = try #require(panel.listInput)
        #expect(!panel.updateResults(from: edited, to: loaded))
        #expect(panel.listCover == nil)
        #expect(model.selectedResult?.title == "Notes")

        panel.close()
        #expect(panel.listInput == nil && panel.listCover == nil)
        #expect(!panel.updateResults(from: edited, to: loaded))
        #expect(model.results.isEmpty)
    }

    @Test("Reopening, display changes or session end during close retire a pending command")
    func staleCommand() {
        var state = SearchPanelActivationState()
        state.beginShowing()
        let admission = state
        #expect(!state.canFinishCommand(admittedIn: admission))
        state.endShowing()
        #expect(state.canFinishCommand(admittedIn: admission))
        var changed = state
        changed.environmentChanged()
        #expect(!changed.canFinishCommand(admittedIn: admission))
        state.beginShowing()
        state.endShowing()
        #expect(!state.canFinishCommand(admittedIn: admission))
    }

    @Test("Only a secondary full-screen display without separate Spaces needs the unreachable message")
    func unreachableDisplay() throws {
        #expect(MenuBarSearchPanel.cannotReachBar(separateSpaces: false, primary: false, fullScreen: true))
        #expect(!MenuBarSearchPanel.cannotReachBar(separateSpaces: true, primary: false, fullScreen: true))
        #expect(!MenuBarSearchPanel.cannotReachBar(separateSpaces: false, primary: true, fullScreen: true))
        #expect(!MenuBarSearchPanel.cannotReachBar(separateSpaces: false, primary: false, fullScreen: false))
        seat("Clock")
        panel.relistResults()
        let row = try #require(model.selection)
        model.isBarUnreachable = true
        #expect(panel.listCover == .unreachable)
        #expect(!panel.canRunCommands)
        #expect(panel.currentRow(for: row) == nil)
        #expect(try panel.handleKeyDown(panel.testKey(.e, .command)) == nil)
        #expect(model.renameSession == nil)
        model.isBarUnreachable = false
        #expect(panel.listCover == nil)
    }

    @Test("Changing profile availability refreshes a general query without typing")
    func profileAvailability() throws {
        seat("Clock")
        let appState = world.appState
        appState.profilesFeature.isOn = true
        appState.profileManager.profiles = [ProfileMetadata(id: UUID(), name: "Office", createdAt: Date(), modifiedAt: Date())]
        model.commandSource = { SearchCommandRunner.commands(appState: appState, apps: []) }
        model.searchText = "preset"
        let before = try #require(panel.listInput)
        panel.updateResults(from: nil, to: before)
        #expect(model.results.compactMap(\.command).map(\.title) == ["Office"])
        appState.profilesFeature.isOn = false
        let after = try #require(panel.listInput)
        #expect(before != after)
        panel.updateResults(from: before, to: after)
        #expect(model.results.isEmpty)
        #expect(panel.listCover == .noMatches)
    }

    @Test("Repeated searches between two identical field values restore the visible query and its speech", arguments: ["", "notes", "unknown"])
    func consecutiveEdits(original: String) throws {
        seat("Clock", "Notes")
        model.searchText = original
        var previous = try #require(panel.listInput)
        panel.updateResults(from: nil, to: previous)
        let originalIDs = model.results.map(\.id)
        let summary = MenuBarSearchAnnouncement.results(model.results)
        let key = try panel.testKey(.upArrow)
        var speech = [String]()
        panel.activationEnvironment.announce = { speech.append($0()) }
        for _ in 0 ..< 2 {
            speech.removeAll()
            model.searchText = "clock"
            #expect(panel.handleKeyDown(key) == nil)
            let clock = try #require(model.selectedResult)
            try #require(clock.title == "Clock")
            model.searchText = original
            let reverted = try #require(panel.listInput)
            try #require(reverted != previous, "an equal value skips SwiftUI's onChange")
            #expect(!panel.updateResults(from: previous, to: reverted))
            #expect(model.results.map(\.id) == originalIDs)
            #expect(!model.needsQueryRefresh)
            #expect(speech == [MenuBarSearchAnnouncement.row(clock)] + (original.isEmpty ? [] : [summary]))
            previous = reverted
        }
        model.searchText += " "
        #expect(panel.listInput == previous, "a trailing space must not repeat the summary")
    }

    @Test("A pending edit changes the section jump and removing the spoken app announces the remaining match once")
    func changedCommands() throws {
        seat("Calendar", "Clock")
        let apps = ["Calendar", "Clock"].map { SearchAppCatalog.command(named: $0, at: URL(fileURLWithPath: "/Applications/\($0).app")) }
        model.commandSource = { apps }
        model.searchText = "cal"
        let initial = try #require(panel.listInput)
        panel.updateResults(from: nil, to: initial)
        let calendar = try #require(model.selectedResult)
        var speech = [String]()
        panel.activationEnvironment.announce = { speech.append($0()) }

        model.searchText = "clock"
        #expect(panel.currentRow(for: calendar.id) == nil)
        panel.jumpToNextSection()
        let clock = try #require(model.selectedResult)
        #expect(clock.command == apps.last)
        let edited = try #require(panel.listInput)
        panel.updateResults(from: initial, to: edited)
        #expect(speech == [MenuBarSearchAnnouncement.row(clock)])
        #expect(panel.currentRow(for: calendar.id) == nil)
        #expect(panel.currentRow(for: clock.id)?.command == apps.last)

        model.commandSource = { [] }
        model.listingRevision += 1
        let removed = try #require(panel.listInput)
        panel.updateResults(from: edited, to: removed)
        model.listingRevision += 1
        panel.updateResults(from: removed, to: try #require(panel.listInput))
        #expect(model.selectedResult?.item?.title == "Clock")
        #expect(speech == [MenuBarSearchAnnouncement.row(clock), MenuBarSearchAnnouncement.results(model.results)])
    }

    @Test("Clicking another row supersedes speech, but a late click after editing cannot retarget the selection")
    func clickDuringEdit() throws {
        seat("Calendar", "Calendar Notes")
        model.searchText = "cal"
        panel.updateResults(from: nil, to: try #require(panel.listInput))
        let first = try #require(model.selectedResult)
        #expect(try panel.handleKeyDown(panel.testKey(.downArrow)) == nil)
        let second = try #require(model.selectedResult)
        #expect(model.announcedRow == second.id)
        panel.selectRow(first.id)
        #expect(model.selection == first.id && model.announcedRow == nil)
        model.searchText = "clock"
        panel.selectRow(second.id)
        #expect(model.selection == first.id)
    }
}
