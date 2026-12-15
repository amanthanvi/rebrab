//
//  SettingsURIParser.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// A parameterless rebrab:// action any sender may run, the same as its hotkey.
nonisolated enum SettingsURIAction: String, CaseIterable, Equatable, Sendable {
    case toggleHidden = "toggle-hidden"
    case toggleAlwaysHidden = "toggle-always-hidden"
    case toggleSwap = "toggle-swap"
    case search
    case toggleApplicationMenus = "toggle-application-menus"
    case toggleZenMode = "toggle-zen-mode"
    case toggleLayoutEditor = "toggle-layout-editor"
    case openSettings = "open-settings"
    case itemHints = "item-hints"
}

/// The rebrab:// operations a launcher drives: it queries, ranks and picks an
/// identifier; Thaw resolves it, acts, and reports what happened.
nonisolated enum LauncherURIOperation: String, CaseIterable, Sendable {
    case listItems = "list-items"
    case activateItem = "activate-item"
    case listProfiles = "list-profiles"
    case applyProfile = "apply-profile"
    case getAppearance = "get-appearance"
    case moveItem = "move-item"

    /// The query parameter carrying the identifier the operation acts on.
    var identifierParameter: String? {
        switch self {
        case .listItems, .listProfiles, .getAppearance: nil
        case .activateItem: "item-id"
        case .applyProfile: "profile-id"
        case .moveItem: "item-id"
        }
    }
}

/// The parameters of rebrab://get, passed through as given.
nonisolated struct SettingsURIGetQuery: Equatable, Sendable {
    let key: String?
    let displayUUID: String?
    let callback: String?
    let broadcast: Bool
    let requestId: String?
}

/// The raw move-item parameters; LayoutBatchMove validates them.
nonisolated struct SettingsURIMoveQuery: Equatable, Sendable {
    /// Every non-empty item-id, in the order given, duplicates kept.
    let itemIDs: [String]
    /// The first section value, empty when absent.
    let section: String
    /// The first after-id, nil when absent or empty.
    let afterID: String?

    init(itemIDs: [String], section: String, afterID: String?) {
        self.itemIDs = itemIDs
        self.section = section
        self.afterID = afterID
    }

    init(queryItems: [URLQueryItem]) {
        let parameters = SettingsURIParameters(queryItems)
        self.init(
            itemIDs: parameters.all("item-id").filter { !$0.isEmpty },
            section: parameters.first("section") ?? "",
            afterID: parameters.nonEmpty("after-id")
        )
    }
}

/// The parameters of a launcher operation. Empty values count as absent.
nonisolated struct SettingsURILauncherQuery: Equatable, Sendable {
    /// The item or profile identifier, nil when the operation takes none.
    let identifier: String?
    let callback: String?
    let broadcast: Bool
    let requestId: String?
    /// Present only for move-item.
    let move: SettingsURIMoveQuery?
    /// Parsed for apply-profile only. The handler checks whether the sender may use it.
    var profileEpisode: UUID?
}

/// The two layouts rebrab://search can ask for; the search panel maps them to its own.
nonisolated enum SettingsURISearchLayout: String, CaseIterable, Sendable {
    /// The list is always shown under the field: the item palette.
    case extended
    /// Only the field until something is typed.
    case compact
}

/// The parameters of rebrab://search when it carries any: the text to open with and the layout for
/// this showing. A bare rebrab://search has neither and stays a plain, ungated action.
nonisolated struct SettingsURISearchQuery: Equatable, Sendable {
    /// What the field starts with, empty when only the layout was given.
    let text: String
    /// The layout for this showing, nil to use the saved one.
    let layout: SettingsURISearchLayout?
}

/// The decoded intent of an incoming rebrab:// URL, with the parameters each route needs.
nonisolated enum SettingsURIRoute: Equatable, Sendable {
    case set(key: String, value: String, displayUUID: String?)
    case toggle(key: String, displayUUID: String?)
    case get(SettingsURIGetQuery)
    case authorize
    /// The handler requires exactly one of the two, so both stay optional here.
    case revealItem(bundle: String?, itemID: String?, hold: Bool)
    /// Lets go of a hold from reveal-item; takes the same two parameters.
    case releaseItem(bundle: String?, itemID: String?)
    /// Shows the hidden section, and with `hold` keeps it shown until release-section.
    case revealSection(hold: Bool)
    /// Lets go of a hold from reveal-section.
    case releaseSection
    /// A module asks to be sent the Spaces report, and gets the current one at once.
    case watchSpaces
    /// A module says it no longer needs the Spaces report.
    case unwatchSpaces
    /// The Widgets module asks Rebrab to write what is playing, with only these fields (`title`, `artist`, `playing`).
    /// Carried as names so this file needs nothing from `ThawModuleKit`, which the fuzz target can't link; the names are
    /// validated here, so a request with none, an empty list or an unknown name is `.malformed`, never all three.
    case watchNowPlaying(fields: Set<String>)
    /// The Widgets module no longer needs what is playing.
    case unwatchNowPlaying
    case launcher(LauncherURIOperation, SettingsURILauncherQuery)
    case proxyPress(bundle: String)
    case toggleThawBar
    /// rebrab://search with a query or layout parameter: prefilled text is something an app chooses
    /// for the user, so unlike the bare action it waits for an approved sender.
    case searchPrefilled(SettingsURISearchQuery)
    /// The callback as given; the handler checks the sender can receive it.
    case dumpItems(callback: String?)
    case action(SettingsURIAction)
    /// A known host whose required query parameters were absent.
    case malformed(host: String)
    /// A host that maps to no known route.
    case unrecognized(host: String)
}

