//
//  RevealGateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import os.lock
import Testing
@testable import Thaw

/// Sticky main-actor completion signal so a participant task exiting early before a waiter
/// starts cannot lose its wakeup notification and stall until the registration timeout.
@MainActor
final class RevealLockStickySignal {
    private(set) var isFired = false
    private var handlers: [(id: UUID, handler: @MainActor () -> Void)] = []

    func fire() {
        guard !isFired else { return }
        isFired = true
        let pending = handlers
        handlers.removeAll()
        for entry in pending {
            entry.handler()
        }
    }

    func onFire(id: UUID, _ handler: @escaping @MainActor () -> Void) {
        if isFired {
            handler()
            return
        }
        handlers.append((id: id, handler: handler))
    }

    func remove(id: UUID) {
        handlers.removeAll { $0.id == id }
    }
}

/// MB-SEC-056: what the reveal lock lets through, when it asks, and when it locks again. Each test has its own
/// defaults and clock, and an evaluator that answers from a script.
@MainActor
final class RevealLockScript {
    var canAuthenticate = true
    var outcomes: [RevealGate.Outcome] = []
    private(set) var asked = 0
    private(set) var reasons: [String] = []
    var holdsDialog = false
    private var held: [CheckedContinuation<RevealGate.Outcome, Never>] = []
    private var totalHeldCount = 0
    private var aborted = false
    private var heldWaiters: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []

    var evaluator: RevealGate.Evaluator {
        RevealGate.Evaluator(
            canAuthenticate: { [weak self] in self?.canAuthenticate ?? false },
            offersTouchID: { false },
            authenticate: { [weak self] reason in
                // Weak: a gate's prompt can outlive the test that made it.
                guard let self else { return .dismissed }
                asked += 1
                reasons.append(reason)
                let outcome = outcomes.isEmpty ? .granted : outcomes.removeFirst()
                guard holdsDialog else { return outcome }
                guard !aborted else { return .dismissed }
                return await withCheckedContinuation { continuation in
                    if aborted {
                        continuation.resume(returning: .dismissed)
                        return
                    }
                    held.append(continuation)
                    totalHeldCount += 1
                    notifyHeldWaiters()
                }
            }
        )
    }

    func release(_ outcome: RevealGate.Outcome) {
        let pending = held
        held = []
        pending.forEach { $0.resume(returning: outcome) }
    }

    /// Cancels every currently waiting `waitForHeldPrompt` caller (for example, on early task exit).
    func cancelHeldWaiters() {
        let pending = heldWaiters
        heldWaiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume(returning: false)
        }
    }

    /// Releases every currently held prompt, cancels waiters, and auto-dismisses any late-arriving prompt.
    func abort() {
        aborted = true
        release(.dismissed)
        cancelHeldWaiters()
    }

    /// Deterministically awaits until `count` prompts have registered in `held`, bounded by `timeout`,
    /// task cancellation, `stopIf` sticky participant completion, or `cancelHeldWaiters()` / `abort()`.
    func waitForHeldPrompt(
        _ count: Int,
        timeout: Duration = .seconds(5),
        stopIf earlyExit: RevealLockStickySignal? = nil
    ) async -> Bool {
        guard totalHeldCount < count else { return true }
        guard !aborted, earlyExit?.isFired != true else { return false }
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.expireHeldWaiter(id: waiterID)
        }
        defer {
            timeoutTask.cancel()
            earlyExit?.remove(id: waiterID)
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if totalHeldCount >= count {
                    continuation.resume(returning: true)
                    return
                }
                if aborted || earlyExit?.isFired == true || Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                heldWaiters.append((id: waiterID, target: count, continuation: continuation))
                earlyExit?.onFire(id: waiterID) { [weak self] in
                    self?.expireHeldWaiter(id: waiterID)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.expireHeldWaiter(id: waiterID)
            }
        }
    }

    private func notifyHeldWaiters() {
        let ready = heldWaiters.filter { totalHeldCount >= $0.target }
        heldWaiters.removeAll { totalHeldCount >= $0.target }
        for waiter in ready {
            waiter.continuation.resume(returning: true)
        }
    }

    private func expireHeldWaiter(id: UUID) {
        guard let index = heldWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = heldWaiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }
}

