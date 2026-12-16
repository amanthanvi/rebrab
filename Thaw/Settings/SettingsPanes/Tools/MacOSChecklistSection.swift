//
//  MacOSChecklistSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControlCore
import SwiftUI
import ThawUI

/// The common macOS 27 problems behind missing menu bar items, checked on this Mac (ONB-018).
nonisolated enum MacOSChecklist {
    /// How long after an app's launch a change to its bundle still counts as part of launching it.
    static let launchGrace: TimeInterval = 5

    /// What the checks need to know about a running app.
    struct App: Equatable, Sendable {
        var bundleID: String
        var name: String
        var bundlePath: String?
        var launchDate: Date?
        /// When the app on disk last changed: any date of its Info.plist or its executable (bundleModified(bundle:executable:)).
        var bundleModified: Date?
        /// Whether Rebrab lists an item of it.
        var hasItems: Bool
    }

    enum Check: String, CaseIterable, Sendable {
        /// Rebrab runs from /Applications.
        case rebrabInApplications
        /// Apps with menu bar items run from outside /Applications: Standard hiding hides them whenever anything is hidden.
        case appsOutsideApplications
        /// Apps switched off in System Settings › Menu Bar.
        case switchedOffInSystemSettings
        /// Apps updated on disk since they started: their items can stay away until they are relaunched.
        case updatedSinceLaunch
        /// A known app is running without a listed icon. This is a suggestion, not a version check.
        case missingLegacyItem
    }

    struct Finding: Equatable, Sendable {
        var check: Check
        /// Whether the check passed.
        var isOK: Bool
        /// The apps it names, by name, sorted; empty when it passed or names none.
        var apps: [String]
        /// Whether it could be checked yet: Control Center's list needs its grant, and the item checks wait for
        /// the menu bar's items.
        var isKnown = true
    }

    /// - Parameters:
    ///   - itemsKnown: whether the menu bar's items have arrived; until then the item checks pass nothing.
    ///   - ownBundleID: this build's bundle identifier, whose helpers are left out with it.
    static func findings(
        rebrabPath: String,
        apps: [App],
        itemsKnown: Bool,
        switchedOff: Set<String>?,
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> [Finding] {
        let apps = apps.filter { !isLeftOut($0, ownBundleID: ownBundleID) }
        let outside = apps.filter { app in
            app.hasItems && !(app.bundlePath.map(ItemLocation.isUnderApplications) ?? true)
        }.map(\.name)
        let updated = apps.filter { app in
            guard app.hasItems, let launched = app.launchDate, let modified = app.bundleModified else { return false }
            // A few seconds' grace: macOS touches a bundle's dates as it launches it (Gatekeeper's quarantine flag).
            return modified > launched.addingTimeInterval(MacOSChecklist.launchGrace)
        }.map(\.name)
        let off = switchedOff.map { off in apps.filter { off.contains($0.bundleID) }.map(\.name) }
        var checks = [
            Finding(check: .rebrabInApplications, isOK: ItemLocation.isUnderApplications(rebrabPath), apps: []),
            Finding(check: .appsOutsideApplications, isOK: itemsKnown && outside.isEmpty, apps: Array(Set(outside)).sorted(), isKnown: itemsKnown),
            Finding(check: .switchedOffInSystemSettings, isOK: off?.isEmpty ?? false, apps: Array(Set(off ?? [])).sorted(), isKnown: off != nil),
            Finding(check: .updatedSinceLaunch, isOK: itemsKnown && updated.isEmpty, apps: Array(Set(updated)).sorted(), isKnown: itemsKnown),
        ]
        if itemsKnown {
            let missing = compatibilityAdvice(apps: apps, switchedOff: switchedOff ?? [])
            if !missing.isEmpty {
                checks.append(Finding(check: .missingLegacyItem, isOK: false, apps: missing))
            }
        }
        return checks
    }

    /// Only suggest an update if a known family has no item at all. An iStat
    /// helper may own every item while its main app has none. Never inspect the
    /// user's installation or infer that a specific build is incompatible.
    static func compatibilityAdvice(apps: [App], switchedOff: Set<String>) -> [String] {
        let families: [(name: String, ids: Set<String>)] = [
            ("f.lux", ["org.herf.Flux"]),
            ("iStat Menus", [
                "com.bjango.istatmenus", "com.bjango.istatmenus.status",
                "com.bjango.istatmenus-setapp", "com.bjango.istatmenus-setapp.status",
                "com.bjango.istatmenus.menubar",
            ]),
        ]
        return families.compactMap { family in
            guard family.ids.isDisjoint(with: switchedOff) else { return nil }
            let owners = apps.filter { family.ids.contains($0.bundleID) }
            guard !owners.isEmpty, !owners.contains(where: \.hasItems) else { return nil }
            return family.name
        }
    }

    /// Apple's own apps (by where they live or their bundle identifier) and Rebrab's own bundles, which no
    /// check is about.
    static func isLeftOut(_ app: App, ownBundleID: String?) -> Bool {
        if app.bundleID.hasPrefix("com.apple.") { return true }
        if let path = app.bundlePath.map({ ($0 as NSString).standardizingPath }),
           path.hasPrefix("/System/Library/") || path.hasPrefix("/System/Applications/") {
            return true
        }
        if app.bundleID.hasPrefix(SingleInstanceRule.baseBundleIdentifier) { return true }
        guard let ownBundleID else { return false }
        return app.bundleID == ownBundleID || app.bundleID.hasPrefix(ownBundleID + ".")
    }

    /// When an app on disk last changed: the latest date of its Info.plist and its executable. The bundle
    /// folder's own date changes whenever anything is added beside Contents, so it isn't used.
    static func bundleModified(bundle: URL?, executable: URL?) -> Date? {
        let files = [bundle?.appending(path: "Contents/Info.plist"), executable].compactMap(\.self)
        return latestChange(files.compactMap(fileDates))
    }

    /// A file's dates that an update can move. An installer that keeps the archive's modification dates
    /// (`ditto`, `cp -p`, many updaters) leaves the modification date in the past, but the file's creation
    /// or attribute-change date still moves.
    struct FileDates: Equatable, Sendable {
        var modified: Date?
        var created: Date?
        var attributesChanged: Date?
    }

    static func fileDates(_ url: URL) -> FileDates? {
        // A URL keeps resource values it read until the run loop turns; an update in between must still show.
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .attributeModificationDateKey])
        else { return nil }
        return FileDates(
            modified: values.contentModificationDate,
            created: values.creationDate,
            attributesChanged: values.attributeModificationDate
        )
    }

    /// The latest of every date of every file; nil when there is none.
    static func latestChange(_ files: [FileDates]) -> Date? {
        files.flatMap { [$0.modified, $0.created, $0.attributesChanged] }.compactMap(\.self).max()
    }
}

