//
//  TestingWriteScope.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControlCore
import MenuBarModel

/// A Debug-only safety rail for live runs on a real menu bar (the M1 gate).
///
/// Launched with `-RebrabTestingWriteScope <location>,<location>…` (bundle IDs or
/// executable names), Rebrab hides only apps at those locations, keeps every
/// other app in Standard's allow-list, and writes only order-table keys under
/// those locations plus its own. Everything else is refused with one log line
/// per refusal, so a misfire can't hide or move the user's own icons.
/// Release builds never read the argument.
///
/// The scope covers what Rebrab does to Control Center's list, not only what it hides: the journal every build shares
/// (`Application Support/Rebrab/journal.json`, see docs/FILE_LOCATIONS.md) also holds the real app's hides, so a scoped copy's
/// replay, Per-app pass and restores leave a journaled app outside the scope as it is (`TestingOwnerScope`).
nonisolated enum TestingWriteScope {
    static let argument = "-RebrabTestingWriteScope"
    static let refusal = "refused: outside the testing write scope"
    /// Said when a full restore can't put the order table back: its writer isn't limited to the scope's keys.
    static let scopedTableRefusal =
        "the order wasn't put back: -RebrabTestingWriteScope is on and the table restore can't be limited to its apps"
    private static let diagLog = DiagLog(category: "TestingWriteScope")

    /// The locations writes are limited to, or nil when unrestricted (always nil in Release).
    @TaskLocal static var locations: Set<String>? = parse(ProcessInfo.processInfo.arguments)

    static func parse(_ arguments: [String]) -> Set<String>? {
        #if DEBUG
            guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.count else { return nil }
            let locations = Set(arguments[index + 1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            return locations.isEmpty ? nil : locations
        #else
            return nil
        #endif
    }

    /// This app's own location: its bundle ID from /Applications, else its executable name.
    static let ownLocation = MechanismPositionStore.ownLocation(
        bundleID: Bundle.main.bundleIdentifier,
        bundlePath: Bundle.main.bundlePath,
        executableName: Bundle.main.executableURL?.lastPathComponent
    )

    // MARK: Order-table keys

    /// Whether an order-table key may be written: one under a scoped location, or Rebrab's own.
    static func allowsKey(_ key: String, scope: Set<String>?, ownLocation: String?) -> Bool {
        guard let scope else { return true }
        guard let location = ItemKey(key).location else { return false }
        return scope.contains(location) || location == ownLocation
    }

    /// The changes a write may make; the rest are refused and logged.
    static func allowedChanges(_ changes: [PositionChange]) -> [PositionChange] {
        guard let scope = locations else { return changes }
        return changes.filter { change in
            let allowed = allowsKey(change.key.rawValue, scope: scope, ownLocation: ownLocation)
            if !allowed { refuse("write \(change.key.rawValue)") }
            return allowed
        }
    }

    /// The named keys a patch or removal may touch; the rest are refused and logged.
    static func allowedKeys(_ keys: some Collection<String>) -> Set<String> {
        guard let scope = locations else { return Set(keys) }
        return Set(keys.filter { key in
            let allowed = allowsKey(key, scope: scope, ownLocation: ownLocation)
            if !allowed { refuse("write \(key)") }
            return allowed
        })
    }

    /// Whether a write scope limits this run (always false in Release).
    static var isRestricted: Bool { locations != nil }

    // MARK: Journaled apps

    /// Which of the journaled apps a replay, a Per-app pass or a restore may touch, resolved where the scope is bound (the
    /// main actor) so the detached passes need not see the task-local. An app that isn't named here is left as it is.
    static func resolveAllowedOwners(for candidates: Set<String>, scope: Set<String>?, executableName: (String) -> String?) -> TestingOwnerScope {
        guard let scope else { return .unrestricted }
        return TestingOwnerScope(allowedBundleIDs: Set(candidates.filter { allowsApp($0, executableName: executableName($0), scope: scope) }))
    }

    /// The same under the live scope, with running apps' executable names.
    static func resolveAllowedOwners(for candidates: Set<String>) -> TestingOwnerScope {
        resolveAllowedOwners(for: candidates, scope: locations, executableName: runningExecutableName)
    }

    /// How many journaled apps a scope keeps out: those it doesn't allow. An app it allows but a selected restore didn't
    /// name isn't refused, only not asked for.
    static func leftAloneCount(journaled: some Collection<String>, allowed: Set<String>) -> Int {
        journaled.filter { !allowed.contains($0) }.count
    }

    /// Logged once a restore has left journaled apps alone (a count; the names are the journal's).
    static func noteLeftAlone(_ leftAloneCount: Int) {
        guard leftAloneCount > 0 else { return }
        diagLog.error("refused: outside the testing write scope: a restore left \(leftAloneCount) journaled app(s) as they are")
    }

    // MARK: Hiding

    /// Whether an app may be hidden: its bundle ID or executable name is scoped.
    static func allowsApp(_ bundleID: String, executableName: String?, scope: Set<String>?) -> Bool {
        guard let scope else { return true }
        return scope.contains(bundleID) || executableName.map(scope.contains) == true
    }

    /// The plan with only scoped apps hidden: a refused app is shown instead, and no Apple item is hidden.
    static func scoped(_ plan: HidingPlan, scope: Set<String>?, executableName: (String) -> String?) -> HidingPlan {
        guard let scope else { return plan }
        var scoped = plan
        for app in plan.hiddenApps where !allowsApp(app, executableName: executableName(app), scope: scope) {
            refuse("hide \(app)")
            scoped.hiddenApps.remove(app)
            scoped.shownApps.insert(app)
        }
        for title in plan.hiddenSystemTitles {
            refuse("hide Apple item \(title)")
        }
        scoped.hiddenSystemTitles = []
        scoped.appleItems = AppleItemPlan()
        scoped.protectedAppleItems = []
        scoped.standardAppleItems = false
        scoped.configuredAppleLocks = []
        scoped.perAppZen = []
        scoped.concealedIdentifiers = plan.concealedIdentifiers.filter { identifier in
            MenuBarItemTag.persistentIdentifierParts(identifier).map { scoped.hiddenApps.contains($0.namespace) } ?? false
        }
        // Room the scope kept out isn't in force either (#132 round 1, item 12).
        scoped.madeRoom = plan.madeRoom.intersection(scoped.concealedIdentifiers)
        return scoped
    }

    /// The live answer, with running apps' executable names.
    static func scoped(_ plan: HidingPlan) -> HidingPlan {
        scoped(plan, scope: locations, executableName: runningExecutableName)
    }

    /// Per-app's hides, scoped the same way.
    static func allowedHides(_ apps: Set<String>) -> Set<String> {
        guard let scope = locations else { return apps }
        return apps.filter { app in
            let allowed = allowsApp(app, executableName: runningExecutableName(app), scope: scope)
            if !allowed { refuse("hide \(app)") }
            return allowed
        }
    }

    /// Every running app inside the scope (the fixtures), for the allow-list's log; none without a scope.
    static func runningAppsInScope() -> Set<String> {
        guard let scope = locations else { return [] }
        return Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bundleID = app.bundleIdentifier else { return nil }
            return allowsApp(bundleID, executableName: app.executableURL?.lastPathComponent, scope: scope) ? bundleID : nil
        })
    }

    /// Every running app outside the scope, for Standard's allow-list.
    static func runningAppsOutsideScope() -> Set<String> {
        guard let scope = locations else { return [] }
        return Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bundleID = app.bundleIdentifier else { return nil }
            return allowsApp(bundleID, executableName: app.executableURL?.lastPathComponent, scope: scope) ? nil : bundleID
        })
    }

    /// An app's executable name: a running app's, else the one LaunchServices finds for its bundle ID, so a scope given as an
    /// executable name still reaches a fixture that has quit (its journal entry would otherwise stay switched off).
    static func runningExecutableName(_ bundleID: String) -> String? {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.executableURL {
            return running.lastPathComponent
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .flatMap { Bundle(url: $0)?.executableURL?.lastPathComponent }
    }

    private static func refuse(_ what: String) {
        diagLog.error("\(refusal): \(what)")
    }
}

/// The journaled apps a Debug write scope lets a pass touch; every other journaled app is left alone, entry and switch.
nonisolated struct TestingOwnerScope: Equatable, Sendable {
    /// Nil when nothing limits the run: Release, or Debug without `-RebrabTestingWriteScope`.
    let allowedBundleIDs: Set<String>?

    static let unrestricted = TestingOwnerScope(allowedBundleIDs: nil)

    var isRestricted: Bool { allowedBundleIDs != nil }

    func allows(_ bundleID: String) -> Bool {
        allowedBundleIDs.map { $0.contains(bundleID) } ?? true
    }
}