/// A clock the test moves by hand. sleep records what it was asked to wait and returns only when cancelled.
@MainActor
final class RevealLockClock {
    let start = ContinuousClock.now
    private let lockedElapsed = OSAllocatedUnfairLock<Duration>(initialState: .zero)
    var elapsed: Duration {
        get { lockedElapsed.withLock { $0 } }
        set { lockedElapsed.withLock { $0 = newValue } }
    }

    private(set) var waits: [Duration] = []

    var clocks: RevealGate.Clocks {
        let start = self.start
        let lockedElapsed = self.lockedElapsed
        return RevealGate.Clocks(
            // Weak: a gate's wake-up task outlives the test that made it.
            uptime: { [weak self] in self.map { $0.start + $0.elapsed } ?? .now },
            sleep: { [weak self] wait in
                self?.waits.append(wait)
                try? await Task.sleep(for: .seconds(3600))
            },
            nonisolatedUptime: { start + lockedElapsed.withLock { $0 } }
        )
    }

    func advance(_ duration: Duration) {
        elapsed += duration
    }
}

@MainActor
enum RevealLockFixture {
    /// The key a gate keeps its script under (`gate(_:_:_:locking:)`).
    private static let scriptKey = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)

    static func defaults() throws -> UserDefaults {
        let name = "RevealGateTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    static func gate(_ script: RevealLockScript, _ clock: RevealLockClock, _ defaults: UserDefaults, locking sections: [MenuBarSectionName] = [.hidden]) -> RevealGate {
        let settings = RevealGate.Settings(defaults: defaults)
        for section in sections {
            settings.setLocks(true, section)
        }
        let gate = RevealGate(evaluator: script.evaluator, defaults: defaults, clocks: clock.clocks, observesSystem: false)
        gate.notify = { _ in /* Counted where a test cares. */ }
        // The gate keeps its script for as long as it lives. `RevealLockScript.evaluator` holds the script weakly (a
        // prompt can outlive its test), so a script passed inline would otherwise go at once, and every prompt would
        // refuse (`.unavailable`) without asking: an arm that needs a grant would pass without ever reaching its check.
        objc_setAssociatedObject(gate, UnsafeRawPointer(scriptKey), script, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return gate
    }

    /// The saved layout record the gate reads without a live controller, as the settings process does.
    static func assign(_ assignment: [String: MenuBarSectionName], in defaults: UserDefaults) {
        var record = SectionLayoutRecord()
        for (key, section) in assignment {
            _ = record.setSection(section, identifier: key)
        }
        record.save(to: defaults)
    }

    static func yield(until condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() {
            await Task.yield()
        }
    }
}

