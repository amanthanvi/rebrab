//
//  SafeModeLedger.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What safe mode remembers between launches: each part's consecutive strikes, and the
/// parts kept off until the user retries them.
public struct SafeModeRecord: Codable, Equatable, Sendable {
    public var strikes: [String: Int]
    public var blamed: Set<String>
    /// Parts turned off because their start threw, which need no second strike.
    public var failedToStart: Set<String>

    public init(strikes: [String: Int] = [:], blamed: Set<String> = [], failedToStart: Set<String> = []) {
        self.strikes = strikes
        self.blamed = blamed
        self.failedToStart = failedToStart
    }

    /// Whether the part is kept off.
    public func isKeptOff(_ part: String) -> Bool {
        blamed.contains(part) || failedToStart.contains(part)
    }
}

/// What a launch should do after reading the markers the last launches left.
public struct SafeModeVerdict: Equatable, Sendable {
    public var record: SafeModeRecord
    /// Parts blamed by this reckoning, for the notice.
    public var newlyBlamed: [String]

    public var isShellKeptOff: Bool {
        record.isKeptOff(SafeModeLedger.shell)
    }

    /// Modules with a strike, which start alone, each before any other module starts.
    public var staged: [String] {
        record.strikes.keys.filter { !SafeModeLedger.shellParts.contains($0) && !record.isKeptOff($0) }.sorted()
    }

    /// Whether the last launch's first show didn't finish while modules were starting. This
    /// launch then shows nothing until those modules, which start one at a time, have each
    /// cleared their markers, so a second first-show crash happens with none of them alive and
    /// names the shell. With nothing staged there is nothing to wait for.
    public var holdsFirstShow: Bool {
        record.strikes[SafeModeLedger.firstShow] != nil && !isShellKeptOff && !staged.isEmpty
    }
}

/// Crash containment for the notch suite (ADR 0016 §1, "Crash containment").
///
/// Before a part starts, the glue writes a `notch.<part>.starting` marker stamped with this
/// launch's ID. A clean start of 30 s, or a clean quit, clears it; the shell's start marker
/// clears once its windows are up, and its first-show marker once the first panel has shown.
/// At the next launch a surviving marker counts one strike, but only if its stamp is the ID of
/// the launch that just ended; older markers are discarded. Two consecutive strikes keep the
/// part off. The first-show marker counts on its own and, after two, keeps the shell off,
/// unless a module's own marker survived the same two launches.
public enum SafeModeLedger {
    /// The shell's start marker: written before the suite starts and cleared once its windows
    /// are up, before any module starts.
    public static let shell = "shell"
    /// The shell's first-show marker: written around the first panel it shows. Its strikes are
    /// its own; it is never kept off itself, but its second strike can keep the shell off.
    public static let firstShow = "shellFirstShow"
    /// The parts that are the shell's, never modules.
    public static let shellParts: Set<String> = [shell, firstShow]
    /// Consecutive surviving markers that keep a part off.
    public static let strikesToBlame = 2

    /// Reads the surviving markers.
    /// - Parameters:
    ///   - markers: Each surviving marker's part and the launch ID stamped in it.
    ///   - previousLaunchID: The ID of the launch that just ended, or nil on a first launch.
    public static func reckon(
        markers: [String: String],
        previousLaunchID: String?,
        record: SafeModeRecord
    ) -> SafeModeVerdict {
        var record = record
        let struck = Set(markers.filter { $0.value == previousLaunchID && previousLaunchID != nil }.keys)
        // Strikes count consecutive launches; a part that came through clean starts over.
        for part in Set(record.strikes.keys).subtracting(struck) {
            record.strikes[part] = nil
        }
        for part in struck {
            record.strikes[part, default: 0] += 1
        }
        let due = struck.filter { record.strikes[$0, default: 0] >= strikesToBlame }
        // The shell's start marker clears before any module starts, so it names the shell alone.
        // The first show can overlap a module's start: it names the shell only when no module's
        // own marker survived both launches too, and then that module is the one blamed.
        let moduleDue = due.contains { !shellParts.contains($0) }
        var blame = due.subtracting([firstShow])
        if due.contains(firstShow), !moduleDue {
            blame.insert(shell)
        }
        var newlyBlamed: [String] = []
        for part in blame.sorted() where record.blamed.insert(part).inserted {
            newlyBlamed.append(part)
        }
        return SafeModeVerdict(record: record, newlyBlamed: newlyBlamed)
    }

    /// A part whose start threw is turned off at once.
    public static func startFailed(_ part: String, record: SafeModeRecord) -> SafeModeRecord {
        var record = record
        record.failedToStart.insert(part)
        return record
    }

    /// The user asked to try a kept-off part again.
    public static func retry(_ part: String, record: SafeModeRecord) -> SafeModeRecord {
        var record = record
        record.blamed.remove(part)
        record.failedToStart.remove(part)
        record.strikes[part] = nil
        if part == shell {
            record.strikes[firstShow] = nil
        }
        return record
    }
}
