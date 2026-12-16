//
//  ModuleHost+Live.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Darwin
import MenuBarModel
import Security
import ThawModuleKit

extension ModuleHost {
    /// Launches a module in the background with the host's bundle and process IDs.
    /// The module uses the process ID to quit when the host exits.
    static func launchConfiguration(
        createsNewApplicationInstance: Bool = true,
        hostProcessIdentifier: pid_t = getpid(),
        socketPath: String? = nil,
        extraArguments: [String] = []
    ) -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = createsNewApplicationInstance
        configuration.allowsRunningApplicationSubstitution = false
        configuration.arguments = extraArguments + HelperLanguage.arguments()
        var environment = [ModuleHostAddress.hostProcessIdentifierKey: String(hostProcessIdentifier)]
        environment[ModuleLaunchEnvironment.hostBundleIdentifierKey] = Bundle.main.bundleIdentifier
        if let socketPath, !socketPath.isEmpty {
            environment[ModuleLaunchEnvironment.hostSocketPathKey] = socketPath
        }
        configuration.environment = environment
        return configuration
    }
}

extension ModuleHost {
    /// True only when `url` is a real directory (`lstat` `S_IFDIR`, rejecting symlinks).
    static nonisolated func isRealDirectory(_ url: URL) -> Bool {
        var entryStat = stat()
        let statOK = url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else { return false }
            return lstat(pointer, &entryStat) == 0
        }
        return statOK && (entryStat.st_mode & S_IFMT) == S_IFDIR
    }

    /// Returns `url`'s decoded POSIX path without stripping `/private` (unlike `URL.standardizedFileURL`).
    static nonisolated func rawFilePath(of url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    /// Resolves `url` via POSIX `realpath(3)` so `/var` / `/tmp` paths retain their kernel
    /// `/private/...` prefix matching `proc_pidpath`.
    static nonisolated func canonicalRealPath(of url: URL) -> URL? {
        url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer, let resolved = realpath(pointer, nil) else { return nil }
            defer { free(resolved) }
            let path = String(cString: resolved)
            return URL(fileURLWithPath: path, isDirectory: url.hasDirectoryPath)
        }
    }

    /// True iff every component of `url` from `/` downward is a real directory (not a symlink),
    /// allowing only macOS's standard root-level `/var` and `/tmp` prefixes (which resolve to `/private/...`).
    static nonisolated func hasNoSymlinkedDirectoryComponents(_ url: URL) -> Bool {
        let rawPath = rawFilePath(of: url)
        guard rawPath.hasPrefix("/") else { return false }
        let parts = rawPath.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty else { return false }
        var current = ""
        for (index, part) in parts.enumerated() {
            guard part != ".", part != ".." else { return false }
            current += "/\(part)"
            var entryStat = stat()
            guard lstat(current, &entryStat) == 0 else { return false }
            let fileType = entryStat.st_mode & S_IFMT
            if fileType == S_IFDIR { continue }
            if fileType == S_IFLNK, index == 0, current == "/var" || current == "/tmp" { continue }
            return false
        }
        return true
    }

    /// True when two file URLs resolve to the same POSIX realpath (falling back to raw path comparison).
    static nonisolated func sameCanonicalPlace(_ lhs: URL, _ rhs: URL) -> Bool {
        if let left = canonicalRealPath(of: lhs), let right = canonicalRealPath(of: rhs) {
            return rawFilePath(of: left) == rawFilePath(of: right)
        }
        return rawFilePath(of: lhs) == rawFilePath(of: rhs)
    }

    /// Only the bundled Contents/Library/Modules folder inside Rebrab's own app bundle is eligible.
    static nonisolated func defaultBundleDirectories(appBundle: URL = Bundle.main.bundleURL) -> [URL] {
        guard let verified = verifiedBundledModulesDirectory(appBundle: appBundle) else {
            return []
        }
        return [verified]
    }

    /// Validates that `appBundle` and each component of `Contents/Library/Modules` is a real directory
    /// (not a symlink), returning the canonical POSIX `Modules` directory URL.
    static nonisolated func verifiedBundledModulesDirectory(appBundle: URL) -> URL? {
        guard hasNoSymlinkedDirectoryComponents(appBundle),
              let canonicalApp = canonicalRealPath(of: appBundle)
        else {
            return nil
        }
        let contents = canonicalApp.appending(path: "Contents", directoryHint: .isDirectory)
        guard isRealDirectory(contents) else { return nil }
        let library = contents.appending(path: "Library", directoryHint: .isDirectory)
        guard isRealDirectory(library) else { return nil }
        let modules = library.appending(path: "Modules", directoryHint: .isDirectory)
        guard isRealDirectory(modules),
              let canonicalModules = canonicalRealPath(of: modules),
              rawFilePath(of: canonicalModules) == rawFilePath(of: modules)
        else {
            return nil
        }
        return canonicalModules
    }

    /// Visible `.app` bundles directly inside each verified directory, returned as canonical URLs in deterministic order.
    static nonisolated func appBundles(in directories: [URL], hostBundle: URL? = nil) -> [URL] {
        directories.flatMap { directory -> [URL] in
            guard let verifiedDirectory = verifiedModulesDirectory(directory, hostBundle: hostBundle) else {
                return []
            }
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: verifiedDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: .skipsHiddenFiles
            )) ?? []
            return contents
                .compactMap { admittedDirectAppChild($0, of: verifiedDirectory, hostBundle: hostBundle) }
                .sorted { rawFilePath(of: $0) < rawFilePath(of: $1) }
        }
    }

    /// Anchors `url` inside `directory` and returns its verified canonical `.app` URL on success.
    /// Returns `nil` if any ancestor or the leaf `.app` is a symlink or escapes `directory`.
    static nonisolated func admittedDirectAppChild(
        _ url: URL,
        of directory: URL,
        hostBundle: URL? = nil
    ) -> URL? {
        guard url.pathExtension == "app",
              !url.pathComponents.contains(".."),
              let verifiedDirectory = verifiedModulesDirectory(directory, hostBundle: hostBundle)
        else { return nil }
        let childName = url.lastPathComponent
        guard !childName.isEmpty, childName != ".", childName != "..", !childName.contains("/") else {
            return nil
        }
        // `hasNoSymlinkedDirectoryComponents` lstats every component from `/` through `parentURL` itself.
        let parentURL = url.deletingLastPathComponent()
        guard hasNoSymlinkedDirectoryComponents(parentURL),
              let resolvedParent = canonicalRealPath(of: parentURL),
              rawFilePath(of: resolvedParent) == rawFilePath(of: verifiedDirectory)
        else {
            return nil
        }
        let anchoredChild = verifiedDirectory.appending(path: childName, directoryHint: .isDirectory)
        guard isRealDirectory(anchoredChild) else { return nil }
        guard let resolvedChild = canonicalRealPath(of: anchoredChild),
              rawFilePath(of: resolvedChild) == rawFilePath(of: anchoredChild),
              rawFilePath(of: resolvedChild.deletingLastPathComponent()) == rawFilePath(of: verifiedDirectory)
        else { return nil }
        return resolvedChild
    }

    /// True only when `url` is admitted as a direct real `.app` child of `directory`.
    static nonisolated func isDirectAppChild(_ url: URL, of directory: URL, hostBundle: URL? = nil) -> Bool {
        admittedDirectAppChild(url, of: directory, hostBundle: hostBundle) != nil
    }

    private static nonisolated func verifiedModulesDirectory(_ directory: URL, hostBundle: URL?) -> URL? {
        guard hasNoSymlinkedDirectoryComponents(directory),
              let resolvedDirectory = canonicalRealPath(of: directory)
        else { return nil }
        guard let hostBundle else { return resolvedDirectory }
        guard let verified = verifiedBundledModulesDirectory(appBundle: hostBundle),
              rawFilePath(of: verified) == rawFilePath(of: resolvedDirectory)
        else { return nil }
        return verified
    }

    /// Reads Contents/Info.plist fresh from disk, bypassing Bundle's in-process cache.
    static nonisolated func readFreshInfoDictionary(at url: URL) -> [String: Any]? {
        let infoURL = url.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            return nil
        }
        return plist
    }

    static nonisolated func liveOwnTeamID() -> String? {
        if case let .team(team) = AnchoredTeam.ofThisProcess() {
            return team
        }
        return nil
    }

    /// Re-verifies whole-chain containment ONCE, carries the admitted canonical URL forward without
    /// re-resolving symlinks, re-checks containment across `readInfo`/`teamID`, and freezes `canonicalURL`.
    static nonisolated func verifyBundleBeforeLaunchOffMain(
        at url: URL,
        allowedDirectories: [URL],
        hostBundle: URL? = nil,
        afterContainment: @escaping @Sendable () -> Void = {},
        readInfo: @escaping @Sendable (URL) -> [String: Any]? = readFreshInfoDictionary(at:),
        teamID: @escaping @Sendable (URL) -> String? = AnchoredTeam.ofApp(at:),
        ownTeamID: @escaping @Sendable () -> String? = liveOwnTeamID
    ) async -> PreLaunchBundleCheck {
        await Task.detached(priority: .userInitiated) {
            let admittedMatch: (directory: URL, canonicalURL: URL)? = allowedDirectories.lazy.compactMap { dir in
                admittedDirectAppChild(url, of: dir, hostBundle: hostBundle).map { (dir, $0) }
            }.first
            guard let admittedMatch else {
                return PreLaunchBundleCheck(manifest: nil, verdict: .untrusted, teamID: nil, canonicalURL: nil)
            }
            let admittedURL = admittedMatch.canonicalURL
            afterContainment()
            guard admittedDirectAppChild(admittedURL, of: admittedMatch.directory, hostBundle: hostBundle) == admittedURL else {
                return PreLaunchBundleCheck(manifest: nil, verdict: .untrusted, teamID: nil, canonicalURL: nil)
            }
            let manifest = readInfo(admittedURL).flatMap(ModuleManifest.init(infoDictionary:))
            let hostTeamID = ownTeamID()
            let moduleTeam = teamID(admittedURL)
            guard admittedDirectAppChild(admittedURL, of: admittedMatch.directory, hostBundle: hostBundle) == admittedURL else {
                return PreLaunchBundleCheck(manifest: nil, verdict: .untrusted, teamID: nil, canonicalURL: nil)
            }
            let verdict = ModuleLaunchRules.verdict(
                manifest: manifest,
                moduleTeamID: moduleTeam,
                ownTeamID: hostTeamID
            )
            return PreLaunchBundleCheck(
                manifest: manifest,
                verdict: verdict,
                teamID: verdict == .launch ? hostTeamID : nil,
                canonicalURL: verdict == .launch ? admittedURL : nil
            )
        }.value
    }

    /// Positive absence check before idle `Open…`: detects any unowned or indeterminate process matching the bundle.
    static nonisolated func checkUnownedRunningLive(
        canonicalURL: URL,
        bundleIdentifier: String,
        ownedIdentities: Set<ProcessIdentity>,
        runningApplications: @escaping @Sendable (String) -> [(pid: pid_t, bundleURL: URL?, isTerminated: Bool)] = { bundleID in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map {
                ($0.processIdentifier, $0.bundleURL, $0.isTerminated)
            }
        },
        queryProc: @escaping @Sendable (pid_t) -> KernelProcQuery = queryKernelProc(pid:)
    ) async -> UnownedPresenceResult {
        await Task.detached(priority: .userInitiated) {
            let candidates = runningApplications(bundleIdentifier)
            for app in candidates where !app.isTerminated {
                guard app.pid > 0 else { return .indeterminate }
                let query = queryProc(app.pid)
                guard query.returnCode == 0,
                      query.populatedBytes >= MemoryLayout<kinfo_proc>.size,
                      query.pid == app.pid,
                      query.stat != SZOMB,
                      let startTime = query.startTime,
                      startTime > 0
                else {
                    if query.returnCode == 0 && (query.populatedBytes == 0 || query.stat == SZOMB) {
                        continue
                    }
                    return .indeterminate
                }
                let identity = ProcessIdentity(pid: app.pid, startTime: startTime)
                if ownedIdentities.contains(identity) { continue }
                return .present(pid: app.pid)
            }
            return .absent
        }.value
    }
}

