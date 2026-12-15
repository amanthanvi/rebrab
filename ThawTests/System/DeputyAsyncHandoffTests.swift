//
//  DeputyAsyncHandoffTests.swift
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

extension SettingsURIResponseSuites {
    /// Route-bound deputy re-validation across async handoffs (#399 Part 1) and
    /// lock-free / locked proxy-press authorization boundaries (wringer 01#9).
    @MainActor
    @Suite("Deputy async handoffs and proxy-press revocation", .scratchDefaults)
    struct DeputyAsyncHandoffTests {
        private let sender = SettingsURISender(
            bundleIdentifier: "com.example.launcher",
            teamIdentifier: nil,
            codeHash: "abc123"
        )
        private let callback = "callback=floe://thaw-response"

        private func admitDeputy(
            urlString: String,
            grants: SettingsURIDeputyGrants,
            builtIn: Bool = false
        ) throws -> DeputyAdmission? {
            let url = try #require(URL(string: urlString))
            let request = SettingsURIParser.parse(url)
            let routeAdmission = SettingsURIHandler.admit(
                forDispatch: request,
                identity: sender,
                builtInTrust: { _ in builtIn },
                deputyGrants: grants,
                askDeputy: { _, _ in true }
            )
            switch routeAdmission {
            case let .run(deputy):
                return deputy
            case .authorizedOnly, .stop:
                Issue.record("Expected route to be admitted")
                return nil
            }
        }

        // MARK: A confirmed Privacy edit revokes an admitted deputy at each boundary (#425)

        private func privacyRemoval(in feature: SettingsAppFeature) throws -> @MainActor () -> Void {
            let handle = try #require(feature.immediateRequests[ApprovalsSettingsLink.edit])
            let edit = ApprovalsSettingsLink.Edit.remove(bundleID: sender.bundleIdentifier)
            let payload = try #require(SettingsLinkPayload.encode(edit))
            return {
                // A Remove needs the row stored, a live registration, a live grant of its family, or its orphan pins (#416, #425); this one has none.
                Defaults.set([sender.bundleIdentifier], forKey: .settingsURIWhitelist)
                do {
                    let data = try handle(payload)
                    #expect(SettingsLinkPayload.decode(ApprovalsSettingsLink.Outcome.self, from: data) == .committed(.init(rows: [], isEnabled: SettingsURIHandler.isEnabled())))
                } catch {
                    Issue.record("Privacy removal failed: \(error)")
                }
            }
        }

        private func privacyRemoval(clearing grants: SettingsURIDeputyGrants) throws -> @MainActor () -> Void {
            let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
            return try privacyRemoval(in: ApprovalsSettingsLink.app(gate: gate, deputyGrants: grants))
        }

        @Test("A confirmed Privacy edit stops list-items at the inventory and response boundaries",
              arguments: [false, true], [false, true])
        func privacyCommitRevokesListItems(duringInventory: Bool, broadcast: Bool) async throws {
            let grants = SettingsURIDeputyGrants()
            let otherStore = SettingsURIDeputyGrants()
            otherStore.give(sender, .read)
            let response = broadcast ? "broadcast=true" : callback
            let urlString = "rebrab://list-items?\(response)&requestId=req-1"
            let deputy = try #require(try admitDeputy(urlString: urlString, grants: grants))
            let features = SettingsLinkFeatures.app(AppState(), deputyGrants: grants)
            let feature = try #require(features.first { $0.immediateRequests[ApprovalsSettingsLink.edit] != nil })
            let remove = try privacyRemoval(in: feature)
            #expect(deputy.isStillValid())
            if !duringInventory { remove() }

            let fake = FakeLauncherEnvironment()
            var environment = fake.environment
            let readItems = environment.items
            if duringInventory {
                environment.items = {
                    let items = readItems()
                    remove()
                    return items
                }
            }
            let url = try #require(URL(string: urlString))
            let request = try #require(LauncherURIRequest(url: url))
            let capture = URIDeliveryCapture()
            await capture.run {
                await SettingsURIHandler.handleLauncherRequest(
                    request,
                    sender: sender,
                    environment: environment,
                    deputy: deputy
                )
            }

            #expect(!deputy.isStillValid())
            #expect(otherStore.allows(sender, .read))
            #expect(fake.itemReads == (duringInventory ? 1 : 0))
            #expect(capture.openedURLs.isEmpty, "revoked deputy must never deliver a callback")
            #expect(capture.broadcasts.isEmpty, "revoked deputy must never broadcast")
        }

