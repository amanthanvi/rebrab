//
//  ImportedTriggerDraftsWriter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// The write step for the trigger drafts an import reads: they go to a key in Rebrab's own defaults, and a ping with no
/// content tells the Triggers module to look. The module takes them in, checked, switched off and at most
/// ``ImportedTriggerDraftLimits/maximumDrafts`` at a time, then clears the key (`ImportedTriggerDrafts` in packages/ThawTriggers).
///
/// The drafts are the shape the module saved earlier "when an app runs" rules in, so the module reads them with what it
/// already knows. A draft here is always switched off, though the module doesn't take that on trust. Both sides hold a draft to
/// ``ImportedTriggerDraftLimits``, so a draft this writes is one the module takes, and what doesn't fit is counted, not lost quietly.
nonisolated enum ImportedTriggerDraftsWriter {
    /// What a write did with the drafts it was given.
    struct WriteResult: Equatable {
        /// Drafts now waiting for the module because of this write.
        var kept = 0
        /// Drafts that were already waiting, by ID or by app and items.
        var alreadyWaiting = 0
        /// Drafts left out: the key was at its limit of 50, the drafts were refused by the contract, or the key would pass its size.
        var droppedForLimit = 0
        /// Whether the key held its limit of drafts after this write, which is why later ones were left out.
        var keyIsFull = false

        /// What the sheet says when drafts were left out, or nil when none were.
        var note: String? {
            guard droppedForLimit > 0 else { return nil }
            if keyIsFull {
                return String(localized: "Some triggers weren't added: \(ImportedTriggerDraftLimits.maximumDrafts) are already waiting for the Triggers module.")
            }
            return String(localized: "Some triggers weren't added: they were too large for the Triggers module to take in.")
        }
    }

    private struct Wire: Codable {
        var version = 1
        var rules: [Bartender7TriggerDraft]
    }

    /// Reads what waits under the key. A value that is too large, of another version or not JSON counts as nothing, and is replaced by the
    /// next write. A rule that doesn't decode or doesn't pass the contract is dropped alone, as the module drops it, and every draft is
    /// switched off.
    static func waitingDrafts(in data: Data?) -> [Bartender7TriggerDraft] {
        struct Lossy: Decodable {
            let draft: Bartender7TriggerDraft?
            init(from decoder: Decoder) {
                draft = try? Bartender7TriggerDraft(from: decoder)
            }
        }
        struct LossyWire: Decodable {
            var version: Int
            var rules: [Lossy]
        }
        guard let data, data.count <= ImportedTriggerDraftLimits.maximumBytes,
              let wire = try? JSONDecoder().decode(LossyWire.self, from: data), wire.version == 1
        else { return [] }
        return wire.rules.compactMap(\.draft).filter(\.isWithinLimits).map { draft in
            var off = draft
            off.isEnabled = false
            return off
        }
    }

    /// Adds the drafts to those already waiting, leaves out one that is already there, one the contract refuses, and any past the
    /// limit of 50 or the key's size, and pings the module if anything was kept.
    @discardableResult
    static func write(
        _ drafts: [Bartender7TriggerDraft],
        ping: (Notification.Name) -> Void = { post($0) },
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> WriteResult {
        var result = WriteResult()
        guard !drafts.isEmpty else { return result }
        var waiting = waitingDrafts(in: Defaults.data(forKey: .importedTriggerDrafts))
        let before = waiting.count
        for draft in drafts {
            if waiting.contains(where: { $0.id == draft.id || $0.isSameRule(as: draft) }) {
                result.alreadyWaiting += 1
            } else if !draft.isWithinLimits || waiting.count >= ImportedTriggerDraftLimits.maximumDrafts {
                result.droppedForLimit += 1
            } else {
                var off = draft
                off.isEnabled = false
                waiting.append(off)
            }
        }
        // The key may not pass the size the module reads: what doesn't fit is dropped from the end, and counted.
        var data = try? JSONEncoder().encode(Wire(rules: waiting))
        while let encoded = data, encoded.count > ImportedTriggerDraftLimits.maximumBytes, waiting.count > before {
            waiting.removeLast()
            result.droppedForLimit += 1
            data = try? JSONEncoder().encode(Wire(rules: waiting))
        }
        result.kept = waiting.count - before
        result.keyIsFull = waiting.count >= ImportedTriggerDraftLimits.maximumDrafts
        guard result.kept > 0, let data else { return result }
        Defaults.set(data, forKey: .importedTriggerDrafts)
        if let bundleIdentifier {
            ping(ImportedTriggerDraftsPing.notificationName(hostBundleIdentifier: bundleIdentifier))
        }
        return result
    }

    /// Posts the ping to every process, which is how the module hears. It carries nothing, and not while tests run.
    private static func post(_ name: Notification.Name) {
        guard !TestHosting.isActive(environment: ProcessInfo.processInfo.environment) else { return }
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil, deliverImmediately: true)
    }
}

nonisolated extension Bartender7TriggerDraft {
    /// Whether it is the same rule: the same app showing the same items, in whatever order.
    func isSameRule(as other: Bartender7TriggerDraft) -> Bool {
        appBundleID == other.appBundleID && Set(targets.map(\.id)) == Set(other.targets.map(\.id))
    }
}
