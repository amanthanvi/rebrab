//
//  RevealGate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import LocalAuthentication
import MenuBarModel
import Observation

/// Touch ID or the login password before Hidden or Always Hidden is shown (MB-SEC-056).
///
/// A privacy screen against someone looking over a shoulder, not a security boundary: anyone using the
/// unlocked Mac can quit Rebrab, which shows every item, or change its settings. Hiding is per app, so an
/// app with an item in Visible can show its locked items too.
///
/// Each grant (a section, or one item opened on its own) lives in memory with its own deadline, at most
/// ``longestUnlock`` after it was given. A section hiding again or a section presentation closing ends the section
/// grants; screen lock, sleep, a session switch and a lock being turned on end every grant. A Layout or preview's Unlock
/// is that presentation's own grant (`presentations`, 06#8). One coordinator asks, in the app.
///
/// What the gate never touches: Restore Original Layout, recovery, safe mode, quitting, and profile applies
/// (the owner's own layout change, including a trigger's profile switch).
@MainActor
@Observable
final class RevealGate {
    /// The longest a grant lasts.
    static let longestUnlock: Duration = .seconds(5 * 60)
    /// A request this soon after a cancelled dialog doesn't raise another one.
    static let pauseAfterCancel: Duration = .seconds(2)

    @ObservationIgnored let evaluator: Evaluator
    @ObservationIgnored let settings: Settings
    @ObservationIgnored let clocks: Clocks
    /// Shows a one-line notice. Tests replace it.
    @ObservationIgnored var notify: @MainActor (LocalizedStringResource) -> Void = { RebrabHUD.show(symbol: "lock", text: $0) }
    /// Hides what a relock leaves revealed. Set when the manager is made.
    @ObservationIgnored private(set) weak var menuBarManager: MenuBarManager?

    /// Section grants. Observed, so a Layout placeholder or a list follows an unlock and a relock.
    private(set) var sectionGrants: [MenuBarSectionName: Grant] = [:] {
        didSet { if oldValue.mapValues(\.id) != sectionGrants.mapValues(\.id) { swapRelockRevision += 1; screening.bump() } }
    }
    /// Items opened on their own after asking, by record key; overlapping opens each own a grant, so one ending keeps the rest.
    private(set) var itemGrants: [String: [Grant]] = [:]
    private(set) var isAsking = false
    /// Bumped when a switch changes, so lists that read the switches redraw.
    private(set) var settingsRevision = 0 { didSet { screening.bump() } }
    /// Bumped when the installed section controller commits a layout change, so screened notices re-evaluate.
    private(set) var layoutRevision = 0

