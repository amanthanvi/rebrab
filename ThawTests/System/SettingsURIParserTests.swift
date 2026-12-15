//
//  SettingsURIParserTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// How rebrab:// URLs become requests, and which of them wait for an approved sender.
@Suite("Settings URI parser")
struct SettingsURIParserTests {
    private func parse(_ string: String) throws -> SettingsURIRequest {
        try SettingsURIParser.parse(#require(URL(string: string)))
    }

    private func route(_ string: String) throws -> SettingsURIRoute {
        try parse(string).route
    }

    // MARK: - Settings routes

    @Test("set reads key, value and display")
    func setParses() throws {
        #expect(try route("rebrab://set?key=autoRehide&value=true") == .set(key: "autoRehide", value: "true", displayUUID: nil))
        #expect(try route("rebrab://set?key=k&value=v&display=D") == .set(key: "k", value: "v", displayUUID: "D"))
    }

    @Test("set keeps empty values, which the handler rejects by key")
    func setKeepsEmptyValues() throws {
        #expect(try route("rebrab://set?key=&value=") == .set(key: "", value: "", displayUUID: nil))
    }

    @Test("set without key or value is malformed", arguments: ["rebrab://set", "rebrab://set?key=k", "rebrab://set?value=v", "rebrab://set?key"])
    func setMissingParameters(string: String) throws {
        #expect(try route(string) == .malformed(host: "set"))
    }

    @Test("toggle reads key and display, and needs a key")
    func toggleParses() throws {
        #expect(try route("rebrab://toggle?key=showOnHover") == .toggle(key: "showOnHover", displayUUID: nil))
        #expect(try route("rebrab://toggle?key=k&display=D") == .toggle(key: "k", displayUUID: "D"))
        #expect(try route("rebrab://toggle?display=D") == .malformed(host: "toggle"))
    }

    @Test("get passes every parameter through and needs none")
    func getParses() throws {
        let full = try route("rebrab://get?key=all&display=D&callback=app://r&broadcast=true&requestId=7")
        #expect(full == .get(SettingsURIGetQuery(key: "all", displayUUID: "D", callback: "app://r", broadcast: true, requestId: "7")))
        let bare = try route("rebrab://get")
        #expect(bare == .get(SettingsURIGetQuery(key: nil, displayUUID: nil, callback: nil, broadcast: false, requestId: nil)))
        let notTrue = try route("rebrab://get?broadcast=yes")
        #expect(notTrue == .get(SettingsURIGetQuery(key: nil, displayUUID: nil, callback: nil, broadcast: false, requestId: nil)))
    }

    @Test("The first value of a repeated parameter wins")
    func firstValueWins() throws {
        #expect(try route("rebrab://toggle?key=a&key=b") == .toggle(key: "a", displayUUID: nil))
    }

    @Test("Only get with key version is the version read")
    func versionRead() throws {
        #expect(try parse("rebrab://get?key=version").isVersionRead)
        #expect(try parse("rebrab://get?key=version&callback=app://r").isVersionRead)
        #expect(try !parse("rebrab://get?key=Version").isVersionRead)
        #expect(try !parse("rebrab://get?key=all").isVersionRead)
        #expect(try !parse("rebrab://get").isVersionRead)
        #expect(try !parse("rebrab://set?key=version&value=1").isVersionRead)
        #expect(try !parse("rebrab://toggle-hidden?key=version").isVersionRead)
    }

    @Test("authorize and toggle-thawbar take no parameters")
    func parameterlessGatedRoutes() throws {
        #expect(try route("rebrab://authorize") == .authorize)
        #expect(try route("rebrab://authorize?key=x") == .authorize)
        #expect(try route("rebrab://toggle-thawbar") == .toggleThawBar)
    }

    // MARK: - Item routes

    @Test("reveal-item passes bundle and item-id through for the handler to check")
    func revealItemParses() throws {
        #expect(try route("rebrab://reveal-item?bundle=com.a") == .revealItem(bundle: "com.a", itemID: nil, hold: false))
        #expect(try route("rebrab://reveal-item?item-id=com.a:x") == .revealItem(bundle: nil, itemID: "com.a:x", hold: false))
        #expect(try route("rebrab://reveal-item") == .revealItem(bundle: nil, itemID: nil, hold: false))
    }

    @Test("reveal-item holds only when hold is exactly true")
    func revealItemHold() throws {
        #expect(try route("rebrab://reveal-item?bundle=com.a&hold=true") == .revealItem(bundle: "com.a", itemID: nil, hold: true))
        #expect(try route("rebrab://reveal-item?bundle=com.a&hold=1") == .revealItem(bundle: "com.a", itemID: nil, hold: false))
    }

    @Test("release-item passes bundle and item-id through and needs authorization")
    func releaseItemParses() throws {
        #expect(try route("rebrab://release-item?bundle=com.a") == .releaseItem(bundle: "com.a", itemID: nil))
        #expect(try route("rebrab://release-item?item-id=com.a:x") == .releaseItem(bundle: nil, itemID: "com.a:x"))
        #expect(SettingsURIParser.parse(try #require(URL(string: "rebrab://release-item?bundle=com.a"))).requiresAuthorization)
    }

    @Test("watch-spaces and unwatch-spaces take no parameters and need authorization")
    func spacesRoutes() throws {
        #expect(try route("rebrab://watch-spaces") == .watchSpaces)
        #expect(try route("rebrab://unwatch-spaces") == .unwatchSpaces)
        for host in ["watch-spaces", "unwatch-spaces"] {
            #expect(SettingsURIParser.parse(try #require(URL(string: "rebrab://\(host)"))).requiresAuthorization)
        }
    }

    @Test("reveal-section and release-section name the hidden section and need authorization")
    func sectionRoutes() throws {
        #expect(try route("rebrab://reveal-section?section=hidden") == .revealSection(hold: false))
        #expect(try route("rebrab://reveal-section?section=Hidden&hold=true") == .revealSection(hold: true))
        #expect(try route("rebrab://reveal-section?section=hidden&hold=1") == .revealSection(hold: false))
        #expect(try route("rebrab://release-section?section=hidden") == .releaseSection)
        #expect(try route("rebrab://reveal-section") == .malformed(host: "reveal-section"))
        #expect(try route("rebrab://reveal-section?section=alwaysHidden") == .malformed(host: "reveal-section"))
        #expect(try route("rebrab://release-section") == .malformed(host: "release-section"))
        #expect(SettingsURIParser.parse(try #require(URL(string: "rebrab://reveal-section?section=hidden"))).requiresAuthorization)
        #expect(SettingsURIParser.parse(try #require(URL(string: "rebrab://release-section"))).requiresAuthorization)
    }

    @Test("proxy-press needs a non-empty bundle")
    func proxyPressParses() throws {
        #expect(try route("rebrab://proxy-press?bundle=com.a") == .proxyPress(bundle: "com.a"))
        #expect(try route("rebrab://proxy-press?bundle=") == .malformed(host: "proxy-press"))
        #expect(try route("rebrab://proxy-press") == .malformed(host: "proxy-press"))
    }

    @Test("dump-items keeps the callback as given")
    func dumpItemsParses() throws {
        #expect(try route("rebrab://dump-items") == .dumpItems(callback: nil))
        #expect(try route("rebrab://dump-items?callback=app://dump") == .dumpItems(callback: "app://dump"))
        #expect(try route("rebrab://dump-items?callback=") == .dumpItems(callback: ""))
    }

    @Test("Launcher operations read their identifier and response parameters, ignoring empty values")
    func launcherParses() throws {
        let activate = try route("rebrab://activate-item?item-id=x&callback=app://r&requestId=1")
        let expected = SettingsURILauncherQuery(identifier: "x", callback: "app://r", broadcast: false, requestId: "1", move: nil)
        #expect(activate == .launcher(.activateItem, expected))

        let empty = try route("rebrab://apply-profile?profile-id=&callback=&requestId=&broadcast=true")
        let emptyExpected = SettingsURILauncherQuery(identifier: nil, callback: nil, broadcast: true, requestId: nil, move: nil)
        #expect(empty == .launcher(.applyProfile, emptyExpected))

        let listing = try route("rebrab://list-items?item-id=x")
        let listingExpected = SettingsURILauncherQuery(identifier: nil, callback: nil, broadcast: false, requestId: nil, move: nil)
        #expect(listing == .launcher(.listItems, listingExpected))
    }

    @Test("move-item carries every item-id, the section and the anchor")
    func moveItemParses() throws {
        let parsed = try route("rebrab://move-item?item-id=a&item-id=&item-id=b&section=hidden&after-id=")
        let move = SettingsURIMoveQuery(itemIDs: ["a", "b"], section: "hidden", afterID: nil)
        let expected = SettingsURILauncherQuery(identifier: "a", callback: nil, broadcast: false, requestId: nil, move: move)
        #expect(parsed == .launcher(.moveItem, expected))

        let anchored = try route("rebrab://move-item?item-id=a&after-id=c")
        guard case let .launcher(_, query) = anchored else {
            Issue.record("move-item did not parse as a launcher operation")
            return
        }
        #expect(query.move == SettingsURIMoveQuery(itemIDs: ["a"], section: "", afterID: "c"))
    }

    // MARK: - Actions and unknown hosts

    @Test("Each action is recognized by its host, in any case", arguments: SettingsURIAction.allCases)
    func actionsParse(action: SettingsURIAction) throws {
        #expect(try route("rebrab://\(action.rawValue)") == .action(action))
        #expect(try route("rebrab://\(action.rawValue.uppercased())?key=x") == .action(action))
    }

    @Test("A host Rebrab does not know is unrecognized", arguments: ["rebrab://", "rebrab://unknown", "rebrab://settings", "rebrab://toggle-thaw-bar"])
    func unknownHosts(string: String) throws {
        let request = try parse(string)
        #expect(request.route == .unrecognized(host: URL(string: string)?.host?.lowercased() ?? ""))
    }

    @Test("Parsing the same URL twice gives the same request")
    func parsingIsDeterministic() throws {
        let string = "rebrab://move-item?item-id=a&section=visible&requestId=3"
        #expect(try parse(string) == parse(string))
    }

    // MARK: - Authorization

    @Test("Routes that change settings, drive items or export data need an approved sender", arguments: [
        "rebrab://set?key=k&value=v", "rebrab://toggle?key=k", "rebrab://get?key=all", "rebrab://get?key=version",
        "rebrab://authorize", "rebrab://reveal-item?bundle=b", "rebrab://proxy-press?bundle=b", "rebrab://PROXY-PRESS?bundle=b",
        "rebrab://toggle-thawbar", "rebrab://dump-items", "rebrab://list-items", "rebrab://activate-item?item-id=x",
        "rebrab://list-profiles", "rebrab://apply-profile?profile-id=p", "rebrab://get-appearance",
        "rebrab://move-item?item-id=a&section=hidden", "rebrab://set", "rebrab://toggle", "rebrab://proxy-press",
    ])
    func gatedRoutesNeedApproval(string: String) throws {
        #expect(try parse(string).requiresAuthorization)
    }

    @Test("Every launcher operation is gated", arguments: LauncherURIOperation.allCases)
    func launcherOperationsAreGated(operation: LauncherURIOperation) throws {
        #expect(try parse("rebrab://\(operation.rawValue)").requiresAuthorization)
    }

    @Test("Actions a hotkey can also run stay open to any sender", arguments: SettingsURIAction.allCases)
    func actionsStayOpen(action: SettingsURIAction) throws {
        #expect(try !parse("rebrab://\(action.rawValue)").requiresAuthorization)
    }

    @Test("Unrecognized hosts need no approval, since nothing runs", arguments: ["rebrab://", "rebrab://unknown"])
    func unrecognizedStaysOpen(string: String) throws {
        #expect(try !parse(string).requiresAuthorization)
    }

    @Test("Each action maps to the hotkey that does the same thing")
    func actionsMapToHotkeys() {
        #expect(SettingsURIAction.toggleHidden.hotkeyAction == .toggleHiddenSection)
        #expect(SettingsURIAction.toggleAlwaysHidden.hotkeyAction == .toggleAlwaysHiddenSection)
        #expect(SettingsURIAction.toggleSwap.hotkeyAction == .toggleSwap)
        #expect(SettingsURIAction.search.hotkeyAction == .searchMenuBarItems)
        #expect(SettingsURIAction.toggleApplicationMenus.hotkeyAction == .toggleApplicationMenus)
        #expect(SettingsURIAction.toggleZenMode.hotkeyAction == .toggleZenMode)
        #expect(SettingsURIAction.toggleLayoutEditor.hotkeyAction == .toggleLayoutEditor)
        #expect(SettingsURIAction.openSettings.hotkeyAction == nil)
        #expect(SettingsURIAction.itemHints.hotkeyAction == nil)
    }

    // MARK: - Prefilled search

    @Test("A bare search stays the open action, so no app needs approval to open the panel")
    func bareSearchStaysOpen() throws {
        #expect(try route("rebrab://search") == .action(.search))
        #expect(try route("rebrab://search?unrelated=1") == .action(.search))
        #expect(try route("rebrab://search?query=&layout=") == .action(.search), "empty values count as absent")
        #expect(try !parse("rebrab://search").requiresAuthorization)
    }

    @Test("A query prefills the field and waits for an approved sender")
    func searchQueryIsGated() throws {
        let request = try parse("rebrab://search?query=wi-fi")
        #expect(request.route == .searchPrefilled(SettingsURISearchQuery(text: "wi-fi", layout: nil)))
        #expect(request.requiresAuthorization)
        #expect(!request.isVersionRead)
    }

    @Test("The query is percent-decoded and keeps its spaces and symbols")
    func searchQueryDecodes() throws {
        #expect(try route("rebrab://search?query=Wi%20Fi%20%26%20VPN") == .searchPrefilled(SettingsURISearchQuery(text: "Wi Fi & VPN", layout: nil)))
        #expect(try route("rebrab://search?query=a&query=b") == .searchPrefilled(SettingsURISearchQuery(text: "a", layout: nil)), "the first one wins")
    }

    @Test("A layout opens the palette in that layout, with or without text", arguments: [("extended", SettingsURISearchLayout.extended), ("compact", .compact), ("EXTENDED", .extended)])
    func searchLayout(name: String, layout: SettingsURISearchLayout) throws {
        #expect(try route("rebrab://search?layout=\(name)") == .searchPrefilled(SettingsURISearchQuery(text: "", layout: layout)))
        #expect(try route("rebrab://search?layout=\(name)&query=mail") == .searchPrefilled(SettingsURISearchQuery(text: "mail", layout: layout)))
    }

    @Test("An unknown layout is ignored, and alone it leaves the plain action")
    func unknownSearchLayout() throws {
        #expect(try route("rebrab://search?layout=huge") == .action(.search))
        #expect(try route("rebrab://search?layout=huge&query=x") == .searchPrefilled(SettingsURISearchQuery(text: "x", layout: nil)))
    }

    // MARK: - Now Playing

    @Test("watch-now-playing names its fields, and unwatch-now-playing takes none; both need authorization")
    func nowPlayingRoutes() throws {
        #expect(try route("rebrab://watch-now-playing?fields=title,artist,playing") == .watchNowPlaying(fields: ["title", "artist", "playing"]))
        #expect(try route("rebrab://watch-now-playing?fields=title") == .watchNowPlaying(fields: ["title"]))
        #expect(try route("rebrab://watch-now-playing?fields=playing,title,title") == .watchNowPlaying(fields: ["playing", "title"]))
        #expect(try route("rebrab://watch-now-playing?fields=title&fields=artist") == .watchNowPlaying(fields: ["title"]), "The first wins")
        #expect(try route("rebrab://unwatch-now-playing") == .unwatchNowPlaying)
        for host in ["watch-now-playing?fields=title", "unwatch-now-playing"] {
            #expect(try parse("rebrab://\(host)").requiresAuthorization)
        }
    }

    @Test("A watch with no fields, an empty one, an empty or unknown name or a long list is refused, never taken as all three", arguments: [
        "rebrab://watch-now-playing", "rebrab://watch-now-playing?fields=", "rebrab://watch-now-playing?fields=,", "rebrab://watch-now-playing?fields=title,",
        "rebrab://watch-now-playing?fields=,title", "rebrab://watch-now-playing?fields=title,,artist", "rebrab://watch-now-playing?fields=album",
        "rebrab://watch-now-playing?fields=title,album", "rebrab://watch-now-playing?fields=Title", "rebrab://watch-now-playing?fields=title%20artist",
        "rebrab://watch-now-playing?fields=artwork", "rebrab://watch-now-playing?fields=position", "rebrab://watch-now-playing?field=title",
        "rebrab://watch-now-playing?fields=title,artist,playing,title,artist,playing,title,artist,playing,title,artist,playing",
    ])
    func incompleteWatchIsMalformed(string: String) throws {
        #expect(try route(string) == .malformed(host: "watch-now-playing"))
        #expect(try parse(string).requiresAuthorization, "A malformed request still waits")
    }

    @Test("The parser's field names are the report's own, and it accepts exactly what NowPlayingReport.fields(inParameter:) does")
    func fieldNamesMatchTheReport() throws {
        #expect(SettingsURIParser.nowPlayingFieldNames == Set(NowPlayingReport.Field.allCases.map(\.rawValue)))
        let inputs = [
            "title", "artist", "playing", "title,artist,playing", "playing,title,title", "", ",", "title,", ",title", "title,,artist", "album", "Title",
            "title artist", "title,album", String(repeating: "title,", count: 20), "playing,artist", "title,artist,playing,title,artist,playing,title,artist,playing,title",
        ]
        for value in inputs {
            let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            let parsed = try route("rebrab://watch-now-playing?fields=\(encoded)")
            let expected = NowPlayingReport.fields(inParameter: value)
            switch parsed {
            case let .watchNowPlaying(names):
                #expect(expected.map { Set($0.map(\.rawValue)) } == names, "\(value)")
            case .malformed:
                #expect(expected == nil, "\(value)")
            default:
                Issue.record("\(value) parsed as \(parsed)")
            }
        }
    }
}
