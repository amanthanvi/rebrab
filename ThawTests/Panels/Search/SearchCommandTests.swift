//
//  SearchCommandTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawModuleKit
import ThawUI

/// Profiles, actions and apps found beside menu bar items: what is listed, in what order, and how many.
@MainActor
@Suite("Search commands")
struct SearchCommandTests {
    private func profile(_ name: String, id: UUID = UUID()) -> ProfileMetadata {
        ProfileMetadata(id: id, name: name, createdAt: Date(), modifiedAt: Date())
    }

    private func app(_ name: String) -> SearchCommand {
        SearchAppCatalog.command(named: name, at: URL(fileURLWithPath: "/Applications/\(name).app"))
    }

    private func titles(_ commands: [SearchCommand]) -> [String] {
        commands.map(\.title)
    }

    // MARK: Actions

    @Test("Every automation action is offered or deliberately left out, so a new one forces a decision")
    func everyActionIsDecided() {
        #expect(Set(SearchCommand.offeredActions + [.search]) == Set(SettingsURIAction.allCases))
        #expect(!SearchCommand.offeredActions.contains(.search), "the panel is already open")
        #expect(Set(SearchCommand.offeredActions).count == SearchCommand.offeredActions.count)
    }

    @Test("Each action row has a name, a symbol, and an id no other row shares")
    func actionRowsAreComplete() {
        let rows = SearchCommand.actionCommands
        #expect(rows.count == SearchCommand.offeredActions.count)
        #expect(rows.allSatisfy { !$0.title.isEmpty && !$0.symbol.isEmpty && $0.group == .actions })
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(Set(rows.map(\.title)).count == rows.count, "two rows with one name would be indistinguishable to VoiceOver")
    }

    // MARK: Profiles

    @Test("A profile row is found by its name and by the word preset, and tags the active one")
    func profileRows() {
        let active = UUID()
        let rows = SearchCommand.profileCommands([profile("Presenting", id: active), profile("Travel")], activeID: active)
        #expect(rows.map(\.group) == [.profiles, .profiles])
        #expect(rows[0].kind == .applyProfile(active))
        #expect(rows[0].subtitle?.contains("Active") == true)
        #expect(rows[1].subtitle == nil)

        #expect(titles(SearchCommand.results(matching: SearchQuery("travel"), in: rows)) == ["Travel"])
        #expect(Set(titles(SearchCommand.results(matching: SearchQuery("preset"), in: rows))) == ["Presenting", "Travel"], "Bartender's name finds them")
    }

    // MARK: Ranking

    @Test("Only the supplied automations appear, by name, trigger or automation, with a distinct keyboard group")
    func automationChoices() {
        let choice = TriggerRunChoice(id: UUID(), title: "Desk lights", token: UUID())
        let other = TriggerRunChoice(id: UUID(), title: "Quiet", token: UUID())
        #expect(SearchCommand.automationCommands([]).isEmpty)
        let rows = SearchCommand.automationCommands([choice, other])
        for word in ["automation", "automations", "trigger"] {
            #expect(SearchCommand.results(matching: SearchQuery(word), in: rows) == rows)
        }
        let mixed = SearchCommand.profileCommands([profile("Desk")], activeID: nil) + rows + [app("Desk")]
        let found = SearchCommand.results(matching: SearchQuery("desk"), in: mixed)
        #expect(found.map(\.group) == [.profiles, .automations, .apps])
        #expect(found[1].kind == .runAutomation(choice))
        #expect(found[1].returnTitle == "Run Automation")
        #expect(!found[1].accessibilityHint.isEmpty)
        let revised = TriggerRunChoice(id: choice.id, title: choice.title, token: UUID())
        #expect(SearchCommand.automationCommands([revised]).first?.id != rows.first?.id)
    }