        @Test("A confirmed Privacy edit stops activate-item before submission or after the awaited operation",
              arguments: [false, true], [false, true])
        func privacyCommitRevokesActivation(atAwait: Bool, broadcast: Bool) async throws {
            let grants = SettingsURIDeputyGrants()
            let response = broadcast ? "broadcast=true" : callback
            let urlString = "rebrab://activate-item?item-id=com.example.secret:Item&\(response)"
            let deputy = try #require(try admitDeputy(urlString: urlString, grants: grants))
            let remove = try privacyRemoval(clearing: grants)
            let url = try #require(URL(string: urlString))
            let request = try #require(LauncherURIRequest(url: url))
            let fake = FakeLauncherEnvironment()
            let capture = URIDeliveryCapture()
            var environment = fake.environment
            var invocations = 0
            environment.activateItemWithDeputy = { _, carried in
                invocations += 1
                #expect(carried?.isStillValid() == true)
                await Task.yield()
                remove()
                return .completed(reactionObserved: true)
            }
            if !atAwait { remove() }
            await capture.run {
                await SettingsURIHandler.handleLauncherRequest(request, sender: sender, environment: environment, deputy: deputy)
            }
            #expect(invocations == (atAwait ? 1 : 0))
            #expect(fake.activatedIdentifiers.isEmpty)
            #expect(!deputy.isStillValid())
            #expect(capture.openedURLs.isEmpty)
            #expect(capture.broadcasts.isEmpty)
        }

        @Test("A Privacy edit during a reveal prompt stops activation and its response")
        func privacyCommitRevokesActivationDuringRevealPrompt() async throws {
            let grants = SettingsURIDeputyGrants()
            let urlString = "rebrab://activate-item?item-id=com.example.secret:Item&\(callback)&requestId=req-2"
            let deputy = try #require(try admitDeputy(urlString: urlString, grants: grants))
            let remove = try privacyRemoval(clearing: grants)

            let script = RevealLockScript()
            script.holdsDialog = true
            let clock = RevealLockClock()
            let defaults = try RevealLockFixture.defaults()
            let gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
            RevealLockFixture.assign(["com.example.secret:Item": .hidden], in: defaults)

            var pressCount = 0
            let fake = FakeLauncherEnvironment()
            var env = fake.environment
            env.activateItemWithDeputy = { identifier, admission in
                guard let admitted = await gate.admitItemPress(
                    identifier,
                    origin: .request,
                    isConcealed: true,
                    deputy: admission
                ) else {
                    return .activationFailed
                }
                guard admitted.authorization.isStillAuthorized else { return .activationFailed }
                pressCount += 1
                return .completed(reactionObserved: true)
            }

            let url = try #require(URL(string: urlString))
            let request = try #require(LauncherURIRequest(url: url))
            let capture = URIDeliveryCapture()

            let task = Task {
                await capture.run {
                    await SettingsURIHandler.handleLauncherRequest(
                        request,
                        sender: sender,
                        environment: env,
                        deputy: deputy
                    )
                }
            }

            let asked = await settingsLinkWait(timeout: .seconds(2)) { script.asked == 1 }
            #expect(asked)
            remove()
            // A slow fixture must finish even if it didn't reach the prompt in time.
            script.holdsDialog = false
            script.release(.granted)
            await task.value

            #expect(pressCount == 0, "revoked deputy must never press after RevealGate returns")
            #expect(capture.openedURLs.isEmpty, "revoked deputy must never deliver a callback")
            #expect(capture.broadcasts.isEmpty)
        }

        @Test("A Privacy edit before submission revokes a locked or lock-free proxy press", arguments: [false, true])
        func privacyCommitRevokesProxyPress(locked: Bool) async throws {
            let grants = SettingsURIDeputyGrants()
            let remove = try privacyRemoval(clearing: grants)
            let deputy = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let script = RevealLockScript()
            let defaults = try RevealLockFixture.defaults()
            let gate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: locked ? [.hidden] : [])
            let item = "com.solo:Item"
            RevealLockFixture.assign([item: .hidden], in: defaults)

            var reachedSubmission = false
            var submissions = 0
            let pressed = await AppDelegate.proxyPress(
                candidates: locked ? [item] : [], bundle: "com.solo", gate: gate, deputy: deputy
            ) { identifier, authorization in
                reachedSubmission = true
                #expect(identifier == (locked ? item : nil))
                #expect(authorization?.isStillAuthorized == true)
                remove()
                guard authorization?.isStillAuthorized == true else { return false }
                submissions += 1
                return true
            }
            #expect(reachedSubmission)
            #expect(script.asked == (locked ? 1 : 0))
            #expect(!pressed && submissions == 0)
        }

