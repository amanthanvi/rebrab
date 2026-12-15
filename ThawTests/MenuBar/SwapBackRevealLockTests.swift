//
//  SwapBackRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Observation
import Synchronization
import Testing
@testable import Thaw

/// Wringer 01#8 (MB-SEC-056): per-operation swap authorization, own-hide prepare handoff with relock-revision
/// isolation, final pre-write checks on traded/unrecorded/forward paths and post-position-table scope boundary,
/// behavioral synchronous pre-write boundary across all six links (and structural no-await check), staged prepare moves
/// with pending-edit ownership across refusals and stopped swaps, count-free data-level late swap feedback screening,
/// dynamic SwapWriteScope refusal screening on relock and membership commits, deterministic two-press queue wiring, and
/// recovery exemption.
@MainActor
@Suite("Swap back reveal lock", .serialized, .scratchDefaults, .barReadable, .timeLimit(.minutes(10)))
struct SwapBackRevealLockTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    private func makeGate(locking sections: [MenuBarSectionName] = [.hidden]) -> RevealGate {
        RevealLockFixture.gate(script, clock, defaults, locking: sections)
    }

    private func swappedMemory(unknownGrab: Bool = false) -> SwapMemory {
        var memory = SwapMemory(
            sectionsBefore: ["a": "visible", "w": "hidden"],
            sectionsSwapped: ["a": "hidden", "w": "visible"],
            orderBefore: ["visible": ["a"], "hidden": ["w"]]
        )
        memory.phase = .swapped
        memory.unknownGrab = unknownGrab
        memory.landedOrder = unknownGrab ? ["w"] : nil
        return memory
    }

    private func settle(_ controller: SwapController) async {
        for _ in 0 ..< 400 where controller.isBusy {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(20))
    }

    private struct StaticBarReader: BarReading {
        let snapshotValue: MenuBarSnapshot
        func snapshot() throws -> MenuBarSnapshot { snapshotValue }
        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { snapshotValue }
    }

    @MainActor
    private final class NoopHider: SectionHiding {
        var unavailableReason: String?
        var isPerApp = false
        var perAppHidden: Set<String> = []
        var perAppUntracked: Set<String> = []
        var perAppChangedExternally: Set<String> = []

        func userWantsHidden(_: Set<String>) {}

        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
            .applied(plan)
        }
    }

    private func makeStore(
        table: [String: Double],
        snapshot: MenuBarSnapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [])
    ) -> (MechanismPositionStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwapBackRevealLockTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")),
            reader: StaticBarReader(snapshotValue: snapshot),
            requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), directory)
    }

    @Test("Swap Back stops before prepare when Hidden relocks during editsSettled, leaving SwapMemory untouched")
    func swapBackStopsBeforePrepareWhenRelockedDuringEditsSettled() async throws {
        let gate = makeGate()
        let auth = try #require(await gate.authorizeSwap())
        #expect(gate.allowsSwapCommit(auth))

        let memory = swappedMemory()
        memory.save()
        let controller = SwapController()
        controller.isSwapped = true

        let editPending = FixtureState(true)
        var prepareCalls = 0
        var commitCalls = 0
        var shown: [String] = []
        let layout = SwapLayout(
            sectionMap: ["a": "hidden", "w": "visible"],
            order: ["visible": ["w"], "hidden": ["a"]]
        )

        let env = SwapEnvironment(
            revealLockAllows: { gate.allowsSwapCommit(auth) },
            layout: { layout },
            canHide: { _ in true },
            layoutApplying: { false },
            layoutEditPending: { editPending.value },
            barReadable: { true },
            drawn: { _ in [:] },
            drawnOrder: { ["w"] },
            name: { $0 },
            membershipSettled: {},
            enterLane: { { } },
            prepare: {
                prepareCalls += 1
                return ["a"]
            },
            commit: { _ in
                commitCalls += 1
                return { work in Task { @MainActor in await work() } }
            },
            verifyCommitted: { _ in true },
            applyArrivingOrder: { _ in .done },
            show: { _, text in shown.append(text) }
        )

        #expect(controller.toggle(env))
        try? await Task.sleep(for: .milliseconds(25))
        gate.relockAndHide()
        editPending.value = false
        await settle(controller)

        #expect(prepareCalls == 0, "commitBack must refuse at its first check before calling prepare()")
        #expect(commitCalls == 0, "commitBack must not commit after relock")
        #expect(controller.isSwapped, "isSwapped stays true when Swap Back is refused")
        #expect(SwapMemory.load() == memory, "SwapMemory stays untouched for a later retry")
        #expect(shown.contains(SwapController.hiddenLockedText))
    }

    @Test("Swap Back stops after keptByUnreadGrab for both traded and unrecorded branches without reading layout or mutating SwapMemory", arguments: [true, false])
    func swapBackStopsAfterUnreadGrabForTradedAndUnrecordedBranches(hasMemory: Bool) async throws {
        let gate = makeGate()
        let auth = try #require(await gate.authorizeSwap())
        #expect(gate.allowsSwapCommit(auth))

        let savedMemory: SwapMemory?
        if hasMemory {
            let memory = swappedMemory(unknownGrab: true)
            memory.save()
            savedMemory = memory
        } else {
            SwapMemory.clear()
            savedMemory = nil
        }

        let controller = SwapController()
        controller.isSwapped = true

        var layoutCalls = 0
        var prepareCalls = 0
        var drawnOrderCalls = 0
        var commitCalls = 0
        var shown: [String] = []
        let layout = SwapLayout(
            sectionMap: ["a": "hidden", "w": "visible"],
            order: ["visible": ["w"], "hidden": ["a"]]
        )

        let env = SwapEnvironment(
            revealLockAllows: { gate.allowsSwapCommit(auth) },
            layout: {
                layoutCalls += 1
                return layout
            },
            canHide: { _ in true },
            layoutApplying: { false },
            layoutEditPending: { false },
            barReadable: { true },
            drawn: { _ in [:] },
            drawnOrder: {
                drawnOrderCalls += 1
                gate.relockAndHide()
                return ["w"]
            },
            name: { $0 },
            membershipSettled: {},
            enterLane: { { } },
            prepare: {
                prepareCalls += 1
                if !hasMemory {
                    gate.relockAndHide()
                }
                return []
            },
            commit: { _ in
                commitCalls += 1
                return { work in Task { @MainActor in await work() } }
            },
            verifyCommitted: { _ in true },
            applyArrivingOrder: { _ in .done },
            show: { _, text in shown.append(text) }
        )

        #expect(controller.toggle(env))
        await settle(controller)

        #expect(prepareCalls == 1, "first check passed and prepare ran before the late relock")
        if hasMemory {
            #expect(drawnOrderCalls == 1, "traded branch reached keptByUnreadGrab before relock")
        }
        #expect(layoutCalls == 1, "post-unread-grab check stops before commitBack's second layout read")
        #expect(commitCalls == 0, "second check must stop both .traded and .unrecorded commits")
        #expect(controller.isSwapped, "isSwapped remains true on late refusal")
        #expect(SwapMemory.load() == savedMemory, "SwapMemory is not updated to .swappingBack on refusal")
        #expect(shown.contains(SwapController.hiddenLockedText))
    }

    @Test("Final pre-write check stops Swap Back when the second layout read advances past the deadline on both traded and unrecorded branches", arguments: [true, false])
    func finalPreWriteCheckStopsSwapBackWhenSecondLayoutReadExpiresDeadline(hasMemory: Bool) async throws {
        let gate = makeGate()
        let auth = try #require(await gate.authorizeSwap())
        #expect(gate.allowsSwapCommit(auth))

        let savedMemory: SwapMemory?
        if hasMemory {
            let memory = swappedMemory(unknownGrab: false)
            memory.save()
            savedMemory = memory
        } else {
            SwapMemory.clear()
            savedMemory = nil
        }

        let controller = SwapController()
        controller.isSwapped = true

        var layoutCalls = 0
        var commitCalls = 0
        var restoredMoved: [Set<String>] = []
        var shown: [String] = []
        let layout = SwapLayout(
            sectionMap: ["a": "hidden", "w": "visible"],
            order: ["visible": ["w"], "hidden": ["a"]]
        )

        let env = SwapEnvironment(
            revealLockAllows: { gate.allowsSwapCommit(auth) },
            layout: {
                layoutCalls += 1
                if layoutCalls == 2 {
                    self.clock.advance(RevealGate.longestUnlock)
                }
                return layout
            },
            canHide: { _ in true },
            layoutApplying: { false },
            layoutEditPending: { false },
            barReadable: { true },
            drawn: { _ in [:] },
            drawnOrder: { ["w"] },
            name: { $0 },
            membershipSettled: {},
            enterLane: { { } },
            prepare: { ["a"] },
            restorePrepared: { moved, _ in restoredMoved.append(moved) },
            commit: { _ in
                commitCalls += 1
                return { work in Task { @MainActor in await work() } }
            },
            verifyCommitted: { _ in true },
            applyArrivingOrder: { _ in .done },
            show: { _, text in shown.append(text) }
        )

        #expect(controller.toggle(env))
        await settle(controller)

        #expect(layoutCalls == 2, "reached commitBack's second layout read before expiring")
        #expect(commitCalls == 0, "final pre-write check stops commit after layout read expired the token")
        #expect(controller.isSwapped, "isSwapped stays true when final pre-write check refuses")
        #expect(SwapMemory.load() == savedMemory, "SwapMemory stays untouched when final pre-write check refuses")
        #expect(restoredMoved == [["a"]], "staged prepare() edit is restored on refusal")
        #expect(shown.contains(SwapController.hiddenLockedText))
    }

    @Test("Final pre-write check stops forward commitSwap when deadline expires during prepare or inside the live position-table scope read")
    func finalPreWriteCheckStopsForwardCommitSwapBeforeWrite() async throws {
        let gate = makeGate()
        let auth = try #require(await gate.authorizeSwap())
        #expect(gate.allowsSwapCommit(auth))

        SwapMemory.clear()
        let controller = SwapController()
        controller.isSwapped = false

        var prepareCalls = 0
        var commitCalls = 0
        var restoredMoved: [Set<String>] = []
        var shown: [String] = []
        let layout = SwapLayout(
            sectionMap: ["a": "visible", "w": "hidden"],
            order: ["visible": ["a"], "hidden": ["w"]]
        )

        let env = SwapEnvironment(
            revealLockAllows: { gate.allowsSwapCommit(auth) },
            layout: { layout },
            canHide: { _ in true },
            layoutApplying: { false },
            layoutEditPending: { false },
            barReadable: { true },
            drawn: { _ in ["a": .inline] },
            drawnOrder: { ["a"] },
            name: { $0 },
            membershipSettled: {},
            enterLane: { { } },
            prepare: {
                prepareCalls += 1
                self.clock.advance(RevealGate.longestUnlock)
                return ["a"]
            },
            restorePrepared: { moved, _ in restoredMoved.append(moved) },
            commit: { _ in
                commitCalls += 1
                return { work in Task { @MainActor in await work() } }
            },
            verifyCommitted: { _ in true },
            applyArrivingOrder: { _ in .done },
            show: { _, text in shown.append(text) }
        )

        #expect(controller.toggle(env))
        await settle(controller)

        #expect(prepareCalls == 1, "reached prepare() before deadline expired")
        #expect(commitCalls == 0, "final pre-write check stops forward commitSwap before applying membership")
        #expect(!controller.isSwapped, "isSwapped stays false when forward swap refuses")
        #expect(SwapMemory.load() == nil, "forward SwapMemory is never saved when final pre-write check refuses")
        #expect(restoredMoved == [["a"]], "staged prepare() edit is restored on forward refusal")
        #expect(shown.contains(SwapController.hiddenLockedText))

        // Live SwapEnvironment.commitAuthorized: token is STILL LIVE on entry, and the clock advances
        // inside profileEdit's real position-table scope read (Opus S1, Sol S4 / M-scope).
        let appState = AppState()
        let sectionController = RecordingSectionController(order: [.visible: ["a"], .hidden: ["w"]])
        appState.menuBarManager.sectionController = sectionController
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)

        let freshAuth = try #require(await gate.authorizeSwap())
        let liveEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, authorization: freshAuth)
        #expect(liveEnv.revealLockAllows(), "entry check passes before profileEdit reads the position table")
        var scopeReadRan = false
        var persisted = false
        let liveRun = ProfileEdit.$afterPositionScopeRead.withValue({
            scopeReadRan = true
            self.clock.advance(RevealGate.longestUnlock)
        }) {
            liveEnv.commitIfAuthorized(
                SwapLayout(sectionMap: ["a": "hidden", "w": "visible"], order: ["visible": ["w"], "hidden": ["a"]]),
                persistBeforeApply: { persisted = true }
            )
        }
        #expect(scopeReadRan, "position-table scope read ran before the final check")
        #expect(liveRun == nil, "final check sits after profileEdit and refuses a token expired during the scope read")
        #expect(!persisted, "persistBeforeApply must not run when live commitAuthorized refuses")
        #expect(sectionController.sectionItemOrder[.visible] == ["a"], "section controller stays unchanged on refusal")
    }

    @Test("No suspension point (await or deferred Task) exists between the final authorization check and controller membership publication across all routes")
    func finalAuthorizationCheckHasNoSuspensionBeforeMembershipWrite() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let backSource = try String(contentsOf: root.appending(path: "Thaw/MenuBar/SwapController+Back.swift"), encoding: .utf8)
        let swapSource = try String(contentsOf: root.appending(path: "Thaw/MenuBar/SwapController.swift"), encoding: .utf8)
        let envSource = try String(contentsOf: root.appending(path: "Thaw/MenuBar/SwapEnvironment.swift"), encoding: .utf8)
        let liveSource = try String(contentsOf: root.appending(path: "Thaw/MenuBar/SwapEnvironment+Live.swift"), encoding: .utf8)
        let profileSource = try String(contentsOf: root.appending(path: "Thaw/MenuBar/Control/MenuBarItemManager+ProfileApply.swift"), encoding: .utf8)
        let controllerSource = try String(contentsOf: root.appending(path: "Thaw/MenuBar/Control/RebrabSectionController.swift"), encoding: .utf8)

        func slice(_ source: String, from start: String, to end: String) throws -> String {
            let startRange = try #require(source.range(of: start))
            let tail = source[startRange.lowerBound...]
            let endRange = try #require(tail.range(of: end))
            return String(tail[..<endRange.lowerBound])
        }

        /// Verifies the function starting at `start` has no `async` effect between its balanced parameter `)` and
        /// top-level `->` / `{` (ignoring closure types inside parameter/return signatures), and no `\bawait\b` in body.
        func assertSyncFunction(_ source: String, from start: String, to end: String) throws -> String {
            let chunk = try slice(source, from: start, to: end)
            let openParen = try #require(chunk.firstIndex(of: "("))
            var depth = 0
            var index = openParen
            var paramClose: String.Index?
            while index < chunk.endIndex {
                let ch = chunk[index]
                if ch == "(" {
                    depth += 1
                } else if ch == ")" {
                    depth -= 1
                    if depth == 0 {
                        paramClose = index
                        break
                    }
                }
                index = chunk.index(after: index)
            }
            let close = try #require(paramClose)
            let afterParams = chunk[chunk.index(after: close)...]
            let bodyOpen = try #require(afterParams.firstIndex(of: "{"))
            let headerTail = afterParams[..<bodyOpen]
            let effectsEnd = headerTail.range(of: "->")?.lowerBound ?? headerTail.endIndex
            let effects = String(headerTail[..<effectsEnd])
            #expect(effects.range(of: #"\basync\b"#, options: .regularExpression) == nil, "\(start) must not be async (effects: \(effects))")
            let body = String(afterParams[bodyOpen...])
            #expect(body.range(of: #"\bawait\b"#, options: .regularExpression) == nil, "\(start) body must not contain await")
            return chunk
        }

        // 1. Swap Back (.traded and .unrecorded).
        let commitBackLayout = try assertSyncFunction(backSource, from: "private func commitBackLayout(", to: "/// Whether a layout apply started")
        #expect(commitBackLayout.contains("env.commitIfAuthorized(traded)"))
        #expect(commitBackLayout.contains("env.commitIfAuthorized(nextLayout"))

        // 2. Forward swap final boundary (entire post-await commit tail: mayCommit -> prepare -> commitIfAuthorized).
        let forwardCommitTail = try slice(swapSource, from: "guard mayCommit(env) else { return nil }", to: "/// Whether a commit may go ahead now")
        #expect(forwardCommitTail.contains("env.commitIfAuthorized(swapped"))
        #expect(forwardCommitTail.range(of: #"\bawait\b"#, options: .regularExpression) == nil, "forward commitSwap final boundary must not suspend")

        // 3. Shared dispatch wrapper (SwapEnvironment.commitIfAuthorized).
        let envDispatch = try assertSyncFunction(envSource, from: "func commitIfAuthorized(", to: "\n}")
        #expect(envDispatch.contains("commitAuthorized("))

        // 4. Live closure (LiveSession.commitAuthorized — closure return type has () async -> Void, function itself is sync).
        let liveCommit = try assertSyncFunction(liveSource, from: "func commitAuthorized(", to: "/// The live system the swap reads")
        #expect(liveCommit.contains("commitProfileEditIfAllowed("))

        /// Every start and publication anchor occurs exactly once in its file, so a later duplicate can't silently move a slice.
        func expectOnce(_ anchor: String, in source: String, _ file: String) {
            #expect(source.components(separatedBy: anchor).count == 2, "\(anchor) must occur exactly once in \(file)")
        }

        // 5. Profile-apply scope-read -> guard -> write ordering (and no deferred Task/DispatchQueue/RunLoop after guard).
        //    A swap's write (#412) goes through commitProfileLayout(correctingSpacers: false) on the real controller and
        //    applyProfileLayout on any other; both must follow the final check.
        expectOnce("func commitProfileEditIfAllowed(", in: profileSource, "MenuBarItemManager+ProfileApply.swift")
        let profileGuard = try assertSyncFunction(profileSource, from: "func commitProfileEditIfAllowed(", to: "/// What a profile switch may write")
        let scopePos = try #require(profileGuard.range(of: "profileEdit(")?.lowerBound)
        let checkPos = try #require(profileGuard.range(of: "guard beforeApply()")?.lowerBound)
        let writePos = try #require(profileGuard.range(of: "controller.commitProfileLayout(")?.lowerBound)
        let fallbackWritePos = try #require(profileGuard.range(of: "controller.applyProfileLayout(")?.lowerBound)
        #expect(scopePos < checkPos && checkPos < writePos, "order must be: position-table scope read -> final check -> membership write")
        #expect(scopePos < checkPos && checkPos < fallbackWritePos, "order must be: position-table scope read -> final check -> fallback membership write")
        let afterGuard = try slice(profileGuard, from: "guard beforeApply()", to: "return edit")
        #expect(afterGuard.contains("controller.commitProfileLayout(") && afterGuard.contains("controller.applyProfileLayout("), "both writes must sit between the final check and return")
        #expect(afterGuard.range(of: #"\b(Task|DispatchQueue|RunLoop)\b|\.async\b|perform\("#, options: .regularExpression) == nil, "commitProfileEditIfAllowed must not defer membership write after beforeApply()")

        // 6. Real section controller membership publication (applyProfileLayout -> commitProfileLayout -> commit ->
        //    record = resolved.record). #412 moved both profile entry points to RebrabSectionController+SpacerAssignments.swift.
        let assignmentsSource = try String(contentsOf: root.appending(path: "Thaw/MenuBar/Control/RebrabSectionController+SpacerAssignments.swift"), encoding: .utf8)
        for anchor in ["func applyProfileLayout(", "@discardableResult\n    func commitProfileLayout(", "func resolveSpacers("] {
            expectOnce(anchor, in: assignmentsSource, "RebrabSectionController+SpacerAssignments.swift")
        }
        for anchor in ["func commit(\n", "record = resolved.record", "func resetAssignment(to assignment:"] {
            expectOnce(anchor, in: controllerSource, "RebrabSectionController.swift")
        }
        let deferral = #"\b(Task|DispatchQueue|RunLoop)\b|\.async\b"#
        let applyProfile = try assertSyncFunction(assignmentsSource, from: "func applyProfileLayout(", to: "@discardableResult\n    func commitProfileLayout(")
        #expect(applyProfile.range(of: deferral, options: .regularExpression) == nil, "applyProfileLayout must not defer commit")
        #expect(applyProfile.contains("commitProfileLayout("), "applyProfileLayout must reach commit through commitProfileLayout")
        let commitProfile = try assertSyncFunction(assignmentsSource, from: "func commitProfileLayout(", to: "func resolveSpacers(")
        #expect(commitProfile.range(of: deferral, options: .regularExpression) == nil, "commitProfileLayout must not defer commit")
        #expect(commitProfile.contains("commit("))

        let controllerCommit = try assertSyncFunction(controllerSource, from: "func commit(\n", to: "func resetAssignment(to assignment:")
        let beforeRecordAssign = try slice(controllerCommit, from: "func commit(\n", to: "record = resolved.record")
        #expect(beforeRecordAssign.range(of: deferral, options: .regularExpression) == nil, "commit must assign record = resolved.record synchronously before any deferral")
    }

    @Test("Final authorization check publishes membership synchronously before return and before enqueued Task or DispatchQueue.main.async relocks across all six links")
    func finalAuthorizationCheckWritesSynchronouslyBeforeEnqueuedRelocksOnAllSixLinks() async throws {
        enum RelockEnqueue: CaseIterable {
            case mainActorTask
            case mainDispatchAsync
        }

        for enqueue in RelockEnqueue.allCases {
            func enqueueRelock(_ gate: RevealGate, flag: @escaping @MainActor () -> Void) {
                switch enqueue {
                case .mainActorTask:
                    Task { @MainActor in
                        flag()
                        gate.relockAndHide()
                    }
                case .mainDispatchAsync:
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            flag()
                            gate.relockAndHide()
                        }
                    }
                }
            }

            func makeLiveRig(initialOrder: [String: [String]]) -> (AppState, RevealGate, RebrabSectionController) {
                let appState = AppState()
                let gate = makeGate(locking: [.hidden])
                // Seed the starting membership through the saved record so setup does not exercise the write under test.
                SectionLayoutRecord(savedOrder: initialOrder).save(to: defaults)
                let controller = RebrabSectionController(
                    context: nil,
                    hider: NoopHider(),
                    defaults: defaults,
                    ownBundleIDs: []
                )
                appState.menuBarManager.sectionController = controller
                appState.menuBarManager.revealGate = gate
                appState.itemManager.appState = appState
                gate.attach(appState.menuBarManager)
                return (appState, gate, controller)
            }

            // Link 1 (.traded Swap Back) & Link 2 (.unrecorded Swap Back and forward commitSwap).
            for route in ["traded", "unrecorded", "forward"] {
                let isForward = route == "forward"
                let startMap = isForward
                    ? ["com.example.a:A": "visible", "com.example.w:W": "hidden"]
                    : ["com.example.a:A": "hidden", "com.example.w:W": "visible"]
                let startOrder = isForward
                    ? ["visible": ["com.example.a:A"], "hidden": ["com.example.w:W"]]
                    : ["visible": ["com.example.w:W"], "hidden": ["com.example.a:A"]]
                let expectedASection: MenuBarSectionName = isForward ? .hidden : .visible
                let (appState, gate, controller) = makeLiveRig(initialOrder: startOrder)

                if route == "traded" {
                    var memory = SwapMemory(
                        sectionsBefore: ["com.example.a:A": "visible", "com.example.w:W": "hidden"],
                        sectionsSwapped: ["com.example.a:A": "hidden", "com.example.w:W": "visible"],
                        orderBefore: ["visible": ["com.example.a:A"], "hidden": ["com.example.w:W"]]
                    )
                    memory.phase = .swapped
                    memory.save()
                } else {
                    SwapMemory.clear()
                }

                let auth = try #require(await gate.authorizeSwap())
                let liveEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, authorization: auth)
                var relockRan = false
                var wroteBeforeRelock = false
                var relockArmed = false
                var publishedAtLaneLeave = false
                let token = controller.layoutChanges.sink {
                    MainActor.assumeIsolated {
                        if relockArmed, controller.sectionAssignment["com.example.a:A"] == expectedASection, !relockRan {
                            wroteBeforeRelock = true
                        }
                    }
                }
                defer { _ = token }

                let swapController = SwapController()
                swapController.isSwapped = !isForward
                let env = SwapEnvironment(
                    revealLockAllows: liveEnv.revealLockAllows,
                    layout: { SwapLayout(sectionMap: startMap, order: startOrder) },
                    canHide: { _ in true },
                    layoutApplying: { false },
                    layoutEditPending: { false },
                    barReadable: { true },
                    drawn: { _ in ["com.example.a:A": .inline] },
                    drawnOrder: { isForward ? ["com.example.a:A"] : ["com.example.w:W"] },
                    name: { $0 },
                    membershipSettled: {},
                    enterLane: {
                        {
                            publishedAtLaneLeave = relockArmed
                                && controller.sectionAssignment["com.example.a:A"] == expectedASection
                                && !relockRan
                        }
                    },
                    prepare: { [] },
                    commit: liveEnv.commit,
                    commitAuthorized: liveEnv.commitAuthorized,
                    verifyCommitted: { _ in true },
                    applyArrivingOrder: { _ in .done },
                    show: { _, _ in }
                )

                _ = SwapEnvironment.$afterFinalAuthorizationPassed.withValue({
                    relockArmed = true
                    enqueueRelock(gate) { relockRan = true }
                }) {
                    swapController.toggle(env)
                }
                await settle(swapController)
                for _ in 0 ..< 50 where !relockRan {
                    try? await Task.sleep(for: .milliseconds(5))
                }
                #expect(relockArmed, "route \(route) reached final-check hook")
                #expect(publishedAtLaneLeave, "route \(route) (\(enqueue)) must publish membership before commit returns and releases the lane, ahead of the enqueued relock")
                #expect(wroteBeforeRelock, "route \(route) (\(enqueue)) must publish membership before enqueued relock runs")
                #expect(relockRan, "enqueued relock actually ran afterwards for route \(route)")
                #expect(controller.sectionAssignment["com.example.a:A"] == expectedASection)
            }

            // Link 3 (SwapEnvironment.commitIfAuthorized), Link 4 (LiveSession.commitAuthorized),
            // Link 5 (commitProfileEditIfAllowed), and Link 6 (RebrabSectionController.applyProfileLayout -> commit).
            let targetLayout = SwapLayout(
                sectionMap: ["com.example.a:A": "hidden", "com.example.w:W": "visible"],
                order: ["visible": ["com.example.w:W"], "hidden": ["com.example.a:A"]]
            )
            let initOrder = ["visible": ["com.example.a:A"], "hidden": ["com.example.w:W"]]

            // Link 3: SwapEnvironment.commitIfAuthorized — written before return AND before enqueued relock.
            do {
                let (appState, gate, controller) = makeLiveRig(initialOrder: initOrder)
                let auth = try #require(await gate.authorizeSwap())
                let liveEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, authorization: auth)
                var relockRan = false
                var wroteBeforeRelock = false
                let sink = controller.layoutChanges.sink {
                    MainActor.assumeIsolated {
                        if controller.sectionAssignment["com.example.a:A"] == .hidden, !relockRan {
                            wroteBeforeRelock = true
                        }
                    }
                }
                defer { _ = sink }
                let run = SwapEnvironment.$afterFinalAuthorizationPassed.withValue({
                    enqueueRelock(gate) { relockRan = true }
                }) {
                    liveEnv.commitIfAuthorized(targetLayout, persistBeforeApply: {})
                }
                #expect(run != nil)
                #expect(controller.sectionAssignment["com.example.a:A"] == .hidden, "Link 3 must write before returning")
                #expect(wroteBeforeRelock && !relockRan, "Link 3 (\(enqueue)) must publish before enqueued relock runs")
                for _ in 0 ..< 50 where !relockRan { try? await Task.sleep(for: .milliseconds(5)) }
                #expect(relockRan)
            }

            // Link 4: LiveSession.commitAuthorized — written before return AND before enqueued relock.
            do {
                let (appState, gate, controller) = makeLiveRig(initialOrder: initOrder)
                let auth = try #require(await gate.authorizeSwap())
                let liveEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, authorization: auth)
                let liveCommit = try #require(liveEnv.commitAuthorized)
                var relockRan = false
                var wroteBeforeRelock = false
                let sink = controller.layoutChanges.sink {
                    MainActor.assumeIsolated {
                        if controller.sectionAssignment["com.example.a:A"] == .hidden, !relockRan {
                            wroteBeforeRelock = true
                        }
                    }
                }
                defer { _ = sink }
                let run = SwapEnvironment.$afterFinalAuthorizationPassed.withValue({
                    enqueueRelock(gate) { relockRan = true }
                }) {
                    liveCommit(targetLayout, {})
                }
                #expect(run != nil)
                #expect(controller.sectionAssignment["com.example.a:A"] == .hidden, "Link 4 must write before returning")
                #expect(wroteBeforeRelock && !relockRan, "Link 4 (\(enqueue)) must publish before enqueued relock runs")
                for _ in 0 ..< 50 where !relockRan { try? await Task.sleep(for: .milliseconds(5)) }
                #expect(relockRan)
            }

            // Link 5: MenuBarItemManager.commitProfileEditIfAllowed — written before return AND before enqueued relock.
            do {
                let (appState, gate, controller) = makeLiveRig(initialOrder: initOrder)
                _ = try #require(await gate.authorizeSwap())
                var relockRan = false
                var wroteBeforeRelock = false
                let sink = controller.layoutChanges.sink {
                    MainActor.assumeIsolated {
                        if controller.sectionAssignment["com.example.a:A"] == .hidden, !relockRan {
                            wroteBeforeRelock = true
                        }
                    }
                }
                defer { _ = sink }
                let edit = appState.itemManager.commitProfileEditIfAllowed(
                    itemSectionMap: targetLayout.sectionMap,
                    itemOrder: targetLayout.order,
                    to: controller,
                    beforeApply: {
                        enqueueRelock(gate) { relockRan = true }
                        return true
                    }
                )
                #expect(edit != nil)
                #expect(controller.sectionAssignment["com.example.a:A"] == .hidden, "Link 5 must write before returning")
                #expect(wroteBeforeRelock && !relockRan, "Link 5 (\(enqueue)) must publish before enqueued relock runs")
                for _ in 0 ..< 50 where !relockRan { try? await Task.sleep(for: .milliseconds(5)) }
                #expect(relockRan)
            }

            // Link 6: RebrabSectionController.applyProfileLayout -> commitProfileLayout -> commit -> record = resolved.record — written before return.
            do {
                let (_, gate, controller) = makeLiveRig(initialOrder: initOrder)
                _ = try #require(await gate.authorizeSwap())
                #expect(
                    controller.sectionAssignment["com.example.a:A"] == .visible
                        && controller.sectionAssignment["com.example.w:W"] == .hidden,
                    "Link 6 starts from known initial membership"
                )
                var relockRan = false
                var wroteBeforeRelock = false
                let sink = controller.layoutChanges.sink {
                    MainActor.assumeIsolated {
                        if controller.sectionAssignment["com.example.a:A"] == .hidden, !relockRan {
                            wroteBeforeRelock = true
                        }
                    }
                }
                defer { _ = sink }
                enqueueRelock(gate) { relockRan = true }
                ExplicitLayoutEdit.perform {
                    controller.applyProfileLayout(itemSectionMap: targetLayout.sectionMap, itemOrder: targetLayout.order)
                }
                #expect(controller.sectionAssignment["com.example.a:A"] == .hidden, "Link 6 must write before returning")
                #expect(wroteBeforeRelock && !relockRan, "Link 6 (\(enqueue)) must publish before enqueued relock runs")
                for _ in 0 ..< 50 where !relockRan { try? await Task.sleep(for: .milliseconds(5)) }
                #expect(relockRan)
            }
        }
    }

    @Test("Refused Swap Back leaves SwapMemory.movedByUser unchanged, survives a live cache mirror through adoptMirroredOrder, respects intervening single-item edits, and restores the pending Layout edit")
    func refusedSwapBackLeavesSwapMemoryUntouchedAndRestoresPendingLayoutEdit() async throws {
        let appState = AppState()
        let gate = makeGate(locking: [.hidden])
        let sectionController = RebrabSectionController(
            context: nil,
            hider: NoopHider(),
            defaults: defaults,
            ownBundleIDs: []
        )
        let authoredOrder = ["com.example.w:W", "com.example.a:A"]
        ExplicitLayoutEdit.perform {
            sectionController.applyProfileLayout(
                itemSectionMap: [
                    "com.example.w:W": "visible",
                    "com.example.a:A": "visible",
                    "com.example.b:B": "hidden",
                ],
                itemOrder: [
                    "visible": authoredOrder,
                    "hidden": ["com.example.b:B"],
                ]
            )
        }
        appState.menuBarManager.sectionController = sectionController
        appState.menuBarManager.revealGate = gate
        appState.itemManager.appState = appState
        gate.attach(appState.menuBarManager)
        defer { appState.itemManager.cancelPendingSectionOrderApply() }

        appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = authoredOrder
        ExplicitLayoutEdit.$isActive.withValue(true) {
            EditScope.$moved.withValue(["com.example.a:A"]) {
                appState.itemManager.scheduleSectionOrderApply(for: .visible)
            }
        }
        #expect(appState.itemManager.authoredVisibleOrderApply.isPending)
        #expect(appState.itemManager.authoredVisibleOrderApply.isExplicit)
        #expect(appState.itemManager.authoredVisibleOrderApply.moved == ["com.example.a:A"])

        let auth = try #require(await gate.authorizeSwap())
        let liveEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, authorization: auth)

        var memory = SwapMemory(
            sectionsBefore: ["com.example.b:B": "visible", "com.example.w:W": "hidden", "com.example.a:A": "hidden"],
            sectionsSwapped: ["com.example.b:B": "hidden", "com.example.w:W": "visible", "com.example.a:A": "visible"],
            orderBefore: ["visible": ["com.example.b:B"], "hidden": ["com.example.w:W", "com.example.a:A"]]
        )
        memory.phase = .swapped
        memory.unknownGrab = true
        memory.landedOrder = authoredOrder
        memory.save()

        let swapController = SwapController()
        swapController.isSwapped = true

        var slotWasCancelledDuringUnreadGrab = false
        var physicalApplyFlagKeptAfterMirror = false
        var suspendedKeptAfterMirror = false
        var commitCalls = 0
        let layout = SwapLayout(
            sectionMap: ["com.example.b:B": "hidden", "com.example.w:W": "visible", "com.example.a:A": "visible"],
            order: ["visible": authoredOrder, "hidden": ["com.example.b:B"]]
        )

        let env = SwapEnvironment(
            revealLockAllows: liveEnv.revealLockAllows,
            layout: { layout },
            canHide: { _ in true },
            layoutApplying: { false },
            layoutEditPending: { false },
            barReadable: { true },
            drawn: { _ in [:] },
            drawnOrder: {
                slotWasCancelledDuringUnreadGrab = !appState.itemManager.authoredVisibleOrderApply.isPending
                // Exercise the real live cache mirror adoption path (adoptMirroredOrder -> adoptObservedOrder == false
                // -> adoptControllerOrder) while the explicit apply is paused (Sol B2, Opus N1).
                let unchangedMirror = [
                    MenuBarSectionName.visible.rawValue: authoredOrder,
                    MenuBarSectionName.hidden.rawValue: ["com.example.b:B"],
                ]
                appState.itemManager.adoptMirroredOrder(unchangedMirror, controller: sectionController)
                physicalApplyFlagKeptAfterMirror = appState.itemManager.authoredVisibleOrderPendingPhysicalApply
                suspendedKeptAfterMirror = appState.itemManager.authoredVisibleOrderApply.suspended != nil
                gate.relockAndHide()
                return authoredOrder
            },
            name: { $0 },
            membershipSettled: {},
            enterLane: { { } },
            prepare: liveEnv.prepare,
            restorePrepared: liveEnv.restorePrepared,
            commit: { _ in
                commitCalls += 1
                return { work in Task { @MainActor in await work() } }
            },
            verifyCommitted: { _ in true },
            applyArrivingOrder: { _ in .done },
            show: { _, _ in }
        )

        #expect(swapController.toggle(env))
        await settle(swapController)

        #expect(slotWasCancelledDuringUnreadGrab, "prepare() paused the pending apply during the unread grab")
        #expect(physicalApplyFlagKeptAfterMirror, "routine cache mirror must not clear authoredVisibleOrderPendingPhysicalApply while paused")
        #expect(suspendedKeptAfterMirror, "routine cache mirror must not discard the suspended explicit apply")
        #expect(commitCalls == 0)
        #expect(swapController.isSwapped)
        #expect(SwapMemory.load()?.movedByUser.isEmpty == true, "prepare() must not persist movedByUser when Swap Back refuses")
        #expect(SwapMemory.load() == memory, "SwapMemory stays completely untouched on refusal")
        #expect(appState.itemManager.authoredVisibleOrderApply.isPending, "refused Swap Back restores the user's pending Layout apply")
        #expect(appState.itemManager.authoredVisibleOrderApply.suspended == nil, "suspended edit was resumed exactly once")
        #expect(appState.itemManager.authoredVisibleOrderApply.isExplicit, "restored apply keeps explicit status")
        #expect(appState.itemManager.authoredVisibleOrderApply.moved == ["com.example.a:A"], "restored apply keeps moved IDs")
        #expect(appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] == authoredOrder, "restored apply reinstates the user's snapshotted authored Visible order")
        #expect(appState.itemManager.authoredVisibleOrderPendingPhysicalApply)

        // Intervening single-item edit while paused: moving `a` out of Visible to Hidden means resuming respects
        // current Visible membership and never resurrects the removed item into savedSectionOrder[.visible].
        _ = appState.itemManager.suspendExplicitOrderApplyForSwap()
        try #require(ExplicitLayoutEdit.perform {
            sectionController.setSection(.hidden, identifier: "com.example.a:A")
        })
        appState.itemManager.resumeSuspendedExplicitOrderApplyIfUnchanged()
        #expect(appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] == ["com.example.w:W"])
        #expect(!appState.itemManager.authoredVisibleOrderApply.moved.contains("com.example.a:A"))

        // Empty Visible from an installed operational controller is authoritative (Sol B2 / Blocking 2, Opus N5):
        // moving the last Visible item out while paused omits the empty key like the mirror does and clears the
        // physical-apply guard without scheduling.
        _ = appState.itemManager.suspendExplicitOrderApplyForSwap()
        try #require(ExplicitLayoutEdit.perform {
            sectionController.setSection(.hidden, identifier: "com.example.w:W")
        })
        #expect(sectionController.sectionItemOrder[.visible]?.isEmpty != false)
        appState.itemManager.resumeSuspendedExplicitOrderApplyIfUnchanged()
        #expect(appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] == nil, "empty Visible from operational controller omits the key like the mirror")
        #expect(!appState.itemManager.authoredVisibleOrderApply.isPending, "no apply scheduled when Visible is empty")
        #expect(!appState.itemManager.authoredVisibleOrderPendingPhysicalApply, "physical-apply guard cleared when no Visible work remains")

        // User ⌘-drag (recordExternalMoveOperation) while paused suppresses the paused Layout edit.
        ExplicitLayoutEdit.perform {
            sectionController.applyProfileLayout(
                itemSectionMap: ["com.example.w:W": "visible", "com.example.a:A": "visible", "com.example.b:B": "hidden"],
                itemOrder: ["visible": ["com.example.w:W", "com.example.a:A"], "hidden": ["com.example.b:B"]]
            )
        }
        appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = ["com.example.w:W", "com.example.a:A"]
        ExplicitLayoutEdit.$isActive.withValue(true) {
            EditScope.$moved.withValue(["com.example.a:A"]) {
                appState.itemManager.scheduleSectionOrderApply(for: .visible)
            }
        }
        _ = appState.itemManager.suspendExplicitOrderApplyForSwap()
        #expect(appState.itemManager.authoredVisibleOrderApply.suspended != nil)
        appState.itemManager.recordExternalMoveOperation()
        #expect(appState.itemManager.authoredVisibleOrderApply.suspended == nil)
        #expect(!appState.itemManager.authoredVisibleOrderPendingPhysicalApply)
    }

    @Test("Paused edit guards (mayReplace, start carry, hadSuspended), profile/reset pending cancellation, and superseding commits are isolated")
    func pausedEditGuardsAndSupersedingCommitsAreIsolated() async throws {
        // 1. mayReplace refuses automatic apply while an explicit edit is paused (Opus N3 / M-may-replace-suspended).
        // 2. start(explicit: true) carries suspended.moved into the new explicit apply (Opus N3 / M-start-carry-moved).
        do {
            let appState = AppState()
            let controller = RecordingSectionController(order: [.visible: ["com.example.a:A", "com.example.w:W"]])
            appState.menuBarManager.sectionController = controller
            appState.itemManager.appState = appState
            defer { appState.itemManager.cancelPendingSectionOrderApply() }

            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = ["com.example.a:A", "com.example.w:W"]
            ExplicitLayoutEdit.$isActive.withValue(true) {
                EditScope.$moved.withValue(["com.example.a:A"]) {
                    appState.itemManager.scheduleSectionOrderApply(for: .visible)
                }
            }
            _ = appState.itemManager.suspendExplicitOrderApplyForSwap()
            #expect(!appState.itemManager.authoredVisibleOrderApply.isPending)
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended != nil)

            // Automatic apply must be refused while paused.
            ExplicitLayoutEdit.$isActive.withValue(false) {
                appState.itemManager.scheduleSectionOrderApply(for: .visible)
            }
            #expect(!appState.itemManager.authoredVisibleOrderApply.isPending, "automatic apply must not replace a swap-paused explicit edit")

            // New explicit apply supersedes pause and carries suspended.moved.
            ExplicitLayoutEdit.$isActive.withValue(true) {
                EditScope.$moved.withValue(["com.example.w:W"]) {
                    appState.itemManager.scheduleSectionOrderApply(for: .visible)
                }
            }
            #expect(appState.itemManager.authoredVisibleOrderApply.isPending)
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended == nil)
            #expect(appState.itemManager.authoredVisibleOrderApply.moved == ["com.example.a:A", "com.example.w:W"])
        }

        // 3. commitProfileLayout and resetControllerAssignment cancel a PENDING (non-paused) apply and suppress a paused apply (Sol B5, Opus N3).
        do {
            let appState = AppState()
            let controller = RecordingSectionController(order: [.visible: ["com.example.a:A"]])
            appState.menuBarManager.sectionController = controller
            appState.itemManager.appState = appState
            defer { appState.itemManager.cancelPendingSectionOrderApply() }

            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = ["com.example.a:A"]
            ExplicitLayoutEdit.$isActive.withValue(true) {
                appState.itemManager.scheduleSectionOrderApply(for: .visible)
            }
            #expect(appState.itemManager.authoredVisibleOrderApply.isPending)
            appState.itemManager.commitProfileLayout(
                itemSectionMap: ["com.example.b:B": "visible"],
                itemOrder: ["visible": ["com.example.b:B"]],
                to: controller
            )
            #expect(!appState.itemManager.authoredVisibleOrderApply.isPending, "commitProfileLayout cancels non-paused pending apply")

            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = ["com.example.b:B"]
            ExplicitLayoutEdit.$isActive.withValue(true) {
                appState.itemManager.scheduleSectionOrderApply(for: .visible)
            }
            #expect(appState.itemManager.authoredVisibleOrderApply.isPending)
            appState.itemManager.resetControllerAssignment(to: ["com.example.c:C": .visible], controller: controller)
            #expect(!appState.itemManager.authoredVisibleOrderApply.isPending, "resetControllerAssignment cancels non-paused pending apply")

            // Paused apply suppressed by resetControllerAssignment (M-supersede-reset).
            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = ["com.example.c:C"]
            ExplicitLayoutEdit.$isActive.withValue(true) {
                appState.itemManager.scheduleSectionOrderApply(for: .visible)
            }
            _ = appState.itemManager.suspendExplicitOrderApplyForSwap()
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended != nil)
            appState.itemManager.resetControllerAssignment(to: ["com.example.d:D": .visible], controller: controller)
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended == nil, "resetControllerAssignment suppresses paused edit")
        }

        // 4. LiveSession.commitAuthorized and SwapEnvironment.commitLayout suppress paused edits; hadSuspended leaves
        // forward landing's own physical-apply guard intact when nothing was paused (Opus N3).
        do {
            let appState = AppState()
            let gate = makeGate(locking: [.hidden])
            let controller = RecordingSectionController(order: [.visible: ["com.example.a:A"], .hidden: ["com.example.w:W"]])
            controller.sectionAssignment = ["com.example.a:A": .visible, "com.example.w:W": .hidden]
            appState.menuBarManager.sectionController = controller
            appState.menuBarManager.revealGate = gate
            appState.itemManager.appState = appState
            gate.attach(appState.menuBarManager)
            defer { appState.itemManager.cancelPendingSectionOrderApply() }

            // hadSuspended conditional clear (M-had-suspended-guard).
            appState.itemManager.authoredVisibleOrderPendingPhysicalApply = true
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended == nil)
            appState.itemManager.noteSupersedingLayoutCommitted()
            #expect(appState.itemManager.authoredVisibleOrderPendingPhysicalApply, "noteSupersedingLayoutCommitted preserves forward landing guard when no edit was paused")
            appState.itemManager.authoredVisibleOrderPendingPhysicalApply = false

            // LiveSession.commitAuthorized suppresses paused edit (M-supersede-commit-auth).
            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = ["com.example.a:A"]
            ExplicitLayoutEdit.$isActive.withValue(true) {
                appState.itemManager.scheduleSectionOrderApply(for: .visible)
            }
            _ = appState.itemManager.suspendExplicitOrderApplyForSwap()
            let auth = try #require(await gate.authorizeSwap())
            let liveEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, authorization: auth)
            let swapped = SwapLayout(sectionMap: ["com.example.a:A": "hidden", "com.example.w:W": "visible"], order: ["visible": ["com.example.w:W"], "hidden": ["com.example.a:A"]])
            #expect(liveEnv.commitIfAuthorized(swapped, persistBeforeApply: {}) != nil)
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended == nil, "commitAuthorized suppresses paused edit")

            // SwapEnvironment.commitLayout (recovery commit) suppresses paused edit (M-supersede-commit-layout).
            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = ["com.example.w:W"]
            ExplicitLayoutEdit.$isActive.withValue(true) {
                appState.itemManager.scheduleSectionOrderApply(for: .visible)
            }
            _ = appState.itemManager.suspendExplicitOrderApplyForSwap()
            let recoveryEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, forRecovery: true)
            _ = recoveryEnv.commit(SwapLayout(sectionMap: ["com.example.a:A": "visible", "com.example.w:W": "hidden"], order: ["visible": ["com.example.a:A"], "hidden": ["com.example.w:W"]]))
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended == nil, "commitLayout suppresses paused edit")
        }
    }

    @Test("Stopped Swap Back resumes the paused explicit Layout apply via RepairLane.onIdle, next-turn fallback, and cancelled-after-admission leave, and suppresses it when Restore Backup commits")
    func stoppedSwapBackPreservesLayoutEditOnRefusedRestoreAndSuppressesOnCommittedRestore() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwapRestoreEdit-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }

        let backup = LayoutBackups.backup(
            itemSectionMap: ["com.example.b:B": "visible", "com.example.w:W": "hidden"],
            itemOrder: ["visible": ["com.example.b:B"], "hidden": ["com.example.w:W"]],
            pinnedHidden: [],
            pinnedAlwaysHidden: [],
            table: nil,
            reason: .beforeProfileApply,
            build: "test",
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let backupURL = try #require(try LayoutBackups.save(backup, in: folder))

        // Case A (M-restore-idle unmasked): Swap Back pauses explicit apply, Restore Backup calls stopSwap(), enters
        // the lane, holds it past Swap Back's next-turn fallback, then refuses (bar unreadable) -> RepairLane.onIdle resumes.
        do {
            let appState = AppState()
            let gate = makeGate(locking: [.hidden])
            let authoredOrder = ["com.example.a:A", "com.example.w:W"]
            let controller = RecordingSectionController(order: [.visible: authoredOrder, .hidden: ["com.example.b:B"]])
            controller.sectionAssignment = ["com.example.a:A": .visible, "com.example.w:W": .visible, "com.example.b:B": .hidden]
            appState.menuBarManager.sectionController = controller
            appState.menuBarManager.revealGate = gate
            appState.itemManager.appState = appState
            gate.attach(appState.menuBarManager)
            defer { appState.itemManager.cancelPendingSectionOrderApply() }

            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = authoredOrder
            ExplicitLayoutEdit.$isActive.withValue(true) {
                EditScope.$moved.withValue(["com.example.a:A"]) {
                    appState.itemManager.scheduleSectionOrderApply(for: .visible)
                }
            }

            let auth = try #require(await gate.authorizeSwap())
            let liveEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, authorization: auth)

            var memory = SwapMemory(
                sectionsBefore: ["com.example.b:B": "visible", "com.example.w:W": "hidden", "com.example.a:A": "hidden"],
                sectionsSwapped: ["com.example.b:B": "hidden", "com.example.w:W": "visible", "com.example.a:A": "visible"],
                orderBefore: ["visible": ["com.example.b:B"], "hidden": ["com.example.w:W", "com.example.a:A"]]
            )
            memory.phase = .swapped
            memory.unknownGrab = true
            memory.landedOrder = authoredOrder
            memory.save()
            appState.menuBarManager.swap.isSwapped = true

            var resumeUnreadGrab: CheckedContinuation<[String]?, Never>?
            let swapEnv = SwapEnvironment(
                revealLockAllows: liveEnv.revealLockAllows,
                layout: { SwapLayout(sectionMap: ["com.example.b:B": "hidden", "com.example.w:W": "visible", "com.example.a:A": "visible"], order: ["visible": authoredOrder, "hidden": ["com.example.b:B"]]) },
                canHide: { _ in true },
                layoutApplying: { false },
                layoutEditPending: { false },
                barReadable: { true },
                drawn: { _ in [:] },
                drawnOrder: {
                    await withCheckedContinuation { resumeUnreadGrab = $0 }
                },
                name: { $0 },
                membershipSettled: {},
                enterLane: liveEnv.enterLane,
                prepare: liveEnv.prepare,
                restorePrepared: liveEnv.restorePrepared,
                commit: { _ in { work in Task { @MainActor in await work() } } },
                verifyCommitted: { _ in true },
                applyArrivingOrder: { _ in .done },
                show: { _, _ in }
            )

            #expect(appState.menuBarManager.swap.toggle(swapEnv))
            await RevealLockFixture.yield { resumeUnreadGrab != nil }
            #expect(!appState.itemManager.authoredVisibleOrderApply.isPending, "prepare() paused the apply while holding the lane")
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended != nil)

            // Hold the lane briefly between Swap Back's exit and Restore Backup's refusal so Swap Back's next-turn
            // isLaneIdle fallback runs while the lane is busy and exits, isolating RepairLane.onIdle (Sol B5).
            var releaseBlocker: CheckedContinuation<Void, Never>?
            let blockerTask = Task { @MainActor in
                guard let hold = await appState.itemManager.repairs.enter(.profileLayoutApply, priority: .user) else { return }
                await withCheckedContinuation { releaseBlocker = $0 }
                appState.itemManager.repairs.leave(hold)
            }
            await RevealLockFixture.yield { appState.itemManager.repairs.userWorkIsWaiting }

            let genBefore = appState.menuBarManager.swap.generation
            var placeReads = 0
            var suspendedStillHeldAtRefusal = false
            // The before-restore backup is seeded (a hosted capture lists no items, and wringer 03#6 admits no empty
            // capture of a layout that has a record), so it reads no places.
            let restoreTask = Task { @MainActor in
                try? await LayoutBackups.withTestPreimage {
                    try await LayoutBackups.restore(backupURL, appState: appState, folder: folder, preflight: {}) { _ in
                        placeReads += 1
                        if placeReads == 1 { return [:] }
                        suspendedStillHeldAtRefusal = !appState.itemManager.authoredVisibleOrderApply.isPending
                            && appState.itemManager.authoredVisibleOrderApply.suspended != nil
                        return nil
                    }
                }
            }
            await RevealLockFixture.yield { appState.menuBarManager.swap.generation > genBefore }
            try? await Task.sleep(for: .milliseconds(20))

            // Release Swap Back -> blockerTask takes the lane synchronously, holding it past Swap Back's fallback.
            resumeUnreadGrab?.resume(returning: authoredOrder)
            await RevealLockFixture.yield { releaseBlocker != nil }
            try? await Task.sleep(for: .milliseconds(30))
            #expect(!appState.itemManager.authoredVisibleOrderApply.isPending, "paused edit stays suspended while lane is busy")
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended != nil)

            // Release blocker -> Restore Backup enters, sees suspended edit still held, refuses, and leaves -> onIdle resumes.
            releaseBlocker?.resume()
            _ = await blockerTask.value
            _ = await restoreTask.value
            await settle(appState.menuBarManager.swap)

            #expect(placeReads == 2, "after the request's read, Restore Backup entered the lane and hit the bar-unreadable refusal")
            #expect(suspendedStillHeldAtRefusal, "Swap Back's next-turn fallback had already exited; only RepairLane.onIdle remained")
            #expect(appState.itemManager.authoredVisibleOrderApply.isPending, "RepairLane.onIdle resumed the user's paused Layout apply")
            #expect(appState.itemManager.authoredVisibleOrderApply.isExplicit)
            #expect(appState.itemManager.authoredVisibleOrderApply.moved == ["com.example.a:A"])
            #expect(appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] == authoredOrder)
        }

        // Case B (M-restore-committed): Swap Back paused explicit apply, Restore Backup calls stopSwap(), then COMMITS.
        do {
            let appState = AppState()
            let gate = makeGate(locking: [.hidden])
            let authoredOrder = ["com.example.a:A", "com.example.w:W"]
            let controller = RecordingSectionController(order: [.visible: authoredOrder, .hidden: ["com.example.b:B"]])
            controller.sectionAssignment = ["com.example.a:A": .visible, "com.example.w:W": .visible, "com.example.b:B": .hidden]
            appState.menuBarManager.sectionController = controller
            appState.menuBarManager.revealGate = gate
            appState.itemManager.appState = appState
            gate.attach(appState.menuBarManager)
            defer { appState.itemManager.cancelPendingSectionOrderApply() }

            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = authoredOrder
            ExplicitLayoutEdit.$isActive.withValue(true) {
                EditScope.$moved.withValue(["com.example.a:A"]) {
                    appState.itemManager.scheduleSectionOrderApply(for: .visible)
                }
            }

            let auth = try #require(await gate.authorizeSwap())
            let liveEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, authorization: auth)

            var memory = SwapMemory(
                sectionsBefore: ["com.example.b:B": "visible", "com.example.w:W": "hidden", "com.example.a:A": "hidden"],
                sectionsSwapped: ["com.example.b:B": "hidden", "com.example.w:W": "visible", "com.example.a:A": "visible"],
                orderBefore: ["visible": ["com.example.b:B"], "hidden": ["com.example.w:W", "com.example.a:A"]]
            )
            memory.phase = .swapped
            memory.unknownGrab = true
            memory.landedOrder = authoredOrder
            memory.save()
            appState.menuBarManager.swap.isSwapped = true

            var resumeUnreadGrab: CheckedContinuation<[String]?, Never>?
            let swapEnv = SwapEnvironment(
                revealLockAllows: liveEnv.revealLockAllows,
                layout: { SwapLayout(sectionMap: ["com.example.b:B": "hidden", "com.example.w:W": "visible", "com.example.a:A": "visible"], order: ["visible": authoredOrder, "hidden": ["com.example.b:B"]]) },
                canHide: { _ in true },
                layoutApplying: { false },
                layoutEditPending: { false },
                barReadable: { true },
                drawn: { _ in [:] },
                drawnOrder: {
                    await withCheckedContinuation { resumeUnreadGrab = $0 }
                },
                name: { $0 },
                membershipSettled: {},
                enterLane: liveEnv.enterLane,
                prepare: liveEnv.prepare,
                restorePrepared: liveEnv.restorePrepared,
                commit: { _ in { work in Task { @MainActor in await work() } } },
                verifyCommitted: { _ in true },
                applyArrivingOrder: { _ in .done },
                show: { _, _ in }
            )

            #expect(appState.menuBarManager.swap.toggle(swapEnv))
            await RevealLockFixture.yield { resumeUnreadGrab != nil }

            let genBefore = appState.menuBarManager.swap.generation
            let restoreTask = Task { @MainActor in
                try? await LayoutBackups.withTestPreimage {
                    try await LayoutBackups.restore(backupURL, appState: appState, folder: folder, preflight: {}) { _ in [:] }
                }
            }
            await RevealLockFixture.yield { appState.menuBarManager.swap.generation > genBefore && appState.itemManager.repairs.userWorkIsWaiting }
            resumeUnreadGrab?.resume(returning: authoredOrder)
            _ = await restoreTask.value
            await settle(appState.menuBarManager.swap)

            #expect(controller.sectionItemOrder[.visible] == ["com.example.b:B"], "Restore Backup committed its layout")
            #expect(appState.itemManager.authoredVisibleOrderApply.suspended == nil, "committed replacement clears suspended apply")
            #expect(!appState.itemManager.authoredVisibleOrderApply.isPending, "old Layout edit is suppressed once replacement commits")
            #expect(appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] == ["com.example.b:B"])
        }

        // Case C (M-restore-fallback unmasked): stopped swap where no lane hold releases on exit -> only the
        // next-turn isLaneIdle fallback in restorePrepared resumes the paused explicit apply (Sol B5).
        do {
            let appState = AppState()
            let gate = makeGate(locking: [.hidden])
            let authoredOrder = ["com.example.a:A", "com.example.w:W"]
            let controller = RecordingSectionController(order: [.visible: authoredOrder, .hidden: ["com.example.b:B"]])
            controller.sectionAssignment = ["com.example.a:A": .visible, "com.example.w:W": .visible, "com.example.b:B": .hidden]
            appState.menuBarManager.sectionController = controller
            appState.menuBarManager.revealGate = gate
            appState.itemManager.appState = appState
            gate.attach(appState.menuBarManager)
            defer { appState.itemManager.cancelPendingSectionOrderApply() }

            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = authoredOrder
            ExplicitLayoutEdit.$isActive.withValue(true) {
                EditScope.$moved.withValue(["com.example.a:A"]) {
                    appState.itemManager.scheduleSectionOrderApply(for: .visible)
                }
            }

            let auth = try #require(await gate.authorizeSwap())
            let liveEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager, authorization: auth)
            let moved = liveEnv.prepare()
            #expect(!appState.itemManager.authoredVisibleOrderApply.isPending)
            #expect(appState.itemManager.repairs.isLaneIdle, "lane is already idle so onLaneIdle will never fire")

            liveEnv.restorePrepared(moved, true)
            await RevealLockFixture.yield { appState.itemManager.authoredVisibleOrderApply.isPending }

            #expect(appState.itemManager.authoredVisibleOrderApply.isPending, "next-turn isLaneIdle fallback resumed the paused edit")
            #expect(appState.itemManager.authoredVisibleOrderApply.moved == ["com.example.a:A"])
            #expect(appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] == authoredOrder)
        }

        // Case D (RepairLane.swift:195 cancelled-after-admission path, Sol B2): a queued waiter cancelled in the
        // same turn it is admitted calls RepairLane.leave directly and must still fire onIdle to resume the edit.
        do {
            let appState = AppState()
            let authoredOrder = ["com.example.a:A", "com.example.w:W"]
            let controller = RecordingSectionController(order: [.visible: authoredOrder, .hidden: ["com.example.b:B"]])
            controller.sectionAssignment = ["com.example.a:A": .visible, "com.example.w:W": .visible, "com.example.b:B": .hidden]
            appState.menuBarManager.sectionController = controller
            appState.itemManager.appState = appState
            defer { appState.itemManager.cancelPendingSectionOrderApply() }

            appState.itemManager.savedSectionOrder[MenuBarSectionName.visible.rawValue] = authoredOrder
            ExplicitLayoutEdit.$isActive.withValue(true) {
                EditScope.$moved.withValue(["com.example.a:A"]) {
                    appState.itemManager.scheduleSectionOrderApply(for: .visible)
                }
            }

            let hold1 = try #require(await appState.itemManager.repairs.enter(.profileLayoutApply, priority: .user))
            _ = appState.itemManager.suspendExplicitOrderApplyForSwap()
            #expect(!appState.itemManager.authoredVisibleOrderApply.isPending)

            let waiterTask = Task { @MainActor in
                await appState.itemManager.repairs.enter(.profileLayoutApply, priority: .user)
            }
            await RevealLockFixture.yield { appState.itemManager.repairs.userWorkIsWaiting }

            // Release hold1 (admitting waiterTask) and cancel waiterTask before it resumes: RepairLane.enter hits
            // its cancelled-after-admission leave(hold) without RepairOrchestrator.leave running.
            appState.itemManager.repairs.leave(hold1)
            waiterTask.cancel()
            let hold2 = await waiterTask.value

            #expect(hold2 == nil, "cancelled-after-admission waiter returned nil")
            #expect(appState.itemManager.repairs.isLaneIdle)
            #expect(appState.itemManager.authoredVisibleOrderApply.isPending, "RepairLane.onIdle fired on cancelled-after-admission leave and resumed the paused edit")
            #expect(appState.itemManager.authoredVisibleOrderApply.moved == ["com.example.a:A"])
        }
    }

    @Test("No-prompt swap authorization enforces immutable grant ID, mint-time securityGeneration, gate identity, and presentation-grant rules")
    func noPromptSwapStopsOnRelockExpiryOrGrantSubstitutionAndRejectsPresentationGrant() async throws {
        // 1. Lock off -> turned on later (even if unlocked globally afterward).
        let gate = makeGate(locking: [])
        let lockOffAuth = try #require(gate.immediateSwapAuthorization())
        #expect(gate.allowsSwapCommit(lockOffAuth))
        gate.setLock(true, .hidden)
        #expect(!gate.allowsSwapCommit(lockOffAuth), "turning Hidden lock on invalidates a lock-off swap")
        #expect(await gate.unlock([.hidden]))
        #expect(!gate.allowsSwapCommit(lockOffAuth), "unlocking later does not revive a pre-lock swap token")
        gate.relock()

        // 2. Live global grant -> expires at deadline even before wakeUp fires.
        #expect(await gate.unlock([.hidden]))
        let expiringAuth = try #require(gate.immediateSwapAuthorization())
        #expect(gate.allowsSwapCommit(expiringAuth))
        clock.advance(RevealGate.longestUnlock)
        #expect(!gate.allowsSwapCommit(expiringAuth), "read-time deadline check refuses expired global grant")
        gate.relock()

        // 3. Same-deadline grant replacement under frozen clock: distinct immutable Grant.id rejects old token.
        #expect(await gate.unlock([.hidden]))
        let frozenClockAuth = try #require(gate.immediateSwapAuthorization())
        let firstGrantDeadline = try #require(gate.sectionGrants[.hidden]?.deadline)
        #expect(gate.allowsSwapCommit(frozenClockAuth))
        gate.relock()
        #expect(!gate.allowsSwapCommit(frozenClockAuth), "benign relock ends a no-prompt swap's authorization")
        #expect(await gate.unlock([.hidden]))
        #expect(gate.sectionGrants[.hidden]?.deadline == firstGrantDeadline, "frozen clock produces identical deadline")
        #expect(!gate.allowsSwapCommit(frozenClockAuth), "same-deadline replacement grant has a different immutable grant ID")
        gate.relock()

        // 4. An older item grant expiring while a newer Hidden grant is live moves swapRelockRevision, which ends the
        //    token. Expiry leaves securityGeneration alone (#424: a grant that runs out ends only itself).
        let secretItem = "com.example.secret:Item"
        RevealLockFixture.assign([secretItem: .hidden], in: defaults)
        #expect(await gate.unlockingItem(secretItem, origin: .request))
        clock.advance(.seconds(60))
        #expect(await gate.unlock([.hidden]))
        let genBoundAuth = try #require(gate.immediateSwapAuthorization())
        #expect(gate.allowsSwapCommit(genBoundAuth))
        clock.advance(RevealGate.longestUnlock - .seconds(60))
        let generationBeforeExpiry = gate.securityGeneration
        let revisionBeforeExpiry = gate.swapRelockRevision
        gate.expire()
        #expect(!gate.isLocked(.hidden), "Hidden's newer grant is still live for another 60 s")
        #expect(gate.securityGeneration == generationBeforeExpiry, "expiry never bumps securityGeneration (#424)")
        #expect(gate.swapRelockRevision > revisionBeforeExpiry, "the expiring item grant moved swapRelockRevision")
        #expect(!gate.allowsSwapCommit(genBoundAuth), "the expiring item grant moved swapRelockRevision, invalidating the mint-time token")

        // 4b & 4c. Isolated independent guard checks (Sol B5: unmask M-grantID and M-gen with all other fields fixed).
        let liveGrant = try #require(gate.sectionGrants[.hidden])
        let mismatchedGrantID = RevealGate.SwapAuthorization.whileUnlocked(
            gateID: ObjectIdentifier(gate),
            epoch: gate.settings.epoch,
            securityGeneration: gate.securityGeneration,
            grantID: liveGrant.id &+ 1,
            grantDeadline: liveGrant.deadline,
            mintedRelockRevision: gate.swapRelockRevision
        )
        #expect(!gate.allowsSwapCommit(mismatchedGrantID), "grant ID mismatch alone refuses even when epoch, generation, deadline, and relock revision match")

        let staleGeneration = RevealGate.SwapAuthorization.whileUnlocked(
            gateID: ObjectIdentifier(gate),
            epoch: gate.settings.epoch,
            securityGeneration: gate.securityGeneration - 1,
            grantID: liveGrant.id,
            grantDeadline: liveGrant.deadline,
            mintedRelockRevision: gate.swapRelockRevision
        )
        #expect(!gate.allowsSwapCommit(staleGeneration), "securityGeneration mismatch alone refuses even when epoch, grant ID, deadline, and relock revision match")

        // 4d. Isolated consumedByOwnHide grant-absence check (unmasks M-adopt independently of swapRelockRevision).
        let adoptedWithLiveGrant = RevealGate.SwapAuthorization.consumedByOwnHide(
            gateID: ObjectIdentifier(gate),
            epoch: gate.settings.epoch,
            securityGeneration: gate.securityGeneration,
            grantID: liveGrant.id,
            deadline: liveGrant.deadline,
            relockRevisionAfterHide: gate.swapRelockRevision
        )
        #expect(!gate.allowsSwapCommit(adoptedWithLiveGrant), "consumedByOwnHide refuses while a Hidden grant is live even if relockRevision matches")
        gate.relock()

        // 5. A presentation's Unlock never touches a live global grant (06#8): with Hidden open globally it asks nothing and
        //    mints nothing, and closing the presentation leaves the global grant, its deadline and the swap token alone.
        #expect(await gate.unlock([.hidden]))
        let liveGlobalGrant = try #require(gate.sectionGrants[.hidden])
        clock.advance(.seconds(60))
        let keepingPresentationID = UUID()
        gate.presentationOpened(keepingPresentationID)
        let askedBeforeKeeping = script.asked
        await gate.unlockForPresentation([.hidden], presentationID: keepingPresentationID)
        #expect(script.asked == askedBeforeKeeping, "a presentation whose section is already open globally asks nothing")
        #expect(gate.presentations.grants.isEmpty)
        let afterPresentation = try #require(gate.sectionGrants[.hidden])
        #expect(afterPresentation.id == liveGlobalGrant.id, "presentation unlock preserves existing live global grant")
        #expect(afterPresentation.deadline == liveGlobalGrant.deadline, "presentation unlock never extends global grant deadline")
        let preservedAuth = try #require(gate.immediateSwapAuthorization())
        let revisionBeforeClose = gate.swapRelockRevision
        gate.presentationClosed(keepingPresentationID)
        #expect(gate.sectionGrants[.hidden]?.id == liveGlobalGrant.id, "closing a presentation leaves the bar's global grant")
        #expect(gate.swapRelockRevision == revisionBeforeClose)
        #expect(gate.allowsSwapCommit(preservedAuth), "and the swap token minted from it")
        clock.advance(RevealGate.longestUnlock - .seconds(60))
        #expect(!gate.allowsSwapCommit(preservedAuth), "preserved global grant expires on its original deadline")
        gate.relock()

        // 6. Presentation-only grant never qualifies for immediateSwapAuthorization or allowsSwapCommit.
        let presentationID = UUID()
        gate.presentationOpened(presentationID)
        await gate.unlockForPresentation([.hidden], presentationID: presentationID)
        #expect(!gate.isLocked(.hidden, for: presentationID))
        #expect(gate.isLocked(.hidden), "a presentation grant never opens the global lock")
        #expect(gate.immediateSwapAuthorization() == nil, "presentation grant must never mint a no-prompt swap token")
        let askedBefore = script.asked
        let promptedAuth = try #require(await gate.authorizeSwap())
        #expect(script.asked == askedBefore + 1, "swap still prompts when only a presentation grant is active")
        #expect(gate.allowsSwapCommit(promptedAuth))
        gate.presentationClosed(presentationID)
        #expect(gate.allowsSwapCommit(promptedAuth), "authenticated swap survives benign presentation close")

        // 7. Cross-gate identity check with identical epoch and identical securityGeneration (Opus S2 / M1e).
        let gateA = RevealLockFixture.gate(script, clock, try RevealLockFixture.defaults(), locking: [.hidden])
        let gateB = RevealLockFixture.gate(script, clock, try RevealLockFixture.defaults(), locking: [.hidden])
        #expect(gateA.settings.epoch == gateB.settings.epoch)
        #expect(gateA.securityGeneration == gateB.securityGeneration)
        let authA = try #require(await gateA.authorizeSwap())
        #expect(gateA.allowsSwapCommit(authA))
        #expect(!gateB.allowsSwapCommit(authA), "two gates with identical epoch and generation still reject each other's tokens by gateID")

        // 8. Cancellation, deadline expiry, and hard relock on authenticated tokens.
        let cancelledAllowed = await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return gateA.allowsSwapCommit(authA)
        }.value
        #expect(!cancelledAllowed, "cancelled task cannot commit a swap")

        let freshAuth = try #require(await gate.authorizeSwap())
        clock.advance(RevealGate.longestUnlock)
        #expect(!gate.allowsSwapCommit(freshAuth), "authenticated token expires at its deadline")

        let relockAuth = try #require(await gate.authorizeSwap())
        gate.relockAndHide()
        #expect(!gate.allowsSwapCommit(relockAuth), "hard relock invalidates authenticated swap")
    }

    @Test("Overlapping swap requests keep independent per-operation authorizations without clobbering or revoking other section grants")
    func overlappingSwapRequestsKeepIndependentAuthorizationsWithoutClobbering() async throws {
        let appState = AppState()
        let gate = makeGate(locking: [.hidden, .alwaysHidden])
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)

        #expect(await gate.unlock([.hidden, .alwaysHidden]))
        var captured: [RevealGate.SwapAuthorization] = []

        #expect(appState.menuBarManager.requestSwapAuthorized { auth in
            captured.append(auth)
            return true
        })
        let firstAuth = try #require(captured.first)
        #expect(gate.allowsSwapCommit(firstAuth))

        gate.relock(keeping: [.alwaysHidden])
        #expect(!gate.allowsSwapCommit(firstAuth), "Request 1's global-grant token ended on relock")

        script.holdsDialog = true
        #expect(!appState.menuBarManager.requestSwapAuthorized { auth in
            captured.append(auth)
            return true
        })
        await RevealLockFixture.yield { script.asked == 2 }
        script.release(.granted)
        await RevealLockFixture.yield { captured.count == 2 }

        let secondAuth = try #require(captured.last)
        #expect(gate.allowsSwapCommit(secondAuth), "Request 2's authenticated token is valid")
        #expect(!gate.allowsSwapCommit(firstAuth), "Request 2 did not revive Request 1's expired token")
        #expect(gate.isLocked(.hidden), "authenticated swap did not write sectionGrants[.hidden]")
        #expect(!gate.isLocked(.alwaysHidden), "authenticated swap did not call global relock() and drop Always Hidden")

        script.holdsDialog = false
        script.outcomes = [.dismissed]
        #expect(!appState.menuBarManager.requestSwapAuthorized { auth in
            captured.append(auth)
            return true
        })
        await RevealLockFixture.yield { script.asked == 3 }
        await RevealLockFixture.yield { false }
        #expect(captured.count == 2)
        #expect(gate.allowsSwapCommit(secondAuth), "a later denied request cannot clobber an earlier swap's authorization")
    }

    @Test("Two presses through MenuBarManager and SwapController prove the queued request commits when live and explicitly refuses after relock")
    func twoPressesThroughMenuBarManagerAndSwapControllerKeepIndependentTokens() async throws {
        let appState = AppState()
        let gate = makeGate(locking: [.hidden])
        let sectionController = RecordingSectionController(order: [.visible: ["com.example.a:A"], .hidden: ["com.example.w:W"]])
        sectionController.sectionAssignment = ["com.example.a:A": .visible, "com.example.w:W": .hidden]
        appState.menuBarManager.sectionController = sectionController
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        for section in appState.menuBarManager.sections {
            section.appState = appState
        }

        var queuedEnvCount = 0
        var secondCommitCount = 0
        var secondShown: [String] = []
        let forwardLayout = SwapLayout(
            sectionMap: ["com.example.a:A": "visible", "com.example.w:W": "hidden"],
            order: ["visible": ["com.example.a:A"], "hidden": ["com.example.w:W"]]
        )
        let playableEnv: @MainActor (AppState, MenuBarManager, RevealGate.SwapAuthorization) -> SwapEnvironment = { _, manager, auth in
            queuedEnvCount += 1
            return SwapEnvironment(
                revealLockAllows: { manager.revealGate.allowsSwapCommit(auth) },
                layout: { forwardLayout },
                canHide: { _ in true },
                layoutApplying: { false },
                layoutEditPending: { false },
                barReadable: { true },
                drawn: { _ in ["com.example.a:A": .inline] },
                drawnOrder: { ["com.example.w:W"] },
                name: { $0 },
                membershipSettled: {},
                enterLane: { { } },
                prepare: { [] },
                commit: { _ in
                    secondCommitCount += 1
                    return { work in Task { @MainActor in await work() } }
                },
                verifyCommitted: { _ in true },
                applyArrivingOrder: { _ in .done },
                show: { _, text in secondShown.append(text) }
            )
        }

        SwapMemory.clear()
        func makeSuspendedBack(_ store: @escaping @MainActor (CheckedContinuation<Void, Never>) -> Void) -> SwapEnvironment {
            SwapEnvironment(
                revealLockAllows: { true },
                layout: { SwapLayout(sectionMap: ["com.example.a:A": "hidden", "com.example.w:W": "visible"], order: ["visible": ["com.example.w:W"], "hidden": ["com.example.a:A"]]) },
                canHide: { _ in true },
                layoutApplying: { false },
                layoutEditPending: { false },
                barReadable: { true },
                // Return A as inline so recorded Swap Back confirms in 1 poll instead of exhausting 16x250ms (Sol B4).
                drawn: { _ in ["com.example.a:A": .inline] },
                drawnOrder: { ["com.example.w:W"] },
                name: { $0 },
                membershipSettled: {
                    await withCheckedContinuation { store($0) }
                },
                enterLane: { { } },
                prepare: { [] },
                commit: { _ in { work in Task { @MainActor in await work() } } },
                verifyCommitted: { _ in true },
                applyArrivingOrder: { _ in .done },
                show: { _, _ in }
            )
        }

        // Control case: live queued second press through MenuBarManager.requestSwap -> toggleSwap commits once Op 1 ends.
        var finishFirstBack: CheckedContinuation<Void, Never>?
        appState.menuBarManager.swap.isSwapped = true
        #expect(appState.menuBarManager.swap.toggle(makeSuspendedBack { finishFirstBack = $0 }))
        await RevealLockFixture.yield { finishFirstBack != nil }

        script.holdsDialog = true
        #expect(!appState.menuBarManager.requestSwap(appState: appState, makeEnvironment: playableEnv))
        await RevealLockFixture.yield { script.asked == 1 }
        script.release(.granted)
        await RevealLockFixture.yield { queuedEnvCount == 1 }
        #expect(appState.menuBarManager.swap.isBusy, "first swap still holds the busy slot while second press is queued")
        #expect(gate.isLocked(.hidden), "production requestSwap -> toggleSwap never writes global sectionGrants[.hidden]")

        finishFirstBack?.resume()
        for _ in 0 ..< 400 where secondCommitCount < 1 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await settle(appState.menuBarManager.swap)
        #expect(secondCommitCount == 1, "control case: queued second press with live token commits after Op 1 completes")
        #expect(appState.menuBarManager.isSwapped, "control case: queued second press swapped the bar")

        // Refusal case: relock AFTER second press is minted and queued -> queued second press explicitly refuses.
        secondShown.removeAll()
        var finishSecondBack: CheckedContinuation<Void, Never>?
        #expect(appState.menuBarManager.swap.toggle(makeSuspendedBack { finishSecondBack = $0 }))
        await RevealLockFixture.yield { finishSecondBack != nil }

        #expect(!appState.menuBarManager.requestSwap(appState: appState, makeEnvironment: playableEnv))
        await RevealLockFixture.yield { script.asked == 2 }
        script.release(.granted)
        await RevealLockFixture.yield { queuedEnvCount == 2 }
        #expect(appState.menuBarManager.swap.isBusy, "second authorized request reached the queue before relock")

        gate.relockAndHide()
        finishSecondBack?.resume()
        for _ in 0 ..< 400 where !secondShown.contains(SwapController.hiddenLockedText) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await settle(appState.menuBarManager.swap)

        #expect(secondCommitCount == 1, "refusal case: queued second press must not commit after relock")
        #expect(secondShown.contains(SwapController.hiddenLockedText), "refusal case: queued second press explicitly reported refusal")
        #expect(!appState.menuBarManager.isSwapped)
    }

    @Test("Late swap feedback screens as data at display time with zero count leak across distinct reasons and disjoint outcome buckets")
    func lateSwapFeedbackScreensItemsThatBecameLocked() async throws {
        let appState = AppState()
        let gate = makeGate(locking: [.hidden])
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)

        let secret1 = RevealGateTests.item("com.example.secret1", "SecretAlpha")
        let secret2 = RevealGateTests.item("com.example.secret2", "SecretBeta")
        let secret3 = RevealGateTests.item("com.example.secret3", "SecretGamma")
        let secret4 = RevealGateTests.item("com.example.secret4", "SecretDelta")
        let secret5 = RevealGateTests.item("com.example.secret5", "SecretEpsilon")
        let visible = RevealGateTests.item("com.example.open", "OpenItem")
        appState.itemManager.itemCache[.hidden] = [secret1, secret2, secret3, secret4, secret5]
        appState.itemManager.itemCache[.visible] = [visible]
        RevealLockFixture.assign(
            [
                secret1.uniqueIdentifier: .hidden,
                secret2.uniqueIdentifier: .hidden,
                secret3.uniqueIdentifier: .hidden,
                secret4.uniqueIdentifier: .hidden,
                secret5.uniqueIdentifier: .hidden,
                visible.uniqueIdentifier: .visible,
            ],
            in: defaults
        )

        // Construct SwapEnvironment.live while UNLOCKED, then relock before rendering late feedback.
        #expect(await gate.unlock([.hidden]))
        let env = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        let unlockedLanding = try #require(
            SwapController.landingText(
                SwapLanding(confirmed: false, refused: [secret1.uniqueIdentifier: "placing it would have moved other items"]),
                isScreened: env.isScreened,
                name: env.name
            )
        )
        #expect(unlockedLanding.contains(MenuBarItemDisplayName.displayName(for: secret1)), "unscreened while unlocked")

        gate.relock()

        let visibleName = MenuBarItemDisplayName.displayName(for: visible)
        #expect(!visibleName.isEmpty)

        // Landing: 1 locked item with reason A == 2 locked items with 2 DISTINCT reasons (Sol S3).
        let oneLockedLanding = try #require(
            SwapController.landingText(
                SwapLanding(confirmed: false, refused: [secret1.uniqueIdentifier: "placing it would have moved other items"]),
                isScreened: env.isScreened,
                name: env.name
            )
        )
        let twoLockedDistinctReasons = try #require(
            SwapController.landingText(
                SwapLanding(
                    confirmed: false,
                    refused: [
                        secret1.uniqueIdentifier: "placing it would have moved other items",
                        secret2.uniqueIdentifier: "its app renumbered its items",
                    ]
                ),
                isScreened: env.isScreened,
                name: env.name
            )
        )
        #expect(oneLockedLanding == twoLockedDistinctReasons, "distinct per-item reasons must not leak locked item count")
        #expect(twoLockedDistinctReasons == "Swapped, but Rebrab couldn’t put a locked item in order.")
        #expect(!twoLockedDistinctReasons.contains("renumbered"))
        #expect(!twoLockedDistinctReasons.contains("Secret"))

        // Mixed landing: unscreened keeps its exact name and reason; 1 vs 2 locked items with different reasons render identically.
        let mixedOneLocked = try #require(
            SwapController.landingText(
                SwapLanding(
                    confirmed: false,
                    refused: [
                        visible.uniqueIdentifier: "busy",
                        secret1.uniqueIdentifier: "placing it would have moved other items",
                    ]
                ),
                isScreened: env.isScreened,
                name: env.name
            )
        )
        let mixedTwoLockedDistinct = try #require(
            SwapController.landingText(
                SwapLanding(
                    confirmed: false,
                    refused: [
                        visible.uniqueIdentifier: "busy",
                        secret1.uniqueIdentifier: "placing it would have moved other items",
                        secret2.uniqueIdentifier: "its app renumbered its items",
                    ]
                ),
                isScreened: env.isScreened,
                name: env.name
            )
        )
        #expect(mixedOneLocked == mixedTwoLockedDistinct, "mixed landing hides locked count and locked reasons")
        #expect(mixedTwoLockedDistinct.contains(visibleName))
        #expect(mixedTwoLockedDistinct.contains("busy"))
        #expect(!mixedTwoLockedDistinct.contains("renumbered"))
        #expect(!mixedTwoLockedDistinct.contains("Secret"))

        // Swap Back: 1 locked item in 1 bucket == 5 locked items + 2 locked apps across ALL 6 disjoint buckets (Sol S3).
        let oneBucketMemory = swappedMemory()
        let oneLockedBack = SwapController.backText(
            oneBucketMemory,
            kept: [],
            seen: SwapController.Seen(overflowed: [secret1.uniqueIdentifier]),
            unchecked: [],
            isScreened: env.isScreened,
            isAppScreened: env.isAppScreened,
            name: env.name,
            appName: env.appName
        )
        var multiBucketMemory = swappedMemory()
        multiBucketMemory.unnamedApps = [
            "com.example.secret1": "SecretAppOne",
            "com.example.secret2": "SecretAppTwo",
        ]
        let manyDisjointLockedBack = SwapController.backText(
            multiBucketMemory,
            kept: [secret3.uniqueIdentifier],
            seen: SwapController.Seen(
                missing: [secret5.uniqueIdentifier],
                overflowed: [secret1.uniqueIdentifier],
                uncached: [secret2.uniqueIdentifier]
            ),
            unchecked: [secret4.uniqueIdentifier],
            isScreened: env.isScreened,
            isAppScreened: env.isAppScreened,
            name: env.name,
            appName: env.appName
        )
        #expect(oneLockedBack == manyDisjointLockedBack, "disjoint outcome buckets must collapse to one generic outcome without revealing count")
        #expect(manyDisjointLockedBack == "Swapped back. A locked item couldn’t be confirmed or stayed where it was.")
        #expect(!manyDisjointLockedBack.contains("Secret"))

        // Mixed Swap Back: unscreened items/apps keep specific notes; 1 vs many disjoint locked items append the same single generic note.
        var mixedBackMemoryOne = swappedMemory()
        mixedBackMemoryOne.unnamedApps = ["com.example.open": "OpenApp"]
        let mixedBackOne = SwapController.backText(
            mixedBackMemoryOne,
            kept: [],
            seen: SwapController.Seen(overflowed: [secret1.uniqueIdentifier], uncached: [visible.uniqueIdentifier]),
            unchecked: [],
            isScreened: env.isScreened,
            isAppScreened: env.isAppScreened,
            name: env.name,
            appName: env.appName
        )
        var mixedBackMemoryMany = swappedMemory()
        mixedBackMemoryMany.unnamedApps = [
            "com.example.open": "OpenApp",
            "com.example.secret1": "SecretAppOne",
        ]
        let mixedBackMany = SwapController.backText(
            mixedBackMemoryMany,
            kept: [secret3.uniqueIdentifier],
            seen: SwapController.Seen(
                missing: [secret5.uniqueIdentifier],
                overflowed: [secret1.uniqueIdentifier],
                uncached: [visible.uniqueIdentifier, secret2.uniqueIdentifier]
            ),
            unchecked: [secret4.uniqueIdentifier],
            isScreened: env.isScreened,
            isAppScreened: env.isAppScreened,
            name: env.name,
            appName: env.appName
        )
        #expect(mixedBackOne == mixedBackMany)
        #expect(mixedBackMany.contains("\(visibleName) isn’t running now."))
        #expect(mixedBackMany.contains("OpenApp kept its items where they were:"))
        #expect(mixedBackMany.contains("A locked item couldn’t be confirmed or stayed where it was."))
        #expect(!mixedBackMany.contains("Secret"))

        // Unread confirmation items (Sol item-7 follow-up / M-unread): 1 vs many locked unread items produce the
        // exact same count-free message, and mixed unread counts only open items.
        let oneLockedUnread = SwapController.backText(
            oneBucketMemory,
            kept: [],
            seen: SwapController.Seen(unreadItems: [secret1.uniqueIdentifier]),
            unchecked: [],
            isScreened: env.isScreened,
            isAppScreened: env.isAppScreened,
            name: env.name,
            appName: env.appName
        )
        let threeLockedUnread = SwapController.backText(
            oneBucketMemory,
            kept: [],
            seen: SwapController.Seen(unreadItems: [secret1.uniqueIdentifier, secret2.uniqueIdentifier, secret3.uniqueIdentifier]),
            unchecked: [],
            isScreened: env.isScreened,
            isAppScreened: env.isAppScreened,
            name: env.name,
            appName: env.appName
        )
        #expect(oneLockedUnread == threeLockedUnread, "locked unread confirmation items must not leak their count")
        #expect(threeLockedUnread == "Swapped back. A locked item couldn’t be confirmed or stayed where it was.")

        let mixedOneLockedUnread = SwapController.backText(
            oneBucketMemory,
            kept: [],
            seen: SwapController.Seen(unreadItems: [visible.uniqueIdentifier, secret1.uniqueIdentifier]),
            unchecked: [],
            isScreened: env.isScreened,
            isAppScreened: env.isAppScreened,
            name: env.name,
            appName: env.appName
        )
        let mixedTwoLockedUnread = SwapController.backText(
            oneBucketMemory,
            kept: [],
            seen: SwapController.Seen(unreadItems: [visible.uniqueIdentifier, secret1.uniqueIdentifier, secret2.uniqueIdentifier]),
            unchecked: [],
            isScreened: env.isScreened,
            isAppScreened: env.isAppScreened,
            name: env.name,
            appName: env.appName
        )
        #expect(mixedOneLockedUnread == mixedTwoLockedUnread, "mixed unread confirmation counts only open items")
        #expect(mixedTwoLockedUnread.contains("1 item is shown again."))
        #expect(mixedTwoLockedUnread.contains("A locked item couldn’t be confirmed or stayed where it was."))
        #expect(!mixedTwoLockedUnread.contains("3 items"))

        // Exercise the real SwapController.confirmBack all-reads-failed producer (drawn returns nil -> Seen(unreadItems:))
        // with mixed open + locked expected items (Sol B5 / Opus N4).
        var producerMemory = SwapMemory(
            sectionsBefore: [
                visible.uniqueIdentifier: "visible",
                secret1.uniqueIdentifier: "visible",
                secret2.uniqueIdentifier: "visible",
                "com.example.w:W": "hidden",
            ],
            sectionsSwapped: [
                visible.uniqueIdentifier: "hidden",
                secret1.uniqueIdentifier: "hidden",
                secret2.uniqueIdentifier: "hidden",
                "com.example.w:W": "visible",
            ],
            orderBefore: [
                "visible": [visible.uniqueIdentifier, secret1.uniqueIdentifier, secret2.uniqueIdentifier],
                "hidden": ["com.example.w:W"],
            ],
            placesBefore: [
                visible.uniqueIdentifier: .inline,
                secret1.uniqueIdentifier: .inline,
                secret2.uniqueIdentifier: .inline,
            ]
        )
        producerMemory.phase = .swapped
        producerMemory.save()

        let producerController = SwapController()
        producerController.isSwapped = true
        var producerShown: [String] = []
        let producerEnv = SwapEnvironment(
            revealLockAllows: { true },
            layout: {
                SwapLayout(
                    sectionMap: producerMemory.sectionsSwapped,
                    order: ["visible": ["com.example.w:W"], "hidden": [visible.uniqueIdentifier, secret1.uniqueIdentifier, secret2.uniqueIdentifier]]
                )
            },
            canHide: { _ in true },
            layoutApplying: { false },
            layoutEditPending: { false },
            barReadable: { true },
            drawn: { _ in nil },
            drawnOrder: { ["com.example.w:W"] },
            name: env.name,
            appName: env.appName,
            isScreened: env.isScreened,
            isAppScreened: env.isAppScreened,
            membershipSettled: {},
            enterLane: { { } },
            prepare: { [] },
            commit: { _ in { work in Task { @MainActor in await work() } } },
            verifyCommitted: { _ in true },
            applyArrivingOrder: { _ in .done },
            show: { _, text in producerShown.append(text) }
        )
        #expect(producerController.toggle(producerEnv))
        for _ in 0 ..< 600 where producerController.isBusy {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let producerMessage = try #require(producerShown.last)
        #expect(producerMessage.contains("couldn’t check that 1 item is shown again."), "real confirmBack producer counts only open unread items")
        #expect(producerMessage.contains("A locked item couldn’t be confirmed or stayed where it was."))
        #expect(!producerMessage.contains("3 items"))
        #expect(!producerMessage.contains("Secret"))
    }

    @Test("SwapWriteScope refusals screen at announcement, on relock, on membership commit alone, on competing basenames, and fail closed when unresolved")
    func swapWriteScopeRefusalsAreScreenedAtAnnouncementAndRender() async throws {
        let appState = AppState()
        let gate = makeGate(locking: [.hidden])
        let liveController = RebrabSectionController(
            context: nil,
            hider: NoopHider(),
            defaults: defaults,
            ownBundleIDs: []
        )
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        appState.menuBarManager.sectionController = liveController

        let secret = RevealGateTests.item("com.example.secret", "SecretUnnamed")
        let open = RevealGateTests.item("com.example.open", "OpenUnnamed")
        ExplicitLayoutEdit.perform {
            liveController.setSection(.hidden, identifier: secret.uniqueIdentifier)
            liveController.setSection(.visible, identifier: open.uniqueIdentifier)
        }

        let center = NotificationCenter()
        let relay = UnnamedItemRefusalRelay(feedback: appState.layoutFeedback, center: center) { gate }
        defer { _ = relay }

        var announced: [String] = []
        appState.layoutFeedback.announce = { text, _ in announced.append(text) }

        let clockEntry = DrawnItem(
            kind: .systemItem,
            frame: CGRect(x: 1400, y: 0, width: 200, height: 24),
            ownerPID: 1,
            identifier: "com.apple.menuextra.clock",
            childIndex: 0
        )
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [clockEntry])
        let (store, directory) = makeStore(
            table: [
                "status:com.example.secret::Item-0": 200,
                "status:com.example.secret::Item-1": 210,
                "status:com.example.open::Item-0": 224,
                "status:com.example.open::Item-1": 248,
            ],
            snapshot: snapshot
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let secretDisplayName = MenuBarItemDisplayName.displayName(for: secret)
        let openDisplayName = MenuBarItemDisplayName.displayName(for: open)

        // 1. reportUnnamedRefusals under SwapWriteScope screens locked item at announcement and render.
        let table = try #require(store.readTable())
        ExplicitLayoutEdit.perform {
            SwapWriteScope.$active.withValue(true) {
                SwapWriteScope.$arriving.withValue([secret.canonicalIdentifier, open.canonicalIdentifier]) {
                    MechanismPositionStore.$refusalCenter.withValue(center) {
                        store.reportUnnamedRefusals(for: [secret], in: table, peers: [secret, open])
                    }
                }
            }
        }
        await RevealLockFixture.yield { !announced.isEmpty }
        let lockedUnnamedAnnouncement = try #require(announced.last)
        #expect(lockedUnnamedAnnouncement.contains("Couldn’t move a locked item"))
        #expect(!lockedUnnamedAnnouncement.contains("Secret"))
        #expect(!lockedUnnamedAnnouncement.contains(secretDisplayName))
        #expect(appState.layoutFeedback.refusal?.title == "Couldn’t move a locked item")
        #expect(appState.layoutFeedback.displayedRefusal(using: gate)?.title == "Couldn’t move a locked item")

        // 2. reportRenumbered keeps original pairing owner even when an unrelated running process shares the executable basename (Sol S2).
        let competingProcessName = ProcessInfo.processInfo.processName
        let competingBasenameStamp = UnnamedPairing.Stamp(
            location: competingProcessName,
            mapping: UnnamedItems.mapping(at: competingProcessName, snapshot: snapshot, table: table),
            itemIdentifier: secret.uniqueIdentifier,
            ownerBundleID: "com.example.secret"
        )
        ExplicitLayoutEdit.perform {
            SwapWriteScope.$active.withValue(true) {
                SwapWriteScope.$arriving.withValue([open.canonicalIdentifier]) {
                    MechanismPositionStore.$refusalCenter.withValue(center) {
                        store.reportRenumbered(.init(stamps: [competingBasenameStamp]))
                    }
                }
            }
        }
        await RevealLockFixture.yield { announced.count >= 2 }
        #expect(announced.last?.contains("Couldn’t move a locked item") == true, "competing running basename must not disable screening of original locked owner")
        #expect(announced.last?.contains(competingProcessName) == false)

        // 2b. Pairing wiring (MechanismPositionStore+Identity.unnamedKey, Opus S2, Opus N3 / M-pairing-stamp, M-pairing-name):
        // pairing captures itemIdentifier, ownerBundleID, and verified ownerDisplayName (only when live PID's bundle agrees).
        let secretDrawn = DrawnItem(
            kind: .statusItem,
            frame: secret.bounds,
            ownerPID: 200,
            bundleID: "com.example.secret",
            childIndex: 0
        )
        let pairingSnapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [secretDrawn, clockEntry])
        let (pairingStore, pairingDirectory) = makeStore(
            table: ["status:com.example.secret::Item-0": 200],
            snapshot: pairingSnapshot
        )
        defer { try? FileManager.default.removeItem(at: pairingDirectory) }
        #expect(pairingStore.beginEdit())
        let pairedTable = try #require(pairingStore.readTable())
        let pairedResult = MechanismPositionStore.$runningAppForPID.withValue({ pid in
            pid == 200 ? (bundleID: "com.example.secret", localizedName: "SecretApp") : nil
        }) {
            pairingStore.unnamedKey(
                of: secret,
                at: ["com.example.secret"],
                snapshot: pairingSnapshot,
                table: pairedTable
            )
        }
        let pairedKey = try #require(pairedResult?.key)
        let capturedStamp = try #require(pairingStore.unnamed.paired[pairedKey])
        pairingStore.endEdit()
        #expect(capturedStamp.itemIdentifier == secret.uniqueIdentifier, "unnamedKey captures original itemIdentifier")
        #expect(capturedStamp.ownerBundleID == "com.example.secret", "unnamedKey captures original ownerBundleID")
        #expect(capturedStamp.ownerDisplayName == "SecretApp", "unnamedKey captures verified ownerDisplayName when PID bundle agrees")

        // Mismatched bundle at pairing time rejects live localizedName (Opus N3 / M-pairing-name).
        #expect(pairingStore.beginEdit())
        _ = MechanismPositionStore.$runningAppForPID.withValue({ pid in
            pid == 200 ? (bundleID: "com.example.impostor", localizedName: "ImpostorApp") : nil
        }) {
            pairingStore.unnamedKey(
                of: secret,
                at: ["com.example.secret"],
                snapshot: pairingSnapshot,
                table: pairedTable
            )
        }
        let mismatchedPairingStamp = try #require(pairingStore.unnamed.paired[pairedKey])
        pairingStore.endEdit()
        #expect(mismatchedPairingStamp.ownerDisplayName == nil, "pairing must not capture localizedName when live PID bundle disagrees")

        let countBeforePaired = announced.count
        ExplicitLayoutEdit.perform {
            SwapWriteScope.$active.withValue(true) {
                SwapWriteScope.$arriving.withValue([open.canonicalIdentifier]) {
                    MechanismPositionStore.$refusalCenter.withValue(center) {
                        pairingStore.reportRenumbered(.init(stamps: [capturedStamp]))
                    }
                }
            }
        }
        await RevealLockFixture.yield { announced.count > countBeforePaired }
        #expect(announced.last?.contains("Couldn’t move a locked item") == true, "captured pairing stamp screens locked owner")
        #expect(announced.last?.contains("com.example.secret") == false)
        #expect(announced.last?.contains("SecretApp") == false)

        // 3. Unlocked known owner in same swap is NOT falsely screened.
        let openStamp = UnnamedPairing.Stamp(
            location: "com.example.open",
            mapping: UnnamedItems.mapping(at: "com.example.open", snapshot: snapshot, table: table),
            itemIdentifier: open.uniqueIdentifier,
            ownerBundleID: "com.example.open"
        )
        ExplicitLayoutEdit.perform {
            SwapWriteScope.$active.withValue(true) {
                SwapWriteScope.$arriving.withValue([secret.canonicalIdentifier, open.canonicalIdentifier]) {
                    MechanismPositionStore.$refusalCenter.withValue(center) {
                        store.reportRenumbered(.init(stamps: [openStamp]))
                    }
                }
            }
        }
        await RevealLockFixture.yield { announced.count >= 3 }
        #expect(announced.last?.contains("com.example.open") == true, "unlocked app in same swap is not falsely screened")

        // 4. Unresolved owner (exited non-/Applications executable with NO bundle ID) fails closed even when arriving items are Visible (Opus N2).
        let unresolvedStamp = UnnamedPairing.Stamp(
            location: "UnknownExitedHelper",
            mapping: UnnamedItems.mapping(at: "UnknownExitedHelper", snapshot: snapshot, table: table)
        )
        ExplicitLayoutEdit.perform {
            SwapWriteScope.$active.withValue(true) {
                SwapWriteScope.$arriving.withValue([open.canonicalIdentifier]) {
                    MechanismPositionStore.$refusalCenter.withValue(center) {
                        store.reportRenumbered(.init(stamps: [unresolvedStamp]))
                    }
                }
            }
        }
        await RevealLockFixture.yield { announced.count >= 4 }
        #expect(announced.last?.contains("Couldn’t move a locked item") == true, "unresolved owner fails closed while any section lock is active")
        #expect(announced.last?.contains("UnknownExitedHelper") == false)

        // 5. Membership commit alone (NO grant change, NO switch change) invalidates observation and re-screens a visible refusal (Sol S1, Opus S2).
        ExplicitLayoutEdit.perform {
            SwapWriteScope.$active.withValue(true) {
                SwapWriteScope.$arriving.withValue([open.canonicalIdentifier]) {
                    MechanismPositionStore.$refusalCenter.withValue(center) {
                        store.reportUnnamedRefusals(for: [open], in: table, peers: [open])
                    }
                }
            }
        }
        await RevealLockFixture.yield { announced.count >= 5 }
        #expect(appState.layoutFeedback.displayedRefusal(using: gate)?.title.contains(openDisplayName) == true, "open item is unscreened while in Visible")

        let observedLayoutInvalidation = Mutex(false)
        withObservationTracking {
            _ = appState.layoutFeedback.displayedRefusal(using: gate)
        } onChange: {
            observedLayoutInvalidation.withLock { $0 = true }
        }
        // Move `open` into already-locked Hidden with zero grant or lock-switch changes.
        let revBefore = gate.settingsRevision
        try #require(ExplicitLayoutEdit.perform {
            liveController.setSection(.hidden, identifier: open.uniqueIdentifier)
        })
        #expect(gate.settingsRevision == revBefore && gate.sectionGrants.isEmpty, "no grant or switch changed")
        #expect(observedLayoutInvalidation.withLock { $0 }, "controller layoutChanges must invalidate observation of visible refusal")
        #expect(appState.layoutFeedback.displayedRefusal(using: gate)?.title == "Couldn’t move a locked item", "membership commit alone re-screens the visible refusal")

        // 6. Posted while unlocked, then Hidden relocks while notice is on screen: render dynamically screens it.
        #expect(await gate.unlock([.hidden]))
        ExplicitLayoutEdit.perform {
            SwapWriteScope.$active.withValue(true) {
                SwapWriteScope.$arriving.withValue([secret.canonicalIdentifier]) {
                    MechanismPositionStore.$refusalCenter.withValue(center) {
                        store.reportUnnamedRefusals(for: [secret], in: table, peers: [secret])
                    }
                }
            }
        }
        await RevealLockFixture.yield { announced.count >= 6 }
        #expect(appState.layoutFeedback.displayedRefusal(using: gate)?.title.contains(secretDisplayName) == true, "unscreened while unlocked")
        gate.relock()
        #expect(appState.layoutFeedback.displayedRefusal(using: gate)?.title == "Couldn’t move a locked item", "relock dynamically screens active notice")

        // 7. Item-only ScreenTarget (empty ownerIdentifiers, failClosed == false) observes layoutRevision in BOTH
        // directions: Visible -> locked Hidden AND initially screened locked Hidden -> Visible (Sol S1).
        let itemOnly = RevealGateTests.item("com.example.itemonly", "ItemOnlyVisible")
        try #require(ExplicitLayoutEdit.perform {
            liveController.setSection(.visible, identifier: itemOnly.uniqueIdentifier)
        })
        appState.layoutFeedback.post(
            LayoutBarFeedbackCenter.Refusal(
                title: "Couldn’t move ItemOnlyVisible",
                message: "Try again.",
                screenTarget: LayoutBarFeedbackCenter.ScreenTarget(
                    itemIdentifiers: [itemOnly.uniqueIdentifier],
                    ownerIdentifiers: [],
                    failClosedWhenOwnerUnresolved: false,
                    screenedTitle: "Couldn’t move a locked item"
                )
            )
        )
        #expect(appState.layoutFeedback.displayedRefusal(using: gate)?.title == "Couldn’t move ItemOnlyVisible")
        let itemOnlyToLocked = Mutex(false)
        withObservationTracking {
            _ = appState.layoutFeedback.displayedRefusal(using: gate)
        } onChange: {
            itemOnlyToLocked.withLock { $0 = true }
        }
        try #require(ExplicitLayoutEdit.perform {
            liveController.setSection(.hidden, identifier: itemOnly.uniqueIdentifier)
        })
        #expect(itemOnlyToLocked.withLock { $0 }, "item-only target with empty ownerIdentifiers must observe layoutRevision")
        #expect(appState.layoutFeedback.displayedRefusal(using: gate)?.title == "Couldn’t move a locked item")

        let screenedToOpen = Mutex(false)
        withObservationTracking {
            _ = appState.layoutFeedback.displayedRefusal(using: gate)
        } onChange: {
            screenedToOpen.withLock { $0 = true }
        }
        try #require(ExplicitLayoutEdit.perform {
            liveController.setSection(.visible, identifier: itemOnly.uniqueIdentifier)
        })
        #expect(screenedToOpen.withLock { $0 }, "initially screened target moving out of locked section must observe layoutRevision")
        #expect(appState.layoutFeedback.displayedRefusal(using: gate)?.title == "Couldn’t move ItemOnlyVisible")

        // 8. Recycled PID pointing to a different locked app never leaks the replacement app's name (Sol S2 / M-owner-pid).
        try #require(ExplicitLayoutEdit.perform {
            liveController.setSection(.visible, identifier: open.uniqueIdentifier)
        })
        var recycledPIDStamp = UnnamedPairing.Stamp(
            location: "com.example.open",
            mapping: UnnamedItems.mapping(at: "com.example.open", snapshot: snapshot, table: table),
            itemIdentifier: open.uniqueIdentifier,
            ownerBundleID: "com.example.open",
            ownerDisplayName: "OpenApp"
        )
        recycledPIDStamp.ownerPID = 4242
        let countBeforeRecycled = announced.count
        ExplicitLayoutEdit.perform {
            SwapWriteScope.$active.withValue(true) {
                SwapWriteScope.$arriving.withValue([open.canonicalIdentifier]) {
                    MechanismPositionStore.$refusalCenter.withValue(center) {
                        MechanismPositionStore.$runningAppForPID.withValue({ pid in
                            pid == 4242 ? (bundleID: "com.example.secret", localizedName: "SecretVault") : nil
                        }) {
                            store.reportRenumbered(.init(stamps: [recycledPIDStamp]))
                        }
                    }
                }
            }
        }
        await RevealLockFixture.yield { announced.count > countBeforeRecycled }
        let recycledAnnouncement = try #require(announced.last)
        #expect(recycledAnnouncement.contains("OpenApp"), "mismatched recycled PID falls back to verified pairing name")
        #expect(!recycledAnnouncement.contains("SecretVault"), "recycled PID must never leak replacement locked app name")

        // 8b. Nil-bundle helper whose PID is recycled to an app whose bundleID equals `stamp.location` never adopts
        // that live app's name (Sol S1 / Should-fix 6 / M-nil-bundle-pid).
        var nilBundleCollisionStamp = UnnamedPairing.Stamp(
            location: "Helper",
            mapping: UnnamedItems.mapping(at: "Helper", snapshot: snapshot, table: table),
            itemIdentifier: nil,
            ownerBundleID: nil,
            ownerDisplayName: nil
        )
        nilBundleCollisionStamp.ownerPID = 4242
        let countBeforeNilBundle = announced.count
        ExplicitLayoutEdit.perform {
            MechanismPositionStore.$refusalCenter.withValue(center) {
                MechanismPositionStore.$runningAppForPID.withValue({ pid in
                    pid == 4242 ? (bundleID: "Helper", localizedName: "RecycledLockedApp") : nil
                }) {
                    store.reportRenumbered(.init(stamps: [nilBundleCollisionStamp]))
                }
            }
        }
        await RevealLockFixture.yield { announced.count > countBeforeNilBundle }
        let nilBundleAnnouncement = try #require(announced.last)
        #expect(nilBundleAnnouncement.contains("Helper"), "nil-bundle stamp keeps its own location label")
        #expect(!nilBundleAnnouncement.contains("RecycledLockedApp"), "location string must never stand in for a captured bundle ID")

        // 9. A refusal outside SwapWriteScope carries its target too (H-LOCK PR 6b, 2.7); only a swap's fails closed when unresolved.
        let countBeforeGeneral = announced.count
        ExplicitLayoutEdit.perform {
            MechanismPositionStore.$refusalCenter.withValue(center) {
                store.reportRenumbered(.init(stamps: [competingBasenameStamp]))
            }
        }
        await RevealLockFixture.yield { announced.count > countBeforeGeneral }
        #expect(appState.layoutFeedback.refusal?.screenTarget?.failClosedWhenOwnerUnresolved == false)
        appState.layoutFeedback.clear()
    }

    /// Non-regression characterization check: recovery (`tradeBackAndClear` via `tradeSwapBack`) is exempt from
    /// reveal-lock authorization and never consults `revealLockAllows`.
    @Test("Recovery tradeSwapBack remains exempt while Hidden is locked")
    func recoveryTradeBackAndClearRemainsExemptUnderLock() async {
        let appState = AppState()
        let gate = makeGate(locking: [.hidden])
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)

        let a = "com.example.a:A"
        let w = "com.example.w:W"
        let controller = RecordingSectionController(order: [.visible: [w], .hidden: [a]])
        controller.sectionAssignment = [w: .visible, a: .hidden]
        appState.menuBarManager.sectionController = controller

        var memory = SwapMemory(
            sectionsBefore: [a: "visible", w: "hidden"],
            sectionsSwapped: [a: "hidden", w: "visible"],
            orderBefore: ["visible": [a], "hidden": [w]]
        )
        memory.phase = .swapped
        memory.save()
        appState.menuBarManager.swap.isSwapped = true

        await appState.menuBarManager.tradeSwapBack(appState: appState)

        #expect(controller.sectionItemOrder[.visible]?.contains(a) == true, "A returns to Visible during recovery")
        #expect(controller.sectionItemOrder[.hidden]?.contains(w) == true, "W returns to Hidden during recovery")
        #expect(SwapMemory.load() == nil && !appState.menuBarManager.isSwapped)
        #expect(script.asked == 0, "recovery never raises the reveal-lock dialog")
    }

    @Test("Live Swap Back prepare() handoff survives only its own hide with original deadline, and rejects empty-slot relock, relock(keeping:), superseding grants, hard relocks, and concurrent ops; a presentation's own unlock and close leave it")
    func liveSwapBackSurvivesOwnPrepareHideButStopsOnHardRelockOrExpiry() async throws {
        let appState = AppState()
        let gate = makeGate(locking: [.hidden, .alwaysHidden])
        let controller = RecordingSectionController()
        appState.menuBarManager.sectionController = controller
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        for section in appState.menuBarManager.sections {
            section.appState = appState
        }

        let hidden = try #require(appState.menuBarManager.section(withName: .hidden))
        func revealHidden() {
            hidden.desiredState = .showSection
            controller.hiddenSections.remove(.hidden)
            controller.revealedSection = .hidden
        }
        func hideHidden() {
            hidden.desiredState = .hideSection
            controller.hiddenSections.insert(.hidden)
            controller.revealedSection = nil
        }

        // 1. Survives own prepare() hide, then stops on hard relock.
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let env = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        #expect(env.revealLockAllows())
        _ = env.prepare()
        #expect(gate.isLocked(.hidden), "prepare() hid Hidden and relocked the gate")
        #expect(env.revealLockAllows(), "swap stays authorized through keptByUnreadGrab after its own prepare()")
        gate.relockAndHide()
        #expect(!env.revealLockAllows(), "hard relock after prepare() refuses commit")

        // 2. Original deadline is preserved, NEVER reset at prepare() (Opus S1 / M-extend).
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let expiringEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        clock.advance(.seconds(240))
        _ = expiringEnv.prepare()
        #expect(expiringEnv.revealLockAllows())
        clock.advance(.seconds(59))
        #expect(expiringEnv.revealLockAllows(), "still within the remaining 60 s of the original 300 s grant")
        clock.advance(.seconds(1))
        #expect(!expiringEnv.revealLockAllows(), "original grant deadline caps commit after prepare(); never extended")

        // 3. Post-prepare empty-slot relock() without granting Hidden again refuses (Sol B1 / M-empty-relock).
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let emptyRelockEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        _ = emptyRelockEnv.prepare()
        #expect(gate.sectionGrants.isEmpty)
        #expect(emptyRelockEnv.revealLockAllows())
        gate.relock()
        #expect(!emptyRelockEnv.revealLockAllows(), "any later benign relock() — even on an empty slot — ends the token")

        // 4. A presentation's own Unlock of Always Hidden, and its close, after prepare() leave the token and the swap
        //    revision alone: a presentation grant never authorized the swap, and lives apart from the global grants (06#8).
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let presCloseEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        _ = presCloseEnv.prepare()
        #expect(presCloseEnv.revealLockAllows())
        let presID = UUID()
        gate.presentationOpened(presID)
        let revBeforePresUnlock = gate.swapRelockRevision
        await gate.unlockForPresentation([.alwaysHidden], presentationID: presID)
        #expect(!gate.isLocked(.alwaysHidden, for: presID) && gate.isLocked(.alwaysHidden) && gate.isLocked(.hidden))
        gate.presentationClosed(presID)
        #expect(gate.swapRelockRevision == revBeforePresUnlock, "a presentation's unlock and close never move swapRelockRevision")
        #expect(presCloseEnv.revealLockAllows(), "nor end a swap token")
        gate.relock()
        #expect(!presCloseEnv.revealLockAllows(), "a benign relock still does")

        // 5. Pre-prepare relock(keeping: [.hidden]) revoking Always Hidden ends a live-grant token (Sol B1).
        #expect(await gate.unlock([.hidden, .alwaysHidden]))
        let keepingHiddenEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        #expect(keepingHiddenEnv.revealLockAllows())
        gate.relock(keeping: [.hidden])
        #expect(!gate.isLocked(.hidden) && gate.isLocked(.alwaysHidden))
        #expect(!keepingHiddenEnv.revealLockAllows(), "relock(keeping: [.hidden]) revoking another section ends a pre-prepare token")
        gate.relock()

        // 6. Second Hidden grant + benign relock during order read refuses; superseding grant does not adopt token (M-adopt, M-seq).
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let secondGrantEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        _ = secondGrantEnv.prepare()
        #expect(secondGrantEnv.revealLockAllows(), "valid immediately after own prepare() hide")
        #expect(await gate.unlock([.hidden]))
        #expect(!secondGrantEnv.revealLockAllows(), "a superseding grant must not adopt a consumedByOwnHide token")
        gate.relock()
        #expect(!secondGrantEnv.revealLockAllows(), "a second grant followed by benign relock during order read refuses")

        // 7. Concurrent operation minted on same live grant does not ride on another operation's own hide.
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let firstOpEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        let secondOpEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        _ = firstOpEnv.prepare()
        #expect(firstOpEnv.revealLockAllows(), "first operation survives its own hide")
        #expect(!secondOpEnv.revealLockAllows(), "second operation's token ends when first operation hides Hidden")

        // 8. If nothing was revealed when prepare() ran, a later benign relock still ends the token.
        hideHidden()
        #expect(hidden.isHidden)
        #expect(await gate.unlock([.hidden]))
        let unrevealedEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        _ = unrevealedEnv.prepare()
        #expect(!gate.isLocked(.hidden), "nothing was revealed so prepare() did not relock")
        #expect(unrevealedEnv.revealLockAllows())
        gate.relock()
        #expect(!unrevealedEnv.revealLockAllows(), "later benign relock ends a token whose prepare() hid nothing")

        // 9. Targeted item-grant revocation after prepare() (via presentationEnded -> endItemGrant) ends the handoff (Sol B1 / M-item-revoke).
        let tempItem = "com.example.temp:Item"
        RevealLockFixture.assign([tempItem: .alwaysHidden], in: defaults)
        #expect(await gate.unlockingItem(tempItem, origin: .request))
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let itemRevokeEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        _ = itemRevokeEnv.prepare()
        #expect(itemRevokeEnv.revealLockAllows())
        // #424: a presentation ends only the grant it was given, by its ID.
        let tempGrantID = try #require(gate.itemGrants[SectionLayoutRecord.key(tempItem)]?.last?.id)
        AppSectionControlContext(appState: appState, revealAttribution: RevealAttribution()).presentationEnded(tempItem, grantID: tempGrantID)
        #expect(!itemRevokeEnv.revealLockAllows(), "ending a live item grant via presentationEnded/endItemGrant after prepare() must invalidate the handoff")

        // 9b. Recorded Swap Back with unknownGrab and landedOrder: replacing a live item grant via give(item:)
        // (noteOpening) inside the injected drawnOrder callback keeps Hidden's slot, securityGeneration, epoch, and
        // clock fixed yet refuses Swap Back with the lock notice, unchanged membership, and unchanged journal (Sol B3 / M-item-replace).
        do {
            let routeDefaults = try RevealLockFixture.defaults()
            let routeAppState = AppState()
            let routeGate = RevealLockFixture.gate(script, clock, routeDefaults, locking: [.hidden, .alwaysHidden])
            let routeController = RebrabSectionController(
                context: nil,
                hider: NoopHider(),
                defaults: routeDefaults,
                ownBundleIDs: []
            )
            let startMap = ["com.example.a:A": "hidden", "com.example.w:W": "visible", tempItem: "alwaysHidden"]
            let startOrder = ["visible": ["com.example.w:W"], "hidden": ["com.example.a:A"], "alwaysHidden": [tempItem]]
            ExplicitLayoutEdit.perform {
                routeController.applyProfileLayout(itemSectionMap: startMap, itemOrder: startOrder)
            }
            routeAppState.menuBarManager.sectionController = routeController
            routeAppState.menuBarManager.revealGate = routeGate
            routeAppState.itemManager.appState = routeAppState
            routeGate.attach(routeAppState.menuBarManager)
            for section in routeAppState.menuBarManager.sections {
                section.appState = routeAppState
            }

            #expect(await routeGate.unlockingItem(tempItem, origin: .request))
            let itemKey = SectionLayoutRecord.key(tempItem)
            let originalGrant = try #require(routeGate.itemGrants[itemKey])
            let routeHidden = try #require(routeAppState.menuBarManager.section(withName: .hidden))
            routeController.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
            routeHidden.desiredState = .showSection
            #expect(!routeHidden.isHidden, "Hidden is revealed before recorded Swap Back starts")
            #expect(await routeGate.unlock([.hidden]))
            let initialMembership = routeController.sectionAssignment
            let initialOrder = routeController.sectionItemOrder

            var routeMemory = SwapMemory(
                sectionsBefore: ["com.example.a:A": "visible", "com.example.w:W": "hidden", tempItem: "alwaysHidden"],
                sectionsSwapped: startMap,
                orderBefore: ["visible": ["com.example.a:A"], "hidden": ["com.example.w:W"], "alwaysHidden": [tempItem]]
            )
            routeMemory.phase = .swapped
            routeMemory.unknownGrab = true
            routeMemory.landedOrder = ["com.example.w:W"]
            routeMemory.save()
            defer {
                SwapMemory.clear()
                routeGate.endItemGrant(tempItem)
            }

            let liveEnv = SwapEnvironment.live(appState: routeAppState, manager: routeAppState.menuBarManager)
            let routeSwap = SwapController()
            routeSwap.isSwapped = true
            var drawnOrderCalls = 0
            var allowedBeforeReplace = false
            var routeShown: [String] = []
            let swapEnv = SwapEnvironment(
                revealLockAllows: liveEnv.revealLockAllows,
                layout: { SwapLayout(sectionMap: startMap, order: startOrder) },
                canHide: { _ in true },
                layoutApplying: { false },
                layoutEditPending: { false },
                barReadable: { true },
                drawn: { _ in [:] },
                drawnOrder: {
                    drawnOrderCalls += 1
                    allowedBeforeReplace = liveEnv.revealLockAllows()
                    let genBefore = routeGate.securityGeneration
                    let epochBefore = routeGate.settings.epoch
                    let elapsedBefore = self.clock.elapsed
                    #expect(routeGate.sectionGrants[.hidden] == nil, "own prepare() already consumed Hidden grant")
                    #expect(routeGate.itemGrants[itemKey] == originalGrant, "original item grant survived prepare()")
                    routeGate.noteOpening(tempItem)
                    // #424 keeps overlapping opens as separate grants: the open adds one at the same deadline.
                    #expect(
                        routeGate.itemGrants[itemKey]?.last?.id != originalGrant.last?.id
                            && routeGate.itemGrants[itemKey]?.last?.deadline == originalGrant.last?.deadline,
                        "drawnOrder added an item grant at the same deadline"
                    )
                    #expect(
                        routeGate.sectionGrants[.hidden] == nil
                            && routeGate.securityGeneration == genBefore
                            && routeGate.settings.epoch == epochBefore
                            && self.clock.elapsed == elapsedBefore,
                        "replacing the item grant kept Hidden's slot, generation, epoch, and clock fixed"
                    )
                    return ["com.example.w:W"]
                },
                name: { $0 },
                membershipSettled: {},
                enterLane: { { } },
                prepare: liveEnv.prepare,
                restorePrepared: liveEnv.restorePrepared,
                commit: liveEnv.commit,
                commitAuthorized: liveEnv.commitAuthorized,
                verifyCommitted: { _ in true },
                applyArrivingOrder: { _ in .done },
                show: { _, text in routeShown.append(text) }
            )

            #expect(routeSwap.toggle(swapEnv))
            await settle(routeSwap)

            #expect(drawnOrderCalls == 1, "recorded Swap Back reached drawnOrder for unknownGrab")
            #expect(allowedBeforeReplace, "handoff survived own prepare() up to drawnOrder")
            #expect(!liveEnv.revealLockAllows(), "replacing a live item grant via give(item:) advanced swapRelockRevision and ended the handoff")
            #expect(routeShown.contains(SwapController.hiddenLockedText), "refused Swap Back showed the lock notice")
            #expect(routeController.sectionAssignment == initialMembership, "controller membership stayed unchanged on refusal")
            #expect(routeController.sectionItemOrder == initialOrder, "controller order stayed unchanged on refusal")
            #expect(SwapMemory.load() == routeMemory, "SwapMemory journal stayed untouched on refusal")
            #expect(routeSwap.isSwapped, "isSwapped stayed true on refusal")
        }

        // 9c. Ending OR replacing an item grant INSIDE the own-hide window counts as unattributed and refuses (Sol B3, Opus S2 / M-item-revoke-in-hide, M-item-replace-in-hide).
        #expect(await gate.unlockingItem(tempItem, origin: .request))
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let inHideRevokeAuth = try #require(gate.immediateSwapAuthorization())
        let inHideGrantID = try #require(gate.itemGrants[SectionLayoutRecord.key(tempItem)]?.last?.id)
        let afterInHideRevoke = gate.consumeSwapGrantDuringOwnHide(inHideRevokeAuth) { token in
            AppSectionControlContext(appState: appState, revealAttribution: RevealAttribution()).presentationEnded(tempItem, grantID: inHideGrantID)
            hidden.hide(using: appState.menuBarManager, ownSwapHide: token)
        }
        #expect(!gate.allowsSwapCommit(afterInHideRevoke), "ending a live item grant inside hide() must reject the handoff")

        #expect(await gate.unlockingItem(tempItem, origin: .request))
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let inHideReplaceAuth = try #require(gate.immediateSwapAuthorization())
        let afterInHideReplace = gate.consumeSwapGrantDuringOwnHide(inHideReplaceAuth) { token in
            gate.noteOpening(tempItem)
            hidden.hide(using: appState.menuBarManager, ownSwapHide: token)
        }
        #expect(!gate.allowsSwapCommit(afterInHideReplace), "replacing a live item grant inside hide() must reject the handoff")
        gate.endItemGrant(tempItem)

        // 10. Explicit one-shot attribution rejects: (a) bare relock(), (b) ordinary reentrant section.hide(),
        // (c) independent relock(keeping: [.hidden]) revoking Always Hidden inside hide() (isolates M-keeping-revocation!),
        // (d) reusing a consumed one-shot token, and (e) nested consumeSwapGrantDuringOwnHide (Sol B4, B5, Opus N5).
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let unattrAuth = try #require(gate.immediateSwapAuthorization())
        let afterUnattr = gate.consumeSwapGrantDuringOwnHide(unattrAuth) { token in
            hidden.hide(using: appState.menuBarManager, ownSwapHide: token)
            gate.relock()
        }
        #expect(!gate.allowsSwapCommit(afterUnattr), "an unattributed relock inside hide() must not be absorbed by the handoff")

        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let reentrantHideAuth = try #require(gate.immediateSwapAuthorization())
        let afterReentrantHide = gate.consumeSwapGrantDuringOwnHide(reentrantHideAuth) { token in
            hidden.hide(using: appState.menuBarManager, ownSwapHide: token)
            // Ordinary section.hide() passes no token and must not borrow ambient attribution.
            hidden.hide()
        }
        #expect(!gate.allowsSwapCommit(afterReentrantHide), "reentrant ordinary section.hide() inside hide() must end the token")

        revealHidden()
        #expect(await gate.unlock([.hidden, .alwaysHidden]))
        let keepingInsideHideAuth = try #require(gate.immediateSwapAuthorization())
        let afterKeepingInsideHide = gate.consumeSwapGrantDuringOwnHide(keepingInsideHideAuth) { token in
            // Independent keeping relock revoking Always Hidden before the permitted hide (isolates M-keeping-revocation).
            gate.relock(keeping: [.hidden])
            hidden.hide(using: appState.menuBarManager, ownSwapHide: token)
        }
        #expect(!gate.allowsSwapCommit(afterKeepingInsideHide), "independent relock(keeping: [.hidden]) revoking Always Hidden inside hide() must reject the handoff")

        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let doubleUseAuth = try #require(gate.immediateSwapAuthorization())
        let afterDoubleUse = gate.consumeSwapGrantDuringOwnHide(doubleUseAuth) { token in
            hidden.hide(using: appState.menuBarManager, ownSwapHide: token)
            // Passing the already-consumed one-shot token a second time must be rejected.
            gate.relock(ownSwapHide: token)
        }
        #expect(!gate.allowsSwapCommit(afterDoubleUse), "one-shot token cannot attribute a second relock")

        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let nestedOuterAuth = try #require(gate.immediateSwapAuthorization())
        var nestedInnerResult: RevealGate.SwapAuthorization?
        let afterNestedOuter = gate.consumeSwapGrantDuringOwnHide(nestedOuterAuth) { token in
            nestedInnerResult = gate.consumeSwapGrantDuringOwnHide(nestedOuterAuth) { innerToken in
                hidden.hide(using: appState.menuBarManager, ownSwapHide: innerToken)
            }
            hidden.hide(using: appState.menuBarManager, ownSwapHide: token)
        }
        #expect(!gate.allowsSwapCommit(afterNestedOuter), "nested consumeSwapGrantDuringOwnHide must refuse outer handoff")
        if let nestedInnerResult {
            #expect(!gate.allowsSwapCommit(nestedInnerResult), "nested consumeSwapGrantDuringOwnHide must refuse inner handoff")
        }

        // 11. Real Rebrab Bar (ThawBarPanel) close path: Swap Back started while Hidden is shown in the Rebrab Bar
        // drives real ThawBar.swift:520 close(ownSwapHide:) and succeeds; dropping ownSwapHide there fails (Opus S2, Blocking 4 / M-bar-close-attr).
        hideHidden()
        let panel = ThawBarPanel()
        panel.dismissesOnOutsideClick = false
        appState.menuBarManager.thawBarPanelIfCreated = panel
        panel.performSetup(
            with: appState,
            displayInvalidations: Empty<Void, Never>(),
            displaySettlements: Empty<EnvironmentChange, Never>()
        )
        defer {
            panel.close()
            appState.menuBarManager.thawBarPanelIfCreated = nil
        }
        panel.presentation = .section
        panel.setPresentedSection(.hidden)
        #expect(!hidden.isHidden, "open Rebrab Bar presenting Hidden marks Hidden as revealed")
        #expect(await gate.unlock([.hidden]))
        let barEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        _ = barEnv.prepare()
        #expect(panel.currentSection == nil, "prepare() closed the real Rebrab Bar panel")
        #expect(gate.isLocked(.hidden), "prepare() relocked Hidden")
        #expect(barEnv.revealLockAllows(), "real ThawBarPanel.close(ownSwapHide:) attributed its close relock and preserved the handoff")
        gate.relock()
        #expect(!barEnv.revealLockAllows(), "subsequent relock after Rebrab Bar close still ends the handoff")

        // 12. Section grant issued/replaced outside Hidden after prepare() ends the handoff (Sol B1, B5 / M-section-grants-didset).
        revealHidden()
        #expect(await gate.unlock([.hidden]))
        let otherGrantEnv = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        _ = otherGrantEnv.prepare()
        #expect(otherGrantEnv.revealLockAllows())
        #expect(await gate.unlock([.alwaysHidden]))
        #expect(!otherGrantEnv.revealLockAllows(), "issuing/replacing an Always Hidden grant after prepare() advances swapRelockRevision and ends the handoff")
        gate.relock()
    }
}