    /// The dialog that's up: what it's for, the security generation and Zen epoch it was raised in, and its answer.
    @ObservationIgnored private var prompt: (purpose: Purpose, generation: Int, zenStarts: Int, task: Task<AuthorizationResult, Never>)?
    /// Bumped only by real relocks (screen lock, sleep, a session switch, a lock turned on), which revoke every grant
    /// at once. A section merely hiding or a single grant expiring does not bump it.
    @ObservationIgnored private(set) var securityGeneration = 0
    /// Bumped on every benign relock, section revocation, Hidden grant change, or hard relock (independent of Hidden's slot).
    @ObservationIgnored private(set) var swapRelockRevision = 0
    /// Counts section grants issued, so `consumeSwapGrantDuringOwnHide` verifies no grant was minted inside `hide()`.
    @ObservationIgnored private(set) var swapGrantIssueCount = 0
    /// Active swap `prepare()` hide token ID and count of unattributed relocks/revocations seen during it.
    @ObservationIgnored private var activeOwnHideID: UUID?
    @ObservationIgnored private var unattributedRelocksDuringOwnHide = 0
    /// Subscription to the installed section controller's committed layout changes.
    @ObservationIgnored private var layoutChangeToken: AnyObject?
    /// Bumped each time Zen Mode starts: an answer to a reveal dialog raised before then reveals nothing, and a concealed
    /// press admitted before then stops at its next check (MB-REV-016). Lock-off dialogs are unaffected.
    @ObservationIgnored var zenStarts = 0
    /// Called synchronously on `@MainActor` when revocation state changes, so the Settings link sends an ordered message.
    @ObservationIgnored var onRevocation: (@MainActor () -> Void)?
    /// Called on `@MainActor` at every benign relock with the sections it kept, so the link ends the settings process's
    /// presentation grants for the rest, in order with `onRevocation` (06#8).
    @ObservationIgnored var onRelock: (@MainActor ([MenuBarSectionName]) -> Void)?
    /// Child-side counter bumped on every ordered revocation message from the app coordinator.
    @ObservationIgnored var appRevocationCount = 0
    #if DEBUG
    @ObservationIgnored var activePromptWaitersForTesting = 0
    @ObservationIgnored var promptWaiterSignals: [(id: UUID, target: Int, continuation: CheckedContinuation<Bool, Never>)] = []
    #endif
    @ObservationIgnored private(set) var nextGrantID: UInt64 = 0
    @ObservationIgnored var isTerminating = false
    /// Thread-safe commit gate mirrored on every state mutation so off-main AX and tap checks never block `@MainActor`.
    @ObservationIgnored let commitGate: PressCommitGate
    /// When the person last cancelled a dialog for each purpose. Set inside the dialog's task, before it frees the slot.
    @ObservationIgnored private var lastCancel: [Purpose: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var wakeUp: Task<Void, Never>?
    /// The open Layout and preview hosts and each one's own Unlock, which only their `(_:for:)` reads see (06#8).
    @ObservationIgnored let presentations = RevealLockPresentations()
    /// What lists, labels and the settings link key on to screen again (`screeningRevision`, RevealGate+Screening).
    @ObservationIgnored let screening = RevealLockScreening()
    @ObservationIgnored private var systemObservers: [SystemSessionEnd.Observation] = []
    /// The kept yeses for pressing and reading other apps' menu bar items, which a relock ends too (#159).
    @ObservationIgnored private let deputyGrants: SettingsURIDeputyGrants

    init(
        evaluator: Evaluator = .localAuthentication,
        defaults: UserDefaults = .standard,
        clocks: Clocks = Clocks(),
        observesSystem: Bool = true,
        deputyGrants: SettingsURIDeputyGrants = .shared
    ) {
        self.evaluator = evaluator
        self.deputyGrants = deputyGrants
        self.settings = Settings(defaults: defaults)
        self.clocks = clocks
        self.commitGate = PressCommitGate(uptime: clocks.nonisolatedUptime ?? { .now })
        if observesSystem { observeSystemLocks() }
        presentations.onGrantsChange = { [screening] in screening.bump() }
        syncCommitState()
    }

    // MARK: The switches

    /// Turns a lock on or off in this process, and puts the bar right at once: on ends every grant and closes what's
    /// shown; off puts Always Show back and has lists read again.
    func setLock(_ on: Bool, _ section: MenuBarSectionName) {
        settings.setLocks(on, section)
        settingsRevision += 1
        if on {
            relockAndHide(because: "a reveal lock was turned on")
        } else {
            syncCommitState()
            menuBarManager?.synchronizeAlwaysShowHiddenItems()
            menuBarManager?.sectionController.refresh()
        }
    }

    /// The app changed a switch for this process (the settings process): lists read them again.
    func noteSettingsChanged() {
        settingsRevision += 1
        syncCommitState()
    }

    /// An item presented on its own was concealed again: its grant ends with it.
    /// When `id` is supplied, only that exact grant is cleared so an overlapping newer open is untouched.
    /// Re-plans hiding whenever a removed record leaves no currently effective item grant for `key`,
    /// even if that removed record was already past its deadline before `expire()` ran (Sol B7).
    func endItemGrant(_ key: String, id: UInt64? = nil) {
        if let id {
            guard var grants = itemGrants[key] else { return }
            let beforeCount = grants.count
            grants.removeAll { $0.id == id }
            guard grants.count != beforeCount else { return }
            itemGrants[key] = grants.isEmpty ? nil : grants
        } else {
            guard itemGrants.removeValue(forKey: key) != nil else { return }
        }
        noteUnattributedGrantChange()
        syncCommitState()
        if !isOpenedItem(key) {
            menuBarManager?.sectionController.refresh()
        }
    }

    /// The one dialog. A request joins a pending prompt for the same purpose only if both security generation and
    /// Zen epoch are unchanged since that prompt was raised; coalesced waiters receive the single authentication
    /// timestamp so all minted grants share one absolute 5-minute deadline. Zen starting ends a reveal's request, never a
    /// lock-off dialog's (MB-REV-016).
    func authorizeResult(_ purpose: Purpose) async -> AuthorizationResult {
        let joined = securityGeneration, joinedZen = zenStarts
        func stillCurrent() -> Bool {
            securityGeneration == joined && (purpose != .reveal || zenStarts == joinedZen)
        }
        while let current = prompt {
            #if DEBUG
            registerPromptWaiterForTesting()
            #endif
            let result = await current.task.value
            #if DEBUG
            activePromptWaitersForTesting -= 1
            #endif
            if current.purpose == purpose, current.generation == joined, current.zenStarts == joinedZen {
                return stillCurrent() ? result : AuthorizationResult(outcome: .dismissed, authenticatedAt: nil)
            }
        }
        // Checked again before raising: a relock while this request waited ends it, as Zen starting does a reveal's.
        guard stillCurrent() else {
            return AuthorizationResult(outcome: .dismissed, authenticatedAt: nil)
        }
        if let cancelled = lastCancel[purpose], clocks.uptime() < cancelled + Self.pauseAfterCancel {
            return AuthorizationResult(outcome: .dismissed, authenticatedAt: nil)
        }
        guard evaluator.canAuthenticate() else {
            notify("macOS can’t ask for Touch ID or your password, so the section stays hidden. You can turn the lock off in Settings › Privacy.")
            return AuthorizationResult(outcome: .unavailable, authenticatedAt: nil)
        }
        let reason = purpose == .reveal
            ? String(localized: "show your hidden menu bar items")
            : String(localized: "turn off the lock on your hidden menu bar items")
        let task = Task { [weak self, evaluator, clocks] in
            let outcome = await evaluator.authenticate(reason)
            let completedAt = clocks.uptime()
            if outcome == .cancelled { self?.lastCancel[purpose] = completedAt }
            self?.prompt = nil
            self?.isAsking = false
            return AuthorizationResult(outcome: outcome, authenticatedAt: outcome == .granted ? completedAt : nil)
        }
        prompt = (purpose, joined, joinedZen, task)
        isAsking = true
        let result = await task.value
        switch result.outcome {
        case .granted, .dismissed:
            break
        case .cancelled:
            notify("Cancelled: the hidden items stay hidden")
        case .unavailable, .failed:
            notify("The hidden items stay hidden: macOS couldn’t check Touch ID or your password")
        }
        return stillCurrent() ? result : AuthorizationResult(outcome: .dismissed, authenticatedAt: nil)
    }

    /// Cancels any pending wake-up timer (used by relock and Zen start).
    func cancelWakeUp() {
        wakeUp?.cancel()
        wakeUp = nil
    }

    /// Clears all active section, item and presentation grants immediately without changing securityGeneration, then re-plans the
    /// hiding so an item shown on a grant goes back behind the lock now, not at the next unrelated apply (Zen's start, r4 item 11),
    /// and ends a tooltip up, which may name what a grant opened (06#5). The settings process has no section controller to re-plan.
    func clearAllGrants() {
        let hadGrants = !sectionGrants.isEmpty || !itemGrants.isEmpty
        if hadGrants || !presentations.grants.isEmpty { CustomTooltipController.dismissShared() }
        sectionGrants = [:]
        itemGrants = [:]
        presentations.clear()
        if hadGrants { noteUnattributedGrantChange() }
        cancelWakeUp()
        if hadGrants { menuBarManager?.sectionController.refresh() }
    }

    func grant(
        authenticatedAt: ContinuousClock.Instant? = nil,
        maxDeadline: ContinuousClock.Instant? = nil,
        isAuthenticated: Bool = false
    ) -> Grant {
        nextGrantID &+= 1
        let standardDeadline = (authenticatedAt ?? clocks.uptime()) + Self.longestUnlock
        let deadline = maxDeadline.map { min($0, standardDeadline) } ?? standardDeadline
        return Grant(id: nextGrantID, epoch: settings.epoch, deadline: deadline, isAuthenticated: isAuthenticated)
    }

    func grant(exactDeadline: ContinuousClock.Instant, epoch: Int, isAuthenticated: Bool) -> Grant {
        nextGrantID &+= 1
        return Grant(id: nextGrantID, epoch: epoch, deadline: exactDeadline, isAuthenticated: isAuthenticated)
    }

    /// Installs a global grant for sections; each counts for a swap's own hide (#429). A presentation's never comes here.
    func installSectionGrants(_ given: Grant, for sections: [MenuBarSectionName]) {
        for section in sections {
            sectionGrants[section] = given
            swapGrantIssueCount += 1
        }
        syncCommitState()
        scheduleWakeUp()
    }

    @discardableResult
    func giveReturningID(
        item key: String,
        authenticatedAt: ContinuousClock.Instant? = nil,
        maxDeadline: ContinuousClock.Instant? = nil,
        isAuthenticated: Bool = false
    ) -> UInt64 {
        let given = grant(authenticatedAt: authenticatedAt, maxDeadline: maxDeadline, isAuthenticated: isAuthenticated)
        if itemGrants[key] != nil { noteUnattributedGrantChange() }
        var active = (itemGrants[key] ?? []).filter(isCurrent)
        active.append(given)
        itemGrants[key] = active
        syncCommitState()
        scheduleWakeUp()
        return given.id
    }
}

// MARK: - Locking again

extension RevealGate {
    /// Ends every section grant but kept and closes a reveal that needed one, so the controller's reveal and the plan
    /// agree: a section hid, or a section presentation closed.
    func relock(keeping kept: [MenuBarSectionName] = [], ownSwapHide: OwnSwapHideToken? = nil) {
        let ending = sectionGrants.keys.filter { !kept.contains($0) }
        let attributed = ownSwapHide?.consume(matching: activeOwnHideID) == true
        if kept.isEmpty || !ending.isEmpty {
            swapRelockRevision += 1
            if activeOwnHideID != nil, !attributed { unattributedRelocksDuringOwnHide += 1 }
        }
        // Benign, so securityGeneration stays; every presentation's grant for a section not kept ends too (06#8, Q5).
        let endedPresentationGrants = presentations.end(keeping: kept)
        onRelock?(kept)
        guard !ending.isEmpty else { if endedPresentationGrants { scheduleWakeUp() }; return }
        for section in ending { sectionGrants[section] = nil }
        syncCommitState()
        let panelToken = attributed ? activeOwnHideID.map { OwnSwapHideToken(id: $0, uses: 1) } : nil
        hideLockedPresentations(because: "a section's grant ended", ownSwapHide: panelToken)
        panelToken?.invalidate()
        scheduleWakeUp()
    }