    @Test("A rule change never transfers a pending Return to a different command", .scratchDefaults)
    func refreshAutomationSelection() throws {
        let choices = ["Alpha", "Beta", "Gamma"].map { TriggerRunChoice(id: UUID(), title: $0, token: UUID()) }
        var offered = choices
        let model = MenuBarSearchModel()
        model.commandSource = { SearchCommand.automationCommands(offered) }
        model.searchText = "triggers"
        let inventory = MenuBarItemCache(displayID: 1)
        model.refresh(from: inventory)
        try #require(model.results.count == 3)
        model.moveSelection(by: 1)
        #expect(model.selectedResult?.command?.kind == .runAutomation(choices[1]))
        offered.removeLast()
        model.refresh(from: inventory)
        #expect(model.selectedResult?.command?.kind == .runAutomation(choices[1]))
        offered[1] = TriggerRunChoice(id: choices[1].id, title: choices[1].title, token: UUID())
        model.refresh(from: inventory)
        #expect(model.selectedResult == nil)
        offered.append(choices[2])
        model.refresh(from: inventory)
        #expect(model.selectedResult == nil)
        #expect(model.moveSelection(by: 1))
        #expect(model.selectedResult?.command?.kind == .runAutomation(choices[0]))
        offered.removeFirst()
        model.refresh(from: inventory)
        #expect(model.selectedResult == nil)
        model.searchText = "Beta"
        model.refresh(from: inventory)
        #expect(model.selectedResult?.command?.kind == .runAutomation(offered[0]))
    }

    @Test("An edited, disconnected or Zen-suppressed automation cannot run from its stale row")
    func staleAutomation() {
        let choice = TriggerRunChoice(id: UUID(), title: "Desk", token: UUID())
        let replacement = TriggerRunChoice(id: choice.id, title: choice.title, token: UUID())
        var sent = [TriggerRunChoice]()
        func dispatch(_ current: [TriggerRunChoice], zen: Bool = false) -> Bool {
            SearchCommandRunner.runAutomation(choice, available: current, zen: zen) {
                sent.append($0)
                return true
            }
        }
        #expect(!dispatch([]))
        #expect(!dispatch([replacement]))
        #expect(!dispatch([choice], zen: true))
        #expect(dispatch([choice]))
        #expect(sent == [choice])
        #expect(!SearchCommandRunner.runAutomation(choice, available: [choice], zen: false) { _ in false })
    }

    @Test("A query shorter than two letters finds no commands, so one key doesn't list half the apps")
    func shortQueries() {
        let all = SearchCommand.actionCommands + [app("Safari")]
        #expect(SearchCommand.results(matching: SearchQuery("s"), in: all).isEmpty)
        #expect(SearchCommand.results(matching: SearchQuery(" s "), in: all).isEmpty, "spaces don't count")
        #expect(!SearchCommand.results(matching: SearchQuery("sa"), in: all).isEmpty)
    }

    @Test("An action is found by its name or a word that means it")
    func actionRowsAreFound() {
        let rows = SearchCommand.actionCommands
        #expect(SearchCommand.results(matching: SearchQuery("zen"), in: rows).first?.kind == .run(.toggleZenMode))
        #expect(SearchCommand.results(matching: SearchQuery("arrange"), in: rows).first?.kind == .run(.toggleLayoutEditor), "by keyword")
        #expect(SearchCommand.results(matching: SearchQuery("hints"), in: rows).first?.kind == .run(.itemHints))
        #expect(SearchCommand.results(matching: SearchQuery("zzzzqq"), in: rows).isEmpty)
    }

    @Test("A partial or misspelled keyword cannot put Zen Mode ahead of Calendar")
    func hiddenKeywords() {
        let calendar = app("Calendar")
        let commands = SearchCommand.actionCommands + [calendar]
        for word in ["cal", "cale"] {
            #expect(SearchCommand.results(matching: SearchQuery(word), in: commands).first == calendar)
        }
        #expect(SearchCommand.results(matching: SearchQuery("calm"), in: commands).first?.kind == .run(.toggleZenMode))
        let localized = SearchCommand(kind: .run(.toggleZenMode), title: "Zen", keywords: ["静音"], symbol: "moon", subtitle: nil)
        #expect(SearchCommand.results(matching: SearchQuery("静音"), in: [localized]) == [localized])
    }

