//
//  SearchCommand.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import ThawModuleKit

/// A row the search field finds besides a menu bar item: a profile to apply, an action to run or an
/// app to open. Together they make search a command bar (QS-010 and QS-012).
struct SearchCommand: Identifiable, Hashable {
    /// What Return does to the row.
    enum Kind: Hashable {
        /// Applies the saved profile. Bartender calls these presets.
        case applyProfile(UUID)
        /// Dispatches only this revision of the automation to its running module.
        case runAutomation(TriggerRunChoice)
        /// Runs what the matching rebrab:// URL and its shortcut run.
        case run(SettingsURIAction)
        /// Opens or switches to the application bundle at the URL.
        case openApp(URL)
        /// Runs a running notch module's command, by its `<module>.<command>` ID.
        case notchCommand(String)
        /// Enters a notch module's search scope, by its scope ID (see NotchSearchScopes).
        case notchScope(String)
        /// Opens one result of the entered notch scope.
        case notchResult(scope: String, id: String)
        /// Shows the notch tour once the panel has closed (NS-SURF-017).
        case showNotchTour
    }

    /// The groups the rows are listed under, in list order.
    enum Group: Int, CaseIterable, Comparable {
        case profiles
        case automations
        case actions
        case apps

        static func < (lhs: Group, rhs: Group) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        /// The heading over the group's rows.
        var title: String {
            switch self {
            case .profiles: String(localized: "Profiles", comment: "Search results heading: profiles Return applies.")
            case .automations: String(localized: "Automations")
            case .actions: String(localized: "Actions", comment: "Search results heading: actions Return runs.")
            case .apps: String(localized: "Applications", comment: "Search results heading: apps Return opens.")
            }
        }

        /// The most rows one group adds, so a short query can't bury the items.
        var limit: Int {
            switch self {
            case .profiles, .actions: 4
            case .automations: TriggerControlState.maximumChoices
            case .apps: 6
            }
        }
    }

    let kind: Kind
    let title: String
    private let fields: SearchFields
    /// The SF Symbol for a row with no icon of its own.
    let symbol: String
    /// Shown right of the title, for what the row is or where it is.
    let subtitle: String?

    nonisolated init(kind: Kind, title: String, keywords: [String], symbol: String, subtitle: String?) {
        self.kind = kind
        self.title = title
        self.symbol = symbol
        self.subtitle = subtitle
        // A protected preview must never become searchable through generic ranking.
        if case .notchResult = kind {
            fields = SearchFields("", keywords: [])
        } else {
            fields = SearchFields(title, keywords: keywords)
        }
    }

    var id: String {
        switch kind {
        case let .applyProfile(id): "profile:\(id.uuidString)"
        case let .runAutomation(choice): "automation:\(choice.id.uuidString):\(choice.token.uuidString)"
        case let .run(action): "action:\(action.rawValue)"
        case let .openApp(url): "app:\(url.standardizedFileURL.path)"
        case let .notchCommand(id): "notch:\(id)"
        case let .notchScope(id): "notchScope:\(id)"
        case let .notchResult(scope, id): "notchResult:\(scope):\(id)"
        case .showNotchTour: "notchTour"
        }
    }

    var group: Group {
        switch kind {
        case .applyProfile: .profiles
        case .runAutomation: .automations
        case .run, .notchCommand, .notchScope, .notchResult, .showNotchTour: .actions
        case .openApp: .apps
        }
    }

    /// What VoiceOver reads after the row's name: what Return will do.
    var accessibilityHint: String {
        switch kind {
        case .applyProfile: String(localized: "Applies this profile")
        case .runAutomation: String(localized: "Runs this automation now")
        case .run, .notchCommand, .showNotchTour: String(localized: "Runs this action")
        case .openApp: String(localized: "Opens this application")
        case .notchScope: String(localized: "Searches here alone, apart from your menu bar items", comment: "VoiceOver hint for a row that starts a search of one notch module, such as Clipboard.")
        case .notchResult: String(localized: "Opens this result", comment: "VoiceOver hint for a result found in a notch module's search.")
        }
    }

    /// The footer button's title.
    var returnTitle: String {
        switch kind {
        case .applyProfile: String(localized: "Apply Profile")
        case .runAutomation: String(localized: "Run Automation")
        case .run, .notchCommand, .showNotchTour: String(localized: "Run Action")
        case .openApp: String(localized: "Open App")
        case .notchScope: String(localized: "Search", comment: "Search footer button that starts a search of one notch module.")
        case .notchResult: String(localized: "Open", comment: "Search footer button that opens a result found in a notch module's search.")
        }
    }
}

// MARK: - Ranking

extension SearchCommand {
    static let minimumQueryLength = 2

