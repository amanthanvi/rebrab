//
//  TriggersManager+Controls.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

@MainActor
final class TriggerControls {
    var preview: [String] = []
    var offered: [Trigger] = []
    var watch = [String]()
    var token = UUID()
    var widthToken: UUID?
    var expiry: (@MainActor () -> Void)?
    var sampleID = UUID()
    var cooldown: (deadline: Date, cancel: @MainActor () -> Void)?

    func reset() {
        preview = []
        offered = []
        watch = []
        token = UUID()
        widthToken = nil
        cancelExpiry()
        cooldown?.cancel()
        cooldown = nil
    }

    func cancelExpiry() {
        expiry?()
        expiry = nil
        sampleID = UUID()
    }

    /// A rule's generated description can contain a network, place or device. Offer a label
    /// instead and number unnamed rules so two of the same kind remain distinguishable.
    static func choice(_ trigger: Trigger, position: Int, token: UUID = UUID()) -> TriggerRunChoice {
        let name = trigger.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if name.isEmpty || name.utf8.count > 128 || name.rangeOfCharacter(from: .controlCharacters) != nil {
            let kind = ConditionKind(trigger.condition)?.title ?? String(localized: "Combined conditions")
            title = String(localized: "Trigger \(position) (\(kind))")
        } else {
            title = name
        }
        return TriggerRunChoice(id: trigger.id, title: title, token: token)
    }
}

extension TriggersManager {
    func refreshControls() {
        guard let engine, engine.canAct else {
            controls.reset()
            if !runChoices.isEmpty { runChoices = [] }
            return
        }
        if !areTriggersOn || !canEdit { controls.preview = [] }
        let enabled = areTriggersOn && canEdit ? triggers.filter(\.isEnabled) : []
        let eligible = enabled.filter { engine.mayRunNow($0) }
        observeCooldown(of: enabled, engine: engine)
        if controls.offered != eligible {
            // A different rule starting or cooling down must not replace the row
            // under the keyboard. A changed rule or a new eligibility period always
            // gets a fresh invitation, even when the title and ID have not changed.
            let old = Dictionary(zip(controls.offered, runChoices).map {
                ($0.id, (rule: $0, token: $1.token))
            }, uniquingKeysWith: { first, _ in first })
            let indices = Dictionary(triggers.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
            controls.offered = eligible
            runChoices = eligible.map { rule in
                let prior = old[rule.id].flatMap { $0.rule == rule ? $0.token : nil }
                return TriggerControls.choice(rule, position: indices[rule.id] ?? 1, token: prior ?? UUID())
            }
            publishChoices()
        }
        let watched = Set(enabled.flatMap { $0.condition.watchedImages })
        let preview = Set(controls.preview).subtracting(watched).sorted()
        let selected = Array((watched.sorted() + preview).prefix(TriggerControlState.maximumItems))
        if controls.watch != selected {
            controls.token = UUID()
            controls.watch = selected
            if let wire = currentWire {
                sendControls?(wire, .watch(token: controls.token, items: selected))
            }
            if environment.itemImages.keys.contains(where: { !selected.contains($0) }) {
                apply({ $0.itemImages = $0.itemImages.filter { selected.contains($0.key) } }, generation: engine.pause?.generation)
            }
            // Retained readings keep their original pulse and freshness deadlines.
            if environment.itemImages.isEmpty { controls.cancelExpiry() }
        }
    }

    /// In a bundled module, NSScreen.main can follow the Triggers window rather than the
    /// active bar. Use the host's display selection for the lifetime of the subscription.
    func localSources(_ requested: Set<TriggerSourceKind>) -> Set<TriggerSourceKind> {
        guard let wire = currentWire, let sendControls else { return requested }
        var local = requested
        let needed = local.remove(.activeScreen) != nil && areTriggersOn
        if needed != (controls.widthToken != nil) {
            controls.widthToken = needed ? UUID() : nil
            sendControls(wire, .watchWidth(token: controls.widthToken))
            if !needed, environment.activeScreenWidth != nil {
                apply({ $0.activeScreenWidth = nil }, generation: engine?.pause?.generation)
            }
        }
        return local
    }

    private func publishChoices() {
        guard let wire = currentWire else { return }
        for page in TriggerControlState.catalog(runChoices) { sendControls?(wire, page) }
    }

    /// A schedule can stay unchanged for days after a run. Make the invitation available
    /// again when its cooldown ends, even if no condition source has reported since.
    private func observeCooldown(of rules: [Trigger], engine: TriggerEngine) {
        let time = engine.clock.now()
        let next = rules.compactMap { rule in
            engine.lastStart[rule.id]?.addingTimeInterval(rule.cooldownSeconds)
        }.filter { $0 > time }.min()
        guard controls.cooldown?.deadline != next else { return }
        controls.cooldown?.cancel()
        controls.cooldown = nil
        guard let next else { return }
        let cancel = engine.clock.after(next.timeIntervalSince(time)) { [weak self] in
            guard self?.controls.cooldown?.deadline == next else { return }
            self?.controls.cooldown = nil
            self?.refreshControls()
        }
        controls.cooldown = (next, cancel)
    }

    @discardableResult
    public func runNow(_ choice: TriggerRunChoice) -> Bool {
        guard areTriggersOn, canEdit, let engine, runChoices.contains(choice),
              let rule = controls.offered.first(where: { $0.id == choice.id }) else { return false }
        return engine.runNow(rule)
    }

    /// The authenticated client checks liveness again before handing off to the main actor.
    /// An edit, command already consumed or changed subscription must fail independently.
    public func receiveControl(_ command: TriggerControlCommand, on wire: TriggerPauseWire, issued: Date) {
        guard wire == currentWire, let engine, engine.canAct, areTriggersOn,
              (0 ... 10).contains(now().timeIntervalSince(issued)) else { return }
        switch command {
        case let .run(id, token):
            guard let choice = runChoices.first(where: { $0.id == id && $0.token == token }) else { return }
            runNow(choice)
        case let .width(token, points):
            guard token == controls.widthToken else { return }
            apply({ $0.activeScreenWidth = points }, generation: engine.pause?.generation)
        case let .samples(token, values):
            let ids = controls.watch
            guard token == controls.token, !ids.isEmpty, ids.count == values.count else { return }
            apply({ environment in
                for (id, digest) in zip(ids, values) { environment.readImage(digest, for: id) }
            }, generation: engine.pause?.generation)
            scheduleImageChange(on: wire)
        }
    }

    /// The end of a change pulse can precede the next sample or freshness deadline.
    /// Reevaluate at each boundary, even when no other source has reported.
    private func scheduleImageChange(on wire: TriggerPauseWire) {
        controls.cancelExpiry()
        guard let engine, currentWire == wire, let next = engine.environment.nextImageChange else { return }
        let sample = controls.sampleID
        let generation = engine.pause?.generation
        let wait = max(0, next.timeIntervalSince(engine.currentReading.imageTime))
        controls.expiry = engine.clock.after(wait) { [weak self] in
            guard let self, self.controls.sampleID == sample, self.currentWire == wire else { return }
            self.apply({ reading in
                reading.itemImages = reading.itemImages.filter { $0.value.isFresh(at: reading.imageTime) }
            }, generation: generation)
            self.scheduleImageChange(on: wire)
        }
    }
}