extension ModuleHost.Environment {
    /// The real system: bundled modules inside Contents/Library/Modules, code signatures and NSWorkspace.
    static func live(
        appBundle: URL = Bundle.main.bundleURL,
        directories: [URL]? = nil
    ) -> Self {
        let resolveDirectories: @Sendable () -> [URL] = {
            directories ?? ModuleHost.defaultBundleDirectories(appBundle: appBundle)
        }
        let hostBundle: URL? = directories == nil ? appBundle : nil
        var environment = Self(
            listBundles: { ModuleHost.appBundles(in: resolveDirectories(), hostBundle: hostBundle) },
            readInfo: ModuleHost.readFreshInfoDictionary(at:),
            teamID: AnchoredTeam.ofApp(at:),
            ownTeamID: ModuleHost.liveOwnTeamID,
            verifyBundleBeforeLaunch: { url in
                await ModuleHost.verifyBundleBeforeLaunchOffMain(
                    at: url,
                    allowedDirectories: resolveDirectories(),
                    hostBundle: hostBundle
                )
            },
            checkUnownedRunning: { canonicalURL, bundleID, ownedIdentities in
                await ModuleHost.checkUnownedRunningLive(
                    canonicalURL: canonicalURL,
                    bundleIdentifier: bundleID,
                    ownedIdentities: ownedIdentities
                )
            },
            launch: ModuleHost.launchBundleLive(at:createsNewInstance:canIssue:),
            verifyLaunchedProcess: { process, expectedCanonicalURL, expectedBundleID, expectedTeamID in
                await ModuleHost.verifyLaunchedProcessLive(
                    process,
                    expectedCanonicalURL: expectedCanonicalURL,
                    expectedBundleID: expectedBundleID,
                    expectedTeamID: expectedTeamID
                )
            },
            now: { .now },
            wait: { seconds in try? await Task.sleep(for: .seconds(seconds)) },
            loadEnabled: { Defaults.stringArray(forKey: .enabledModules).map(Set.init) },
            saveEnabled: { Defaults.set($0.sorted(), forKey: .enabledModules) },
            enabledByDefault: { identifier in
                ModuleDefaults.startsEnabled(
                    identifier,
                    priorWork: ModuleDefaults.priorWorkInThawSettings(profileFiles: thawProfileFiles)
                )
            },
            watchExit: ModuleHost.watchExitLive,
            setScriptsEnabled: ProfileSwitchAnnouncer.setScriptsEnabled,
            setScriptsRunning: ProfileSwitchAnnouncer.setScriptsRunning,
            announceHostQuit: ProfileSwitchAnnouncer.announceQuit
        )
        environment.connectLiveEventChannel()
        return environment
    }

