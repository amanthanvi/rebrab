//
//  RebrabScriptHostedTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// An unlaunched app state with a recording controller and a scripted authenticator. No event leaves the process.
@MainActor
@Suite("AppleScript through the app state", .serialized, .scratchDefaults)
struct RebrabScriptHostedTests {
    private let suites = ScratchSuites(prefix: "ScriptBar")
    private let grants = SettingsURIDeputyGrants()
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let controller = RecordingSectionController()
    private let state: AppState
    private let item = MenuBarItem(
        tag: MenuBarItemTag(namespace: .string("org.example.scripting"), title: "Sample", instanceIndex: 0),
        windowID: 42,
        ownerPID: pid_t.max,
        sourcePID: pid_t.max,
        bounds: CGRect(x: 80, y: 0, width: 24, height: 24),
        title: "Sample",
        isOnScreen: true
    )

    init() {
        state = AppState(defaultsStore: suites.store())
        let defaults = suites.store()
        RevealLockFixture.assign([item.uniqueIdentifier: .hidden], in: defaults)
        let gate = RevealLockFixture.gate(script, clock, defaults)
        state.itemManager.appState = state
        state.itemManager.itemCache[.hidden] = [item]
        state.menuBarManager.sectionController = controller
        state.menuBarManager.revealGate = gate
        gate.attach(state.menuBarManager)
    }

    private func run(_ command: RebrabScriptCommand, trusted: Bool = true) async throws -> RebrabScriptReply {
        var actions = RebrabScriptActions.live(state, openSettings: { Issue.record("Unexpected settings action") })
        actions.engineReady = { true }
        actions.icon = { _ in
            Issue.record("An icon lookup escaped screening")
            return nil
        }
        let admission = DeputyAdmission(grants: grants, epoch: grants.epoch)
        let access = RebrabScriptAccess(grants: grants, session: .init(read: { (false, true) }), enabled: { true }, zen: { false })
        return try await SettingsURIHandler.LauncherEnvironment.$trustOverride.withValue(trusted) {
            try await actions.run(command, access: access, admission: admission)
        }
    }

    @Test("A reveal grants only that item, while identifiers and JSON stay screened by section")
    func lockedInventory() async throws {
        #expect(try await run(.identifiers) == .identifiers([]))
        #expect(try await run(.showItem(item.uniqueIdentifier)) == .nothing)
        #expect(script.asked == 1)
        #expect(controller.temporaryReveals == [item.uniqueIdentifier])
        #expect(controller.temporaryRevealGrantIDs.compactMap { $0 }.count == 1)
        #expect(controller.scheduledConceals == [item.uniqueIdentifier])
        guard case let .text(json) = try await run(.listItems(includingIcons: true)) else {
            Issue.record("Expected a JSON list")
            return
        }
        let result = try JSONDecoder().decode(LauncherURIPayload.ItemList.self, from: Data(json.utf8))
        #expect(result.items.isEmpty)
        #expect(!json.contains(item.uniqueIdentifier))
        #expect(try await run(.identifiers) == .identifiers([]))
        state.menuBarManager.revealGate.settings.setLocks(false, .hidden)
        #expect(try await run(.identifiers) == .identifiers([item.uniqueIdentifier]))
    }

    @Test("Revoking during authentication cancels the show and leaves no item grant")
    func revokedWhileAuthenticating() async throws {
        script.holdsDialog = true
        let finished = RevealLockStickySignal()
        let request = Task {
            defer { finished.fire() }
            return try await run(.showItem(item.uniqueIdentifier))
        }
        let reached = await script.waitForHeldPrompt(1, stopIf: finished)
        #expect(reached)
        grants.clear(because: "test")
        script.release(.granted)
        script.abort()
        await #expect(throws: RebrabScriptError.denied) { try await request.value }
        #expect(controller.temporaryReveals.isEmpty)
        #expect(!state.menuBarManager.revealGate.isOpenedItem(SectionLayoutRecord.key(item.uniqueIdentifier)))
    }

    @Test("Missing items and lost Accessibility never ask to reveal or press")
    func unavailable() async throws {
        let absent = "org.example.missing:Unknown"
        await #expect(throws: RebrabScriptError.unavailable) { try await run(.showItem(absent)) }
        for click in RebrabScriptCommand.Click.allCases {
            await #expect(throws: RebrabScriptError.unavailable) { try await run(.press(absent, click)) }
            await #expect(throws: RebrabScriptError.missingAccessibility) { try await run(.press(item.uniqueIdentifier, click), trusted: false) }
        }
        #expect(script.asked == 0)
        #expect(controller.temporaryReveals.isEmpty)
    }
}
