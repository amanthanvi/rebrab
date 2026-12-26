//
//  LayoutBackups.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

/// One layout backup, in Rebrab's own format: which section each item is in and their order, as a profile captures
/// them (what the bar shows, transient widgets left out), plus the order table's values at the time for reference
/// (MB-LAY-017, SET-009).
///
/// A backup is restored as a profile is applied: one explicit edit through the one writer, with its guards and
/// budget, never by writing the table file back. So the table's values aren't restored as they were; the order
/// they give is.
nonisolated struct LayoutBackup: Codable, Equatable, Sendable {
    static let formatVersion = 1

    /// What Rebrab was about to do when it saved the backup.
    enum Reason: String, Codable, Sendable {
        case beforeImport
        case beforeRestore
        case beforeReset
        case beforeProfileApply
        case beforeRebuild

        /// For public logs: the case name, which names no item or app.
        var logToken: String { rawValue }
    }

    var version = Self.formatVersion
    var created: Date
    var reason: Reason
    /// The build that saved it (BuildIdentity).
    var build: String
    /// Section key ("visible", "hidden", "alwaysHidden") per item identifier.
    var itemSectionMap: [String: String]
    /// Per-section order of item identifiers.
    var itemOrder: [String: [String]]
    var pinnedHiddenBundleIDs: [String] = []
    var pinnedAlwaysHiddenBundleIDs: [String] = []
    /// The order table when it could be read, by key. Shown, never written back.
    var table: [String: Double]?
    /// Whether a change Rebrab made on its own saved it (a trigger's profile switch, a reapply): those are kept
    /// apart from the user's own, so a busy trigger can't push the user's backups out.
    var automatic: Bool?
    /// The items MenuBarAgent drew on the bar, right of its overflow chevron, when it was saved (drawnOnBar); nil
    /// when the bar couldn't be read, and in a backup from before it was kept. A restore says which of them it
    /// couldn't put back on the bar.
    var drawn: [String]?
    /// Nil for backups from before spacer appearance was recorded.
    var spacers: [MenuBarSpacer]?

    /// How many items it places.
    var itemCount: Int {
        itemSectionMap.count
    }

    /// Whether other holds the same layout: sections, order and pinned apps, whatever its date, reason and table.
    func sameLayout(as other: LayoutBackup) -> Bool {
        itemSectionMap == other.itemSectionMap && itemOrder == other.itemOrder && spacers == other.spacers
            && pinnedHiddenBundleIDs == other.pinnedHiddenBundleIDs && pinnedAlwaysHiddenBundleIDs == other.pinnedAlwaysHiddenBundleIDs
    }
}

