//
//  SearchAppCatalogTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The apps search can open, read from folders on the disk.
@MainActor
@Suite("Search app catalog")
struct SearchAppCatalogTests {
    /// A scratch folder holding the entries named: a name ending in .app becomes a real bundle (an
    /// Info.plist and an executable), anything else an empty folder. bundleIDs overrides an app's
    /// identifier, which is otherwise made from its name.
    private func folder(_ entries: [String], in root: URL, named name: String, bundleIDs: [String: String] = [:]) throws -> URL {
        let directory = root.appending(path: name, directoryHint: .isDirectory)
        for entry in entries {
            let url = directory.appending(path: entry, directoryHint: .isDirectory)
            if entry.hasSuffix(".app") {
                try makeBundle(at: url, id: bundleIDs[entry] ?? "test.\(entry)")
            } else {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }
        return directory
    }

    private func makeBundle(at url: URL, id: String) throws {
        let macOS = url.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try Data().write(to: macOS.appending(path: "Run"))
        let info: [String: Any] = ["CFBundleExecutable": "Run", "CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: url.appending(path: "Contents/Info.plist"))
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "rebrab-apps-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("App bundles are listed by name, sorted, without the .app suffix, and other entries are skipped")
    func scansBundles() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let applications = try folder(["Safari.app", "Notes.app", "calculator.app", "Utilities", "ReadMe.txt.app.bak"], in: root, named: "Applications")

        let found = SearchAppCatalog.scan([applications])

        #expect(found.map(\.title) == ["calculator", "Notes", "Safari"])
        #expect(found.allSatisfy { $0.group == .apps })
        if case let .openApp(url) = found.first?.kind {
            #expect(url.lastPathComponent == "calculator.app")
        } else {
            Issue.record("the first row does not open an app")
        }
    }

    @Test("A folder called .app with no executable in it, and one that is only a name, are not apps")
    func ghostsAreSkipped() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let applications = try folder(["Real.app"], in: root, named: "Applications")
        try FileManager.default.createDirectory(at: applications.appending(path: "Empty.app", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try makeBundle(at: applications.appending(path: "NoRun.app", directoryHint: .isDirectory), id: "test.norun")
        try FileManager.default.removeItem(at: applications.appending(path: "NoRun.app/Contents/MacOS/Run"))

        #expect(SearchAppCatalog.scan([applications]).map(\.title) == ["Real"])
    }

    @Test("A symlink to a real app lists it, and the same app reached by link and by folder lists once")
    func symlinksResolve() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let system = try folder(["Safari.app"], in: root, named: "System")
        let applications = try folder([], in: root, named: "Applications")
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: applications.appending(path: "Safari.app"), withDestinationURL: system.appending(path: "Safari.app")
        )
        try FileManager.default.createSymbolicLink(
            at: applications.appending(path: "Dangling.app"), withDestinationURL: root.appending(path: "Nowhere.app")
        )

        let found = SearchAppCatalog.scan([applications, system])
        #expect(found.map(\.title) == ["Safari"])
        if case let .openApp(url) = found.first?.kind {
            #expect(url.resolvingSymlinksInPath().path == url.path, "the row opens the bundle itself")
        }
    }

    @Test("One bundle identifier in two folders lists once, from the first folder")
    func bundleIDDeduplicates() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try folder(["Mail.app"], in: root, named: "A", bundleIDs: ["Mail.app": "test.mail"])
        let second = try folder(["Mail.app"], in: root, named: "B", bundleIDs: ["Mail.app": "test.mail"])
        let found = SearchAppCatalog.scan([first, second])
        #expect(found.count == 1)
        if case let .openApp(url) = found.first?.kind {
            #expect(url.path.contains("/A/"))
        }
    }

    @Test("Two different apps with one name show their folders; a name nobody shares stays plain")
    func collidingTitles() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try folder(["Terminal.app", "Notes.app"], in: root, named: "Applications")
        let second = try folder(["Terminal.app"], in: root, named: "Utilities", bundleIDs: ["Terminal.app": "test.other-terminal"])

