//
//  GroupFolders+SetAside.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// #460: the way out when saved groups or folders can't be read. While any of the four stores can't be read in full, no
/// group or folder edit is saved, so this build never writes over what it couldn't read. Layout says so
/// (UnreadableLayoutDataNotice), and Set Aside copies all four stores and every picture Rebrab made into one file
/// (SetAsideCopy), reads it back, and only then saves what this build shows now in their place. Never automatic: it's
/// the user's own work.
extension GroupFolders {
    /// What can't be read, for Layout's notice and the copy's parts, in a fixed order.
    enum UnreadablePart: String, CaseIterable, Sendable {
        case groups
        case folderList
        case folderStyles
        case folderNotes
    }

    enum SetAsideRefusal: Error, Equatable {
        /// The Settings process has no folders or groups running: the app would keep refusing until it relaunched.
        case settingsProcess
        /// Setup hasn't run: there's nothing to reconcile afterwards (Reduced Mode, or before the bootstrap).
        case notStarted
        case nothingUnreadable
    }

    #if DEBUG
        /// Tests: whether this counts as the Settings process.
        @TaskLocal static var settingsProcessForTesting: Bool?
    #endif

    /// Whether this is the Settings process, which has no folders, groups or section controller running (#460, #474).
    static var isSettingsProcess: Bool {
        #if DEBUG
            if let settingsProcessForTesting { return settingsProcessForTesting }
        #endif
        return SettingsProcessApp.isRequested
    }

    var unreadableParts: [UnreadablePart] {
        var parts: [UnreadablePart] = []
        if groupManager?.loadState == .unreadable { parts.append(.groups) }
        if unreadableStores.contains(.list) { parts.append(.folderList) }
        if unreadableStores.contains(.styles) { parts.append(.folderStyles) }
        if unreadableStores.contains(.notes) { parts.append(.folderNotes) }
        return parts
    }

    /// The groups can't be read because a newer version of Rebrab saved them.
    var groupsSavedByNewerVersion: Bool {
        groupManager?.loadState == .unreadable && groupManager?.savedByNewerVersion == true
    }

    /// Copies what can't be read aside and saves what this build shows now in its place: the groups in memory (none, or a
    /// profile's applied this launch), and the folders, styles and notes as read. A folder whose notes couldn't be read
    /// keeps an empty entry, so turning it off moves nothing. With the groups set aside, folders go with them at the
    /// reconcile that follows. One main-actor turn, so no other write lands between the copy and the saves.
    /// - Returns: the copy. Throws, having changed nothing, when it refuses or the copy isn't written and read back.
    @discardableResult
    func setAsideUnreadable(in folder: URL? = SetAsideCopy.directory(), now: Date = Date()) throws -> URL {
        guard !Self.isSettingsProcess else { throw SetAsideRefusal.settingsProcess }
        guard appState != nil, let groupManager else { throw SetAsideRefusal.notStarted }
        let parts = unreadableParts
        guard !parts.isEmpty else { throw SetAsideRefusal.nothingUnreadable }
        var values: [String: Any] = [:]
        if let groups = groupManager.storedValueForSetAside { values[Defaults.Key.menuBarItemGroups.rawValue] = groups }
        for key in [Self.foldersKey, Self.stylesKey, FolderPriorSections.defaultsKey] {
            if let value = Defaults.store.object(forKey: key) { values[key] = value }
        }
        let contents = try SetAsideCopy.Contents(
            parts: parts.map(\.rawValue),
            defaults: values,
            pictures: GroupFolderIcons.ownPictures(in: iconDirectory)
        )
        let url = try SetAsideCopy.write(contents, kind: .user, in: folder, now: now)

        // The copy holds everything from here.
        let groupsWereUnreadable = groupManager.loadState == .unreadable
        let notesWhollyUnreadable = unreadableStores.contains(.notes)
            && !(Defaults.store.object(forKey: FolderPriorSections.defaultsKey) is [String: Any])
        groupManager.adoptAfterSetAside()
        if unreadableStores.contains(.notes) {
            // Read in part, an unreadable entry is already kept empty (FolderPriorSections.load). Not read at all, every
            // folder gets one: none can be told from a folder made before notes were kept.
            for id in folderIDs where notesWhollyUnreadable && priorSections.entry(for: id) == nil {
                priorSections.replace([:], for: id)
            }
        }
        saveAsReadAfterSetAside()
        savePriorSections()
        if groupsWereUnreadable { startReconciling() }
        reconcile()
        diagLog.notice("Set aside \(parts.count) unreadable group or folder store(s): the copy was written and read back")
        return url
    }
}
