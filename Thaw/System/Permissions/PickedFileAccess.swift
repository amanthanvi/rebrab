//
//  PickedFileAccess.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import UniformTypeIdentifiers

/// Access to one protected file the user picks in an open panel, kept across
/// launches as a bookmark.
///
/// Group containers of other apps refuse every read until the user selects the
/// file themselves; the panel runs in the system's process and hands the
/// selection back with the access.
@MainActor
final class PickedFileAccess {
    /// The preferences file of a group container in the user's Library.
    static func groupContainerPreferencesFile(_ group: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Group Containers/\(group)/Library/Preferences/\(group).plist", directoryHint: .notDirectory)
    }

    /// MenuBarAgent's layout table (TrailingItemPreferredPositions), which
    /// holds the order of every item on the bar.
    static let menuBarLayoutTable = PickedFileAccess(
        fileURL: groupContainerPreferencesFile("com.apple.MenuBar"),
        bookmarkKey: "MenuBarLayoutTableBookmark",
        title: String(localized: "Grant Access to the Menu Bar Layout"),
        message: String(localized: "Select “com.apple.MenuBar.plist” to let \(Constants.displayName) read and update the order of menu bar items. \(Constants.displayName) is granted access to this one file only.")
    )

    /// Control Center's list of apps allowed in the menu bar, which native app
    /// hiding switches apps off in.
    static let controlCenterAppList = PickedFileAccess(
        fileURL: groupContainerPreferencesFile("group.com.apple.controlcenter"),
        bookmarkKey: "NativeAppHidingAppListBookmark",
        title: String(localized: "Grant Access to Control Center's App List"),
        message: String(localized: "Select “group.com.apple.controlcenter.plist” to let \(Constants.displayName) hide apps the way System Settings does. \(Constants.displayName) is granted access to this one file only.")
    )

    static let controlCenterVisibilityRecovery = PickedFileAccess(
        fileURL: groupContainerPreferencesFile("group.com.apple.controlcenter"),
        bookmarkKey: "NativeVisibilityRecoveryFileBookmark",
        title: String(localized: "Grant Access to Restore Menu Bar Items"),
        message: String(localized: "Select “group.com.apple.controlcenter.plist” to restore app visibility. Recovery will not change saved item positions.")
    )

    /// The one file this grant covers.
    let fileURL: URL
    private let bookmarkKey: String
    private let title: String
    private let message: String
    /// Where the bookmark is kept. Tests pass a scratch suite.
    private let defaults: UserDefaults
    /// Shows the panel the request describes and returns what was picked. Tests answer in its place.
    private let choose: @MainActor (PanelRequest) -> URL?
    private var scopedURL: URL?
    private let diagLog = DiagLog(category: "PickedFileAccess")

    init(
        fileURL: URL,
        bookmarkKey: String,
        title: String,
        message: String,
        defaults: UserDefaults = .standard,
        choose: @escaping @MainActor (PanelRequest) -> URL? = PickedFileAccess.runModal
    ) {
        self.fileURL = fileURL
        self.defaults = defaults
        self.choose = choose
        self.bookmarkKey = bookmarkKey
        self.title = title
        self.message = message
    }

    /// Whether the file can be read now.
    var hasAccess: Bool {
        activateIfNeeded()
        return FileManager.default.isReadableFile(atPath: fileURL.path)
            && NSDictionary(contentsOf: fileURL) != nil
    }

    /// Recovery requires its own read/write grant, not an older read-only one.
    var hasReadWriteAccess: Bool {
        guard hasAccess, defaults.data(forKey: bookmarkKey) != nil else { return false }
        do {
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.close()
            return true
        } catch {
            return false
        }
    }

    /// Resolves the stored bookmark and takes its scope, once.
    func activateIfNeeded() {
        guard scopedURL == nil, let data = defaults.data(forKey: bookmarkKey) else { return }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            defaults.removeObject(forKey: bookmarkKey)
            return
        }
        if url.startAccessingSecurityScopedResource() {
            scopedURL = url
        }
        if isStale {
            store(url)
        }
    }

    /// Gives up the security scope taken by activateIfNeeded(), as at quit.
    func release() {
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
    }

    /// What the open panel is asked to show. The panel is built from it only when it runs: an `NSOpenPanel` waits for
    /// the system's panel service when it is made, so a test that only needs the configuration never makes one (#321).
    struct PanelRequest: Equatable {
        let directoryURL: URL
        let title: String
        let message: String
        let prompt: String
        let allowedContentTypes: [UTType]
        let canChooseFiles = true
        let canChooseDirectories = false
        let allowsMultipleSelection = false
    }

    /// Shows the panel on the file's folder. Returns whether the user picked
    /// that file.
    func requestAccessViaOpenPanel() -> Bool {
        let request = PanelRequest(
            directoryURL: fileURL.deletingLastPathComponent(),
            title: title,
            message: message,
            prompt: String(localized: "Grant Access"),
            allowedContentTypes: [.propertyList]
        )
        guard let picked = choose(request),
              picked.standardizedFileURL.path == fileURL.standardizedFileURL.path
        else {
            diagLog.info("No access to \(fileURL.lastPathComponent): the panel closed without that file")
            return false
        }
        store(picked)
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
        activateIfNeeded()
        diagLog.info("Access granted to \(fileURL.lastPathComponent)")
        return true
    }

    /// The system panel, built from request and run modally in front of everything else.
    static func runModal(_ request: PanelRequest) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = request.canChooseFiles
        panel.canChooseDirectories = request.canChooseDirectories
        panel.allowsMultipleSelection = request.allowsMultipleSelection
        panel.allowedContentTypes = request.allowedContentTypes
        panel.directoryURL = request.directoryURL
        panel.title = request.title
        panel.message = request.message
        panel.prompt = request.prompt
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func store(_ url: URL) {
        let data = (try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? url.bookmarkData(includingResourceValuesForKeys: nil, relativeTo: nil))
        if let data {
            defaults.set(data, forKey: bookmarkKey)
        }
    }
}
