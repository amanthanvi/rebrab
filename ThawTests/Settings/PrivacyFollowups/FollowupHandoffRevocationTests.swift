//
//  FollowupHandoffRevocationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@preconcurrency import CoreGraphics
import Foundation
import MenuBarModel
import os.lock
import Testing
@testable import Thaw

/// A16: turning the switch off and End Menu Bar Access Now, sent through the app's registered Privacy request, end an
/// admitted deputy at each of K's handoff guards, with the guards before it still satisfied (#414, #415, #399).
@MainActor
@Suite("Off and End revoke each admitted deputy handoff (A16)", .serialized, .scratchDefaults)
struct FollowupHandoffRevocationTests {
    typealias Link = ApprovalsSettingsLink

    private let sender = SettingsURISender(bundleIdentifier: "com.example.launcher", teamIdentifier: nil, codeHash: "abc123")
    private let callback = "callback=floe://thaw-response"

    private func admit(_ urlString: String, grants: SettingsURIDeputyGrants) throws -> DeputyAdmission? {
        let request = SettingsURIParser.parse(try #require(URL(string: urlString)))
        guard case let .run(deputy) = SettingsURIHandler.admit(
            forDispatch: request, identity: sender, builtInTrust: { _ in false }, deputyGrants: grants, askDeputy: { _, _ in true }
        ) else {
            Issue.record("expected the route to be admitted")
            return nil
        }
        return deputy
    }

    /// Off or End, through the app feature the app registers for its settings process.
    private func action(_ edit: Link.Edit, grants: SettingsURIDeputyGrants) throws -> @MainActor () -> Void {
        let feature = try #require(SettingsLinkFeatures.app(AppState(), deputyGrants: grants).first {
            $0.immediateRequests[Link.edit] != nil
        })
        let handle = try #require(feature.immediateRequests[Link.edit])
        let payload = try #require(SettingsLinkPayload.encode(edit))
        return {
            do {
                let data = try handle(payload)
                #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: data) != .unconfirmed)
            } catch {
                Issue.record("the Privacy action failed: \(error)")
            }
        }
    }

    private nonisolated static let edits: [Link.Edit] = [.setSwitch(on: false), .endAccess]

    @Test("Off or End stops list-items at the inventory read or before delivery", arguments: edits, [false, true])
    func followupActionsRevokeListItems(_ edit: Link.Edit, duringInventory: Bool) async throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let grants = SettingsURIDeputyGrants()
        let urlString = "rebrab://list-items?\(callback)&requestId=req-1"
        let deputy = try #require(try admit(urlString, grants: grants))
        let revoke = try action(edit, grants: grants)
        if !duringInventory { revoke() }
        let fake = FakeLauncherEnvironment()
        var environment = fake.environment
        let readItems = environment.items
        if duringInventory {
            environment.items = {
                let items = readItems()
                revoke()
                return items
            }
        }
        let url = try #require(URL(string: urlString))
        let request = try #require(LauncherURIRequest(url: url))
        let capture = URIDeliveryCapture()
        await capture.run {
            await SettingsURIHandler.handleLauncherRequest(request, sender: sender, environment: environment, deputy: deputy)
        }
        #expect(!deputy.isStillValid())
        #expect(fake.itemReads == (duringInventory ? 1 : 0))
        #expect(capture.openedURLs.isEmpty && capture.broadcasts.isEmpty)
    }

    @Test("Off or End stops activate-item before it starts, or after the awaited activation before its callback",
          arguments: edits, [false, true])
    func followupActionsRevokeActivation(_ edit: Link.Edit, atAwait: Bool) async throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let grants = SettingsURIDeputyGrants()
        let urlString = "rebrab://activate-item?item-id=com.example.secret:Item&\(callback)"
        let deputy = try #require(try admit(urlString, grants: grants))
        let revoke = try action(edit, grants: grants)
        let fake = FakeLauncherEnvironment()
        var environment = fake.environment
        var invocations = 0
        environment.activateItemWithDeputy = { _, carried in
            invocations += 1
            #expect(carried?.isStillValid() == true, "the guards before the effect were satisfied")
            await Task.yield()
            revoke()
            return .completed(reactionObserved: true)
        }
        if !atAwait { revoke() }
        let url = try #require(URL(string: urlString))
        let request = try #require(LauncherURIRequest(url: url))
        let capture = URIDeliveryCapture()
        await capture.run {
            await SettingsURIHandler.handleLauncherRequest(request, sender: sender, environment: environment, deputy: deputy)
        }
        #expect(invocations == (atAwait ? 1 : 0))
        #expect(!deputy.isStillValid())
        #expect(capture.openedURLs.isEmpty && capture.broadcasts.isEmpty)
    }

    @Test("Off or End at submission stops a locked or lock-free proxy press", arguments: edits, [false, true])
    func followupActionsRevokeProxyPress(_ edit: Link.Edit, locked: Bool) async throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let grants = SettingsURIDeputyGrants()
        let revoke = try action(edit, grants: grants)
        let deputy = try #require(try admit("rebrab://proxy-press?bundle=com.solo", grants: grants))
        let script = RevealLockScript()
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: locked ? [.hidden] : [])
        let item = "com.solo:Item"
        RevealLockFixture.assign([item: .hidden], in: defaults)
        var submissions = 0
        var reached = false
        let pressed = await AppDelegate.proxyPress(
            candidates: locked ? [item] : [], bundle: "com.solo", gate: gate, deputy: deputy
        ) { _, authorization in
            reached = true
            #expect(authorization?.isStillAuthorized == true)
            revoke()
            guard authorization?.isStillAuthorized == true else { return false }
            submissions += 1
            return true
        }
        #expect(reached)
        #expect(!pressed && submissions == 0)
    }

    @Test("Off or End before an activation's concealed click asks no Touch ID, presses nothing and mints no grant",
          arguments: edits)
    func followupActionsStopTheClickBeforeTouchID(_ edit: Link.Edit) async throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let grants = SettingsURIDeputyGrants()
        let secretID = "com.example.secret:Item"
        let deputy = try #require(try admit("rebrab://activate-item?item-id=\(secretID)&\(callback)", grants: grants))
        let revoke = try action(edit, grants: grants)
        let script = RevealLockScript()
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.hidden])
        RevealLockFixture.assign([secretID: .hidden], in: defaults)
        let appState = AppState()
        appState.itemManager.appState = appState
        appState.menuBarManager.revealGate = gate
        appState.menuBarManager.sectionController = RecordingSectionController()
        gate.attach(appState.menuBarManager)
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.secret"), title: "Item", windowID: 44, instanceIndex: 0),
            windowID: 44, ownerPID: 5100, sourcePID: 5100, bounds: CGRect(x: 900, y: 2, width: 24, height: 24),
            title: "Item", isOnScreen: true
        )
        appState.itemManager.itemCache[.hidden] = [item]
        let before = gate.nextGrantID
        let presses = OSAllocatedUnfairLock(initialState: 0)
        revoke()
        _ = await ConcealedPress.$ownOutcome.withValue({ _, _ in
            presses.withLock { $0 += 1 }
            return .delivered(reactionObserved: true)
        }) {
            await appState.itemManager.activateItem(withIdentifier: secretID, on: 1, deputy: deputy, hasAccessibilityPermission: true)
        }
        #expect(script.asked == 0, "refused before Touch ID")
        #expect(presses.withLock { $0 } == 0)
        #expect(gate.nextGrantID == before)
    }

    @Test("Off or End before a locked proxy press's unlock, or while Touch ID is up, presses nothing and mints no grant",
          arguments: edits, [false, true])
    func followupActionsStopTheLockedPressAtTheUnlock(_ edit: Link.Edit, duringUnlock: Bool) async throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let grants = SettingsURIDeputyGrants()
        let revoke = try action(edit, grants: grants)
        let deputy = try #require(try admit("rebrab://proxy-press?bundle=com.solo", grants: grants))
        let script = RevealLockScript()
        script.holdsDialog = duringUnlock
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.hidden])
        let item = "com.solo:Item"
        RevealLockFixture.assign([item: .hidden], in: defaults)
        let before = gate.nextGrantID
        var submissions = 0
        if !duringUnlock { revoke() }
        let task = Task {
            await AppDelegate.proxyPress(candidates: [item], bundle: "com.solo", gate: gate, deputy: deputy) { _, _ in
                submissions += 1
                return true
            }
        }
        if duringUnlock {
            await RevealLockFixture.yield { script.asked == 1 }
            revoke()
            script.release(.granted)
        }
        #expect(!(await task.value) && submissions == 0)
        #expect(script.asked == (duringUnlock ? 1 : 0), "an action before the unlock means no Touch ID at all")
        #expect(gate.nextGrantID == before)
        #expect(!gate.isOpenedItem(SectionLayoutRecord.key(item)))
    }
}
