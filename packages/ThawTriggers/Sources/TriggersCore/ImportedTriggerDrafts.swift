//
//  ImportedTriggerDrafts.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// The "when an app runs, show these items" drafts an import from another menu bar app leaves for this module, and
/// the checks that make taking them safe.
///
/// Rebrab writes the drafts to a key in its own defaults and posts a ping that carries nothing. The module reads the
/// key when it starts and when pinged. Anyone who can write that key or post that ping can only make this read the
/// key again, so what comes out of the key is checked as untrusted: a draft is always switched off, whatever it says;
/// at most ``ImportedTriggerDraftLimits/maximumDrafts`` are read at a time and the list never grows past
/// ``ImportedTriggerDraftLimits/maximumTriggers``; each one's bundle ID, name and items must satisfy the same
/// ``ImportedTriggerDraftLimits`` Rebrab's import held them to; one that doesn't is dropped and nothing else changes.
public enum ImportedTriggerDrafts {
    /// What a read of the key gives: the triggers to add, and how many well-formed drafts were left out only because the list is full.
    public struct Reading: Equatable {
        public var added: [Trigger] = []
        /// Drafts that were fine but didn't fit under the ceiling. The key stays until they do.
        public var deferredByCeiling = 0
    }

    /// The shape Rebrab writes, which is the one `AppRunningTrigger` was saved in. Each draft decodes on its own, so one
    /// that doesn't fit is dropped without losing the rest.
    private struct Wire: Decodable {
        var version: Int
        var rules: [Lossy]
    }

    private struct Lossy: Decodable {
        let rule: Rule?

        init(from decoder: Decoder) {
            rule = try? Rule(from: decoder)
        }
    }

    private struct RuleItem: Decodable {
        var id: String
        var name: String
    }

    private struct Rule: Decodable {
        var id: UUID
        var appBundleID: String
        var appName: String
        var targets: [RuleItem]
    }

    /// What makes two drafts the same rule: the app, and the items it shows, in any order.
    private struct Signature: Hashable {
        var bundleID: String
        var items: Set<String>
    }

    /// The triggers the key adds to `existing`: valid drafts that aren't there already, switched off. A key that is too large, of
    /// another version or not JSON gives nothing.
    public static func triggers(from data: Data, adding existing: [Trigger]) -> Reading {
        guard data.count <= ImportedTriggerDraftLimits.maximumBytes,
              let wire = try? JSONDecoder().decode(Wire.self, from: data), wire.version == 1
        else { return Reading() }
        var seenIDs = Set(existing.map(\.id))
        var seenSignatures = Set(existing.compactMap(signature))
        var reading = Reading()
        for lossy in wire.rules.prefix(ImportedTriggerDraftLimits.maximumDrafts) {
            guard let rule = lossy.rule, isWellFormed(rule), !seenIDs.contains(rule.id) else { continue }
            let draft = AppRunningTrigger(
                id: rule.id,
                appBundleID: rule.appBundleID,
                appName: rule.appName.trimmingCharacters(in: .whitespacesAndNewlines),
                targets: rule.targets.map { .init(id: $0.id, name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines)) },
                isEnabled: false
            ).trigger
            guard draft.isValid, let key = signature(of: draft), !seenSignatures.contains(key) else { continue }
            guard existing.count + reading.added.count < ImportedTriggerDraftLimits.maximumTriggers else {
                reading.deferredByCeiling += 1
                continue
            }
            seenIDs.insert(draft.id)
            seenSignatures.insert(key)
            reading.added.append(draft)
        }
        return reading
    }

    /// An app running, showing items: what the trigger is for a person who has one already, and so what a draft repeats.
    private static func signature(of trigger: Trigger) -> Signature? {
        guard case let .appRunning(app) = trigger.condition, trigger.actions.count == 1,
              case let .showItems(items) = trigger.actions[0]
        else { return nil }
        return Signature(bundleID: app.bundleID, items: Set(items.map(\.id)))
    }

    private static func isWellFormed(_ rule: Rule) -> Bool {
        ImportedTriggerDraftLimits.isWellFormed(
            appBundleID: rule.appBundleID, appName: rule.appName, items: rule.targets.map { ($0.id, $0.name) }
        )
    }
}
