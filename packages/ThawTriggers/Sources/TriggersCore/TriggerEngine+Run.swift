//
//  TriggerEngine+Run.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension TriggerEngine {
    /// A press starts the rule now without sampling its condition or starting any scripts. Its
    /// ordinary hold, priority and profile ownership rules still apply. While the rule is acting
    /// a second press could override a manual profile choice, so it isn't offered.
    func mayRunNow(_ trigger: Trigger) -> Bool {
        guard canAct, trigger.isEnabled, !active.contains(trigger.id), !holds.contains(trigger.id),
              trigger.condition.scripts.isEmpty, trigger.isValid, cooldownRemaining(trigger) <= 0,
              pause?.retired.contains(trigger.id) != true else { return false }
        guard trigger.profileSwitch != nil else { return true }
        guard !awaitingProfileReport, expected == nil, pause?.waitingForObservation != true else { return false }
        return !triggers.prefix { $0.id != trigger.id }.contains { active.contains($0.id) && $0.profileSwitch != nil }
    }

    func runNow(_ trigger: Trigger) -> Bool {
        guard triggers.contains(trigger), mayRunNow(trigger) else { return false }
        let id = trigger.id
        cancelPending(id)
        let duration: TimeInterval = if case let .forTime(seconds) = trigger.revealDuration { seconds } else { 10 }
        let token = UUID()
        let cancel = clock.after(duration) { [weak self] in
            guard let self, self.manualRuns[id]?.token == token else { return }
            self.manualRuns[id] = nil
            if trigger.condition.evaluate(in: self.currentReading, isActive: false) != .yes {
                self.endedManualRuns.insert(id)
                self.commit(id, wantsActive: false)
            }
            self.evaluate()
        }
        manualRuns[id] = (token, cancel)
        evaluated.insert(id)
        commit(id, wantsActive: true)
        reconcile()
        return true
    }

    func currentTruth(_ rule: Trigger) -> Truth {
        if manualRuns[rule.id] != nil { return .yes }
        return rule.condition.evaluate(in: currentReading, isActive: active.contains(rule.id))
    }

    /// A manual request never survives an edit, disconnect or Zen transition.
    func retireRuns(keeping updated: [Trigger] = []) {
        if !endedManualRuns.isEmpty {
            endedManualRuns.formIntersection(updated.filter { triggers.contains($0) }.map(\.id))
        }
        guard !manualRuns.isEmpty else { return }
        for rule in triggers where manualRuns[rule.id] != nil && !updated.contains(rule) {
            manualRuns.removeValue(forKey: rule.id)?.cancel()
            commit(rule.id, wantsActive: false)
            endHold(rule.id)
        }
    }
}