/// A parsed rebrab:// URL. Every URL yields one, so the call site decides what to do with bad input.
nonisolated struct SettingsURIRequest: Equatable, Sendable {
    let route: SettingsURIRoute

    /// Routes that change settings, act on menu bar items or export data wait for the Settings URI
    /// switch and an approved sender. A malformed request comes only from such a host, so it waits too.
    var requiresAuthorization: Bool {
        switch route {
        case .action, .unrecognized: false
        case .set, .toggle, .get, .authorize, .revealItem, .releaseItem, .revealSection, .releaseSection, .watchSpaces, .unwatchSpaces, .watchNowPlaying, .unwatchNowPlaying, .launcher, .proxyPress, .toggleThawBar, .searchPrefilled, .dumpItems, .malformed: true
        }
    }

    /// Whether the route asks to reveal an item or the hidden section once, without a hold.
    var isPlainReveal: Bool {
        switch route {
        case .revealItem(_, _, hold: false), .revealSection(hold: false): true
        default: false
        }
    }

    /// Whether the route opens Search with text an app chose (`rebrab://search?…`).
    var isPrefilledSearch: Bool {
        if case .searchPrefilled = route { return true }
        return false
    }

    /// Whether the route is one of the two that carry what is playing. Only the Widgets module may send them.
    var isNowPlayingRoute: Bool {
        switch route {
        case .watchNowPlaying, .unwatchNowPlaying: true
        default: false
        }
    }

    /// The app version is public metadata, so rebrab://get?key=version skips whitelist approval.
    var isVersionRead: Bool {
        if case let .get(query) = route {
            return query.key == "version"
        }
        return false
    }
}

