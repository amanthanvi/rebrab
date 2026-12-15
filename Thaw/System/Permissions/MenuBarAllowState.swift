//
//  MenuBarAllowState.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// Control Center's own switch for an app's menu bar items (System Settings › Menu Bar), which macOS
/// applies before anything Rebrab does.
///
/// Read from Control Center's app list (`trackedApplications`) only with the user's explicit grant for that
/// file, the one Per-app hiding asks for (ADR 0014, M2 notes): without it every answer is "cannot be told".
/// Never asks for access. A read is reused for two seconds, so Layout notices a switch within a few.
/// The settings process never reads the list: it answers from what the app last sent (`mirror`).
@MainActor
enum MenuBarAllowState {
    /// What one read of the list says.
    nonisolated struct Reading: Equatable, Sendable {
        /// Each listed app's switch, by bundle identifier.
        var allowed: [String: Bool]
        /// The apps Rebrab itself switched off (Per-app hiding's journal), which aren't the user's doing.
        var switchedOffByRebrab: Set<String>

        /// The apps whose switch is off, other than those Rebrab switched off itself.
        var switchedOffInSystemSettings: Set<String> {
            Set(allowed.filter { !$0.value && !switchedOffByRebrab.contains($0.key) }.keys)
        }
    }

    /// Reads the list, or nil without the grant or when it can't be read. Tests replace it.
    static var read: @MainActor () -> Reading? = {
        SettingsProcessApp.isRequested ? mirrored.map(Self.reading(switchedOffInSystemSettings:)) : live()
    }

    private static var cached: (at: ContinuousClock.Instant, reading: Reading?)?

    /// The list's current reading, at most two seconds old.
    static func current() -> Reading? {
        if let cached, cached.at.duration(to: .now) < .seconds(2) { return cached.reading }
        let reading = read()
        cached = (.now, reading)
        return reading
    }

    /// Forgets the last read, after a write to the list or a grant change.
    static func invalidate() {
        cached = nil
    }

    /// The switch for Rebrab itself, or nil when it cannot be told. Never asks for access.
    static func ofThaw() -> Bool? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return current()?.allowed[bundleID]
    }

    /// The given apps whose switch is off in System Settings. Empty when the list cannot be read. Never asks for access.
    static func switchedOff(among bundleIDs: Set<String>) -> Set<String> {
        (current()?.switchedOffInSystemSettings ?? []).intersection(bundleIDs)
    }

    /// Every app switched off in System Settings, not by Rebrab; nil when it cannot be told.
    static func switchedOffInSystemSettings() -> Set<String>? {
        current()?.switchedOffInSystemSettings
    }

    // MARK: The settings process

    /// In the settings process, the app's last answer (ToolsAppStatus); nil until it comes or while it cannot be told.
    private(set) static var mirrored: Set<String>?

    /// Takes the app's answer in the settings process.
    static func mirror(_ switchedOffInSystemSettings: Set<String>?) {
        guard switchedOffInSystemSettings != mirrored else { return }
        mirrored = switchedOffInSystemSettings
        invalidate()
    }

    /// A reading that says only which apps are switched off in System Settings.
    nonisolated static func reading(switchedOffInSystemSettings off: Set<String>) -> Reading {
        Reading(allowed: Dictionary(uniqueKeysWithValues: off.map { ($0, false) }), switchedOffByRebrab: [])
    }

    // MARK: The app

    /// The reading through the mechanism: only with an explicit Control Center grant (a bookmark or Full Disk
    /// Access) that hasn't lapsed, through the mechanism's access path so a lapse is recorded. Rebrab's own hides
    /// come from the mechanism's cached copy of the journal, so a read never takes the journal lock.
    static func live(mechanism: MenuBarMechanism = .shared) -> Reading? {
        guard mechanism.isLiveSystemAllowed, mechanism.grantState(.tracked).isUsableForWrites,
              let ours = mechanism.journaledHides,
              let tracked = try? mechanism.withAccess(.tracked, { try mechanism.control.allowance.read() })
        else { return nil }
        return reading(of: tracked, switchedOffByRebrab: ours)
    }

    nonisolated static func reading(of tracked: TrackedApplications, journal: Journal) -> Reading {
        reading(of: tracked, switchedOffByRebrab: Set(rebrabHides(in: journal).keys))
    }

    nonisolated static func reading(of tracked: TrackedApplications, switchedOffByRebrab: Set<String>) -> Reading {
        var allowed: [String: Bool] = [:]
        for bundleID in tracked.bundleIDs {
            if let isAllowed = tracked.isAllowed(bundleID: bundleID) { allowed[bundleID] = isAllowed }
        }
        return Reading(allowed: allowed, switchedOffByRebrab: switchedOffByRebrab)
    }

    /// The apps the journal says Rebrab switched off, with when it last did: its Per-app hides whose entry
    /// switched the app from on to off and was last written off, or holds an unconfirmed switch-off. A Present's
    /// reveal or an entry that started off isn't Rebrab's hide.
    nonisolated static func rebrabHides(in journal: Journal) -> [String: Date] {
        var hides: [String: Date] = [:]
        for bundleID in journal.perAppHidden {
            guard let entry = journal.tracked[bundleID], entry.original == .bool(true) else { continue }
            if let hide = [entry.unconfirmedWrite, entry.writes.last].compactMap({ $0 })
                .first(where: { $0.written == .bool(false) && $0.temporary != true })
            {
                hides[bundleID] = hide.at
            }
        }
        return hides
    }
}
