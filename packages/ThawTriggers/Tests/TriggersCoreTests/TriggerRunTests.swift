//
//  TriggerRunTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
import ThawModuleTestSupport
@testable import TriggersCore

@MainActor
struct TriggerRunTests {
    let clock = ManualClock()
    let out = RecordedOutputs()
    let sources = FakeSources()

    @Test("Run now holds only the chosen items, then yields to automatic evaluation")
    func manual() {
        let rule = Trigger(
            condition: .power(.init()), actions: [.showItems([.init(id: "example:a", name: "A")])],
            delaySeconds: 90
        )
        let engine = TriggerEngine(outputs: out.outputs, clock: clock.triggerClock)
        engine.setTriggers([rule])
        #expect(engine.runNow(rule))
        #expect(!engine.runNow(rule))
        #expect(out.events == ["+example:a"])
        clock.advance(by: 11)
        #expect(!engine.isActive(rule.id))
        #expect(out.events == ["+example:a", "-example:a"])
        #expect(engine.runNow(rule))
        engine.setTriggers([])
        clock.advance(by: 15)
        #expect(out.events == ["+example:a", "-example:a", "+example:a", "-example:a"])
        #expect(!engine.runNow(rule))
    }

    @Test("Search sees only enabled rules. A stale choice cannot run a replacement")
    func stale() throws {
        let suite = ScratchSuites.name("TriggerRunTests")
        defer { ScratchSuites.remove(suite) }
        let store = try #require(UserDefaults(suiteName: suite))
        var rule = Trigger(condition: .wifi(.init(kind: .connectedTo, networks: ["Private"])), actions: [.showHiddenSection])
        let off = Trigger(isEnabled: false, condition: .power(.init()), actions: [.showHiddenSection])
        let script = Trigger(condition: .script(.init(path: "/test/path")), actions: [.showHiddenSection])
        try TriggerStore(store: store).save([rule, off, script])
        let manager = TriggersManager(store: store)
        manager.start(sources: sources, outputs: out.outputs, clock: clock.triggerClock)
        defer { manager.stop() }
        #expect(manager.runChoices.map(\.id) == [rule.id])
        let first = try #require(manager.runChoices.first)
        #expect(!first.title.contains("Private"))
        rule.actions = [.showItems([.init(id: "example:b", name: "B")])]
        #expect(manager.save(rule))
        #expect(!manager.runNow(first))
        let second = try #require(manager.runChoices.first)
        #expect(manager.runNow(second))
        #expect(!manager.runNow(second))
        #expect(out.events == ["+example:b"])
        manager.setTriggersOn(false)
        #expect(manager.runChoices.isEmpty)
        manager.setTriggersOn(true)
        #expect(!manager.runNow(second))
    }
}

extension TriggerEnginePauseTests {
    @Test("An explicit run while its source is unreadable restores the previous profile, even if the reply was late", arguments: [true, false])
    func profileRun(late: Bool) throws {
        let target = UUID.test(20)
        let rule = Trigger(
            condition: .power(.init()),
            actions: [.switchProfile(profileID: target, name: "Work", restorePrevious: true)]
        )
        let (engine, _, session) = try start([rule])
        engine.sample(false)
        #expect(engine.runNow(rule))
        let request = try #require(engine.expected?.request)
        if late { clock.advance(by: 11) }
        engine.profileCommitted(requestID: request.requestID.uuidString, activeProfileID: target, attempted: nil, session: session)
        if !late { clock.advance(by: 11) }
        #expect(engine.expected?.request.profileID == .test(10))
        #expect(engine.expected?.request.restoringRequest == request.requestID)
    }

    @Test("A timed manual hold requires a synchronized snapshot. Zen retires its timer and authority")
    func timedManual() throws {
        var rule = section
        rule.revealDuration = .forTime(seconds: 22)
        let (engine, pause, session) = try start([rule])
        #expect(!engine.runNow(rule))
        engine.sample(false)
        #expect(engine.runNow(rule))
        #expect(pause.snapshot.desired == [.section: .until(22_000_000_000)])
        #expect(out.events.isEmpty)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(out.events == ["+section"])
        let stale = try #require(clock.nextAction)
        engine.setZen(true, session: session)
        #expect(pause.snapshot.desired.isEmpty)
        #expect(!engine.runNow(rule))
        stale()
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(false)
        #expect(!engine.isActive(rule.id))
        #expect(pause.snapshot.desired.isEmpty)
        #expect(out.events == ["+section"])
    }
}