        // MARK: list-items deputy clear before read AND during inventory read (M10)

        @Test("list-items stops with zero callbacks when deputy clears before read or during inventory read")
        func launcherListItemsStopsWithNoCallbackAfterDeputyClear() async throws {
            let grants = SettingsURIDeputyGrants()
            let urlString = "rebrab://list-items?\(callback)&requestId=req-1"
            let deputy = try #require(try admitDeputy(urlString: urlString, grants: grants))
            #expect(deputy.isStillValid())

            // 1. Pre-inventory guard: deputy cleared before handleLauncherRequest starts.
            grants.clear(because: "test")
            #expect(!deputy.isStillValid())

            let fake = FakeLauncherEnvironment()
            fake.items = [
                LauncherURIPayload.Item(
                    id: "com.example.app:Item",
                    name: "Item",
                    section: "hidden",
                    bundleId: "com.example.app"
                ),
            ]
            let url = try #require(URL(string: urlString))
            let request = try #require(LauncherURIRequest(url: url))
            let capture = URIDeliveryCapture()
            await capture.run {
                await SettingsURIHandler.handleLauncherRequest(
                    request,
                    sender: sender,
                    environment: fake.environment,
                    deputy: deputy
                )
            }

            #expect(fake.itemReads == 0, "revoked deputy must never read inventory")
            #expect(capture.openedURLs.isEmpty, "revoked deputy must never deliver a callback")
            #expect(capture.broadcasts.isEmpty, "revoked deputy must never broadcast")

            // 2. Shared synchronous pre-delivery boundary (M10): pre-inventory guard passes,
            // deputy clears while inventory is being read, so delivery MUST be suppressed.
            let deputy2 = try #require(try admitDeputy(urlString: urlString, grants: grants))
            var midReadEnv = fake.environment
            var midReadCount = 0
            midReadEnv.items = {
                midReadCount += 1
                grants.clear(because: "test")
                return fake.items
            }
            let midReadCapture = URIDeliveryCapture()
            await midReadCapture.run {
                await SettingsURIHandler.handleLauncherRequest(
                    request,
                    sender: sender,
                    environment: midReadEnv,
                    deputy: deputy2
                )
            }
            #expect(midReadCount == 1, "inventory read ran before deputy cleared")
            #expect(midReadCapture.openedURLs.isEmpty, "shared delivery guard must suppress callback after mid-read revocation")
            #expect(midReadCapture.broadcasts.isEmpty, "shared delivery guard must suppress broadcast after mid-read revocation")
        }

        // MARK: activate-item deputy clear during RevealGate prompt (real activateItem -> clickConcealedItem path)

        @Test("activate-item stops with zero press, zero grant, and zero callback when deputy clears during RevealGate prompt")
        func launcherActivateItemStopsAfterRevealPromptWhenDeputyCleared() async throws {
            let grants = SettingsURIDeputyGrants()
            let secretID = "com.example.secret:Item"
            let urlString = "rebrab://activate-item?item-id=\(secretID)&\(callback)&requestId=req-2"
            let deputy = try #require(try admitDeputy(urlString: urlString, grants: grants))

            let script = RevealLockScript()
            script.holdsDialog = true
            let clock = RevealLockClock()
            let defaults = try RevealLockFixture.defaults()
            let gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
            RevealLockFixture.assign([secretID: .hidden], in: defaults)

            let appState = AppState()
            appState.itemManager.appState = appState
            appState.menuBarManager.revealGate = gate
            appState.menuBarManager.sectionController = RecordingSectionController()
            gate.attach(appState.menuBarManager)
            let secretItem = MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.example.secret"), title: "Item", windowID: 44, instanceIndex: 0),
                windowID: 44,
                ownerPID: 5100,
                sourcePID: 5100,
                bounds: CGRect(x: 900, y: 2, width: 24, height: 24),
                title: "Item",
                isOnScreen: true
            )
            appState.itemManager.itemCache[.hidden] = [secretItem]

            let pressCount = OSAllocatedUnfairLock(initialState: 0)
            let fake = FakeLauncherEnvironment()
            var env = fake.environment
            env.activateItemWithDeputy = { identifier, admission in
                await ConcealedPress.$ownOutcome.withValue({ _, _ in
                    pressCount.withLock { $0 += 1 }
                    return .delivered(reactionObserved: true)
                }) {
                    await appState.itemManager.activateItem(
                        withIdentifier: identifier,
                        on: 1,
                        deputy: admission,
                        hasAccessibilityPermission: true
                    )
                }
            }

