//
//  TriggersManagerExtensionsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleTestSupport
@testable import TriggersCore

@MainActor
@Suite("Triggers manager: the switch above every trigger, test runs and the log")
struct TriggersManagerExtensionsTests {
    private func withManager(_ body: (TriggersManager, UserDefaults, FakeSources, RecordedOutputs, ManualClock) throws -> Void) throws {
        let suite = ScratchSuites.name("TriggersManagerExtensionsTests")
        let store = try #require(UserDefaults(suiteName: suite))
        defer { ScratchSuites.remove(suite) }
        let manager = TriggersManager(store: store, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let sources = FakeSources()
        let outputs = RecordedOutputs()
        let clock = ManualClock()
        defer { manager.stop() }
        try body(manager, store, sources, outputs, clock)
    }

    private func start(_ manager: TriggersManager, _ sources: FakeSources, _ outputs: RecordedOutputs, _ clock: ManualClock) {
        manager.start(sources: sources, outputs: outputs.outputs, clock: clock.triggerClock)
    }

    private let vpnTrigger = Trigger(condition: .vpn(.init()), actions: [.showHiddenSection])

    @Test("Switched off, no source runs, nothing is held, and the choice is kept for next time")
    func switchOff() throws {
        try withManager { manager, store, sources, outputs, clock in
            #expect(manager.areTriggersOn)
            manager.save(vpnTrigger)
            start(manager, sources, outputs, clock)
            #expect(sources.configured.last?.kinds == [.vpn])
            sources.change { $0.isVPNConnected = true }
            #expect(outputs.events == ["+section"])
            #expect(manager.statuses[vpnTrigger.id] == .active)

            manager.setTriggersOn(false)
            #expect(outputs.events == ["+section", "-section"])
            #expect(sources.configured.last?.kinds == [])
            #expect(manager.statuses[vpnTrigger.id] == .allOff)
            #expect(manager.events.first?.kind == .allOff)

            sources.change { $0.isVPNConnected = false }
            sources.change { $0.isVPNConnected = true }
            #expect(outputs.events == ["+section", "-section"], "Nothing acts while they are off")

            let restored = TriggersManager(store: store)
            #expect(!restored.areTriggersOn)

            manager.setTriggersOn(true)
            #expect(sources.configured.last?.kinds == [.vpn])
            #expect(manager.events.first?.kind == .allOn)
        }
    }

    @Test("A trigger saved while all are off waits; it doesn't start sources or act")
    func saveWhileOff() throws {
        try withManager { manager, _, sources, outputs, clock in
            start(manager, sources, outputs, clock)
            manager.setTriggersOn(false)
            manager.save(vpnTrigger)
            #expect(sources.configured.last?.kinds != [.vpn])
            sources.change { $0.isVPNConnected = true }
            #expect(outputs.events.isEmpty)
            manager.setTriggersOn(true)
            #expect(outputs.events == ["+section"])
        }
    }

    @Test("When all are switched off the chosen profile is applied, and is remembered")
    func offProfile() throws {
        try withManager { manager, store, sources, outputs, clock in
            let choice = TriggersManager.ProfileChoice(id: .test(30), name: "Plain")
            manager.setOffProfile(choice)
            #expect(TriggersManager(store: store).offProfile == choice)
            start(manager, sources, outputs, clock)
            manager.observedProfile(.test(10))
            manager.setTriggersOn(false)
            #expect(outputs.events == ["profile 1E00"])
            manager.setTriggersOn(true)
            manager.setOffProfile(nil)
            #expect(TriggersManager(store: store).offProfile == nil)
            manager.setTriggersOn(false)
            #expect(outputs.events == ["profile 1E00"], "With none chosen, switching off applies nothing")
        }
    }

    @Test("The editor's sources run while it is open, so Right Now reads before saving, and stop after")
    func previewSources() throws {
        try withManager { manager, _, sources, outputs, clock in
            start(manager, sources, outputs, clock)
            #expect(sources.configured.isEmpty)
            let draft = Trigger(condition: .vpn(.init()), actions: [.showHiddenSection])
            manager.previewSources(for: draft.condition)
            #expect(sources.configured.last?.kinds == [.vpn])
            sources.change { $0.isVPNConnected = true }
            #expect(manager.liveRun(draft).overall == .yes)
            #expect(manager.testRun(draft).overall == .yes)
            #expect(outputs.events.isEmpty, "Reading for a draft acts on nothing")
            manager.previewSources(for: nil)
            #expect(sources.configured.last?.kinds == [])
        }
    }

    @Test("The editor asks for no permission and runs no script or permission-gated source")
    func previewAsksForNothing() throws {
        try withManager { manager, _, sources, outputs, clock in
            start(manager, sources, outputs, clock)
            let combined = Condition.all([
                .wifi(.init(kind: .connectedTo, networks: ["Home"])), .place(.init(latitude: 1, longitude: 1)),
                .focus(.init()), .script(.init(path: "/tmp/x.sh")), .vpn(.init()),
            ])
            manager.previewSources(for: combined)
            #expect(sources.requested.isEmpty)
            #expect(sources.configured.last?.kinds == [.wifi, .vpn])
            #expect(sources.configured.last?.scripts.isEmpty == true)
        }
    }

    @Test("A profile chosen for off while everything is off applies at once")
    func offProfileChosenWhileOff() throws {
        try withManager { manager, _, sources, outputs, clock in
            start(manager, sources, outputs, clock)
            manager.observedProfile(.test(10))
            manager.setTriggersOn(false)
            #expect(outputs.events.isEmpty)
            manager.setOffProfile(.init(id: .test(30), name: "Plain"))
            #expect(outputs.events == ["profile 1E00"])
            manager.setOffProfile(.init(id: .test(30), name: "Plain"))
            #expect(outputs.events == ["profile 1E00"], "Choosing the same one again asks for nothing more")
        }
    }

    @Test("Recent Activity names a trigger only by what the user called it")
    func activityTitle() {
        let named = Trigger(name: "Meeting", condition: .wifi(.init(networks: ["HomeNet"])), actions: [.showHiddenSection])
        let unnamed = Trigger(condition: .audioOutput(.init(uid: "u", name: "Studio Display")), actions: [.showHiddenSection])
        #expect(named.activityTitle == "Meeting")
        #expect(unnamed.activityTitle == "A trigger")
        #expect(!unnamed.activityTitle.contains("Studio"))
    }

    @Test("A test run reads the current environment, logs a line, and shows or switches nothing")
    func testRun() throws {
        try withManager { manager, _, sources, outputs, clock in
            manager.save(vpnTrigger)
            start(manager, sources, outputs, clock)
            sources.change { $0.isVPNConnected = false }
            let run = manager.testRun(vpnTrigger)
            #expect(run.overall == .no)
            #expect(manager.events.first?.kind == .testRun(.no))
            #expect(outputs.events.isEmpty)
            #expect(manager.liveRun(vpnTrigger).overall == .no)
            manager.clearLog()
            #expect(manager.events.isEmpty)
        }
    }

    @Test("A test run with no sources running still answers, from what has been read")
    func testRunNotStarted() throws {
        try withManager { manager, _, _, _, _ in
            #expect(manager.testRun(vpnTrigger).overall == .unknown)
        }
    }
}
