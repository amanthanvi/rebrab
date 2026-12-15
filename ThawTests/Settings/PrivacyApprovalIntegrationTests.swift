//
//  PrivacyApprovalIntegrationTests.swift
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

/// #425's approval edits against the seams its neighbours landed: the settings link's drain (#421, T03), the refused
/// child's fallback (#410, T13) and the deputy's press and delivery boundaries (#424 and #444, T15).
@MainActor
@Suite("Privacy approval edits with the settings link's drain and refused-child fallback", .serialized, .scratchDefaults)
struct PrivacyApprovalLinkIntegrationTests {
    private typealias Link = ApprovalsSettingsLink
    private let sender = SettingsURISender(bundleIdentifier: "com.example.approved", teamIdentifier: nil, codeHash: "abc123")
    private let child = FakeSettingsChild()
    private let grants = SettingsURIDeputyGrants()
    private let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
    private let calls = Calls()

    @MainActor
    private final class Calls {
        var reloads = 0
        var quits = 0
        var processEnds = 0
        var asyncRequests = 0
        var openedInApp = [String]()
        var pagesChanged = [String]()
    }

    /// A host whose app side registers the real Privacy requests on `grants`, beside one ordinary async request.
    private func host(drainTimeout: Duration = .seconds(2)) -> SettingsProcessHost {
        let calls = calls
        let child = child
        let privacy = Link.app(gate: gate, deputyGrants: grants)
        let other = SettingsAppFeature(
            requests: ["proof.async": { _ in
                calls.asyncRequests += 1
                return Data()
            }],
            processEnded: { calls.processEnds += 1 }
        )
        let side = SettingsProcessHost.AppSide(
            reloadSettings: { calls.reloads += 1 },
            openInApp: { calls.openedInApp.append($0) },
            pageChanged: { calls.pagesChanged.append($0) },
            quit: { calls.quits += 1 },
            features: [privacy, other]
        )
        return SettingsProcessHost(
            app: side,
            isEnabled: { true },
            launch: { try child.launch(arguments: $0, onEnd: $1) },
            childArguments: [],
            drainTimeout: drainTimeout
        )
    }

    private func seedApproval() {
        SettingsURIHandler.addToWhitelist(bundleId: sender.bundleIdentifier, teamIdentifier: "TEAMA00001")
        grants.give(sender, .read)
        grants.give(sender, .press)
    }

    /// Nothing was edited: the row, both kept yeses and the issuing store's epoch are as seeded.
    private func expectApprovalUntouched(_ comment: Comment) {
        #expect(SettingsURIHandler.getWhitelist() == [sender.bundleIdentifier], comment)
        #expect(grants.epoch == 0, comment)
        #expect(grants.allows(sender, .read) && grants.allows(sender, .press), comment)
    }

    private func removal() throws -> Data {
        try #require(SettingsLinkPayload.encode(Link.Edit.remove(bundleID: sender.bundleIdentifier)))
    }

    private var childGotReply: Bool {
        child.receivedMessages.contains {
            if case .reply = $0 { return true }
            return false
        }
    }

    @Test("A reload hides only its own main-thread defaults writes: another thread's write during it still reaches the other end")
    func reloadSuppressesOnlyItsOwnWrites() async throws {
        let toPeer = Pipe()
        let fromPeer = Pipe()
        var notices = 0
        let tested = SettingsLinkEndpoint(input: fromPeer.fileHandleForReading, output: toPeer.fileHandleForWriting) { _ in }
        let peer = SettingsLinkEndpoint(input: toPeer.fileHandleForReading, output: fromPeer.fileHandleForWriting) {
            if $0 == .settingsChanged { notices += 1 }
        }
        defer {
            tested.close()
            peer.close()
        }

        // The reload's own write, on the main thread: no notice (the debounce is 200 ms).
        tested.reloading { NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(notices == 0, "the reload's own write must not echo")

        // A write another thread makes while the reload runs is told.
        // `async` and a wait, not `sync`: a sync block may run on the calling thread, which here is the main one.
        tested.reloading {
            let posted = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
                posted.signal()
            }
            posted.wait()
        }
        #expect(await settingsLinkWait(timeout: .seconds(5)) { notices >= 1 }, "another thread's write during a reload is still told")
    }

