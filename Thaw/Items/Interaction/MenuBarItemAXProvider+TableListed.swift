//
//  MenuBarItemAXProvider+TableListed.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Cocoa
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Synchronization

/// Items the walk can't read from their apps but MenuBarAgent's order table and Control Center's app list name
/// (ADR 0014, Decision 3: the inventory is drawn items, the order table's keys, trackedApplications with its grant,
/// and retained snapshots).
///
/// - An app macOS put behind its overflow lists only its items still on the bar in its own tree, or none. Its
///   overflowed items are named by the keys its visible items leave over (OverflowedItems), at their frames in
///   MenuBarAgent's window, so Layout, search and the Rebrab Bar list them; an app with one item and nothing
///   else is DrawnOnlyItems'.
/// - A running app that Control Center's list has switched off (System Settings, or a manager before Rebrab) is
///   drawn nowhere. With the Control Center grant it's listed under its table keys, parked off the bar, so
///   Layout shows it as an item macOS isn't drawing. Apps Rebrab switched off itself (its journal) aren't.
///
/// Each file is read only with the user's explicit grant for it (a bookmark or Full Disk Access): the public
/// route would read both without one, and that isn't consent. The items listed here are listed only
/// (listedOnly(in:)): new-item placement never places them, and a switched-off app's item in a concealed section
/// leaves the hiding plan (hidingAssignment); every other one keeps its assignment.
nonisolated extension MenuBarItemAXProvider {
    /// What the walk reads besides the apps. Each read runs off the main actor; consent is asked on it.
    struct TableListedSource: Sendable {
        /// Whether the user granted the table file and Control Center's file, explicitly and not lapsed.
        var consent: @MainActor @Sendable () -> (table: Bool, tracked: Bool)
        /// The file reads run on the main actor, through the mechanism's access path, so a lapsed grant is
        /// reported where Settings and Layout show it and the bookmark isn't resolved again off it.
        var readTable: @MainActor @Sendable () -> PositionTable?
        var readBar: @Sendable () -> MenuBarSnapshot?
        /// Bundle identifiers Control Center's list has switched off and Rebrab's journal didn't.
        var readSwitchedOff: @MainActor @Sendable () -> Set<String>?
        /// The titles Rebrab has seen each app's items under, by bundle identifier.
        var savedTitles: @Sendable () -> [String: Set<String>] = { [:] }
    }

    struct TableListedRead: Sendable {
        var overflowed: [OverflowedItems.Listed]
        var table: PositionTable
        /// Bundle identifiers Control Center's list has switched off and Rebrab's journal didn't; nil without the grant.
        var switchedOff: Set<String>?
        var savedTitles: [String: Set<String>] = [:]
    }

    /// The live source, installed once the app's mechanism is set up; nil in tests and before setup.
    static let tableListedSource = Mutex<TableListedSource?>(nil)

    /// The items the last walk listed only from the table or Control Center's list, by window ID with the frame it
    /// listed them at: all of them, and those of switched-off apps (parked, not drawn). An item that draws again
    /// keeps its synthetic window ID but not that frame, so it is no longer listed-only (isTableListed). Window
    /// IDs and frames survive the walk's identity adoption.
    static let tableListedWindowIDs = TableListedIDs()

    /// Whether item is one the last walk listed only from the table or Control Center's list: its window and frame.
    static func isTableListed(_ item: MenuBarItem, in listed: [CGWindowID: CGRect]) -> Bool {
        listed[item.windowID] == item.bounds
    }

    /// One read is reused this long: the walk runs several times a second while the bar changes.
    private static let tableListedReadAge = Duration.seconds(2)
    private static let tableListedCache = Mutex<(at: ContinuousClock.Instant, read: TableListedRead?)?>(nil)

    private static let tableListedLog = DiagLog(category: "MenuBarItemAXProvider")

    /// The walk's items, and its fresh items, with the table-listed items the walk missed added to the items.
    static func assembledWithTableListed(_ observations: [RawItem], fresh: [RawItem]) async -> ([MenuBarItem], [MenuBarItem]) {
        let read = await tableListedRead()
        let extra = read.map { read in
            tableListedItems(besides: observations, read: read, apps: NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map(App.init))
        } ?? []
        if !extra.isEmpty {
            tableListedLog.debug("menuBarItems: listing \(extra.count) item(s) the walk can't read from their apps: \(extra.map(\.identityTitle))")
        }
        let items = assemble(observations + extra)
        let name = { (namespace: MenuBarItemTag.Namespace, title: String) in "\(namespace):\(title)" }
        let listed = Set(extra.map { name($0.namespace, $0.identityTitle) })
        let parked = Set(extra.filter { $0.bounds.minX == MenuBarItemGeometry.transientSentinelX }.map { name($0.namespace, $0.identityTitle) })
        let listedItems = items.filter { listed.contains(name($0.tag.namespace, $0.tag.title)) }
        tableListedWindowIDs.withLock { ids in
            ids = (
                Dictionary(listedItems.map { ($0.windowID, $0.bounds) }, uniquingKeysWith: { first, _ in first }),
                Set(listedItems.filter { parked.contains(name($0.tag.namespace, $0.tag.title)) }.map(\.windowID))
            )
        }
        return (items, assemble(fresh))
    }

    /// The source's read, reused briefly; nil without a source or without the table grant.
    static func tableListedRead() async -> TableListedRead? {
        guard let source = tableListedSource.withLock({ $0 }) else { return nil }
        if let cached = tableListedCache.withLock({ $0 }), cached.at.duration(to: .now) < tableListedReadAge {
            return cached.read
        }
        let read = await read(from: source)
        tableListedCache.withLock { $0 = (.now, read) }
        return read
    }

    /// Reads through source, each file only with its grant: nothing without the table's, and no switched-off
    /// apps without Control Center's.
    static func read(from source: TableListedSource) async -> TableListedRead? {
        let (table, switchedOff) = await MainActor.run { () -> (PositionTable?, Set<String>?) in
            let consent = source.consent()
            guard consent.table, let table = source.readTable() else { return (nil, nil) }
            return (table, consent.tracked ? source.readSwitchedOff() : nil)
        }
        guard let table, let snapshot = source.readBar() else { return nil }
        return TableListedRead(
            overflowed: OverflowedItems.listed(snapshot: snapshot, table: table),
            table: table,
            switchedOff: switchedOff,
            savedTitles: source.savedTitles()
        )
    }

    /// What the selection needs to know about a running app.
    struct App: Sendable, Equatable {
        var pid: pid_t
        var bundleID: String?
        var localizedName: String?
        var locations: [String]
        var canShowItems: Bool

        init(pid: pid_t, bundleID: String?, localizedName: String?, locations: [String], canShowItems: Bool = true) {
            self.pid = pid
            self.bundleID = bundleID
            self.localizedName = localizedName
            self.locations = locations
            self.canShowItems = canShowItems
        }

        init(_ app: NSRunningApplication) {
            self.init(
                pid: app.processIdentifier,
                bundleID: app.bundleIdentifier,
                localizedName: app.localizedName,
                locations: ItemLocation.candidates(
                    bundleID: app.bundleIdentifier, bundlePath: app.bundleURL?.path, executableName: app.executableURL?.lastPathComponent
                ),
                canShowItems: app.activationPolicy != .prohibited
            )
        }
    }

    /// The items to add to the walk's:
    /// - each overflowed item the app's own tree doesn't account for, by frame or by count (an app with one drawn
    ///   entry and nothing listed is DrawnOnlyItems');
    /// - each switched-off app's keys, parked off the bar: all of them when the app has one, else only those
    ///   Rebrab has seen its items under (others may be keys of items the app no longer makes). A key is never
    ///   invented: an app with none isn't listed.
    static func tableListedItems(besides raw: [RawItem], read: TableListedRead, apps: [App]) -> [RawItem] {
        let byPID = Dictionary(apps.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let listed = Dictionary(grouping: raw, by: \.ownerPID)
        var items: [RawItem] = []
        for (pid, entries) in Dictionary(grouping: read.overflowed, by: \.ownerPID).sorted(by: { $0.key < $1.key }) {
            guard let app = byPID[pid], let namespace = namespace(of: app) else { continue }
            let own = listed[pid] ?? []
            // One overflowed entry and nothing else listed: DrawnOnlyItems names it, so its identity stays one.
            guard !own.isEmpty || entries.count > 1 else { continue }
            let titles = Set(own.map(\.identityTitle))
            // While an item leaves the overflow the app's tree can already list it: what the tree accounts for,
            // by count or by an item over the entry's frame, isn't listed again.
            var room = (entries.first?.appDrawnCount ?? 0) - own.count
            for entry in entries where room > 0 {
                guard case let .status(_, name) = entry.key, !titles.contains(name),
                      !own.contains(where: { DrawnOnlyItems.covers($0.bounds, entry.frame) })
                else { continue }
                items.append(RawItem(namespace: namespace, identityTitle: name, displayTitle: app.localizedName ?? name, bounds: entry.frame, ownerPID: pid))
                room -= 1
            }
        }
        guard let switchedOff = read.switchedOff else { return items }
        let drawn = Set(read.overflowed.map(\.ownerPID)).union(listed.keys)
        for app in apps where app.canShowItems && !drawn.contains(app.pid) {
            guard let bundleID = app.bundleID, switchedOff.contains(bundleID), let namespace = namespace(of: app),
                  let location = app.locations.first(where: { location in read.table.keys.contains { $0.location == location } })
            else { continue }
            let names = read.table.leftToRight.compactMap { entry -> String? in
                guard case let .status(at, name) = entry.key, at == location else { return nil }
                return name
            }
            let seen = read.savedTitles[bundleID] ?? []
            for name in names where names.count == 1 || seen.contains(name) {
                // Parked where macOS parks an item it left off the bar, so Layout counts it as not shown.
                let parked = CGRect(x: MenuBarItemGeometry.transientSentinelX, y: 0, width: 22, height: 24)
                items.append(RawItem(namespace: namespace, identityTitle: name, displayTitle: app.localizedName ?? name, bounds: parked, ownerPID: app.pid))
            }
        }
        return items
    }

    /// The namespace the walk files the app's items under, or nil for this app's and MenuBarAgent's own.
    private static func namespace(of app: App) -> MenuBarItemTag.Namespace? {
        guard let bundleID = app.bundleID else { return nil }
        let namespace = namespace(forBundleIdentifier: bundleID, localizedName: app.localizedName)
        return namespace == .thaw || namespace == .menuBarAgent ? nil : namespace
    }

    /// The listed-only items among items, by canonical identifier: all of them, and those of switched-off apps.
    static func listedOnly(in items: [MenuBarItem]) -> (listed: Set<String>, switchedOff: Set<String>) {
        let ids = tableListedWindowIDs.withLock { $0 }
        let listed = items.filter { isTableListed($0, in: ids.listed) }
        return (
            Set(listed.map(\.canonicalIdentifier)),
            Set(listed.filter { ids.switchedOff.contains($0.windowID) }.map(\.canonicalIdentifier))
        )
    }

    /// The assignment the hiding plan is made from: a switched-off app's listed item in a concealed section is left
    /// out, so it never raises the assertion for an app macOS doesn't draw anyway. Every other assignment stays:
    /// a listed-only item may keep its app shown (an overflowed Visible item of an app split with a Hidden one), and
    /// an overflowed app the user put in Hidden is hidden.
    static func hidingAssignment(
        _ assignment: [String: MenuBarSectionName],
        switchedOff: Set<String>,
        concealed: Set<MenuBarSectionName>
    ) -> [String: MenuBarSectionName] {
        assignment.filter { identifier, section in
            !(concealed.contains(section) && switchedOff.contains(MenuBarItemTag.canonicalPersistentIdentifier(identifier)))
        }
    }

    /// The items new-item placement may place: not Rebrab's controls, and not items listed only, which aren't on the bar.
    static func placeable(_ items: [MenuBarItem], listedOnly: Set<String>) -> [MenuBarItem] {
        items.filter { !$0.isControlItem && !listedOnly.contains($0.canonicalIdentifier) }
    }

    /// The titles in Rebrab's saved section order, by bundle identifier.
    static func savedTitlesByApp(in order: [String: [String]]) -> [String: Set<String>] {
        var titles: [String: Set<String>] = [:]
        for identifier in order.values.joined().map(MenuBarItemTag.canonicalPersistentIdentifier) {
            guard let (bundleID, title) = MenuBarItemTag.persistentIdentifierParts(identifier), !title.isEmpty else { continue }
            titles[bundleID, default: []].insert(title)
        }
        return titles
    }
}

extension MenuBarItemAXProvider.TableListedSource {
    /// The mechanism's own grants, reader and stores. Consent is an explicit grant for the file (a bookmark or
    /// Full Disk Access) that hasn't lapsed; a file that merely opens isn't consent. Reads go through
    /// MenuBarMechanism.withAccess, which resolves a stale bookmark again once and reports a lapse.
    @MainActor
    static func live(_ mechanism: MenuBarMechanism) -> Self {
        let control = mechanism.control
        return Self(
            consent: {
                (mechanism.canReadTable, mechanism.grantState(.tracked).isUsableForWrites)
            },
            // MenuBarMechanism.withAccess marks a grant lapsed when the container refuses even after one re-resolve.
            readTable: { try? mechanism.withAccess(.table) { try control.table.read() } },
            readBar: { try? control.reader.snapshot() },
            readSwitchedOff: {
                guard let tracked = try? mechanism.withAccess(.tracked, { try control.allowance.read() }),
                      let journal = try? control.journal.load()
                else { return nil }
                let ours = Set(journal.tracked.keys)
                return Set(tracked.bundleIDs.filter { tracked.isAllowed(bundleID: $0) == false && !ours.contains($0) })
            },
            savedTitles: { MenuBarItemAXProvider.savedTitlesByApp(in: SavedSectionOrderDefaults.read()) }
        )
    }
}
