//
//  NetworkAccessInventoryTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// Rejects network clients outside the Privacy pane's inventory in shipping sources.
/// Add legitimate clients to both the pane and the allowance in the same change.
@Suite("Network access inventory")
struct NetworkAccessInventoryTests {
    /// Network API names requiring an explicit privacy inventory entry.
    private static let networkClientTokens = [
        "URLSession",
        "NWConnection",
        "NWPathMonitor",
        "NWBrowser",
        "NWListener",
        "WKWebView",
        "CFStreamCreatePairWithSocket",
        "getaddrinfo",
    ]

    /// Includes local packages and bundled extensions; excludes standalone ThawCtl, which has no shipping Xcode target.
    /// Rebrab uses ThawUI’s changelog parser for the bundled notes.
    private static let shippingSourceRoots = [
        "Thaw",
        "targets/MenuBarCaptureService",
        "targets/ThawControls",
        "packages/MenuBarModel/Sources",
        "packages/ThawCapture/Sources",
        // The modules ship inside Thaw too.
        "packages/ThawModuleKit/Sources",
        "packages/ThawAutomation/Sources",
        "packages/ThawTriggers/Sources",
        "packages/ThawWidgets/Sources",
        // The notch suite is in-process; its modules reach the network only through NotchNetworkAccess.
        "packages/NotchCore/Sources",
        "packages/NotchIsland/Sources",
        "packages/NotchNowPlaying/Sources",
        "packages/NotchAudio/Sources",
        "packages/NotchWeather/Sources",
        "packages/NotchCalendar/Sources",
        "packages/NotchClipboard/Sources",
        "packages/NotchShelf/Sources",
        "packages/NotchAgents/Sources",
    ]

    /// Repository-relative paths for the optional network features.
    private static let allowedFiles: Set<String> = [
        "Thaw/Notch/NotchNetworkAccess.swift",
        "Thaw/System/Updates/UpdateNetwork.swift",
        // A widget's Web page source: behind its own switch in Privacy › Network access, off by default.
        "packages/ThawWidgets/Sources/WidgetsCore/Actions/WidgetNetwork.swift",
    ]

    /// Passive route observation, documented separately from outbound requests: each is a `ConnectionReader` in the
    /// Privacy pane's Local connection status. Change the two together.
    /// Allow only this token; adding a network client to the sampler still fails.
    private static let localPathMonitors: Set<String> = [
        "packages/ThawWidgets/Sources/WidgetsCore/StatusIconLiveSampler.swift",
        // Tells Weather, after a failed read, that the Mac lost its network or has one again.
        "Thaw/Notch/NotchNetworkRoute.swift",
    ]

    private static var repositoryRoot: URL {
        // ThawTests/Settings/<this file> -> repository root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// A file's path from the repository root, with both resolved first: the enumerator can hand back `/private/var/...`
    /// where the root says `/var/...` (a checkout under $TMPDIR), and a prefix that doesn't match would leave the
    /// whole path in place and turn every allowed file into an offender.
    static func relativePath(of url: URL, from root: URL) -> String {
        let base = root.resolvingSymlinksInPath().path + "/"
        let path = url.resolvingSymlinksInPath().path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }

    @Test("A path is relative to the root whether either side goes through a symlink")
    func relativePathResolvesSymlinks() throws {
        let fileManager = FileManager.default
        let real = fileManager.temporaryDirectory.appendingPathComponent("NetworkInventory-\(UUID().uuidString)", isDirectory: true)
        let alias = fileManager.temporaryDirectory.appendingPathComponent("NetworkInventoryAlias-\(UUID().uuidString)")
        defer {
            try? fileManager.removeItem(at: real)
            try? fileManager.removeItem(at: alias)
        }
        try fileManager.createDirectory(at: real.appendingPathComponent("Thaw/Notch"), withIntermediateDirectories: true)
        let file = real.appendingPathComponent("Thaw/Notch/File.swift")
        try Data("x".utf8).write(to: file)
        try fileManager.createSymbolicLink(at: alias, withDestinationURL: real)
        let viaAlias = alias.appendingPathComponent("Thaw/Notch/File.swift")

        #expect(Self.relativePath(of: file, from: real) == "Thaw/Notch/File.swift")
        #expect(Self.relativePath(of: viaAlias, from: real) == "Thaw/Notch/File.swift", "the file through the symlink, the root real")
        #expect(Self.relativePath(of: file, from: alias) == "Thaw/Notch/File.swift", "the file real, the root through the symlink")
        #expect(Self.relativePath(of: viaAlias, from: alias) == "Thaw/Notch/File.swift")
        // A path outside the root stays whole; nothing is cut out of the middle of it.
        #expect(Self.relativePath(of: URL(fileURLWithPath: "/etc/hosts"), from: real).hasSuffix("hosts"))
    }

    @Test("Only declared optional features touch the network", arguments: shippingSourceRoots)
    func networkClientsAreDeclared(sourceRoot: String) throws {
        let repositoryRoot = Self.repositoryRoot
        let root = repositoryRoot.appendingPathComponent(sourceRoot)

        // A missing root would otherwise pass with an empty scan.
        try #require(
            FileManager.default.fileExists(atPath: root.path),
            "\(sourceRoot) is no longer a source root; update shippingSourceRoots"
        )

        let enumerator = try #require(
            FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        )

        var offenders: [String] = []
        var scannedFiles = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let relative = Self.relativePath(of: url, from: repositoryRoot)
            scannedFiles += 1
            guard !Self.allowedFiles.contains(relative) else {
                continue
            }
            let source = try String(contentsOf: url, encoding: .utf8)
            for token in Self.networkClientTokens where source.contains(token) {
                if token == "NWPathMonitor", Self.localPathMonitors.contains(relative) {
                    continue
                }
                offenders.append("\(relative): \(token)")
            }
        }

        // Same reasoning as the existence check: an empty walk is not a pass.
        #expect(scannedFiles > 0, "\(sourceRoot) contains no Swift sources to scan")

        #expect(
            offenders.isEmpty,
            "A network client appeared outside the Privacy pane's inventory: \(offenders.joined(separator: ", "))"
        )
    }
}