    @Test("T03: a retiring link delivers its buffered Quit and settings notice and runs no approval edit or other request")
    func retirementDrainsQuitWithoutRunningRequests() async throws {
        seedApproval()
        let host = host()
        #expect(host.show(pane: "Privacy", simpleMode: false))
        let launched = try #require(child.launches.first)

        // The process ends before its last input, so the link drains to EOF as a retiring endpoint (#421).
        launched.onEnd(0)
        await mainActorQueueDrained()
        #expect(!host.isLinked)

        let snapshot = try #require(SettingsLinkPayload.encode(Link.SnapshotRequest()))
        launched.end.send(.request(id: UUID(), name: Link.edit, payload: try removal()))
        launched.end.send(.request(id: UUID(), name: Link.snapshot, payload: snapshot))
        launched.end.send(.request(id: UUID(), name: "proof.async", payload: Data()))
        launched.end.send(.settingsChanged)
        launched.end.send(.quit)
        try launched.fromChild.fileHandleForWriting.close()

        #expect(await settingsLinkWait { calls.processEnds == 1 })
        await mainActorQueueDrained()
        #expect(calls.quits == 1, "the buffered Quit still reaches the app")
        #expect(calls.reloads == 2, "the buffered settings notice reloads, then the end reads everything again")
        expectApprovalUntouched("a buffered approval edit never runs on a retiring link")
        #expect(calls.asyncRequests == 0, "a buffered async request never runs on a retiring link")
        #expect(!childGotReply, "neither request lane answers a retiring link")
    }

    @Test("T13: a refused child opens Privacy in the app, a stale message neither edits nor stops that, and only a fresh in-app Remove revokes")
    func privacyFallbackCommitsOnlyFromTheApp() async throws {
        seedApproval()
        let host = host(drainTimeout: .milliseconds(500))
        #expect(host.show(pane: "Privacy", simpleMode: false)) // generation 1
        let retired = try #require(host.link)
        child.isRunning = false
        #expect(host.show(pane: "Privacy", simpleMode: false)) // generation 2 starts once 1 has drained
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })
        child.isRunning = true

        // Generation 1's endpoint is stale now: its edit and its page notice must do nothing (#410's live-link check).
        host.receive(.request(id: UUID(), name: Link.edit, payload: try removal()), from: retired, generation: 1)
        host.receive(.pageChanged(pane: "Privacy"), from: retired, generation: 1)
        #expect(calls.pagesChanged.isEmpty)
        expectApprovalUntouched("a stale endpoint's edit writes nothing")

        // Generation 2 is refused before its first message (exit 77): Privacy opens in the app, and opening writes nothing.
        child.isRunning = false
        child.launches[1].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == ["Privacy"] }, "the stale notice must not stand in for generation 2's")
        #expect(!host.show(pane: "Privacy", simpleMode: false), "the refusal latches, so Settings stays in the app")
        #expect(child.launches.count == 2)
        expectApprovalUntouched("the refused child and the fallback opening write nothing")
        #expect(!childGotReply)

        // A detached pane without a remote can't be mistaken for the app: it stays unavailable and writes nothing.
        let detached = PrivacySettings(isDetached: true, remote: { nil }, gate: gate, deputyGrants: grants)
        detached.approvalEdits.paneDidAppear()
        detached.approvalEdits.sessionDidStart()
        #expect(await settingsLinkWait { detached.approvalEdits.unavailable })
        detached.removeFromWhitelist(bundleId: sender.bundleIdentifier)
        expectApprovalUntouched("a detached pane without a remote never edits locally")

        // The app's own pane commits a fresh Remove through the issuing store.
        let inApp = PrivacySettings(isDetached: false, remote: { nil }, gate: gate, deputyGrants: grants)
        inApp.removeFromWhitelist(bundleId: sender.bundleIdentifier)
        #expect(SettingsURIHandler.getWhitelist().isEmpty)
        #expect(grants.epoch == 1)
        #expect(!grants.allows(sender, .read) && !grants.allows(sender, .press))
    }
}