            let url = try #require(URL(string: urlString))
            let request = try #require(LauncherURIRequest(url: url))
            let capture = URIDeliveryCapture()

            let task = Task {
                await capture.run {
                    await SettingsURIHandler.handleLauncherRequest(
                        request,
                        sender: sender,
                        environment: env,
                        deputy: deputy
                    )
                }
            }

            await RevealLockFixture.yield { script.asked == 1 }
            // Deputy grants cleared while Touch ID / password dialog is still up.
            grants.clear(because: "test")
            script.release(.granted)
            await task.value

            #expect(pressCount.withLock { $0 } == 0, "revoked deputy must never press after RevealGate returns")
            #expect(!gate.isOpenedItem(SectionLayoutRecord.key(secretID)), "revoked deputy must not mint an item grant")
            #expect(capture.openedURLs.isEmpty, "revoked deputy must never deliver a callback")
            #expect(capture.broadcasts.isEmpty)
        }

        // MARK: proxy-press locked, lock-free, and built-in sender (M9, Sol 2)

        @Test("Lock-free and locked proxy-press stop on deputy clear during Touch ID, lock turned on, screen lock, and relock/re-unlock; built-in stays exempt from deputy only")
        func proxyPressLockedAndLockFreeRespectDeputyClearAndLockOn() async throws {
            let script = RevealLockScript()
            let clock = RevealLockClock()
            let defaults = try RevealLockFixture.defaults()
            let gate = RevealLockFixture.gate(script, clock, defaults, locking: [])

            // 1. Lock-free proxy-press stopped by deputy clear before press commit.
            let grants = SettingsURIDeputyGrants()
            let deputy = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            var lockFreePressed = 0
            let clearedResult = await AppDelegate.proxyPress(
                candidates: [],
                bundle: "com.solo",
                gate: gate,
                deputy: deputy
            ) { identifier, auth in
                #expect(identifier == nil)
                guard let auth else { return false }
                grants.clear(because: "test")
                guard auth.isStillAuthorized else { return false }
                lockFreePressed += 1
                return true
            }
            #expect(!clearedResult)
            #expect(lockFreePressed == 0)

            // 2. Lock-free proxy-press stopped when a reveal lock switch turns on before commit.
            let deputy2 = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let lockOnResult = await AppDelegate.proxyPress(
                candidates: [],
                bundle: "com.solo",
                gate: gate,
                deputy: deputy2
            ) { _, auth in
                guard let auth else { return false }
                gate.settings.setLocks(true, .hidden)
                gate.syncCommitState()
                #expect(auth.refusalReason() == .authorizationRevoked)
                guard auth.isStillAuthorized else { return false }
                lockFreePressed += 1
                return true
            }
            #expect(!lockOnResult)
            #expect(lockFreePressed == 0)

            // 3. Screen lock (relockAndHide) stops lock-free proxy-press.
            let freshGate = RevealLockFixture.gate(script, clock, try RevealLockFixture.defaults(), locking: [])
            let deputy3 = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let screenLockResult = await AppDelegate.proxyPress(
                candidates: [],
                bundle: "com.solo",
                gate: freshGate,
                deputy: deputy3
            ) { _, auth in
                guard let auth else { return false }
                freshGate.relockAndHide()
                #expect(auth.refusalReason() == .authorizationRevoked)
                return auth.isStillAuthorized
            }
            #expect(!screenLockResult)

            // 4. Built-in sender receives nil deputy (exempt from deputy epoch) while still obeying reveal locks.
            let builtInDeputy = try admitDeputy(
                urlString: "rebrab://proxy-press?bundle=com.solo",
                grants: grants,
                builtIn: true
            )
            #expect(builtInDeputy == nil)
            let builtInGate = RevealLockFixture.gate(script, clock, try RevealLockFixture.defaults(), locking: [])
            let builtInAllowed = await AppDelegate.proxyPress(
                candidates: [],
                bundle: "com.solo",
                gate: builtInGate,
                deputy: builtInDeputy
            ) { _, auth in
                grants.clear(because: "test")
                // Exempt from deputy clear:
                #expect(auth?.isStillAuthorized == true)
                // Still stopped if a reveal lock turns on:
                builtInGate.settings.setLocks(true, .hidden)
                builtInGate.syncCommitState()
                #expect(auth?.refusalReason() == .authorizationRevoked)
                return auth?.isStillAuthorized ?? false
            }
            #expect(!builtInAllowed)

            // 5. Locked proxy-press (Sol 2): deputy cleared DURING Touch ID prompt -> NO grant minted and NO press.
            let lockedDefaults = try RevealLockFixture.defaults()
            let lockedScript = RevealLockScript()
            lockedScript.holdsDialog = true
            let lockedGate = RevealLockFixture.gate(lockedScript, clock, lockedDefaults, locking: [.hidden])
            let soloID = "com.solo:Item"
            RevealLockFixture.assign([soloID: .hidden], in: lockedDefaults)
            let lockedDeputy = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let grantIDBefore = lockedGate.nextGrantID
            var lockedPresses = 0
            let lockedTask = Task {
                await AppDelegate.proxyPress(
                    candidates: [soloID],
                    bundle: "com.solo",
                    gate: lockedGate,
                    deputy: lockedDeputy
                ) { _, _ in
                    lockedPresses += 1
                    return true
                }
            }
            await RevealLockFixture.yield { lockedScript.asked == 1 }
            grants.clear(because: "test")
            lockedScript.release(.granted)
            #expect(!(await lockedTask.value))
            #expect(lockedPresses == 0)
            #expect(lockedGate.nextGrantID == grantIDBefore, "revoked deputy during Touch ID must never mint any grant ID (M10b)")
            #expect(!lockedGate.isOpenedItem(SectionLayoutRecord.key(soloID)), "deputy revocation during Touch ID must not mint a usable item grant")

            // 6. Locked proxy-press (Sol 2, Opus S4 M9): drive production AppDelegate.dispatchAdmittedProxyPress directly.
            //    (a) Section relock + re-unlock before dispatch executes cannot re-bind to a replacement section grant.
            let rebindDefaults = try RevealLockFixture.defaults()
            let rebindScript = RevealLockScript()
            let rebindGate = RevealLockFixture.gate(rebindScript, clock, rebindDefaults, locking: [.hidden])
            RevealLockFixture.assign([soloID: .hidden], in: rebindDefaults)
            #expect(await rebindGate.unlocking([.hidden], origin: .request))
            let rebindDeputy = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let rebindAppState = AppState()
            rebindAppState.itemManager.appState = rebindAppState
            rebindAppState.menuBarManager.revealGate = rebindGate
            rebindAppState.menuBarManager.sectionController = RecordingSectionController()
            rebindGate.attach(rebindAppState.menuBarManager)
            let soloItem = MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.solo"), title: "Item", windowID: 88, instanceIndex: 0),
                windowID: 88,
                ownerPID: 5200,
                sourcePID: 5200,
                bounds: CGRect(x: 900, y: 2, width: 24, height: 24),
                title: "Item",
                isOnScreen: true
            )
            rebindAppState.itemManager.itemCache[.hidden] = [soloItem]
            let ownPressCalls = OSAllocatedUnfairLock(initialState: 0)
            let rebindPressed = await ConcealedPress.$ownOutcome.withValue({ _, _ in
                ownPressCalls.withLock { $0 += 1 }
                return .delivered(reactionObserved: true)
            }) {
                await AppDelegate.proxyPressWithGrant(
                    candidates: [soloID],
                    bundle: "com.solo",
                    gate: rebindGate,
                    deputy: rebindDeputy
                ) { identifier, authorization, mintedGrantID in
                    // Section relocks and re-unlocks under a brand-new section grant #2 before dispatch runs.
                    rebindGate.relock()
                    #expect(await rebindGate.unlocking([.hidden], origin: .request))
                    return await AppDelegate.dispatchAdmittedProxyPress(
                        identifier: identifier,
                        pid: 5200,
                        authorization: authorization,
                        mintedItemGrantID: mintedGrantID,
                        deputy: rebindDeputy,
                        state: rebindAppState
                    )
                }
            }
            #expect(!rebindPressed, "production dispatchAdmittedProxyPress must refuse revoked authorization instead of re-binding")
            #expect(ownPressCalls.withLock { $0 } == 0)

            //    (b) PID mismatch in production dispatchAdmittedProxyPress refuses press and ends minted item grant.
            let pidDefaults = try RevealLockFixture.defaults()
            let pidScript = RevealLockScript()
            let pidGate = RevealLockFixture.gate(pidScript, clock, pidDefaults, locking: [.hidden])
            RevealLockFixture.assign([soloID: .hidden], in: pidDefaults)
            let pidDeputy = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let pidAppState = AppState()
            pidAppState.itemManager.appState = pidAppState
            pidAppState.menuBarManager.revealGate = pidGate
            pidAppState.menuBarManager.sectionController = RecordingSectionController()
            pidGate.attach(pidAppState.menuBarManager)
            pidAppState.itemManager.itemCache[.hidden] = [soloItem]
            let pidMismatchPressed = await ConcealedPress.$ownOutcome.withValue({ _, _ in
                ownPressCalls.withLock { $0 += 1 }
                return .delivered(reactionObserved: true)
            }) {
                await AppDelegate.proxyPressWithGrant(
                    candidates: [soloID],
                    bundle: "com.solo",
                    gate: pidGate,
                    deputy: pidDeputy
                ) { identifier, authorization, mintedGrantID in
                    await AppDelegate.dispatchAdmittedProxyPress(
                        identifier: identifier,
                        pid: 9999, // Does not match soloItem's PID 5200.
                        authorization: authorization,
                        mintedItemGrantID: mintedGrantID,
                        deputy: pidDeputy,
                        state: pidAppState
                    )
                }
            }
            #expect(!pidMismatchPressed, "production dispatchAdmittedProxyPress must refuse mismatched PID")
            #expect(ownPressCalls.withLock { $0 } == 0)
            #expect(!pidGate.isOpenedItem(SectionLayoutRecord.key(soloID)), "PID mismatch must end its minted item grant")

            //    (c) Production dispatchAdmittedProxyPress forwards exact authorization & grant ID without re-admitting.
            //        Drive BOTH display lookups from one controlled fixture (Blocking 8) and assert the exact in-place sink ran.
            let controlledDisplay: CGDirectDisplayID = 77
            let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
            let fwdDefaults = try RevealLockFixture.defaults()
            let fwdScript = RevealLockScript()
            let fwdGate = RevealLockFixture.gate(fwdScript, clock, fwdDefaults, locking: [.hidden])
            RevealLockFixture.assign([soloID: .hidden], in: fwdDefaults)
            let fwdDeputy = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let fwdAppState = AppState()
            fwdAppState.itemManager.appState = fwdAppState
            fwdAppState.menuBarManager.revealGate = fwdGate
            fwdAppState.menuBarManager.sectionController = RecordingSectionController()
            fwdGate.attach(fwdAppState.menuBarManager)
            fwdAppState.itemManager.itemCache[.hidden] = [soloItem]
            var admittedScope: PressAuthorization.Scope?
            let dispatchedScope = OSAllocatedUnfairLock<PressAuthorization.Scope?>(initialState: nil)
            let ownSinkCalls = OSAllocatedUnfairLock(initialState: 0)
            let forwardedPressed = await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in }) {
                    await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ _, _ in }) {
                        await ConcealedPress.$activeMenuBarDisplayID.withValue({ controlledDisplay }) {
                            await ConcealedPress.$activationDisplay.withValue({ controlledDisplay }) {
                                await ConcealedPress.$ownerMenuWindowIDs.withValue({ _ in [] }) {
                                    await ConcealedPress.$checkAnyMenuOpen.withValue({ false }) {
                                        await ConcealedPress.$waitForDrawn.withValue({ _ in true }) {
                                            await ConcealedPress.$ownOutcome.withValue({ _, passedAuth in
                                                ownSinkCalls.withLock { $0 += 1 }
                                                dispatchedScope.withLock { $0 = passedAuth.scope }
                                                return .delivered(reactionObserved: true)
                                            }) {
                                                await AppDelegate.proxyPressWithGrant(
                                                    candidates: [soloID],
                                                    bundle: "com.solo",
                                                    gate: fwdGate,
                                                    deputy: fwdDeputy
                                                ) { identifier, authorization, mintedGrantID in
                                                    admittedScope = authorization?.scope
                                                    return await AppDelegate.dispatchAdmittedProxyPress(
                                                        identifier: identifier,
                                                        pid: 5200,
                                                        authorization: authorization,
                                                        mintedItemGrantID: mintedGrantID,
                                                        deputy: fwdDeputy,
                                                        state: fwdAppState
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            #expect(ownSinkCalls.withLock { $0 } == 1, "controlled active display must route directly to the in-place press sink (M9b)")
            #expect(forwardedPressed)
            #expect(fwdScript.asked == 1, "dispatchAdmittedProxyPress must not re-ask Touch ID")
            #expect(admittedScope != nil && dispatchedScope.withLock { $0 } == admittedScope, "dispatchAdmittedProxyPress must forward exact authorization without re-admitting")

            //    (d) No-display and missing-manager early returns never leave an unadopted grant alive (Sol B1).
            //    Each arm keeps its script: the gate holds it weakly (`RevealLockScript.evaluator`), and a released script
            //    refuses every prompt, so the press would stop at admission, before the early return the arm checks.
            let noDisplayDefaults = try RevealLockFixture.defaults()
            let noDisplayScript = RevealLockScript()
            let noDisplayGate = RevealLockFixture.gate(noDisplayScript, clock, noDisplayDefaults, locking: [.hidden])
            RevealLockFixture.assign([soloID: .hidden], in: noDisplayDefaults)
            let noDisplayState = AppState()
            noDisplayState.itemManager.appState = noDisplayState
            noDisplayState.menuBarManager.revealGate = noDisplayGate
            noDisplayState.menuBarManager.sectionController = RecordingSectionController()
            noDisplayGate.attach(noDisplayState.menuBarManager)
            noDisplayState.itemManager.itemCache[.hidden] = [soloItem]
            let noDisplayDeputy = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let noDisplayMinted = OSAllocatedUnfairLock<UInt64?>(initialState: nil)
            let noDisplayPressed = await ConcealedPress.$activationDisplay.withValue({ nil }) {
                await AppDelegate.proxyPressWithGrant(
                    candidates: [soloID],
                    bundle: "com.solo",
                    gate: noDisplayGate,
                    deputy: noDisplayDeputy
                ) { identifier, authorization, mintedGrantID in
                    noDisplayMinted.withLock { $0 = mintedGrantID }
                    return await AppDelegate.dispatchAdmittedProxyPress(
                        identifier: identifier,
                        pid: 5200,
                        authorization: authorization,
                        mintedItemGrantID: mintedGrantID,
                        deputy: noDisplayDeputy,
                        state: noDisplayState
                    )
                }
            }
            #expect(noDisplayScript.asked == 1, "the no-display arm is admitted after one prompt")
            #expect(noDisplayMinted.withLock { $0 } != nil, "and its press carries the item grant the early return must end")
            #expect(!noDisplayPressed, "no-display return must fail activation")
            #expect(!noDisplayGate.isOpenedItem(SectionLayoutRecord.key(soloID)), "no-display return must end its minted item grant")

            let missingMgrDefaults = try RevealLockFixture.defaults()
            let missingMgrScript = RevealLockScript()
            let missingMgrGate = RevealLockFixture.gate(missingMgrScript, clock, missingMgrDefaults, locking: [.hidden])
            RevealLockFixture.assign([soloID: .hidden], in: missingMgrDefaults)
            let missingMgrState = AppState()
            // Deliberately leave itemManager.appState == nil to hit clickConcealedItem's missing-manager return, which
            // comes before the defer that would end the grant.
            missingMgrState.menuBarManager.revealGate = missingMgrGate
            missingMgrState.itemManager.itemCache[.hidden] = [soloItem]
            let missingMgrDeputy = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let missingMgrMinted = OSAllocatedUnfairLock<UInt64?>(initialState: nil)
            let missingMgrPressed = await ConcealedPress.$activationDisplay.withValue({ 1 }) {
                await AppDelegate.proxyPressWithGrant(
                    candidates: [soloID],
                    bundle: "com.solo",
                    gate: missingMgrGate,
                    deputy: missingMgrDeputy
                ) { identifier, authorization, mintedGrantID in
                    missingMgrMinted.withLock { $0 = mintedGrantID }
                    return await AppDelegate.dispatchAdmittedProxyPress(
                        identifier: identifier,
                        pid: 5200,
                        authorization: authorization,
                        mintedItemGrantID: mintedGrantID,
                        deputy: missingMgrDeputy,
                        state: missingMgrState
                    )
                }
            }
            #expect(missingMgrScript.asked == 1, "the missing-manager arm is admitted after one prompt")
            #expect(missingMgrMinted.withLock { $0 } != nil, "and its press carries the item grant only the proxy's cleanup ends")
            #expect(!missingMgrPressed, "missing-manager early return must fail activation")
            #expect(!missingMgrGate.isOpenedItem(SectionLayoutRecord.key(soloID)), "missing-manager early return must end its minted item grant")

            //    (e) Production isProxyPressTargetConcealed closure (Should-fix 2) and concealed-after-admission Zen binding.
            let zenDefaults = try RevealLockFixture.defaults()
            let zenGate = RevealLockFixture.gate(RevealLockScript(), clock, zenDefaults, locking: [.alwaysHidden])
            let visibleSolo = MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.solo"), title: "Item", windowID: 88, instanceIndex: 0),
                windowID: 88,
                ownerPID: 5200,
                sourcePID: 5200,
                bounds: CGRect(x: 900, y: 2, width: 24, height: 24),
                title: "Item",
                isOnScreen: true
            )
            let zenState = AppState()
            zenState.itemManager.appState = zenState
            zenState.menuBarManager.revealGate = zenGate
            let zenController = RecordingSectionController()
            zenState.menuBarManager.sectionController = zenController
            zenGate.attach(zenState.menuBarManager)
            zenState.itemManager.itemCache[.hidden] = [visibleSolo]
            zenController.itemSections[visibleSolo.uniqueIdentifier] = .hidden

            // Production closure returns true for Hidden, false for drawn non-folded Visible, true for folded/notShown/missing.
            #expect(AppDelegate.isProxyPressTargetConcealed(soloID, state: zenState))
            zenController.itemSections[visibleSolo.uniqueIdentifier] = .visible
            zenState.itemManager.itemCache[.hidden] = []
            zenState.itemManager.itemCache[.visible] = [visibleSolo]
            #expect(!AppDelegate.isProxyPressTargetConcealed(soloID, state: zenState))
            zenState.itemManager.itemsNotShownOnBarTags = [visibleSolo.tag]
            #expect(AppDelegate.isProxyPressTargetConcealed(soloID, state: zenState))
            zenState.itemManager.itemsNotShownOnBarTags = []
            ConcealedPress.$folded.withValue([visibleSolo.canonicalIdentifier]) {
                #expect(AppDelegate.isProxyPressTargetConcealed(soloID, state: zenState))
            }
            #expect(AppDelegate.isProxyPressTargetConcealed("com.missing:Absent", state: zenState))

            // Unlocked-app concealed candidate using production isProxyPressTargetConcealed captures Zen count.
            zenController.itemSections[visibleSolo.uniqueIdentifier] = .hidden
            zenState.itemManager.itemCache[.visible] = []
            zenState.itemManager.itemCache[.hidden] = [visibleSolo]
            RevealLockFixture.assign(["com.locked:A": .alwaysHidden, soloID: .hidden], in: zenDefaults)
            let zenDeputy = try #require(try admitDeputy(urlString: "rebrab://proxy-press?bundle=com.solo", grants: grants))
            let zenAdmitted = await zenGate.admitProxyItemPress(
                candidates: [soloID],
                bundle: "com.solo",
                deputy: zenDeputy,
                isConcealed: { AppDelegate.isProxyPressTargetConcealed($0, state: zenState) }
            )
            #expect(zenAdmitted?.authorization.capturedZenStarts == zenGate.zenStarts)
            zenGate.noteZenStarted()
            #expect(zenAdmitted?.authorization.refusalReason() == .zenStarted)

            // Simplification 3 (Sol S2): candidate admitted while Visible ALWAYS captures zenStarts at admission,
            // so Zen starting BEFORE clickConcealedItem runs immediately refuses it even if concealment changes!
            zenController.itemSections[visibleSolo.uniqueIdentifier] = .visible
            zenState.itemManager.itemCache[.hidden] = []
            zenState.itemManager.itemCache[.visible] = [visibleSolo]
            let visAdmitted = try #require(await zenGate.admitProxyItemPress(
                candidates: [soloID],
                bundle: "com.solo",
                deputy: zenDeputy,
                isConcealed: { AppDelegate.isProxyPressTargetConcealed($0, state: zenState) }
            ))
            #expect(visAdmitted.authorization.capturedZenStarts == zenGate.zenStarts)
            // Zen starts AND item becomes concealed BEFORE clickConcealedItem even starts!
            zenGate.noteZenStarted()
            zenController.itemSections[visibleSolo.uniqueIdentifier] = .hidden
            zenState.itemManager.itemCache[.visible] = []
            zenState.itemManager.itemCache[.hidden] = [visibleSolo]
            let becameConcealedPresses = OSAllocatedUnfairLock(initialState: 0)
            let becameConcealedOutcome = await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in }) {
                    await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ _, _ in }) {
                        await ConcealedPress.$activeMenuBarDisplayID.withValue({ controlledDisplay }) {
                            await ConcealedPress.$ownerMenuWindowIDs.withValue({ _ in [] }) {
                                await ConcealedPress.$ownOutcome.withValue({ _, _ in
                                    becameConcealedPresses.withLock { $0 += 1 }
                                    return .delivered(reactionObserved: true)
                                }) {
                                    await zenState.itemManager.clickConcealedItem(
                                        item: visibleSolo,
                                        with: .left,
                                        on: controlledDisplay,
                                        authorization: visAdmitted.authorization,
                                        mintedItemGrantID: visAdmitted.mintedItemGrantID,
                                        deputy: zenDeputy,
                                        trigger: .external
                                    )
                                }
                            }
                        }
                    }
                }
            }
            #expect(becameConcealedOutcome == .activationFailed)
            #expect(becameConcealedPresses.withLock { $0 } == 0)
        }
    }
}