    /// Ends every grant and hides what that leaves revealed: the screen locked, the Mac slept, the session switched or a
    /// lock was turned on. The kept yeses for pressing and reading other apps' menu bar items end too (#159).
    func relockAndHide(because why: String = "the screen locked, the Mac slept or the session switched") {
        securityGeneration += 1
        swapRelockRevision += 1
        deputyGrants.clear(because: why)
        sectionGrants = [:]
        itemGrants = [:]
        presentations.clear()
        syncCommitState()
        cancelWakeUp()
        prompt?.task.cancel()
        screening.bump()
        onRevocation?()
        hideLockedPresentations(because: why, showingHeldHiddenAgain: true)
    }

    /// Wakes at the earliest outstanding deadline; a later grant never extends an earlier one.
    func scheduleWakeUp() {
        wakeUp?.cancel()
        let deadlines = sectionGrants.values.map(\.deadline)
            + itemGrants.values.flatMap { $0.map(\.deadline) } + presentations.deadlines
        guard let earliest = deadlines.min() else { wakeUp = nil; return }
        let wait = max(.zero, clocks.uptime().duration(to: earliest))
        wakeUp = Task { [weak self, clocks] in
            await clocks.sleep(wait)
            guard !Task.isCancelled else { return }
            self?.expire()
        }
    }