extension SettingsURIResponseSuites {
    /// T15: a Privacy edit committed through the app's registered request, at the boundaries #424 and #444 left.
    @MainActor
    @Suite("Privacy approval edits at the deputy's press and delivery boundaries", .scratchDefaults)
    struct PrivacyApprovalDeputyIntegrationTests {
        private func admitDeputy(_ urlString: String, sender: SettingsURISender, grants: SettingsURIDeputyGrants) throws -> DeputyAdmission? {
            let request = SettingsURIParser.parse(try #require(URL(string: urlString)))
            let admission = SettingsURIHandler.admit(
                forDispatch: request,
                identity: sender,
                builtInTrust: { _ in false },
                deputyGrants: grants,
                askDeputy: { _, _ in true }
            )
            guard case let .run(deputy) = admission else {
                Issue.record("Expected the route to be admitted")
                return nil
            }
            return deputy
        }

        /// The Remove the app's real Privacy registration answers, bound to `grants`.
        private func privacyRemoval(of bundleID: String, clearing grants: SettingsURIDeputyGrants) throws -> @MainActor () -> Void {
            let features = SettingsLinkFeatures.app(AppState(), deputyGrants: grants)
            let handle = try #require(features.lazy.compactMap { $0.immediateRequests[ApprovalsSettingsLink.edit] }.first)
            let payload = try #require(SettingsLinkPayload.encode(ApprovalsSettingsLink.Edit.remove(bundleID: bundleID)))
            return {
                // A Remove needs the row stored, a live registration, a live grant of its family, or its orphan pins (#416, #425); this one has none.
                Defaults.set([bundleID], forKey: .settingsURIWhitelist)
                do {
                    let reply = try handle(payload)
                    #expect(SettingsLinkPayload.decode(ApprovalsSettingsLink.Outcome.self, from: reply) == .committed(.init(rows: [], isEnabled: SettingsURIHandler.isEnabled())))
                } catch {
                    Issue.record("The Privacy removal failed: \(error)")
                }
            }
        }

        @Test("T15: the live locked proxy closure carries the exact admitted authorization, which a Privacy edit revokes",
              arguments: [false, true])
        func liveLockedProxyClosureKeepsItsExactAuthorization(revokes: Bool) async throws {
            let sender = SettingsURISender(bundleIdentifier: "com.example.launcher", teamIdentifier: nil, codeHash: "abc123")
            let grants = SettingsURIDeputyGrants()
            let remove = try privacyRemoval(of: sender.bundleIdentifier, clearing: grants)
            let itemID = "com.solo:Item"
            let script = RevealLockScript()
            let defaults = try RevealLockFixture.defaults()
            let gate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.hidden])
            RevealLockFixture.assign([itemID: .hidden], in: defaults)
            let deputy = try #require(try admitDeputy("rebrab://proxy-press?bundle=com.solo", sender: sender, grants: grants))
            let state = AppState()
            state.itemManager.appState = state
            state.menuBarManager.revealGate = gate
            state.menuBarManager.sectionController = RecordingSectionController()
            gate.attach(state.menuBarManager)
            state.itemManager.itemCache[.hidden] = [MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.solo"), title: "Item", windowID: 88, instanceIndex: 0),
                windowID: 88,
                ownerPID: 5200,
                sourcePID: 5200,
                bounds: CGRect(x: 900, y: 2, width: 24, height: 24),
                title: "Item",
                isOnScreen: true
            )]

            var admitted: PressAuthorization?
            let submitted = OSAllocatedUnfairLock<[PressAuthorization]>(initialState: [])
            // The closure handleProxyPressRequest passes, run as is after the edit.
            let live = AppDelegate.proxyPressDispatch(pid: 5200, deputy: deputy, state: state)
            let pressed = await withControlledPress(submitted: submitted) {
                await AppDelegate.proxyPressWithGrant(
                    candidates: [itemID],
                    bundle: "com.solo",
                    gate: gate,
                    deputy: deputy
                ) { identifier, authorization, mintedGrantID in
                    admitted = authorization
                    if revokes { remove() }
                    return await live(identifier, authorization, mintedGrantID)
                }
            }