extension TriggersPauseIntegrationTests {
    @Test("Expired and replaced invitations and subscriptions cannot act after editing, Zen or disconnect")
    func choicesAndImages() throws {
        let suite = ScratchSuites.name("TriggerControls")
        let store = try #require(UserDefaults(suiteName: suite))
        defer { ScratchSuites.remove(suite) }
        let item = ItemTarget(id: "app:X", name: "Example")
        let rule = Trigger(condition: .itemImage(.init(item: item)), actions: [.showItems([item])])
        try TriggerStore(store: store).save([rule])
        let manager = TriggersManager(store: store, now: clock.triggerClock.now)
        var controls: [TriggerControlState] = []
        var replies: [Data] = []
        manager.sendControls = { _, state in controls.append(state) }
        manager.start(sources: sources, outputs: out.outputs, clock: clock.triggerClock, synchronize: { wire, first, second in
            guard let pending = wire.decodeSync(from: first, after: 0), let pair = pending.complete(with: second),
                  let empty = try? TriggerHoldSnapshot([]),
                  let reply = wire.encodeSyncAck(sequence: 5, revision: pending.revision, desired: pair.desired, retained: empty)
            else { return }
            replies.append(reply)
        })
        defer { manager.stop() }
        let open = try wire(on: connection)
        manager.receivePause(open, zen: false)
        manager.activeProfileCleared()
        #expect(controls.isEmpty)
        manager.receiveAck(try #require(replies.last), after: 0)
        guard case let .watch(token, ids) = controls.last else { Issue.record("Missing image subscription"); return }
        #expect(ids == [item.id])
        let now = clock.triggerClock.now()
        manager.previewSources(for: .screenWidth(.init()))
        guard case let .watchWidth(widthToken?) = controls.last else {
            Issue.record("Missing screen width request")
            return
        }
        #expect(sources.configured.last?.kinds.contains(.activeScreen) != true)
        manager.receiveControl(.width(token: UUID(), points: 1024), on: open, issued: now)
        #expect(manager.environment.activeScreenWidth == nil)
        manager.receiveControl(.width(token: widthToken, points: 1728), on: open, issued: now)
        #expect(manager.environment.activeScreenWidth == 1728)
        manager.previewSources(for: nil)
        #expect(controls.last == .watchWidth(token: nil))
        #expect(manager.environment.activeScreenWidth == nil)
        manager.receiveControl(.width(token: widthToken, points: 1024), on: open, issued: now)
        #expect(manager.environment.activeScreenWidth == nil)
        let one = Data(repeating: 1, count: 32)
        let sample = TriggerControlCommand.samples(token: token, fingerprints: [one])
        let choice = try #require(manager.runChoices.first)
        let run = TriggerControlCommand.run(id: choice.id, token: choice.token)
        manager.receiveControl(run, on: open, issued: now.addingTimeInterval(-11))
        manager.receiveControl(run, on: try wire(on: connection), issued: now)
        manager.receiveControl(sample, on: try wire(on: connection), issued: now)
        manager.receiveControl(.samples(token: UUID(), fingerprints: [one]), on: open, issued: now)
        #expect(manager.environment.itemImages.isEmpty)
        #expect(manager.runChoices == [choice])
        manager.receiveControl(sample, on: open, issued: now)
        #expect(manager.environment.imageReference(for: item.id, at: now) == one)
        #expect(manager.liveRun(rule).overall == .no)
        clock.advance(by: 16)
        #expect(manager.environment.itemImages.isEmpty)
        manager.receiveControl(run, on: open, issued: clock.triggerClock.now())
        #expect(manager.runChoices.isEmpty)
        manager.receiveAck(try #require(replies.last), after: 0)
        #expect(out.events == ["+app:X"])
        manager.receivePause(try wire(on: connection), zen: true)
        manager.receiveControl(run, on: open, issued: clock.triggerClock.now())
        manager.receiveControl(sample, on: open, issued: clock.triggerClock.now())
        #expect(manager.environment.itemImages.isEmpty)
        #expect(manager.runChoices.isEmpty)
        manager.rearmAwaitingProfileReport()
        #expect(manager.currentWire == nil)
        #expect(out.events == ["+app:X"])
    }
}

extension TriggerRunTests {
    @Test("An unrelated rule cooling down keeps other invitations stable")
    func independentChoices() throws {
        let suite = ScratchSuites.name("TriggerRunIndependentChoices")
        defer { ScratchSuites.remove(suite) }
        let store = try #require(UserDefaults(suiteName: suite))
        let rules = ["Alpha", "Beta", "Gamma"].map { name in
            Trigger(name: name, condition: .power(.init()), actions: [.showHiddenSection], cooldownSeconds: 15)
        }
        try TriggerStore(store: store).save(rules)
        let manager = TriggersManager(store: store)
        manager.start(sources: sources, outputs: out.outputs, clock: clock.triggerClock)
        defer { manager.stop() }
        let before = manager.runChoices
        try #require(before.count == 3)
        #expect(manager.runNow(before[2]))
        #expect(manager.runChoices == Array(before.prefix(2)))
        clock.advance(by: 11)
        #expect(manager.runChoices == Array(before.prefix(2)))
        clock.advance(by: 5)
        #expect(manager.runChoices.prefix(2).elementsEqual(before.prefix(2)))
        #expect(manager.runChoices.last?.id == rules[2].id)
        #expect(manager.runChoices.last?.token != before[2].token)
        #expect(!manager.runNow(before[2]))
        var changed = rules[1]
        changed.actions = [.showApp(bundleID: "example.other", name: "Other")]
        #expect(manager.save(changed))
        #expect(!manager.runNow(before[1]))
        #expect(manager.runChoices.first == before[0])
        #expect(manager.runNow(before[0]))
    }

    @Test("A manual choice returns after cooldown without waiting for a fresh reading")
    func cooldown() throws {
        let suite = ScratchSuites.name("TriggerRunCooldown")
        defer { ScratchSuites.remove(suite) }
        let store = try #require(UserDefaults(suiteName: suite))
        let rule = Trigger(condition: .power(.init()), actions: [.showHiddenSection], cooldownSeconds: 15)
        try TriggerStore(store: store).save([rule])
        let manager = TriggersManager(store: store)
        manager.start(sources: sources, outputs: out.outputs, clock: clock.triggerClock)
        defer { manager.stop() }
        let choice = try #require(manager.runChoices.first)
        #expect(manager.runNow(choice))
        clock.advance(by: 11)
        #expect(manager.runChoices.isEmpty)
        clock.advance(by: 5)
        #expect(manager.runChoices.first?.id == rule.id)
        #expect(manager.runChoices.first?.token != choice.token)
    }
}

extension TriggerRunTests {
    @Test("Editing a disabled rule does not watch an icon without an explicit preview")
    func preview() throws {
        let suite = ScratchSuites.name("TriggerPreview")
        defer { ScratchSuites.remove(suite) }
        let store = try #require(UserDefaults(suiteName: suite))
        let item = ItemTarget(id: "app:X", name: "Example")
        let condition = Condition.itemImage(.init(item: item))
        let manager = TriggersManager(store: store)
        manager.start(sources: sources, outputs: out.outputs, clock: clock.triggerClock)
        defer { manager.stop() }
        #expect(manager.save(Trigger(isEnabled: false, condition: condition, actions: [.showHiddenSection])))
        manager.previewSources(for: condition)
        #expect(manager.controls.watch.isEmpty)
        manager.previewImage(item)
        #expect(manager.controls.watch == [item.id])
        manager.setTriggersOn(false)
        manager.setTriggersOn(true)
        #expect(manager.controls.watch.isEmpty)
        manager.previewImage(item)
        #expect(manager.controls.watch == [item.id])
        manager.previewSources(for: nil)
        #expect(manager.controls.watch.isEmpty)
        manager.setTriggersOn(false)
        manager.previewImage(item)
        #expect(manager.controls.watch.isEmpty)
    }
}