        let found = SearchAppCatalog.scan([first, second])
        let terminals = found.filter { $0.title == "Terminal" }
        #expect(terminals.count == 2)
        #expect(terminals.contains { $0.subtitle?.hasSuffix("Applications") == true })
        #expect(terminals.contains { $0.subtitle?.hasSuffix("Utilities") == true })
        let rows = terminals.map { MenuBarSearchResult(command: $0, section: $0.group.title) }
        let labels = rows.map(MenuBarSearchAnnouncement.row)
        #expect(Set(labels).count == 2)
        for (terminal, label) in zip(terminals, labels) {
            let folder = try #require(terminal.subtitle)
            #expect(label.contains(terminal.title) && label.contains(folder))
        }
        #expect(found.first { $0.title == "Notes" }?.subtitle == SearchAppCatalog.command(named: "Notes", at: root).subtitle)
    }

    @Test("Safari, wherever this Mac keeps it, still lists")
    func safariLists() throws {
        let candidates = ["/Applications/Safari.app", "/System/Cryptexes/App/System/Applications/Safari.app", "/System/Applications/Safari.app"]
        guard candidates.contains(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return
        }
        let found = SearchAppCatalog.scan(SearchAppCatalog.standardDirectories)
        #expect(found.contains { $0.title == "Safari" }, "\(found.count) apps, none of them Safari")
    }

    @Test("A dot-file bundle is skipped, but a link flagged hidden by the system is not")
    func hiddenFlagVersusDotName() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let applications = try folder([".Ghost.app", "Shown.app"], in: root, named: "Applications")
        var flagged = applications.appending(path: "Flagged.app", directoryHint: .isDirectory)
        try makeBundle(at: flagged, id: "test.flagged")
        var values = URLResourceValues()
        values.isHidden = true
        try flagged.setResourceValues(values)

        #expect(SearchAppCatalog.scan([applications]).map(\.title) == ["Flagged", "Shown"])
    }

    @Test("A folder that is missing or holds nothing adds nothing")
    func missingFolders() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(SearchAppCatalog.scan([root.appending(path: "Nope"), root]).isEmpty)
    }

    @Test("The same bundle reached through two folders is listed once")
    func deduplicates() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let applications = try folder(["Mail.app"], in: root, named: "Applications")
        #expect(SearchAppCatalog.scan([applications, applications]).map(\.title) == ["Mail"])
    }

    @Test("Folders are read in the order given and each app is searched alphabetically with the rest")
    func mergesFolders() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let system = try folder(["Maps.app", "Zoom Helper.app"], in: root, named: "System")
        let user = try folder(["Alacritty.app"], in: root, named: "User")
        #expect(SearchAppCatalog.scan([system, user]).map(\.title) == ["Alacritty", "Maps", "Zoom Helper"])
    }

    @Test("The standard folders are the system's and the user's, never the home folder's contents at large")
    func standardFolders() {
        let paths = SearchAppCatalog.standardDirectories.map(\.path)
        #expect(paths.contains("/Applications"))
        #expect(paths.contains("/System/Applications"))
        #expect(paths.contains { $0.hasSuffix("/Applications") && $0.hasPrefix(NSHomeDirectory()) })
    }

    @Test("A read fills the catalog once, and a fresh one is not repeated")
    func refreshes() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let applications = try folder(["Mail.app"], in: root, named: "Applications")
        let catalog = SearchAppCatalog(directories: [applications])

        #expect(!catalog.isLoadingFirstCatalog)
        catalog.refreshIfStale()
        #expect(catalog.isLoadingFirstCatalog)
        await catalog.loading?.value
        #expect(catalog.apps.map(\.title) == ["Mail"])
        #expect(catalog.generation == 1)
        #expect(!catalog.isLoadingFirstCatalog)

        catalog.refreshIfStale()
        #expect(catalog.loading == nil)
        #expect(catalog.generation == 1, "a read under a minute old stands")

        catalog.refreshIfStale(now: .distantFuture)
        let rescan = try #require(catalog.loading)
        await rescan.value
        #expect(catalog.generation == 1, "an unchanged rescan must not repeat the query announcement")

        try makeBundle(at: applications.appending(path: "Notes.app"), id: "test.notes")
        catalog.refreshIfStale(now: .distantFuture)
        await catalog.loading?.value
        #expect(catalog.apps.map(\.title) == ["Mail", "Notes"])
        #expect(catalog.generation == 2)
    }

    @Test("An empty app catalog still completes the first search")
    func emptyCatalog() async {
        let catalog = SearchAppCatalog(directories: [])
        catalog.refreshIfStale()
        await catalog.loading?.value
        #expect(catalog.generation == 1)
        #expect(catalog.apps.isEmpty && !catalog.isLoadingFirstCatalog)
    }
}
