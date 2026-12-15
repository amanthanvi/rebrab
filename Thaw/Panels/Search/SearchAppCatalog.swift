//
//  SearchAppCatalog.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Observation

/// The installed apps search can open: the app bundles sitting in the standard application folders,
/// read off the disk, with no Spotlight query and nothing sent anywhere.
///
/// The first query eligible for apps starts a read off the main thread, at most once a minute.
@MainActor
@Observable
final class SearchAppCatalog {
    /// One row per app, in alphabetical order.
    private(set) var apps = [SearchCommand]()

    /// Publish the first read, even when empty, then only changes to the catalog.
    private(set) var generation = 0

    @ObservationIgnored
    private var loadedAt: Date?

    private(set) var loading: Task<Void, Never>?

    /// A later scan can keep showing the previous catalog until its replacement arrives.
    var isLoadingFirstCatalog: Bool {
        generation == 0 && loading != nil
    }

    @ObservationIgnored
    private let directories: [URL]

    /// How long a read stays good.
    private static let staleAfter: TimeInterval = 60

    /// The folders apps are installed in, beside the system's own, including the Utilities folders
    /// and the user's Applications folder.
    nonisolated static var standardDirectories: [URL] {
        let user = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory)
        return [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        ].map { URL(fileURLWithPath: $0, isDirectory: true) } + [user]
    }

    init(directories: [URL] = SearchAppCatalog.standardDirectories) {
        self.directories = directories
    }

    /// Starts a read unless a fresh one is held or under way.
    func refreshIfStale(now: Date = Date()) {
        guard loading == nil, loadedAt.map({ now.timeIntervalSince($0) > Self.staleAfter }) ?? true else {
            return
        }
        let directories = directories
        loading = Task { [weak self] in
            let scanned = await Task.detached(priority: .utility) { Self.scan(directories) }.value
            guard let self else { return }
            loadedAt = Date()
            if generation == 0 || apps != scanned {
                apps = scanned
                generation += 1
            }
            loading = nil
        }
    }

    /// The real app bundles directly inside directories, sorted by name. A symlink is followed to the
    /// bundle it names, and a folder called .app with no executable in it is not an app, so neither
    /// lists a ghost. A bundle reached twice, by link or by two folders, lists once, from the first
    /// folder; two different apps with one name are told apart by their folder. A folder that can't
    /// be read is skipped.
    nonisolated static func scan(_ directories: [URL], fileManager: FileManager = .default) -> [SearchCommand] {
        struct Found {
            let name: String
            let bundleURL: URL
            let folder: URL
        }
        var seen = Set<String>()
        var found = [Found]()
        for directory in directories {
            let entries = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                // Not .skipsHiddenFiles: macOS flags Safari's link in /Applications as hidden.
                options: [.skipsPackageDescendants]
            )) ?? []
            for url in entries where url.pathExtension.lowercased() == "app" && !url.lastPathComponent.hasPrefix(".") {
                let resolved = url.resolvingSymlinksInPath()
                guard let bundle = Bundle(url: resolved), bundle.executableURL != nil else {
                    continue
                }
                // The identifier says it is the same app even when two copies sit in different folders.
                let key = bundle.bundleIdentifier ?? resolved.standardizedFileURL.path
                let name = fileManager.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
                guard !name.isEmpty, seen.insert(key).inserted else {
                    continue
                }
                found.append(Found(name: name, bundleURL: resolved, folder: directory))
            }
        }
        let titleCounts = Dictionary(found.map { ($0.name.lowercased(), 1) }, uniquingKeysWith: +)
        return found
            .map { app in
                // Only a name two apps share needs the folder to tell its rows apart.
                let shared = (titleCounts[app.name.lowercased()] ?? 0) > 1
                return command(named: app.name, at: app.bundleURL, folder: shared ? app.folder : nil)
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Only apps with the same name need a folder next to their title.
    nonisolated static func command(named name: String, at url: URL, folder: URL? = nil) -> SearchCommand {
        SearchCommand(
            kind: .openApp(url),
            title: name,
            keywords: [],
            symbol: "app",
            subtitle: folder.map { ($0.path as NSString).abbreviatingWithTildeInPath }
        )
    }
}
