//
//  NotchSafeMode.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Observation

/// Keeps a notch module, or the whole suite, off after it crashed Rebrab twice in a row
/// (ADR 0016 §1, "Crash containment"). The rules are in SafeModeLedger; this stores the
/// markers and the record in Rebrab's defaults.
///
/// A marker is written and synchronized before the part starts, so it survives a crash:
/// defaults live in cfprefsd, outside Rebrab's process.
@MainActor
@Observable
final class NotchSafeMode {
    static let recordKey = "NotchSafeModeRecord"
    static let lastLaunchKey = "NotchLastLaunchID"

    /// This launch's random ID, stamped into every marker it writes.
    let launchID: String
    private(set) var record = SafeModeRecord()
    /// Modules with a strike from the last launch, which start alone this launch, each before
    /// any other module starts.
    private(set) var staged: Set<String> = []
    /// Parts blamed when this launch began, for the notice.
    private(set) var newlyBlamed: [String] = []
    /// Whether the last launch's first show didn't finish, so this launch shows nothing until
    /// the staged modules have cleared their markers (SafeModeVerdict.holdsFirstShow).
    private(set) var holdsFirstShow = false

    @ObservationIgnored private let store: UserDefaults

    init(store: UserDefaults = Defaults.store, launchID: String = UUID().uuidString) {
        self.store = store
        self.launchID = launchID
    }

    static func markerKey(_ part: String) -> String {
        "notch.\(part).starting"
    }

    /// A module's call marker (S10 plan §10): `notch.<module>~<name>.starting`. The name keeps
    /// only letters and digits. At the next launch it counts against the module itself.
    static func callMarkerKey(_ part: String, _ name: String) -> String {
        markerKey("\(part)\(callSeparator)\(String(name.filter { $0.isLetter || $0.isNumber }))")
    }

    private static let callSeparator: Character = "~"

    /// A call marker for one of a module's risky calls, stamped with this launch. It writes
    /// straight to the store, which any thread may use, so the call may run off the main actor.
    func callMarker(for part: String, name: String) -> NotchCallMarker {
        let key = Self.callMarkerKey(part, name)
        // UserDefaults is documented as safe to use from any thread, though the SDK doesn't mark
        // it Sendable; the marker only sets and removes one key.
        nonisolated(unsafe) let store = store
        let stamp = launchID
        return NotchCallMarker(
            begin: {
                store.set(stamp, forKey: key)
                store.synchronize()
            },
            end: {
                store.removeObject(forKey: key)
                store.synchronize()
            }
        )
    }

    /// Reads and clears the markers the last launch left, then records this launch.
    /// Runs once at every launch, with the suite on or off, so a marker is only ever
    /// counted against the launch that wrote it.
    func beginLaunch() {
        if let data = store.data(forKey: Self.recordKey),
           let saved = try? JSONDecoder().decode(SafeModeRecord.self, from: data)
        {
            record = saved
        }
        let suffix = ".starting"
        let previousLaunchID = store.string(forKey: Self.lastLaunchKey)
        var markers: [String: String] = [:]
        for (key, value) in store.dictionaryRepresentation() where key.hasPrefix("notch.") && key.hasSuffix(suffix) {
            let name = key.dropFirst("notch.".count).dropLast(suffix.count)
            // A call marker counts against its module, as its startup marker does.
            let part = String(name.split(separator: Self.callSeparator, maxSplits: 1).first ?? name)
            if let stamp = value as? String, markers[part] != previousLaunchID {
                markers[part] = stamp
            }
            store.removeObject(forKey: key)
        }
        let verdict = SafeModeLedger.reckon(
            markers: markers,
            previousLaunchID: previousLaunchID,
            record: record
        )
        record = verdict.record
        staged = Set(verdict.staged)
        newlyBlamed = verdict.newlyBlamed
        holdsFirstShow = verdict.holdsFirstShow
        store.set(launchID, forKey: Self.lastLaunchKey)
        save()
    }

    /// Whether the part must start alone, before any other module.
    func hasStrike(_ part: String) -> Bool {
        staged.contains(part)
    }

    /// A staged module has had its turn; later starts are ordinary.
    func finishedStaging(_ part: String) {
        staged.remove(part)
    }

    /// The staged modules have cleared their markers; shows go ahead.
    func finishedHoldingFirstShow() {
        holdsFirstShow = false
    }

    func isKeptOff(_ part: String) -> Bool {
        record.isKeptOff(part)
    }

    var isShellKeptOff: Bool {
        record.isKeptOff(SafeModeLedger.shell)
    }

    /// Writes the part's marker, stamped with this launch, and makes sure it is stored.
    func markStarting(_ part: String) {
        store.set(launchID, forKey: Self.markerKey(part))
        store.synchronize()
    }

    /// The part ran long enough, or stopped cleanly.
    func clear(_ part: String) {
        store.removeObject(forKey: Self.markerKey(part))
        store.synchronize()
    }

    func isMarked(_ part: String) -> Bool {
        store.string(forKey: Self.markerKey(part)) == launchID
    }

    /// A clean quit clears every marker but a call marker, which only its call's return clears:
    /// a quit that begins while the call runs leaves it.
    func clearAll() {
        for key in store.dictionaryRepresentation().keys
            where key.hasPrefix("notch.") && key.hasSuffix(".starting") && !key.contains(Self.callSeparator)
        {
            store.removeObject(forKey: key)
        }
        store.synchronize()
    }

    func startFailed(_ part: String) {
        record = SafeModeLedger.startFailed(part, record: record)
        save()
    }

    /// The user's retry from Settings.
    func retry(_ part: String) {
        record = SafeModeLedger.retry(part, record: record)
        newlyBlamed.removeAll { $0 == part }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(record) {
            store.set(data, forKey: Self.recordKey)
        }
        store.synchronize()
    }
}