    /// One letter would list half the apps. Defer even building the commands until the second letter.
    static func results(matching query: SearchQuery, in commands: @autoclosure () -> [SearchCommand]) -> [SearchCommand] {
        guard query.length >= minimumQueryLength else { return [] }
        let matches = query.ranked(in: commands(), by: \.fields)
        let groups = Dictionary(grouping: matches, by: \.group)
        return Group.allCases.flatMap { group in
            (groups[group] ?? []).prefix(group.limit)
        }
    }
}

// MARK: - Actions

extension SearchCommand {
    /// The rebrab:// actions offered as rows, in the order the list shows them. Search itself is
    /// left out, since the panel is already open.
    static let offeredActions: [SettingsURIAction] = [
        .toggleHidden, .toggleAlwaysHidden, .toggleSwap, .toggleApplicationMenus,
        .toggleZenMode, .toggleLayoutEditor, .itemHints, .openSettings,
    ]

    /// The built-in actions and their search fields don't change between keystrokes.
    static let actionCommands = offeredActions.map { action in
        SearchCommand(
            kind: .run(action),
            title: action.searchTitle,
            keywords: action.searchKeywords,
            symbol: action.searchSymbol,
            subtitle: nil
        )
    }

    /// One row per command the running notch modules offer, the same commands as Rebrab's menu.
    /// "Show Notch Tour", while the suite runs.
    static func notchTourCommands(suiteRuns: Bool) -> [SearchCommand] {
        guard suiteRuns else { return [] }
        let row = SearchCommand(
            kind: .showNotchTour,
            title: String(localized: "Show Notch Tour"),
            keywords: [String(localized: "notch"), String(localized: "tour"), String(localized: "help")],
            symbol: "macbook",
            subtitle: nil
        )
        return [row]
    }

    static func notchCommands(_ commands: [NotchHotkeyAction]) -> [SearchCommand] {
        commands.map { command in
            SearchCommand(
                kind: .notchCommand(command.id),
                title: command.title,
                keywords: [String(localized: "notch")],
                symbol: "macbook",
                subtitle: nil
            )
        }
    }

    /// One row per saved profile, the active one tagged.
    static func profileCommands(_ profiles: [ProfileMetadata], activeID: UUID?) -> [SearchCommand] {
        profiles.map { profile in
            SearchCommand(
                kind: .applyProfile(profile.id),
                title: profile.name,
                keywords: [String(localized: "preset"), String(localized: "profile"), String(localized: "presets"), String(localized: "profiles")],
                symbol: "person.crop.rectangle.stack",
                subtitle: profile.id == activeID ? String(localized: "Active") : nil
            )
        }
    }

    static func automationCommands(_ choices: [TriggerRunChoice]) -> [SearchCommand] {
        choices.map { choice in
            SearchCommand(
                kind: .runAutomation(choice),
                title: choice.title,
                keywords: [String(localized: "automations"), String(localized: "triggers")],
                symbol: "bolt.circle",
                subtitle: nil
            )
        }
    }
}

extension SettingsURIAction {
    /// The row's name: what the action does, as the Shortcuts pane words it.
    nonisolated var searchTitle: String {
        switch self {
        case .toggleHidden: String(localized: "Toggle Hidden Section")
        case .toggleAlwaysHidden: String(localized: "Toggle Always-Hidden Section")
        case .toggleSwap: String(localized: "Swap Shown and Hidden Items")
        case .search: String(localized: "Search Menu Bar Items")
        case .toggleApplicationMenus: String(localized: "Toggle Application Menus")
        case .toggleZenMode: String(localized: "Toggle Zen Mode")
        case .toggleLayoutEditor: String(localized: "Toggle Layout Editor")
        case .openSettings: String(localized: "Open Settings")
        case .itemHints: String(localized: "Show Item Hints")
        }
    }

    nonisolated var searchKeywords: [String] {
        switch self {
        case .toggleHidden: [String(localized: "show"), String(localized: "hide"), String(localized: "reveal")]
        case .toggleAlwaysHidden: [String(localized: "show"), String(localized: "hide"), String(localized: "reveal")]
        case .toggleSwap: [String(localized: "trade"), String(localized: "invert")]
        case .search: []
        case .toggleApplicationMenus: [String(localized: "app menus"), String(localized: "menus")]
        case .toggleZenMode: [String(localized: "focus"), String(localized: "calm")]
        case .toggleLayoutEditor: [String(localized: "arrange"), String(localized: "edit"), String(localized: "rearrange")]
        case .openSettings: [String(localized: "preferences"), String(localized: "options")]
        case .itemHints: [String(localized: "keyboard"), String(localized: "letters")]
        }
    }

    nonisolated var searchSymbol: String {
        switch self {
        case .toggleHidden, .toggleAlwaysHidden, .toggleSwap: "eye"
        case .search: "magnifyingglass"
        case .toggleApplicationMenus: "menubar.rectangle"
        case .toggleZenMode: "moon.zzz"
        case .toggleLayoutEditor: "rectangle.3.group"
        case .openSettings: "gearshape"
        case .itemHints: "keyboard"
        }
    }
}