    /// Drops only the grants that ran out, hides what they let show, and waits for the next one.
    /// Expiry never changes `securityGeneration`, so independently authenticated grants stay valid
    /// until their own deadline while each expired grant ends only itself.
    func expire() {
        let now = clocks.uptime()
        presentations.expire(at: now)
        let expiredSections = sectionGrants.filter { $0.value.deadline <= now }.keys
        var hadExpiredItem = false
        for (key, grants) in itemGrants {
            let remaining = grants.filter { $0.deadline > now }
            if remaining.count != grants.count {
                hadExpiredItem = true
                itemGrants[key] = remaining.isEmpty ? nil : remaining
            }
        }
        guard !expiredSections.isEmpty || hadExpiredItem else { scheduleWakeUp(); return }
        swapRelockRevision += 1
        for section in expiredSections { sectionGrants[section] = nil }
        syncCommitState()
        hideLockedPresentations(because: "a reveal grant ran out", showingHeldHiddenAgain: true)
        scheduleWakeUp()
    }

    private func observeSystemLocks() {
        systemObservers = SystemSessionEnd.observe { [weak self] why in self?.relockAndHide(because: why) }
    }

    /// The manager whose bar a relock hides. MenuBarManager calls it as it is made.
    func attach(_ manager: MenuBarManager) {
        menuBarManager = manager
        observeLayoutChanges(of: manager.sectionController)
        syncCommitState()
    }