@MainActor
@Suite("Reveal lock", .timeLimit(.minutes(1)))
struct RevealGateTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    private func gate(locking sections: [MenuBarSectionName] = [.hidden]) -> RevealGate {
        RevealLockFixture.gate(script, clock, defaults, locking: sections)
    }

    @Test("With no lock on, nothing is locked and nothing asks")
    func offByDefault() async {
        let gate = gate(locking: [])
        #expect(gate.lockedSections.isEmpty)
        #expect(await gate.unlocking([.hidden, .alwaysHidden], origin: .request))
        #expect(gate.admits(revealing: .alwaysHidden, origin: .gesture) { /* Not run. */ })
        #expect(script.asked == 0)
        #expect(!gate.isAnyLockOn)
    }

    @Test("A request to a locked section asks once and is let through after Touch ID or the password")
    func requestAsks() async {
        let gate = gate()
        #expect(gate.isLocked(.hidden))
        #expect(!gate.isLocked(.alwaysHidden), "only the switched-on section locks")
        #expect(await gate.unlocking([.hidden], origin: .request))
        #expect(script.asked == 1)
        #expect(!gate.isLocked(.hidden))
        #expect(await gate.unlocking([.hidden], origin: .request), "unlocked, it doesn't ask again")
        #expect(script.asked == 1)
    }

    @Test("A request's reveal runs once the section is unlocked; a hover, scroll or Rebrab's own reveal never asks", arguments: [RevealOrigin.gesture, .automatic])
    func onlyRequestsAsk(origin: RevealOrigin) async {
        let gate = gate()
        var retried = 0
        #expect(!gate.admits(revealing: .hidden, origin: origin) { retried += 1 })
        await RevealLockFixture.yield { false }
        #expect(script.asked == 0)
        #expect(retried == 0)
        #expect(gate.isLocked(.hidden))

        #expect(!gate.admits(revealing: .hidden, origin: .request) { retried += 1 }, "the reveal waits for the answer")
        await RevealLockFixture.yield { retried > 0 }
        #expect(script.asked == 1)
        #expect(retried == 1)
        #expect(gate.admits(revealing: .hidden, origin: origin) { retried += 1 }, "unlocked, any origin goes ahead")
    }

    /// Council round 1, finding 1; round 2, finding 5: a grant covers everything the target shows that a lock is on for.
    @Test("Showing Visible (the Rebrab icon) needs Hidden unlocked; Always Hidden needs both, and one dialog grants both")
    func revealTargets() async {
        let gate = gate(locking: [.hidden, .alwaysHidden])
        #expect(gate.lockedSections(revealing: .visible) == [.hidden])
        #expect(gate.lockedSections(revealing: .alwaysHidden) == [.hidden, .alwaysHidden])
        #expect(await gate.unlocking([.hidden], origin: .request))
        clock.advance(.seconds(4 * 60))
        #expect(!gate.admits(revealing: .alwaysHidden, origin: .request) { /* Granted below. */ })
        await RevealLockFixture.yield { gate.lockedSections.isEmpty }
        #expect(script.asked == 2)
        clock.advance(.seconds(90))
        #expect(gate.lockedSections.isEmpty, "the Always Hidden reveal granted Hidden afresh too")
    }

    @Test("A cancel, a failure or no way to ask keeps the section locked; a cancel by the person says so, one by macOS doesn't")
    func failsClosed() async {
        let gate = gate()
        var notices = 0
        gate.notify = { _ in notices += 1 }
        script.outcomes = [.cancelled]
        #expect(!(await gate.unlocking([.hidden], origin: .request)))
        #expect(notices == 1, "the person's cancel gets the one-line notice")

        clock.advance(RevealGate.pauseAfterCancel)
        script.outcomes = [.dismissed]
        #expect(!(await gate.unlocking([.hidden], origin: .request)))
        #expect(notices == 1, "macOS or Rebrab taking the dialog down says nothing")

        script.outcomes = [.failed]
        #expect(!(await gate.unlocking([.hidden], origin: .request)))
        #expect(notices == 2)

        script.canAuthenticate = false
        #expect(!(await gate.unlocking([.hidden], origin: .request)))
        #expect(script.asked == 3, "with no way to ask, no dialog")
        #expect(notices == 3)
        #expect(gate.isLocked(.hidden))
    }

    @Test("Just after a cancel, the same gesture repeated doesn't raise another dialog")
    func pauseAfterCancel() async {
        let gate = gate()
        script.outcomes = [.cancelled]
        #expect(!(await gate.unlocking([.hidden], origin: .request)))
        clock.advance(.milliseconds(1500))
        #expect(!(await gate.unlocking([.hidden], origin: .request)))
        #expect(script.asked == 1)
        clock.advance(.seconds(1))
        #expect(await gate.unlocking([.hidden], origin: .request))
        #expect(script.asked == 2)
    }

    /// Council round 1, finding 10; round 2, finding 5.
    @Test("Requests for the same purpose share one dialog; turning a lock off waits for it and then asks for itself")
    func oneDialogAtATime() async {
        let gate = gate(locking: [.hidden, .alwaysHidden])
        script.holdsDialog = true
        let hidden = Task { await gate.unlocking([.hidden], origin: .request) }
        await RevealLockFixture.yield { script.asked == 1 }
        let alwaysHidden = Task { await gate.unlocking([.alwaysHidden], origin: .request) }
        let turnOff = Task { await gate.mayTurnOff() }
        await RevealLockFixture.yield { false }
        #expect(script.asked == 1)
        script.release(.granted)
        #expect(await hidden.value)
        #expect(await alwaysHidden.value)
        #expect(gate.lockedSections.isEmpty, "one answer unlocked both")
        await RevealLockFixture.yield { script.asked == 2 }
        #expect(script.asked == 2, "turning a lock off has a dialog of its own")
        script.release(.granted)
        #expect(await turnOff.value)
    }

    /// Council round 2, finding 5: a section hiding (a smart rehide as the dialog takes focus) isn't a relock.
    @Test("A section hiding while the dialog is up loses no answer and raises no second dialog")
    func rehideDuringDialog() async {
        let gate = gate(locking: [.hidden, .alwaysHidden])
        // A grant for relock() to actually end, so the test sees it end one without voiding the answer in flight.
        #expect(await gate.unlocking([.alwaysHidden], origin: .request))
        script.holdsDialog = true
        var retried = 0
        #expect(!gate.admits(revealing: .hidden, origin: .request) { retried += 1 })
        await RevealLockFixture.yield { script.asked == 2 }
        gate.relock()
        #expect(gate.isLocked(.alwaysHidden), "the section hiding ended its grant")
        script.release(.granted)
        await RevealLockFixture.yield { retried > 0 }
        #expect(retried == 1)
        #expect(script.asked == 2)
    }

    @Test("A real relock while the dialog is up grants nothing when it's answered")
    func answerAfterRelock() async {
        let gate = gate()
        script.holdsDialog = true
        var retried = 0
        #expect(!gate.admits(revealing: .hidden, origin: .request) { retried += 1 })
        await RevealLockFixture.yield { script.asked == 1 }
        gate.relockAndHide()
        script.release(.granted)
        await RevealLockFixture.yield { false }
        #expect(retried == 0, "the reveal doesn't run")
        #expect(gate.isLocked(.hidden))
    }

    @Test("An unlock ends when a section hides, at its deadline, and when a lock is turned on again")
    func relocks() async {
        let gate = gate()
        #expect(await gate.unlocking([.hidden], origin: .request))
        gate.relock()
        #expect(gate.isLocked(.hidden), "hiding the section locks it again")

        #expect(await gate.unlocking([.hidden], origin: .request))
        clock.advance(RevealGate.longestUnlock - .seconds(1))
        #expect(!gate.isLocked(.hidden))
        clock.advance(.seconds(1))
        #expect(gate.isLocked(.hidden), "five minutes at most")

        #expect(await gate.unlocking([.hidden], origin: .request))
        gate.settings.setLocks(true, .alwaysHidden)
        #expect(gate.isLocked(.hidden), "turning a lock on, in either process, voids an earlier unlock")
    }

    /// Council round 1, finding 9: the four-minute case.
    @Test("Each grant keeps its own deadline; the wake-up is for the earliest, and a later grant doesn't extend it")
    func perGrantDeadlines() async {
        RevealLockFixture.assign(["com.fx:FX": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.hidden, .alwaysHidden])
        #expect(await gate.unlockingItem("com.fx:FX", origin: .request))
        await RevealLockFixture.yield { clock.waits.count == 1 }
        #expect(clock.waits.last == RevealGate.longestUnlock)
        clock.advance(.seconds(4 * 60))
        #expect(await gate.unlocking([.hidden], origin: .request))
        await RevealLockFixture.yield { clock.waits.count == 2 }
        #expect(clock.waits.last == .seconds(60), "it still wakes for the item's deadline")

        clock.advance(.seconds(60))
        gate.expire()
        await RevealLockFixture.yield { clock.waits.count == 3 }
        #expect(!gate.isOpenedItem(SectionLayoutRecord.key("com.fx:FX")), "the item's grant ended on time")
        #expect(!gate.isLocked(.hidden), "the later section grant runs on")
        #expect(clock.waits.last == .seconds(4 * 60))
    }

    @Test("Turning a lock off asks when macOS can ask, and doesn't when it can't or reports it can't")
    func turningOff() async {
        let gate = gate()
        script.outcomes = [.cancelled]
        #expect(!(await gate.mayTurnOff()))
        clock.advance(RevealGate.pauseAfterCancel)
        #expect(await gate.mayTurnOff())
        script.outcomes = [.unavailable]
        #expect(await gate.mayTurnOff(), "no password set, or no way to show the dialog")
        #expect(script.asked == 3)
        script.canAuthenticate = false
        #expect(await gate.mayTurnOff())
        #expect(script.asked == 3)
    }

    /// The first draft's security review: an item open must not unlock its whole section for a hover to reveal.
    @Test("Opening one item behind a lock lets only that item through, not a hover of its section")
    func itemOpenIsItemScoped() async {
        RevealLockFixture.assign(["com.fx:FX": .hidden, "com.other:O": .hidden, "com.shown:S": .visible], in: defaults)
        let gate = gate()
        #expect(await gate.unlockingItem("com.fx:FX", origin: .request))
        #expect(script.asked == 1)
        #expect(gate.isLocked(.hidden), "the section stays locked")
        #expect(!gate.admits(revealing: .hidden, origin: .gesture) { /* Not run. */ })
        #expect(gate.isOpenedItem(SectionLayoutRecord.key("com.fx:FX")))
        #expect(!gate.isOpenedItem(SectionLayoutRecord.key("com.other:O")))
        #expect(await gate.unlockingItem("com.fx:FX", origin: .request), "the same item again doesn't ask")
        #expect(script.asked == 1)
        #expect(!(await gate.unlockingItem("com.other:O", origin: .automatic)))
        #expect(await gate.unlockingItem("com.shown:S", origin: .automatic), "a Visible item needs nothing")
        clock.advance(RevealGate.longestUnlock)
        #expect(!gate.isOpenedItem(SectionLayoutRecord.key("com.fx:FX")), "five minutes at most")
        #expect(await gate.unlockingItem("com.fx:FX", origin: .request))
        gate.relockAndHide()
        #expect(!gate.isOpenedItem(SectionLayoutRecord.key("com.fx:FX")), "and screen lock or sleep ends it")
    }

    /// Council round 2, finding 8: per-app hiding keeps such an item off the bar, so it asks rather than fail silently.
    @Test("Opening an unlocked item whose app has an item behind a lock asks, then lets it through")
    func itemWithLockedSibling() async {
        RevealLockFixture.assign(["com.mixed:H": .hidden, "com.mixed:A": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        #expect(!gate.isScreened("com.mixed:H"))
        #expect(gate.needsItemGrant("com.mixed:H"))
        #expect(await gate.unlockingItem("com.mixed:H", origin: .request))
        #expect(script.asked == 1)
        #expect(!gate.needsItemGrant("com.mixed:H"), "checked again right before the press, it may open")
    }

    /// Council round 1, finding 4: a Rebrab Bar item click closes the bar, which relocks, then opens the item.
    @Test("An open noted while its item may show survives the bar closing, so it doesn't ask twice")
    func openSurvivesClose() async {
        RevealLockFixture.assign(["com.fx:FX": .hidden, "com.other:O": .hidden], in: defaults)
        let gate = gate()
        #expect(await gate.unlocking([.hidden], origin: .request))
        gate.noteOpening("com.fx:FX")
        gate.relock()
        #expect(gate.isLocked(.hidden))
        #expect(await gate.unlockingItem("com.fx:FX", origin: .request))
        #expect(script.asked == 1, "one prompt for the whole click")

        gate.noteOpening("com.other:O")
        #expect(!gate.isOpenedItem(SectionLayoutRecord.key("com.other:O")), "noting an open while locked grants nothing")
    }

    /// Council round 2, finding 5: the settings process changes a switch through the app.
    @Test("A switch changed over the settings link turns a lock on with every grant ended, and off only after asking")
    func settingsLink() async throws {
        let gate = gate()
        let feature = RevealLockSettingsLink.app { gate }
        let request = try #require(feature.requests[RevealLockSettingsLink.set])
        #expect(await gate.unlocking([.hidden], origin: .request))

        let on = try #require(SettingsLinkPayload.encode(RevealLockSettingsLink.Change(section: .alwaysHidden, on: true)))
        #expect(SettingsLinkPayload.decode(Bool.self, from: try await request(on)) == true)
        #expect(gate.sectionGrants.isEmpty, "turning a lock on ends this process's grants")
        #expect(gate.isLocked(.alwaysHidden))

        script.outcomes = [.cancelled]
        let off = try #require(SettingsLinkPayload.encode(RevealLockSettingsLink.Change(section: .alwaysHidden, on: false)))
        #expect(SettingsLinkPayload.decode(Bool.self, from: try await request(off)) == false)
        #expect(gate.settings.locks(.alwaysHidden), "a cancelled dialog leaves the lock on")
        clock.advance(RevealGate.pauseAfterCancel)
        #expect(SettingsLinkPayload.decode(Bool.self, from: try await request(off)) == true)
        #expect(!gate.settings.locks(.alwaysHidden))
    }

    @Test("Lists leave out what's behind a lock, by assignment: an item drawn in another bucket, and an unassigned sibling")
    func listsScreenByAssignment() async {
        RevealLockFixture.assign(["com.shown:Shown": .visible, "com.buried:Buried": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        let shown = Self.item("com.shown", "Shown")
        let buried = Self.item("com.buried", "Buried")
        let sibling = Self.item("com.buried", "New")
        var cache = MenuBarItemCache(displayID: nil)
        cache[.visible] = [shown]
        // With Always Hidden switched off, its items are drawn in the Hidden bucket.
        cache[.hidden] = [buried, sibling]

        #expect(gate.screened(cache).managedItems == [shown])
        #expect(gate.unlockedItems([shown, buried, sibling]) == [shown])
        #expect(await gate.unlocking([.alwaysHidden], origin: .request))
        #expect(gate.screened(cache).managedItems == [shown, buried, sibling])
    }

    @Test("Without a live controller, as in the settings process, a saved ID is placed by the saved record")
    func screensSavedIdentifiers() {
        RevealLockFixture.assign(["com.quit:Q": .hidden], in: defaults)
        let gate = gate(locking: [.hidden])
        #expect(gate.isScreened("com.quit:Q"), "a quit app's saved item in a locked section")
        #expect(gate.isScreened("com.quit:Other"), "and an unassigned item of the same app")
        #expect(!gate.isScreened("com.elsewhere:E"))
    }

    /// Council round 2, finding 2.
    @Test("proxy-press and move-item act only after a grant; an ambiguous press with a locked candidate is refused")
    func linkRoutes() async {
        RevealLockFixture.assign(["com.fx:FX": .hidden, "com.fx:Two": .visible, "com.solo:S": .hidden, "com.open:O": .visible], in: defaults)
        let gate = gate()
        script.holdsDialog = true
        var acted = 0
        let press = Task { if await gate.admitsPress(of: ["com.solo:S"], bundle: "com.solo") { acted += 1 } }
        await RevealLockFixture.yield { script.asked == 1 }
        #expect(acted == 0, "nothing is pressed before the answer")
        script.release(.cancelled)
        await press.value
        #expect(acted == 0)

        // Past the pause after that cancel, and with dialogs answered at once, so only the refusal itself keeps these from asking.
        clock.advance(RevealGate.pauseAfterCancel)
        script.holdsDialog = false
        script.outcomes = [.granted]
        #expect(!(await gate.admitsPress(of: ["com.fx:FX", "com.fx:Two"], bundle: "com.fx")), "which item would be pressed isn't known")
        #expect(!(await gate.admitsPress(of: [], bundle: "com.fx")), "nor is it with no item listed, the app's saved one locked")
        #expect(!(await gate.admitsPress(of: [], bundle: "com.unlisted")), "an app with nothing listed is refused while a lock is on")
        #expect(await gate.admitsPress(of: ["com.open:O"], bundle: "com.open"), "an app with nothing behind a lock is pressed")
        #expect(script.asked == 1, "refused without a dialog")

        script.holdsDialog = true
        let move = Task { await gate.withMoveAuthorization(moving: ["com.solo:S": .visible]) { acted += 1 } }
        await RevealLockFixture.yield { script.asked == 2 }
        #expect(acted == 0, "nothing is moved before the answer")
        script.release(.granted)
        _ = await move.value
        #expect(acted == 1)
        #expect(await gate.withMoveAuthorization(moving: ["com.fx:Two": .visible]) { true } == true, "a move of an unlocked item needs nothing")
        #expect(script.asked == 2)
    }

    @Test("The switches live outside profiles, under their own keys; turning one on starts a new epoch")
    func settingsKeys() {
        let gate = gate(locking: [])
        let start = gate.settings.epoch
        gate.settings.setLocks(true, .alwaysHidden)
        #expect(defaults.bool(forKey: RevealGate.Settings.alwaysHiddenKey))
        #expect(!defaults.bool(forKey: RevealGate.Settings.hiddenKey))
        #expect(gate.settings.epoch == start + 1)
        gate.settings.setLocks(false, .alwaysHidden)
        #expect(gate.settings.epoch == start + 1, "turning off leaves the epoch")
        #expect(!gate.isAnyLockOn)
    }

    static func item(_ bundle: String, _ title: String) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
            windowID: CGWindowID(title.count) + 1,
            ownerPID: 100,
            sourcePID: 200,
            bounds: CGRect(x: 0, y: 0, width: 24, height: 24),
            title: title,
            isOnScreen: true
        )
    }
}

/// Council rounds 1 and 2, finding 7 and finding 1: hiding is per app, and owners come from assignments.
@Suite("Reveal lock and per-app hiding")
struct RevealLockOwnersTests {
    @Test("An app with an item in a locked section is hidden whole, unless it has one assigned to Visible or one opened on its own")
    func owners() {
        let owners = RevealLockOwners(
            sections: [
                "com.mixed:H": .hidden, "com.mixed:A": .alwaysHidden,
                "com.split:V": .visible, "com.split:A": .alwaysHidden,
                "com.opened:A": .alwaysHidden,
                "com.plain:H": .hidden,
                "com.apple.MenuBarAgent:Clock": .alwaysHidden,
                "com.rebrab:Icon": .alwaysHidden,
            ],
            locked: [.alwaysHidden],
            opened: ["com.opened:A"],
            own: ["com.rebrab"]
        )
        #expect(owners.protected == ["com.mixed"], "a Hidden item doesn't show while its app's Always Hidden item is locked")
        #expect(owners.unprotectable == ["com.split"])
    }

    @Test("An unassigned item follows its app's assigned sections and never counts as Visible")
    func unassignedFollowsItsApp() {
        let assignment: [String: MenuBarSectionName] = ["com.fx:FX": .hidden, "com.fx:Deep": .alwaysHidden]
        #expect(RevealLockOwners.lockSections(of: "com.fx:New", in: assignment) == [.hidden, .alwaysHidden])
        #expect(RevealLockOwners.lockSections(of: "com.fx:FX", in: assignment) == [.hidden])
        #expect(RevealLockOwners.lockSections(of: "com.unknown:U", in: assignment).isEmpty)
    }
}