    @Test("Profiles list before actions before apps, whatever order they come in")
    func groupOrder() {
        let rows = [app("Zenith")] + SearchCommand.actionCommands + SearchCommand.profileCommands([profile("Zen Desk")], activeID: nil)
        let found = SearchCommand.results(matching: SearchQuery("zen"), in: rows)
        #expect(found.map(\.group) == found.map(\.group).sorted())
        #expect(Set(found.map(\.group)) == [.profiles, .actions, .apps])
    }

    @Test("A prefix of the name ranks ahead of a match in its middle")
    func prefixFirst() {
        let ranked = SearchCommand.results(matching: SearchQuery("cal"), in: [app("Backup Calendar"), app("Calendar"), app("Calculator")])
        #expect(titles(ranked).prefix(2) == ["Calendar", "Calculator"])
        #expect(titles(ranked).last == "Backup Calendar")
    }

    @Test("A group adds at most its limit of rows, the best ones")
    func groupsAreCapped() {
        let apps = (1 ... 20).map { app("Sample \($0)") } + [app("Sampler")]
        let found = SearchCommand.results(matching: SearchQuery("Sample"), in: apps)
        #expect(found.count == SearchCommand.Group.apps.limit)
        #expect(found.allSatisfy { $0.group == .apps })
    }

    @Test("Equal matches keep the order they were listed in, so the list doesn't shuffle between keystrokes")
    func ties() {
        let apps = ["Alpha One", "Alpha Two", "Alpha Three"].map(app)
        #expect(titles(SearchCommand.results(matching: SearchQuery("alpha"), in: apps)) == ["Alpha One", "Alpha Two", "Alpha Three"])
    }

    @Test("Rows from different groups never share an id")
    func ids() {
        let id = UUID()
        let rows = SearchCommand.profileCommands([profile("Open Settings", id: id)], activeID: nil) + SearchCommand.actionCommands + [app("Open Settings")]
        #expect(Set(rows.map(\.id)).count == rows.count)
    }
}

// MARK: - Activation

@MainActor
@Suite("Search activation")
struct SearchActivationTests {
    @Test("Return alone clicks, ⌘ right-clicks and ⇧ only shows")
    func modifiers() {
        #expect(SearchActivation(returnKeyModifiers: Modifiers(nsEventFlags: [])) == .click)
        #expect(SearchActivation(returnKeyModifiers: Modifiers(nsEventFlags: .command)) == .rightClick)
        #expect(SearchActivation(returnKeyModifiers: Modifiers(nsEventFlags: .shift)) == .showOnly)
    }

    @Test("Other combinations mean nothing (⌥ and ⌥⌘ are the Option variants, ItemClickModifiersTests)")
    func unsupportedModifiers() {
        for flags: NSEvent.ModifierFlags in [[.option, .shift], [.command, .shift], .control] {
            #expect(SearchActivation(returnKeyModifiers: Modifiers(nsEventFlags: flags)) == nil)
        }
    }

    @Test("VoiceOver hears what was done and to which item")
    func announcements() {
        #expect(SearchActivation.showOnly.announcement(itemName: "Wi-Fi") == "Shown Wi-Fi")
        #expect(SearchActivation.click.announcement(itemName: "Wi-Fi") == "Clicked Wi-Fi")
        #expect(SearchActivation.rightClick.announcement(itemName: "Wi-Fi") == "Right-clicked Wi-Fi")
    }

    @Test("The footer names what Return would do")
    func footerTitles() {
        #expect(SearchActivation.click.footerTitle(itemIsInTheBar: true) == "Click Item")
        #expect(SearchActivation.click.footerTitle(itemIsInTheBar: false) == "Show Item")
        #expect(SearchActivation.rightClick.footerTitle(itemIsInTheBar: true) == "Right-Click")
        #expect(SearchActivation.showOnly.footerTitle(itemIsInTheBar: true) == "Show Item")
        #expect(SearchActivation.allCases.map(\.modifierGlyph) == ["", "⌘", "⇧", "⌥", "⌥⌘"])
    }
}
