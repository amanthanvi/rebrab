//
//  ModuleHostAddress.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Security

/// Which running Rebrab a module talks to. Two copies can run with one bundle ID, such as a build run from
/// outside /Applications beside an installed one, and anything can claim a bundle ID, so a module sends
/// only to a host it can vouch for.
///
/// - A module inside `<Host>.app/Contents/Library/Modules/` talks only to that enclosing app, and to nothing
///   when it isn't running.
/// - A standalone module talks to the copy that launched it (`THAW_HOST_PID`), else to the first running copy.
/// - Either way the running host must be signed by the module's own team, anchored to Apple
///   (``AnchoredTeam``). Only a module whose running code has no team at all (an ad-hoc test build) trusts
///   its enclosing app without that check. A module that names a team its signature can't back trusts nothing.
public enum ModuleHostAddress {
    /// The environment variable that holds the launching Rebrab's process ID.
    public static let hostProcessIdentifierKey = "THAW_HOST_PID"

    /// A running app, as a module sees it.
    public struct RunningApp: Equatable, Sendable {
        public var processIdentifier: Int32
        public var bundleIdentifier: String?
        public var bundleURL: URL?

        public init(processIdentifier: Int32, bundleIdentifier: String?, bundleURL: URL?) {
            self.processIdentifier = processIdentifier
            self.bundleIdentifier = bundleIdentifier
            self.bundleURL = bundleURL
        }
    }

    /// The launching Rebrab's process ID from the module's environment, if Rebrab passed one.
    public static func hostProcessIdentifier(environment: [String: String] = ProcessInfo.processInfo.environment) -> Int32? {
        environment[hostProcessIdentifierKey].flatMap(Int32.init).flatMap { $0 > 0 ? $0 : nil }
    }

    /// The app a bundled module sits in, when its bundle is at `<Host>.app/Contents/Library/Modules/<Module>.app`.
    public static func enclosingAppURL(ofModuleAt url: URL) -> URL? {
        let modules = url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        guard modules.lastPathComponent == "Modules" else { return nil }
        let library = modules.deletingLastPathComponent()
        let contents = library.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard library.lastPathComponent == "Library", contents.lastPathComponent == "Contents", app.pathExtension == "app" else { return nil }
        return app
    }

    /// Whether two file URLs name the same place once symbolic links are resolved.
    public static func samePlace(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.resolvingSymlinksInPath().standardizedFileURL.path == rhs.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Whether a module trusts a host. hostTeam is asked only when the answer depends on it, since it checks a signature.
    public static func trusts(_ own: AnchoredTeam.OwnSigning, hostIsEnclosingApp: Bool, hostTeam: () -> String?) -> Bool {
        switch own {
        case let .team(team): hostTeam() == team
        case .noTeam: hostIsEnclosingApp
        case .unverified: false
        }
    }

    /// The bundle of the Rebrab to send to, or nil when none it may trust runs.
    /// - Parameter hostTeam: the anchored team of a running host, or nil when its signature doesn't check out.
    public static func hostApplicationURL(
        hostBundleIdentifier: String,
        hostProcessIdentifier: Int32?,
        moduleBundleURL: URL?,
        own: AnchoredTeam.OwnSigning,
        running: [RunningApp],
        hostTeam: (RunningApp) -> String?
    ) -> URL? {
        let hosts = running.compactMap { app -> (app: RunningApp, url: URL)? in
            guard app.bundleIdentifier == hostBundleIdentifier, let url = app.bundleURL else { return nil }
            return (app, url)
        }
        if let enclosing = moduleBundleURL.flatMap(enclosingAppURL(ofModuleAt:)) {
            // A bundled module answers to the app it ships in and nothing else, launching PID or not. Any process
            // there may be the one that checks out.
            let atEnclosing = hosts.filter { samePlace($0.url, enclosing) }
            return atEnclosing.first { host in trusts(own, hostIsEnclosingApp: true, hostTeam: { hostTeam(host.app) }) }?.url
        }
        let launcherFirst = hosts.filter { $0.app.processIdentifier == hostProcessIdentifier } + hosts.filter { $0.app.processIdentifier != hostProcessIdentifier }
        return launcherFirst.first { host in trusts(own, hostIsEnclosingApp: false, hostTeam: { hostTeam(host.app) }) }?.url
    }
}

/// The hosts a module has vouched for. A success is kept for that one process, by its PID and start time, so
/// a Rebrab that relaunches or is replaced is checked again. A refusal is never kept: the next request checks again.
public struct HostTrust: Sendable {
    public struct Process: Hashable, Sendable {
        public var processIdentifier: Int32
        public var startTime: UInt64
    }

    private var teams: [Process: String] = [:]

    public init() {}

    /// The anchored team of the host process app, from the cache or a fresh check.
    /// - Parameter startTime: when it started, or nil when that can't be read, which keeps nothing.
    /// - Parameter refused: told why a host was refused.
    public mutating func team(
        of app: ModuleHostAddress.RunningApp,
        startTime: UInt64?,
        check: (ModuleHostAddress.RunningApp) -> AnchoredTeam.Check,
        refused: (String) -> Void
    ) -> String? {
        let pid = app.processIdentifier
        let process = startTime.map { Process(processIdentifier: pid, startTime: $0) }
        if let process, let team = teams[process] {
            return team
        }
        switch check(app) {
        case let .anchored(team):
            if let process {
                teams = teams.filter { $0.key.processIdentifier != pid }
                teams[process] = team
            }
            return team
        case let .refused(reason):
            refused(reason)
            return nil
        }
    }
}
