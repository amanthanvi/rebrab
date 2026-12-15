//
//  ConflictingAppDetector.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit

/// Detects other running menu bar management apps that may conflict with Rebrab.
///
/// Two rules, which differ on purpose (MB-SEC-027):
/// - **Stand-down** (`sharesMechanism`): Bartender, a Thaw build and another Rebrab build share Rebrab's mechanism and
///   its order table, so while one runs Rebrab won't hide or move items (MenuBarControlSession.checkCoexistence).
/// - **Launch alert** (`conflicts(among:)`): every known manager, those three included, gets a warning at launch. For
///   the others, "Continue Anyway" is the person's explicit choice and Rebrab keeps hiding.
enum ConflictingAppDetector {
    /// Thaw's release and development builds, which Rebrab is based on and
    /// competes with for the same menu bar.
    nonisolated static let thawBundleIdentifiers: Set<String> = [
        "com.stonerl.Thaw",
        "com.stonerl.Thaw.debug",
        "com.stonerl.Thaw.dev",
    ]

    /// The other known managers by bundle identifier, with the name the alert gives them. Bartender and Thaw
    /// are matched by `isBartender` and `isThaw` instead, since their identifiers vary by build.
    nonisolated static let knownConflictingApps: [String: String] = [
        "com.jordanbaird.Ice": "Ice",
        "com.dwarvesv.minimalbar": "Hidden Bar",
        "com.macpaw.CleanMyMac-setapp": "CleanMyMac Menu",
        "com.gaosun.BarTender": "iBar",
        "com.HyperartFlow.Barbee": "Barbee",
        "com.sanebar.app": "SaneBar",
        "com.mrmango1.Glow": "Glow",
    ]

    private nonisolated static let bartenderPrefix = "com.surteesstudios.Bartender"
    private nonisolated static let thawPrefix = "com.stonerl.Thaw."

    /// A running app, reduced to what the rules read.
    typealias RunningApp = (bundleIdentifier: String?, name: String?, isTerminated: Bool)

    /// "Thaw" for any of Thaw's builds, otherwise nil.
    static func thawName(_ bundleIdentifier: String) -> String? {
        thawBundleIdentifiers.contains(bundleIdentifier) ? "Thaw" : nil
    }

    /// Bartender in any edition (the Setapp one has its own identifier).
    nonisolated static func isBartender(_ bundleIdentifier: String) -> Bool {
        bundleIdentifier.hasPrefix(bartenderPrefix)
    }

    /// Any build of Thaw, the listed ones and any other under its identifier.
    nonisolated static func isThaw(_ bundleIdentifier: String) -> Bool {
        thawBundleIdentifiers.contains(bundleIdentifier) || bundleIdentifier.hasPrefix(thawPrefix)
    }

    /// Whether the app shares Rebrab's mechanism and order table, so Rebrab stands down while it runs: Bartender,
    /// a Thaw build, or a Rebrab build other than this one.
    nonisolated static func sharesMechanism(_ bundleIdentifier: String, ownBundleIdentifier: String?) -> Bool {
        guard bundleIdentifier != ownBundleIdentifier else { return false }
        return isBartender(bundleIdentifier)
            || isThaw(bundleIdentifier)
            || SingleInstanceRule.isThawApp(bundleIdentifier: bundleIdentifier, ownBundleIdentifier: nil)
            || bundleIdentifier == "com.amanthanvi.rebrab.mechanism-ctl"
    }

    /// The name the launch alert gives a known manager, or nil for any other app.
    nonisolated static func alertName(forBundleIdentifier bundleIdentifier: String) -> String? {
        if isBartender(bundleIdentifier) { return "Bartender" }
        if isThaw(bundleIdentifier) { return "Thaw" }
        return knownConflictingApps[bundleIdentifier]
    }

    /// The names of the known managers among the running apps, in the order they run, for the launch alert.
    nonisolated static func conflicts(among running: [RunningApp]) -> [String] {
        running.compactMap { app in
            guard !app.isTerminated, let bundleID = app.bundleIdentifier else { return nil }
            return alertName(forBundleIdentifier: bundleID)
        }
    }

    /// Returns display names rather than bundle IDs for the conflict warning.
    @MainActor
    static func detectConflictingApps() -> [String] {
        conflicts(among: NSWorkspace.shared.runningApplications.map {
            (bundleIdentifier: $0.bundleIdentifier, name: $0.localizedName, isTerminated: $0.isTerminated)
        })
    }

    /// The launch alert: "Continue Anyway" first, so it is the default, and Quit second.
    @MainActor
    static func makeWarning(for conflicts: [String]) -> NSAlert {
        let appList = conflicts.formatted(.list(type: .and))
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(
            localized: "Conflicting Menu Bar Manager Detected"
        )
        alert.informativeText = String(
            localized: """
            \(appList) is currently running. Running multiple menu bar \
            managers at the same time can cause display issues and unexpected \
            behavior. Consider quitting \(appList) before using \(Constants.displayName).
            """
        )
        alert.addButton(withTitle: String(localized: "Continue Anyway"))
        alert.addButton(withTitle: String(localized: "Quit \(Constants.displayName)"))
        return alert
    }

    /// Returns true with no conflicts or if the user continues; choosing Quit requests termination.
    @MainActor
    @discardableResult
    static func showWarningIfNeeded() -> Bool {
        showWarningIfNeeded(
            conflicts: detectConflictingApps(),
            run: { $0.runModal() },
            quit: { ApplicationTermination.request() }
        )
    }

    /// The same, with the running apps, the alert and the quit passed in, so a test raises no dialog.
    @MainActor
    @discardableResult
    static func showWarningIfNeeded(
        conflicts: [String],
        run: (NSAlert) -> NSApplication.ModalResponse,
        quit: () -> Void
    ) -> Bool {
        guard !conflicts.isEmpty else { return true }
        if run(makeWarning(for: conflicts)) == .alertSecondButtonReturn {
            quit()
            return false
        }
        return true
    }
}
