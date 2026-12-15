//
//  RunningApplicationSnapshot.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

nonisolated struct RunningApplicationSnapshot: Sendable, Equatable {
    let processIDs: Set<pid_t>
    let bundleIdentifiers: Set<String>
    /// Each running process's bundle, for callers that need to know which app a process is.
    let bundleIdentifiersByPID: [pid_t: String]
    /// Each running process's item namespace, by the walk's mapping (`MenuBarItemAXProvider.namespace(forBundleIdentifier:
    /// localizedName:)`): which app a retained snapshot's PID belongs to now (#263).
    let namespacesByPID: [pid_t: MenuBarItemTag.Namespace]

    /// The namespaces default to each bundled process's, for tests and callers that know only bundles.
    init(
        processIDs: Set<pid_t>,
        bundleIdentifiers: Set<String>,
        bundleIdentifiersByPID: [pid_t: String] = [:],
        namespacesByPID: [pid_t: MenuBarItemTag.Namespace]? = nil
    ) {
        self.processIDs = processIDs
        self.bundleIdentifiers = bundleIdentifiers
        self.bundleIdentifiersByPID = bundleIdentifiersByPID
        self.namespacesByPID = namespacesByPID
            ?? bundleIdentifiersByPID.mapValues { MenuBarItemAXProvider.namespace(forBundleIdentifier: $0) }
    }

    @concurrent
    static func current(
        collect: @Sendable () -> Self = readSystem
    ) async -> Self {
        collect()
    }

    /// The process table as it is now, read on the caller's thread. For a caller that cannot wait.
    static func readSystem() -> Self {
        make(NSWorkspace.shared.runningApplications.map {
            App(pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier, localizedName: $0.localizedName, isTerminated: $0.isTerminated)
        })
    }

    /// One entry of the running list.
    struct App: Sendable {
        let pid: pid_t
        let bundleIdentifier: String?
        let localizedName: String?
        var isTerminated = false
    }

    /// The snapshot of apps. One that has quit isn't running: its PID is gone.
    static func make(_ apps: [App]) -> Self {
        let live = apps.filter { !$0.isTerminated }
        return Self(
            processIDs: Set(live.map(\.pid)),
            bundleIdentifiers: Set(live.compactMap(\.bundleIdentifier)),
            bundleIdentifiersByPID: Dictionary(
                live.compactMap { app in app.bundleIdentifier.map { (app.pid, $0) } },
                uniquingKeysWith: { first, _ in first }
            ),
            namespacesByPID: Dictionary(
                live.map { ($0.pid, MenuBarItemAXProvider.namespace(forBundleIdentifier: $0.bundleIdentifier, localizedName: $0.localizedName)) },
                uniquingKeysWith: { first, _ in first }
            )
        )
    }

    // MARK: Which app a PID is (#263)

    /// Whether pid runs as a process of the app namespace names: the app at that PID files its items there. A PID with
    /// no running app, or whose app has quit, is gone, and isn't.
    func isProcess(_ pid: pid_t, of namespace: MenuBarItemTag.Namespace) -> Bool {
        pid > 0 && namespacesByPID[pid] == namespace
    }

    /// Whether pid runs as a process of another app than the one namespace names: a reused PID.
    func isReused(_ pid: pid_t, by namespace: MenuBarItemTag.Namespace) -> Bool {
        pid > 0 && namespacesByPID[pid].map { $0 != namespace } == true
    }

    /// The running processes of the app with bundleID.
    func processIDs(ofBundle bundleID: String) -> [pid_t] {
        bundleIdentifiersByPID.filter { $0.value == bundleID }.map(\.key).sorted()
    }
}