    /// Subscribes to the installed controller's committed layout changes so screened notices re-evaluate on membership commits.
    func observeLayoutChanges(of controller: any MenuBarSectionControlling) {
        layoutChangeToken = controller.layoutChanges.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutRevision &+= 1; self?.scheduleScreeningBump() }
        }
    }

    /// A grant ended or an item grant was replaced: the swap revision moves, unattributed within an own hide (#429).
    func noteUnattributedGrantChange() {
        swapRelockRevision += 1
        if activeOwnHideID != nil { unattributedRelocksDuringOwnHide += 1 }
    }

    /// Runs `body` inside a non-reentrant own-hide attribution window with a single-use token.
    /// Refuses nested consumes and returns true only when no unattributed relock or item-grant change occurred.
    func runOwnSwapHideWindow(_ body: (OwnSwapHideToken) -> Void) -> Bool {
        guard activeOwnHideID == nil else {
            unattributedRelocksDuringOwnHide += 1
            body(OwnSwapHideToken(uses: 0))
            return false
        }
        let token = OwnSwapHideToken(uses: 1)
        activeOwnHideID = token.id
        unattributedRelocksDuringOwnHide = 0
        defer {
            token.invalidate()
            activeOwnHideID = nil
            unattributedRelocksDuringOwnHide = 0
        }
        body(token)
        return unattributedRelocksDuringOwnHide == 0
    }
}