            #expect(script.asked == 1, "the locked press asks once and dispatch never asks again")
            let carried = try #require(admitted)
            #expect(carried.deputy?.admittedEpoch == deputy.admittedEpoch, "the admitted authorization is bound to the deputy")
            let sunk = submitted.withLock { $0 }
            if revokes {
                #expect(carried.refusalReason() == .deputyRevoked)
                #expect(!pressed && sunk.isEmpty, "a revoked authorization reaches no submission")
                #expect(!gate.isOpenedItem(SectionLayoutRecord.key(itemID)), "the refused dispatch ends its minted grant")
            } else {
                #expect(pressed)
                let reached = try #require(sunk.first)
                #expect(sunk.count == 1)
                #expect(reached.gate === carried.gate && reached.scope == carried.scope)
                #expect(reached.capturedSecurityGeneration == carried.capturedSecurityGeneration)
                #expect(reached.capturedZenStarts == carried.capturedZenStarts)
                #expect(reached.deputy?.admittedEpoch == deputy.admittedEpoch, "the submission keeps the deputy it was admitted with")
            }
        }

        @Test("T15: activation's shared delivery check follows its last await, so an edit at the post-press Zen check sends nothing",
              arguments: [false, true])
        func activationDeliveryRechecksAfterItsOuterAwait(revokes: Bool) async throws {
            // Admitted for an ordinary launcher; the answer goes to the capture's sender, which can take a callback.
            let launcher = SettingsURISender(bundleIdentifier: "com.example.launcher", teamIdentifier: nil, codeHash: "abc123")
            let sender = URIDeliveryCapture.testSender
            let grants = SettingsURIDeputyGrants()
            let remove = try privacyRemoval(of: launcher.bundleIdentifier, clearing: grants)
            let urlString = "rebrab://activate-item?item-id=com.example.secret:Item&callback=floe://thaw-response&requestId=req-t15"
            let deputy = try #require(try admitDeputy(urlString, sender: launcher, grants: grants))
            let url = try #require(URL(string: urlString))
            let request = try #require(LauncherURIRequest(url: url))
            let fake = FakeLauncherEnvironment()
            var environment = fake.environment
            var presses = 0
            var zenChecks = 0
            environment.activateItemWithDeputy = { _, carried in
                #expect(carried?.isStillValid() == true)
                await Task.yield()
                presses += 1
                return .activationFailed
            }
            // #444 checks Zen before the press and again after a failed one; the second check is the last step before delivery.
            environment.zenRefuses = { _ in
                zenChecks += 1
                if zenChecks == 2, revokes { remove() }
                return false
            }
            let capture = URIDeliveryCapture()
            await capture.run {
                await SettingsURIHandler.handleLauncherRequest(request, sender: sender, environment: environment, deputy: deputy)
            }

            #expect(presses == 1 && zenChecks == 2)
            #expect(deputy.isStillValid() == !revokes)
            #expect(capture.broadcasts.isEmpty)
            if revokes {
                #expect(capture.openedURLs.isEmpty, "a deputy revoked after the outer await gets no response")
            } else {
                #expect(capture.openedURLs.count == 1, "without the edit the same request is answered")
                #expect(try capture.callbackResponse()["requestId"] as? String == "req-t15")
            }
        }

        /// Runs body with the in-place press sink recording each authorization it is handed and no real event posted.
        private func withControlledPress<T>(
            submitted: OSAllocatedUnfairLock<[PressAuthorization]>,
            _ body: () async -> T
        ) async -> T {
            let display: CGDirectDisplayID = 77
            let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
            return await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in }) {
                    await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ _, _ in }) {
                        await ConcealedPress.$activeMenuBarDisplayID.withValue({ display }) {
                            await ConcealedPress.$activationDisplay.withValue({ display }) {
                                await ConcealedPress.$ownerMenuWindowIDs.withValue({ _ in [] }) {
                                    await ConcealedPress.$checkAnyMenuOpen.withValue({ false }) {
                                        await ConcealedPress.$waitForDrawn.withValue({ _ in true }) {
                                            await ConcealedPress.$ownOutcome.withValue({ _, authorization in
                                                submitted.withLock { $0.append(authorization) }
                                                return .delivered(reactionObserved: true)
                                            }, operation: body)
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
}