/// Where layout backups live and how many are kept: the newest 10 of the user's own changes and the newest 10 of
/// Rebrab's automatic ones, in this build's own folder.
nonisolated enum LayoutBackups {
    static let keep = 10
    /// The largest file read as a backup.
    static let maxFileSize = 2_000_000

    /// Whether the change running now is one Rebrab makes on its own (ProfileManager's automatic switches).
    @TaskLocal static var automatic = false

    /// The two kinds of backup, kept and pruned apart by their file names.
    enum Ring: Equatable {
        case user
        case automatic

        var prefix: String {
            switch self {
            case .user: "layout-user-"
            case .automatic: "layout-auto-"
            }
        }

        /// The ring a file belongs to, or nil for a file that isn't a backup. Backups from before the rings count
        /// as the user's.
        static func of(fileName name: String) -> Ring? {
            guard name.hasPrefix("layout-"), name.hasSuffix(".json") else { return nil }
            return name.hasPrefix(Ring.automatic.prefix) ? .automatic : .user
        }
    }

    /// A saved backup and where it is.
    struct Entry: Identifiable, Equatable, Sendable {
        var url: URL
        var backup: LayoutBackup
        var id: URL { url }
    }

    /// ~/Library/Application Support/Rebrab/<bundle ID>/LayoutBackups.
    static func directory(home: URL = FileManager.default.homeDirectoryForCurrentUser, bundleID: String? = Bundle.main.bundleIdentifier) -> URL {
        home.appending(path: "Library/Application Support/Rebrab", directoryHint: .isDirectory)
            .appending(path: bundleID ?? "unknown", directoryHint: .isDirectory)
            .appending(path: "LayoutBackups", directoryHint: .isDirectory)
    }

    /// A file name part that sorts in time order, to the millisecond, in UTC.
    static func fileStamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let fields = [parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second].map { $0 ?? 0 }
        let date = String(format: "%04d%02d%02d", fields[0], fields[1], fields[2])
        let time = String(format: "%02d%02d%02d", fields[3], fields[4], fields[5])
        return "\(date)-\(time)-\(String(format: "%03d", (parts.nanosecond ?? 0) / 1_000_000))"
    }

    /// The valid backups, newest first. A save only needs to read files in its own ring.
    static func list(in folder: URL = directory(), ring: Ring? = nil) -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .compactMap { url -> Entry? in
                guard let fileRing = Ring.of(fileName: url.lastPathComponent), ring == nil || ring == fileRing,
                      let backup = load(url, in: folder) else { return nil }
                return Entry(url: url, backup: backup)
            }
            // created is stored to the second; the file name, stamped to the millisecond, breaks ties.
            .sorted { ($0.backup.created, $0.url.lastPathComponent) > ($1.backup.created, $1.url.lastPathComponent) }
    }

    /// The one form a backup's path is compared in: every symlink in it resolved, as a folder listing gives it, so a
    /// lease, a listing and a folder reached through a link agree (A-S4).
    static func canonical(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// The backup at url, or nil unless url is a backup file directly in folder (not a link, not too large) that
    /// decodes and passes validate.
    static func load(_ url: URL, in folder: URL = directory()) -> LayoutBackup? {
        guard canonical(url.deletingLastPathComponent()).path == canonical(folder).path,
              Ring.of(fileName: url.lastPathComponent) != nil,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? .max) <= maxFileSize,
              let data = try? Data(contentsOf: url)
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(LayoutBackup.self, from: data), validate(backup) else { return nil }
        return backup
    }

    /// Whether a backup may be listed and restored: a known format version, only known section keys, at least one
    /// item, no more identifiers per section than a profile import keeps, and no protected item (the Clock, Control
    /// Center, BentoBox, Rebrab's own controls) in a concealed section.
    static func validate(_ backup: LayoutBackup, knownSpacerIDs: Set<UUID> = MenuBarSpacerIdentity.storedIDs()) -> Bool {
        let sections = Set(MenuBarSectionName.allCases.map(\.rawValue))
        let cap = ProfileImportPolicy.maxIdentifiersPerSection
        guard (1 ... LayoutBackup.formatVersion).contains(backup.version), backup.itemCount > 0,
              Set(backup.itemSectionMap.values).isSubset(of: sections), Set(backup.itemOrder.keys).isSubset(of: sections),
              !backup.itemOrder.isEmpty, backup.itemOrder.values.allSatisfy({ $0.count <= cap }), backup.itemSectionMap.count <= cap * sections.count
        else { return false }
        if let spacers = backup.spacers, !MenuBarSpacer.validForImport(spacers) { return false }
        let knownSpacerIDs = backup.spacers.map { Set($0.map(\.id)) } ?? knownSpacerIDs
        let concealed = backup.itemSectionMap.filter { $0.value != MenuBarSectionName.visible.rawValue }.map(\.key)
            + backup.itemOrder.filter { $0.key != MenuBarSectionName.visible.rawValue }.values.joined()
        let protected = concealed.filter(isProtected)
        guard !protected.isEmpty else { return true }
        // Explicit Restore can match a proved spacer alias that predates its current title.
        return protected.allSatisfy { MenuBarSpacerIdentity.isLegacyAlias($0, knownIDs: knownSpacerIDs) }
    }

    /// Whether identifier names an item that must stay visible: one of MenuBarAgent's anchored modules (the Clock,
    /// Control Center, BentoBox) or a Rebrab control.
    static func isProtected(_ identifier: String) -> Bool {
        let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
        guard let (namespace, title) = MenuBarItemTag.persistentIdentifierParts(canonical) else { return false }
        if title.hasPrefix("Thaw.ControlItem.") { return true }
        return namespace == MenuBarItemTag.Namespace.menuBarAgent.description && MenuBarItemTag.menuBarAgentAnchoredModuleTitles.contains(title)
    }

    /// Deletes all but the newest `keeping` backups of ring in folder, by the date inside them: only regular files
    /// named as that ring's, never one of sparing, never anything else in the folder. A file over the size cap
    /// isn't read, and counts as the oldest.
    static func prune(_ folder: URL, ring: Ring, keeping: Int, sparing: [URL] = []) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { Ring.of(fileName: $0.lastPathComponent) == ring && (try? $0.resourceValues(forKeys: keys).isRegularFile) == true }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dated = files.map { url in
            let size = (try? url.resourceValues(forKeys: keys).fileSize) ?? .max
            let data = size <= maxFileSize ? try? Data(contentsOf: url) : nil
            return (url, data.flatMap { try? decoder.decode(LayoutBackup.self, from: $0).created } ?? .distantPast)
        }
        let spared = Set(sparing.map(canonical))
        let newestFirst = dated.sorted { ($0.1, $0.0.lastPathComponent) > ($1.1, $1.0.lastPathComponent) }
        for (file, _) in newestFirst.dropFirst(max(0, keeping)) where !spared.contains(canonical(file)) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The backup of a layout, as a profile captures it: per-section order and the section of each item.
    static func backup(
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        pinnedHidden: [String],
        pinnedAlwaysHidden: [String],
        table: [String: Double]?,
        reason: LayoutBackup.Reason,
        build: String,
        automatic: Bool = false,
        drawn: Set<String>? = nil,
        now: Date = .now
    ) -> LayoutBackup {
        var sectionMap = itemSectionMap
        // An item an order lists keeps the section that order is for.
        for (section, identifiers) in itemOrder {
            for identifier in identifiers {
                sectionMap[identifier] = section
            }
        }
        return LayoutBackup(
            created: now,
            reason: reason,
            build: build,
            itemSectionMap: sectionMap,
            itemOrder: itemOrder.filter { !$0.value.isEmpty },
            pinnedHiddenBundleIDs: pinnedHidden.sorted(),
            pinnedAlwaysHiddenBundleIDs: pinnedAlwaysHidden.sorted(),
            table: table,
            automatic: automatic ? true : nil,
            drawn: drawn?.sorted()
        )
    }

    /// Of a backup's items, how many the menu bar lists now (placed by a restore) and how many it doesn't (kept
    /// in the record for when their apps come back).
    static func coverage(of backup: LayoutBackup, listed: Set<String>) -> (placed: Int, absent: Int) {
        let live = Set(listed.map(MenuBarItemTag.canonicalPersistentIdentifier))
        let known = Set(live.compactMap { key -> UUID? in
            guard let parts = MenuBarItemTag.persistentIdentifierParts(key), ThawMenuBarIdentity.owns(bundleIdentifier: parts.namespace) else { return nil }
            return MenuBarSpacerIdentity.currentID(in: parts.title)
        })
        let identifiers = Set(backup.itemSectionMap.keys.map { key in
            if let id = MenuBarSpacerIdentity.savedID(for: key, knownIDs: known) { return MenuBarSpacer.identifier(for: id) }
            return MenuBarItemTag.canonicalPersistentIdentifier(key)
        })
        let placed = identifiers.intersection(live).count
        return (placed, identifiers.count - placed)
    }

    enum RestoreError: LocalizedError, Equatable {
        case unreadable
        case spacerAliasUnproved
        case noTableGrant
        case stoodDown(String)
        case journalUnreadable
        case cancelled
        case noSavedLayout
        /// MenuBarAgent's bar can't be read; hidden: because macOS hides the menu bar now.
        case barUnreadable(hidden: Bool)
        case nothingChanged(manualVisible: Bool)
        /// A swapped bar couldn't be traded back first, so its swap was kept and nothing was written over it (wringer 01#3).
        case swapKept(String)
        /// No verified backup of the layout about to be replaced could be saved, for a reason a retry may get past, so
        /// nothing was changed (wringer 03#6).
        case backupFailed
        /// The backup would be larger than a backup may be (maxFileSize), so nothing was changed (wringer 03#6).
        case backupTooLarge
        /// The backups folder couldn't be written, or the backup in it, so nothing was changed (wringer 03#6).
        case backupFolderUnwritable
        /// The layout about to be replaced isn't one a backup may hold (a protected item in a hidden section, a section
        /// over the item limit), so it can't be backed up and nothing was changed (wringer 03#6).
        case backupInvalid
        /// The layout changed after its backup was taken and before the change held the lane, or the bar was settling
        /// or a ⌘-drag's membership reading was still scheduled once it did (wringer 03#6).
        case layoutChangedBeforeApply
        /// Rebuild traded a swapped bar back in its turn of the lane and then stopped for this reason: the trade back
        /// stays, so it isn't said that nothing changed (wringer 03#6).
        indirect case tradedBack(then: RestoreError)
        /// The saved layout can't be read, so nothing may change it until it's set aside in Layout (#474).
        case layoutUnreadable
        /// Restore or Rebuild stopped a swap or a profile change in progress as it asked for the lane, and then stopped for
        /// this reason: the person's request was dropped, so it isn't said that nothing changed (#473).
        indirect case stoppedFirst(StoppedWork, then: RestoreError)

        var errorDescription: String? {
            switch self {
            case .unreadable:
                String(localized: "The backup can’t be read.")
            case .spacerAliasUnproved:
                String(localized: "The backup names an old spacer that Rebrab can no longer identify. Nothing was changed.")
            case .noTableGrant:
                String(localized: "Rebrab can’t change the menu bar order without access to its order file. Nothing was changed.")
            case let .stoodDown(reason):
                String(localized: "Rebrab has stepped back from the menu bar (\(reason)). Nothing was changed.")
            case .journalUnreadable:
                String(localized: "Rebrab’s record of its menu bar changes can’t be read, so it won’t write. Nothing was changed.")
            case .cancelled:
                String(localized: "Another layout change replaced this one before it finished.")
            case .noSavedLayout:
                String(localized: "There’s no saved layout to rebuild yet. Rebrab saves one as you arrange items in Layout. Nothing was changed.")
            case .barUnreadable(hidden: true):
                String(localized: "Rebrab can’t read the menu bar while it’s hidden. Turn off automatic hiding in Settings › Displays › Spaces, or in System Settings › Menu Bar, then try again. Nothing was changed.")
            case .barUnreadable(hidden: false):
                String(localized: "Rebrab can’t read the menu bar right now. Nothing was changed.")
            case .nothingChanged(manualVisible: true):
                String(localized: "Nothing was changed. With Manual arrangement, Rebrab leaves the Visible order to you.")
            case .nothingChanged(manualVisible: false):
                String(localized: "Nothing was changed: the menu bar already matches, or Rebrab couldn’t write the order.")
            case let .swapKept(reason):
                String(localized: "Rebrab kept the swap and changed nothing, because the swapped sections couldn’t be traded back first: \(reason).")
            case .backupFailed:
                String(localized: "Rebrab couldn’t save a backup of your current layout first, so it changed nothing. Try again in a moment.")
            case .backupTooLarge:
                String(localized: "Your current layout is too large for a backup, so Rebrab couldn’t back it up and changed nothing. Use Reset Layout… in Layout settings, then try again.")
            case .backupFolderUnwritable:
                String(localized: "Rebrab couldn’t write a backup of your current layout to its LayoutBackups folder in ~/Library/Application Support/Rebrab, so it changed nothing. Check that your disk has free space and that the folder can be written, then try again.")
            case .backupInvalid:
                String(localized: "Rebrab couldn’t save a valid backup of your current layout (a protected item such as the Clock is in a hidden section, or a section has too many items), so it changed nothing. Use Reset Layout… in Layout settings, then try again.")
            case .layoutChangedBeforeApply:
                String(localized: "The menu bar changed while Rebrab was getting ready, so it didn’t apply the layout. Try again.")
            case let .tradedBack(then: reason):
                Self.tradedBackDescription(then: reason)
            case .layoutUnreadable:
                HeldLayoutText.toolsRefused
            case let .stoppedFirst(stopped, then: reason):
                Self.stoppedFirstDescription(stopped.phrase, then: reason)
            }
        }

        /// What Rebuild says when it stopped after trading a swapped bar back.
        private static func tradedBackDescription(then reason: RestoreError) -> String {
            switch reason {
            case .layoutChangedBeforeApply:
                String(localized: "Rebrab put the swapped sections back, but the menu bar changed before it could rebuild your saved layout, so it didn’t. Try again.")
            case .barUnreadable(hidden: true):
                String(localized: "Rebrab put the swapped sections back, but can’t read the menu bar while it’s hidden, so it didn’t rebuild your saved layout. Turn off automatic hiding in Settings › Displays › Spaces, or in System Settings › Menu Bar, then try again.")
            case .barUnreadable(hidden: false):
                String(localized: "Rebrab put the swapped sections back, but can’t read the menu bar right now, so it didn’t rebuild your saved layout.")
            case .cancelled:
                String(localized: "Rebrab put the swapped sections back, but another layout change replaced the rebuild before it finished.")
            case .noSavedLayout:
                String(localized: "Rebrab put the swapped sections back. There was no saved layout to rebuild after that.")
            case .nothingChanged(manualVisible: true):
                String(localized: "Rebrab put the swapped sections back. With Manual arrangement, Rebrab leaves the Visible order to you.")
            case .nothingChanged(manualVisible: false):
                String(localized: "Rebrab put the swapped sections back. The rest of the menu bar already matched your saved layout, or Rebrab couldn’t write the order.")
            // Not thrown after a trade back today (the preflight, the backup and the trade back's own refusal all come
            // before it); a case that becomes so chooses its own sentence above.
            case .unreadable, .spacerAliasUnproved, .noTableGrant, .stoodDown, .journalUnreadable, .swapKept, .backupFailed,
                 .backupTooLarge, .backupFolderUnwritable, .backupInvalid, .tradedBack, .layoutUnreadable, .stoppedFirst:
                String(localized: "Rebrab put the swapped sections back, but didn’t rebuild your saved layout.")
            }
        }
    }
}
