//
//  ImportedTriggerDrafts.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// The defaults key and ping are untrusted. Only the shared draft types are allowed through and every rule
/// starts switched off, even if someone writes an enabled rule straight into the key.
public enum ImportedTriggerDrafts {
    public struct Reading: Equatable {
        public var added: [Trigger] = []
        /// Drafts that were fine but didn't fit under the ceiling. The key stays until they do.
        var deferred: [ImportedTriggerDraft] = []
        public var deferredByCeiling: Int { deferred.count }
    }

    private typealias Signature = ImportedTriggerDraft.Signature

    public static func triggers(from data: Data, adding existing: [Trigger]) -> Reading {
        var seenIDs = Set(existing.map(\.id))
        var seenSignatures = Set(existing.compactMap(signature))
        var reading = Reading()
        for rule in ImportedTriggerDraftBatch.read(data) {
            let draft = trigger(for: rule)
            guard draft.isValid, !seenIDs.contains(rule.id), !seenSignatures.contains(rule.signature) else { continue }
            seenIDs.insert(rule.id)
            seenSignatures.insert(rule.signature)
            guard existing.count + reading.added.count < ImportedTriggerDraftLimits.maximumTriggers else {
                reading.deferred.append(rule)
                continue
            }
            reading.added.append(draft)
        }
        return reading
    }

    private static func trigger(for rule: ImportedTriggerDraft) -> Trigger {
        let parts = rule.conditions.map { condition -> Condition in
            switch condition {
            case let .appRunning(bundleID, name):
                .appRunning(.init(bundleID: bundleID, name: name.trimmingCharacters(in: .whitespacesAndNewlines)))
            case let .appFrontmost(bundleID, name):
                .appFrontmost(.init(bundleID: bundleID, name: name.trimmingCharacters(in: .whitespacesAndNewlines)))
            case let .batteryLevel(comparison, percent):
                .batteryLevel(.init(threshold: comparison == .below ? .below : .above, percent: percent))
            case .onBatteryPower: .power(.init(kind: .onBattery))
            case .onExternalPower: .power(.init(kind: .onPower))
            case .charging: .power(.init(kind: .charging))
            case .wifiDisconnected: .wifi(.init(kind: .notConnected))
            }
        }
        let condition: Condition = parts.count == 1 ? parts[0] : (rule.combination == .all ? .all(parts) : .any(parts))
        let action: TriggerAction = switch rule.action {
        case let .showItems(targets):
            .showItems(targets.map { .init(id: $0.id, name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines)) })
        case let .switchProfile(id, name, restore):
            .switchProfile(profileID: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), restorePrevious: restore)
        }
        return Trigger(id: rule.id, isEnabled: false, condition: condition, actions: [action])
    }

    /// Only a trigger with the same complete condition and one action can match a draft.
    private static func signature(of trigger: Trigger) -> Signature? {
        guard trigger.actions.count == 1, trigger.delaySeconds == 0, trigger.cooldownSeconds == 0,
              trigger.revealDuration == .untilClears else { return nil }
        let effect: ImportedTriggerDraft.Effect
        switch trigger.actions[0] {
        case let .showItems(items): effect = .items(Set(items.map(\.id)))
        case let .switchProfile(id, _, restore): effect = .profile(id, restore)
        default: return nil
        }
        return signature(of: trigger.condition, effect: effect)
    }

    private static func signature(of condition: Condition, effect: ImportedTriggerDraft.Effect) -> Signature? {
        let parts: [Condition]
        let combination: ImportedTriggerDraft.Combination
        switch condition {
        case let .all(conditions): (combination, parts) = (.all, conditions)
        case let .any(conditions): (combination, parts) = (.any, conditions)
        default: (combination, parts) = (.all, [condition])
        }
        var tests = Set<ImportedTriggerDraft.Test>()
        for part in parts {
            guard let test = matchingTest(part) else { return nil }
            tests.insert(test)
        }
        return Signature(combination: combination, tests: tests, effect: effect)
    }

    private static func matchingTest(_ condition: Condition) -> ImportedTriggerDraft.Test? {
        switch condition {
        case let .appRunning(app): .app(app.bundleID)
        case let .appFrontmost(app): .frontmost(app.bundleID)
        case let .batteryLevel(level): .battery(level.threshold == .below ? .below : .above, level.percent)
        case let .power(power):
            switch power.kind {
            case .onBattery: .onBatteryPower
            case .onPower: .onExternalPower
            case .charging: .charging
            }
        case let .wifi(wifi) where wifi.kind == .notConnected: .wifiDisconnected
        default: nil
        }
    }
}