    /// Routes the module event channel hooks to the live socket server behind `ProfileSwitchAnnouncer`.
    private mutating func connectLiveEventChannel() {
        startEventServer = { ProfileSwitchAnnouncer.startEventServer() }
        ensureEventSocketIntact = { _ = await ProfileSwitchAnnouncer.ensureEventSocketIntact() }
        stopEventServer = { ProfileSwitchAnnouncer.stopEventServer() }
        disconnectModule = { ProfileSwitchAnnouncer.disconnect(module: $0) }
        markHostQuitting = { NowPlayingReporter.shared.markHostQuitting() }
    }

    private static func thawProfileFiles() -> [Data] {
        let folder = URL.applicationSupportDirectory.appending(path: "Rebrab/Profiles", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != "profiles.json" }
            .compactMap { try? Data(contentsOf: $0) }
    }
}

extension ModuleHost {
    /// Registers for process exit, then verifies the original instance has not already exited.
    static func watchExitLive(_ process: LaunchedProcess, onExit: @escaping @MainActor () -> Void) -> () -> Void {
        let source = DispatchSource.makeProcessSource(identifier: process.pid, eventMask: .exit, queue: .main)
        let finish: @MainActor @Sendable () -> Void = {
            guard !source.isCancelled else { return }
            source.cancel()
            onExit()
        }
        source.setEventHandler { MainActor.assumeIsolated(finish) }
        source.resume()
        if process.liveness() == .exited {
            Task { @MainActor in finish() }
        }
        return { source.cancel() }
    }
}