/// Troubleshooting's checklist of the macOS 27 problems that keep items off the bar (ONB-018). It checks again
/// whenever the bar's items or the switches in System Settings change.
struct MacOSChecklistSection: View {
    @Environment(AppState.self) private var appState
    @State private var findings: [MacOSChecklist.Finding] = []

    var body: some View {
        ThawSection {
            Text("Checklist")
        } content: {
            ForEach(findings, id: \.check) { finding in
                Label {
                    VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
                        Text(Self.title(finding))
                        if !finding.apps.isEmpty {
                            Text(finding.apps.formatted(.list(type: .and)))
                                .font(ThawType.detail)
                                .foregroundStyle(ThawInk.supporting)
                        }
                    }
                } icon: {
                    Image(systemName: !finding.isKnown ? "questionmark.circle" : finding.isOK ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(!finding.isKnown ? Color.secondary : finding.isOK ? Color.green : Color.orange)
                }
            }
            Text("If you can’t move or click an icon while the screen is magnified, try zooming out in System Settings › Accessibility › Zoom.")
                .font(ThawType.detail)
                .foregroundStyle(ThawInk.supporting)
                .fixedSize(horizontal: false, vertical: true)
            Button("Check Again") {
                MenuBarAllowState.invalidate()
                check()
            }
            .buttonStyle(.settingsGlass)
        }
        .settingsSearchAnchor("tools.macOSChecklist")
        .task {
            // The first answer comes at once; in the settings process it is the app's, sent over the link.
            for await _ in SystemSwitchWatch.switchedOff() {
                check()
            }
        }
        .onChange(of: listedBundleIDs) { check() }
    }

    /// The apps with an item on the bar; in the settings process, those of the items the app sent.
    private var listedBundleIDs: Set<String> {
        Set(appState.itemManager.managedItems.compactMap(\.tag.namespace.bundleIdentifier))
    }

    private func check() {
        let listed = listedBundleIDs
        let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap { app -> MacOSChecklist.App? in
            guard let bundleID = app.bundleIdentifier else { return nil }
            return MacOSChecklist.App(
                bundleID: bundleID,
                name: app.localizedName ?? bundleID,
                bundlePath: app.bundleURL?.path,
                launchDate: app.launchDate,
                bundleModified: MacOSChecklist.bundleModified(bundle: app.bundleURL, executable: app.executableURL),
                hasItems: listed.contains(bundleID)
            )
        }
        findings = MacOSChecklist.findings(
            rebrabPath: Bundle.main.bundlePath,
            apps: apps,
            itemsKnown: !listed.isEmpty,
            switchedOff: MenuBarAllowState.switchedOffInSystemSettings()
        )
    }

    private static func installationStatus(inApplications: Bool) -> String {
        if inApplications {
            return String(localized: "\(Constants.displayName) runs from the Applications folder.")
        }
        return String(localized: "\(Constants.displayName) isn’t in the Applications folder. Move it there: while Standard hiding hides anything, macOS hides apps elsewhere, \(Constants.displayName)’s own icon included.")
    }

    private static func title(_ finding: MacOSChecklist.Finding) -> String {
        switch (finding.check, finding.isOK, finding.isKnown) {
        case (.missingLegacyItem, _, _):
            String(localized: "No menu bar icon was found for these apps. If you expect one, check for an update that supports macOS 27.")
        case (.rebrabInApplications, _, _):
            installationStatus(inApplications: finding.isOK)
        case (.appsOutsideApplications, _, false), (.updatedSinceLaunch, _, false):
            String(localized: "Waiting for the menu bar’s items…")
        case (.appsOutsideApplications, true, true):
            String(localized: "Every app with a menu bar item runs from the Applications folder.")
        case (.appsOutsideApplications, false, true):
            String(localized: "These apps run from outside the Applications folder. With Standard hiding, macOS hides their items whenever anything is hidden:")
        case (.switchedOffInSystemSettings, _, false):
            String(localized: "Switches in System Settings › Menu Bar can be checked once you give access to Control Center’s app list (Per-app hiding asks for it).")
        case (.switchedOffInSystemSettings, true, true):
            String(localized: "No running app is switched off in System Settings › Menu Bar.")
        case (.switchedOffInSystemSettings, false, true):
            String(localized: "These apps are switched off in System Settings › Menu Bar:")
        case (.updatedSinceLaunch, true, true):
            String(localized: "No app with a menu bar item was updated while it ran.")
        case (.updatedSinceLaunch, false, true):
            String(localized: "These apps were updated while they ran. Quit and reopen them if their items are missing:")
        }
    }
}
