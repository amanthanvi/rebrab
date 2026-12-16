//
//  PerAppZenTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

@MainActor
@Suite("Zen in Per-app mode", .scratchDefaults)
struct PerAppZenTests {
    private func arrange(_ rig: ReplayOrderingRig) -> (MenuBarMechanism, HidingPlan) {
        Defaults.set(true, forKey: .enableNativeAppHiding)
        Defaults.set(true, forKey: .zenClearsPerApp)
        let mechanism = rig.makeMechanism()
        var plan = HidingPlan.make(assignment: [rig.itemA: .hidden, rig.itemB: .visible], revealed: nil, perApp: true)
        plan.perAppZen = [rig.itemB, "com.apple.MenuBarAgent:com.apple.menuextra.wifi"]
        return (mechanism, plan)
    }

    @Test("Only a registered, usable Toggle Zen Mode shortcut replaces the escape icon")
    func escapeShortcut() {
        let key = KeyCombination(key: .h, modifiers: .command)
        let shortcut = Hotkey(action: .toggleZenMode, keyCombination: key)
        #expect(!MenuBarManager.canExitZen(using: nil))
        #expect(!MenuBarManager.canExitZen(using: shortcut))
        shortcut.isEnabledInApp = true
        #expect(MenuBarManager.canExitZen(using: shortcut))
        shortcut.setRecording(true)
        #expect(!MenuBarManager.canExitZen(using: shortcut))
        shortcut.setRecording(false)
        shortcut.keyCombination = nil
        #expect(!MenuBarManager.canExitZen(using: shortcut))
        let other = Hotkey(action: .toggleHiddenSection, keyCombination: key)
        other.isEnabledInApp = true
        #expect(!MenuBarManager.canExitZen(using: other))
    }

    @Test("A temporary assertion never switches off a Visible owner and releases on exit")
    func reversibleAssertion() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let (mechanism, plan) = arrange(rig)
        defer { mechanism.stopHiding() }
        guard case let .applied(applied) = await mechanism.apply(plan, presenting: []) else {
            Issue.record("The Per-app plan was not applied")
            return
        }
        #expect(applied.madeRoom == plan.perAppZen)
        #expect(applied.perAppZen.isEmpty)
        #expect(applied.hiddenApps == [rig.bundleA, rig.bundleB])
        #expect(applied.hiddenSystemTitles == ["com.apple.menuextra.wifi"])
        #expect(mechanism.perAppHidden == [rig.bundleA])
        #expect(try rig.switchValue(rig.bundleB) == true)
        #expect(try rig.switchValue(rig.bundleA) == false)
        #expect(mechanism.standard.isTemporaryZen)
        #expect(rig.assessment.isActive)
        let before = rig.assessment.activations
        await mechanism.menuBarAgentRestarted(retryAfter: [])
        #expect(rig.assessment.activations == before + 1)
        var end = plan
        end.perAppZen = []
        #expect(await mechanism.apply(end, presenting: []) == .applied(end.restricted(toApps: [rig.bundleA])))
        #expect(!rig.assessment.isActive)
        #expect(!mechanism.standard.isTemporaryZen)
        #expect(try rig.switchValue(rig.bundleB) == true)
        #expect(try rig.switchValue(rig.bundleA) == false)
    }

    @Test("Temporary hiding is local, explicit and cannot conceal a presentation or an unnamed system extra")
    func optInAndIdentity() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let (mechanism, initial) = arrange(rig)
        var plan = initial
        defer { mechanism.stopHiding() }
        let scoped = TestingWriteScope.scoped(plan, scope: [rig.bundleA, rig.bundleB], executableName: { _ in nil })
        #expect(scoped.perAppZen.isEmpty)
        Defaults.set(false, forKey: .zenClearsPerApp)
        _ = await mechanism.apply(plan, presenting: [])
        #expect(!rig.assessment.isActive)
        Defaults.set(true, forKey: .zenClearsPerApp)
        Defaults.set(false, forKey: .enableNativeAppHiding)
        _ = await mechanism.apply(plan, presenting: [])
        #expect(!rig.assessment.isActive)
        Defaults.set(true, forKey: .enableNativeAppHiding)
        plan.perAppZen = [
            rig.itemB, "com.apple.systemuiserver:Item-0", "com.apple.MenuBarAgent:InternalCaptureIndicator",
            "com.apple.controlcenter:Siri", ThawMenuBarIdentity.bundleIdentifier + ":Own",
        ]
        _ = await mechanism.apply(plan, presenting: [rig.bundleB])
        #expect(rig.assessment.activations == 0)
        #expect(try rig.switchValue(rig.bundleB) == true)
    }

    @Test("A failed or cancelled Zen layer does not undo an ordinary Per-app hide")
    func failureAndRevocation() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let (mechanism, plan) = arrange(rig)
        defer { mechanism.stopHiding() }
        rig.assessment.onActivate = { throw CancellationError() }
        let base = plan.restricted(toApps: [rig.bundleA])
        #expect(await mechanism.apply(plan, presenting: []) == .applied(base))
        #expect(!rig.assessment.isActive)
        rig.assessment.onActivate = { Defaults.set(false, forKey: .zenClearsPerApp) }
        #expect(await mechanism.apply(plan, presenting: []) == .applied(base))
        #expect(!rig.assessment.isActive)
        #expect(!mechanism.standard.isTemporaryZen)
        #expect(try rig.switchValue(rig.bundleB) == true)
        #expect(try rig.switchValue(rig.bundleA) == false)
    }

    @Test("Switching methods and standing down both invalidate Zen ownership")
    func methodChangeAndStandDown() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let (mechanism, plan) = arrange(rig)
        defer { mechanism.stopHiding() }
        _ = await mechanism.apply(plan, presenting: [])
        #expect(rig.assessment.isActive)
        mechanism.standDown(because: "Test conflict")
        #expect(!rig.assessment.isActive)
        #expect(!mechanism.standard.isTemporaryZen)
        mechanism.resume()
        _ = await mechanism.apply(plan, presenting: [])
        #expect(rig.assessment.isActive)
        #expect(await mechanism.setMode(.standard))
        #expect(!rig.assessment.isActive)
        #expect(!mechanism.standard.isTemporaryZen)
        #expect(try rig.switchValue(rig.bundleB) == true)
    }
}
