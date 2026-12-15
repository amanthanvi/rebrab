//
//  TriggersManager+DebugTrace.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Debug builds only: what the engine holds, one line per change, for a live check that can't open the Triggers window
/// (PRF-014, TRG-037). Counts and states only: no app, item, profile, network or place names.
public enum TriggersDebugTrace {
    /// The module's own defaults key naming the file to append to.
    public static let fileKey = "RebrabTriggersTraceFile"

    /// The file `path` names, only if it is an absolute path inside `temporaryDirectory` (the user's temporary folder), with
    /// symlinks resolved, so the trace can't be pointed anywhere else.
    public static func fileURL(from path: String?, temporaryDirectory: String = NSTemporaryDirectory()) -> URL? {
        guard let path, path.hasPrefix("/") else { return nil }
        let resolve = { (p: String) in URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }
        let root = resolve(temporaryDirectory)
        let file = URL(fileURLWithPath: resolve((path as NSString).deletingLastPathComponent))
            .appendingPathComponent((path as NSString).lastPathComponent)
        guard !root.isEmpty, root != "/", file.path.hasPrefix(root.hasSuffix("/") ? root : root + "/"),
              !file.lastPathComponent.isEmpty, file.lastPathComponent != ".", file.lastPathComponent != ".."
        else { return nil }
        return file
    }
}

extension TriggersManager {
    /// One line of the engine's state: the switch, each trigger's state, whether a profile report is awaited and one is known,
    /// how many running apps the sources report, and the last events' kinds.
    public func debugTraceLine() -> String {
        let states = triggers.map { trigger in
            "\(trigger.isEnabled ? "on" : "off") valid=\(trigger.isValid) \(statuses[trigger.id].map { String(describing: $0) } ?? "none")"
        }
        let awaiting = engine.map { String($0.awaitingProfileReport) } ?? "no engine"
        let profileKnown = engine.map { String($0.currentProfileID != nil) } ?? "no engine"
        let apps = environment.runningApps.map { String($0.count) } ?? "unknown"
        let kinds = events.suffix(5).map { String(describing: $0.kind) }
        return "triggersOn=\(areTriggersOn) canEdit=\(canEdit) triggers=\(triggers.count) [\(states.joined(separator: "; "))] "
            + "awaitingProfile=\(awaiting) profileKnown=\(profileKnown) override=\(profileOverrideOwner != nil) runningApps=\(apps) events=\(kinds)"
    }
}