/// Turns rebrab:// URLs into requests. Free of AppKit, app state and I/O so it can be unit tested and fuzzed.
nonisolated enum SettingsURIParser {
    static func parse(_ url: URL) -> SettingsURIRequest {
        let host = url.host?.lowercased() ?? ""
        let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false).map {
            SettingsURIParameters($0.queryItems ?? [])
        }
        return SettingsURIRequest(route: route(host: host, parameters: parameters))
    }

    /// Parameters is nil when the URL has no readable components.
    private static func route(host: String, parameters: SettingsURIParameters?) -> SettingsURIRoute {
        if host == SettingsURIAction.search.rawValue, let query = searchQuery(parameters) {
            return .searchPrefilled(query)
        }
        if let action = SettingsURIAction(rawValue: host) {
            return .action(action)
        }
        if let operation = LauncherURIOperation(rawValue: host) {
            return .launcher(operation, launcherQuery(operation, parameters ?? SettingsURIParameters([])))
        }
        if let route = settingsRoute(host: host, parameters: parameters) ?? itemRoute(host: host, parameters: parameters)
            ?? sectionRoute(host: host, parameters: parameters) ?? spacesRoute(host: host)
            ?? nowPlayingRoute(host: host, parameters: parameters) {
            return route
        }
        return .unrecognized(host: host)
    }

    private static func settingsRoute(host: String, parameters: SettingsURIParameters?) -> SettingsURIRoute? {
        switch host {
        case "set":
            guard let key = parameters?.first("key"), let value = parameters?.first("value") else {
                return .malformed(host: host)
            }
            return .set(key: key, value: value, displayUUID: parameters?.first("display"))
        case "toggle":
            guard let key = parameters?.first("key") else {
                return .malformed(host: host)
            }
            return .toggle(key: key, displayUUID: parameters?.first("display"))
        case "get":
            guard let parameters else {
                return .malformed(host: host)
            }
            return .get(getQuery(parameters))
        case "authorize":
            return .authorize
        default:
            return nil
        }
    }

    private static func itemRoute(host: String, parameters: SettingsURIParameters?) -> SettingsURIRoute? {
        switch host {
        case "reveal-item":
            guard let parameters else {
                return .malformed(host: host)
            }
            return .revealItem(
                bundle: parameters.first("bundle"),
                itemID: parameters.first("item-id"),
                hold: parameters.first("hold") == "true"
            )
        case "release-item":
            guard let parameters else {
                return .malformed(host: host)
            }
            return .releaseItem(bundle: parameters.first("bundle"), itemID: parameters.first("item-id"))
        case "proxy-press":
            guard let bundle = parameters?.nonEmpty("bundle") else {
                return .malformed(host: host)
            }
            return .proxyPress(bundle: bundle)
        case "toggle-thawbar":
            return .toggleThawBar
        case "dump-items":
            return .dumpItems(callback: parameters?.first("callback"))
        default:
            return nil
        }
    }

    /// The search parameters when there are any usable ones, else nil: a URL that sets nothing is
    /// the plain action. A layout that is not one of the two is ignored rather than refused.
    private static func searchQuery(_ parameters: SettingsURIParameters?) -> SettingsURISearchQuery? {
        let text = parameters?.nonEmpty("query")
        let layout = parameters?.nonEmpty("layout").flatMap { SettingsURISearchLayout(rawValue: $0.lowercased()) }
        guard text != nil || layout != nil else {
            return nil
        }
        return SettingsURISearchQuery(text: text ?? "", layout: layout)
    }

    /// The requests a module sends to start and stop the Spaces report. They take no parameters.
    private static func spacesRoute(host: String) -> SettingsURIRoute? {
        switch host {
        case "watch-spaces": .watchSpaces
        case "unwatch-spaces": .unwatchSpaces
        default: nil
        }
    }

    /// The fields a watch may name: the file's `title` and `artist`, and `playing` for its `isPlaying`. `NowPlayingReport.Field`
    /// has the same three, and a test keeps the two lists equal.
    static let nowPlayingFieldNames: Set<String> = ["title", "artist", "playing"]

    /// The most bytes a `fields` value may have, as `NowPlayingReport.fields(inParameter:)` allows.
    private static let nowPlayingFieldsLimit = 64

    /// The requests the Widgets module sends to start and stop the Now Playing file. A watch names its fields; one that
    /// names none, an empty list or anything else is malformed, so an older module or a bug never gets the artist by default.
    private static func nowPlayingRoute(host: String, parameters: SettingsURIParameters?) -> SettingsURIRoute? {
        switch host {
        case "watch-now-playing":
            guard let value = parameters?.first("fields"), !value.isEmpty, value.utf8.count <= nowPlayingFieldsLimit else {
                return .malformed(host: host)
            }
            let names = value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard !names.isEmpty, names.allSatisfy(nowPlayingFieldNames.contains) else { return .malformed(host: host) }
            return .watchNowPlaying(fields: Set(names))
        case "unwatch-now-playing":
            return .unwatchNowPlaying
        default:
            return nil
        }
    }

    private static func sectionRoute(host: String, parameters: SettingsURIParameters?) -> SettingsURIRoute? {
        guard host == "reveal-section" || host == "release-section" else { return nil }
        // Only the hidden section can be held for now.
        guard parameters?.first("section")?.lowercased() == "hidden" else {
            return .malformed(host: host)
        }
        return host == "release-section" ? .releaseSection : .revealSection(hold: parameters?.first("hold") == "true")
    }

    private static func getQuery(_ parameters: SettingsURIParameters) -> SettingsURIGetQuery {
        SettingsURIGetQuery(
            key: parameters.first("key"),
            displayUUID: parameters.first("display"),
            callback: parameters.first("callback"),
            broadcast: parameters.first("broadcast") == "true",
            requestId: parameters.first("requestId")
        )
    }

    private static func launcherQuery(
        _ operation: LauncherURIOperation,
        _ parameters: SettingsURIParameters
    ) -> SettingsURILauncherQuery {
        SettingsURILauncherQuery(
            identifier: operation.identifierParameter.flatMap(parameters.nonEmpty),
            callback: parameters.nonEmpty("callback"),
            broadcast: parameters.nonEmpty("broadcast") == "true",
            requestId: parameters.nonEmpty("requestId"),
            move: operation == .moveItem ? SettingsURIMoveQuery(queryItems: parameters.items) : nil,
            profileEpisode: operation == .applyProfile ? parameters.nonEmpty("profile-episode").flatMap(UUID.init(uuidString:)) : nil
        )
    }
}

/// Query lookups by name. The first item with a name wins, as URLComponents users expect.
private nonisolated struct SettingsURIParameters {
    let items: [URLQueryItem]

    init(_ items: [URLQueryItem]) {
        self.items = items
    }

    func first(_ name: String) -> String? {
        items.first { $0.name == name }?.value
    }

    /// The first value for name, nil when it is absent or empty.
    func nonEmpty(_ name: String) -> String? {
        first(name).flatMap { $0.isEmpty ? nil : $0 }
    }

    func all(_ name: String) -> [String] {
        items.filter { $0.name == name }.compactMap(\.value)
    }
}
