//
//  MenuBarMechanism.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// Which backend owns section visibility (ADR 0014). Zen can temporarily cover shown items.
enum HidingBackendMode: String, CaseIterable, Sendable {
    /// Assessment mode: fast and crash-safe, no Control Center grant.
    case standard
    /// trackedApplications and, with separate consent, the individual Apple visibility switches.
    case perApp
}

/// Rebrab's one door to the system mechanism in `MenuBarControl`: the grants,
/// the journaled writers of both containers, the assessment-mode hider and the
/// MenuBarAgent reader. Everything that writes the menu bar's containers goes
/// through here, holding the cross-process mechanism lock.
///
/// While unit tests host the app, nothing here touches the live system.
@MainActor
final class MenuBarMechanism {
    static let shared = MenuBarMechanism()

    let diagLog = DiagLog(category: "MenuBarMechanism")

    /// The MenuBarControl controller: grants (this build's own), the journal
    /// (shared by every Rebrab build), the stores and the AX reader.
    let control: MenuBarController

    /// False while unit tests host the app, or when this macOS lacks a private API.
    let isLiveSystemAllowed: Bool

    /// Whether hiding may act on the system: false for a mechanism built over
    /// in-memory preferences in tests, which must never raise an assertion.
    let isHidingAllowed: Bool

    /// Live Accessibility trust read used at every hiding and write boundary (wringer 01#6).
    let isAccessibilityTrusted: @Sendable () -> Bool

    let standard: StandardAllowListHider

    /// Active stand-down reasons keyed by owner so independent causes never overwrite or clear each other.
    var activeStandDowns: [StandDownCause: String] = [:]

    /// Serialized leftover Per-app replay coordination state (wringer 01#6, Sol 2, Opus S1).
    var leftoverReplay = LeftoverReplayState()
    private(set) var hidingStopGeneration: UInt64 = 0

    /// Why Rebrab stopped writing, or nil while it may write.
    var standDownReason: String? {
        activeStandDowns.min { lhs, rhs in
            lhs.key.precedence != rhs.key.precedence ? lhs.key.precedence < rhs.key.precedence : lhs.value < rhs.value
        }?.value
    }

    /// The last hiding failure, for Settings and the log.
    var lastHidingError: String?

    /// Apps Per-app hiding switched off through trackedApplications.
    var perAppHidden: Set<String> = []
    /// Apps Per-app hiding could not switch off: no trackedApplications entry.
    var perAppUntracked: Set<String> = []
    /// Apps whose switch the user changed in System Settings after Rebrab wrote it.
    var perAppChangedExternally: Set<String> = []
    /// Apps switched back on in System Settings after Rebrab hid them: Per-app
    /// leaves them on until Rebrab quits.
    var perAppLeftAlone: Set<String> = []
    var appleItemsLeftAlone: Set<AppleMenuSwitch> = []
    var explicitHideSequence: UInt64 = 0
    var explicitHideRequests: [String: UInt64] = [:]
    /// Raised while stood down, for work running off the main thread.
    nonisolated let standDownSignal = MechanismSignal()
    /// Raised while a conflicting menu bar manager is active, readable off `@MainActor` under `journal.lock`.
    nonisolated let coexistenceSignal = MechanismSignal()
    /// Raised from the moment Rebrab starts leaving Per-app until it enters it
    /// again: no Per-app pass writes then, one already waiting for the lock included.
    nonisolated let leavingPerAppSignal = MechanismSignal()

    /// Incremented whenever Reset Permissions begins so a modal grant picker open beforehand stores nothing.
    var permissionResetGeneration: UInt64 = 0
    /// Incremented whenever picked-file grants are revoked so Settings children drop scopes even with FDA on.
    var grantsRevocationGeneration = 0

    /// What a Per-app pass checks inside the lock and before each write.
    nonisolated var perAppPassShouldStop: @Sendable () -> Bool {
        let standDown = standDownSignal, leaving = leavingPerAppSignal
        return { standDown.isRaised || leaving.isRaised }
    }

    /// Where the hiding backend is saved.
    let modeDefaults: UserDefaults

    /// Fires after anything here changed that callers show (stand-down, mode, errors).
    var onStateChange: (() -> Void)?

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isSettingsProcess: Bool = SettingsProcessApp.isRequested,
        supportDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Rebrab", directoryHint: .isDirectory),
        modeDefaults: UserDefaults = .standard,
        hasFullDiskAccess: (@Sendable () -> Bool)? = nil
    ) {
        let build = Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab"
        control = MenuBarController(
            stateDirectory: supportDirectory.appending(path: build, directoryHint: .isDirectory),
            journalURL: supportDirectory.appending(path: "journal.json", directoryHint: .notDirectory),
            hasFullDiskAccess: hasFullDiskAccess
        )
        // Neither unit tests nor the Settings child process may activate GrantStore or control the live bar.
        isLiveSystemAllowed = !TestHosting.isActive(environment: environment) && !isSettingsProcess
        isHidingAllowed = isLiveSystemAllowed
        let trustCheck: @Sendable () -> Bool = { LiveAccessibilityTrust.isTrusted() }
        isAccessibilityTrusted = trustCheck
        self.modeDefaults = modeDefaults
        standard = StandardAllowListHider(isTrusted: { trustCheck() })
        wireStandardReplay()
        if isLiveSystemAllowed {
            try? FileManager.default.createDirectory(
                at: control.stateDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
    }

    /// A mechanism over a controller a test built (in-memory preferences,
    /// no grants): its table writes go to that controller, and it never hides.
    init(
        testing control: MenuBarController,
        modeDefaults: UserDefaults = .standard,
        standard: StandardAllowListHider? = nil,
        isAccessibilityTrusted: @escaping @Sendable () -> Bool = { LiveAccessibilityTrust.overrideForTesting?() ?? true },
        isHidingAllowed: Bool = false
    ) {
        self.control = control
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.standard = standard ?? StandardAllowListHider(isTrusted: { isAccessibilityTrusted() })
        isLiveSystemAllowed = true
        self.isHidingAllowed = isHidingAllowed
        self.modeDefaults = modeDefaults
        wireStandardReplay()
    }

    // MARK: Availability

    /// Why hiding cannot work on this macOS, or nil when it can.
    var hidingUnsupportedReason: String? {
        guard isHidingAllowed else { return "unit tests are hosting the app" }
        switch mode {
        case .standard: return AssessmentModeController.unsupportedReason
        case .perApp: return ContainerPreferences.unsupportedReason.map { "\($0)" }
        }
    }

    /// Whether moves can be written: the table's CFPreferences route works and
    /// this build holds a usable grant for the table file.
    var canWriteTable: Bool {
        guard isLiveSystemAllowed, standDownReason == nil, !lapsedGrants.contains(.table), isAccessibilityTrusted() else { return false }
        guard control.requiresGrants else { return true }
        guard ContainerPreferences.unsupportedReason(for: .menuBar()) == nil else { return false }
        return grantState(.table).isUsableForWrites
    }

    var canReadTable: Bool {
        guard isLiveSystemAllowed, !lapsedGrants.contains(.table) else { return false }
        guard control.requiresGrants else { return true }
        guard ContainerPreferences.unsupportedReason(for: .menuBar()) == nil else { return false }
        return grantState(.table).isUsableForWrites
    }

    func grantState(_ target: GrantTarget) -> GrantState {
        guard isLiveSystemAllowed else { return .missing }
        // A container that refused even after the bookmark was resolved again needs a new pick.
        if lapsedGrants.contains(target) { return .needsRegrant("macOS refused access after re-resolving the bookmark") }
        return control.writeGrantState(target)
    }

    var trackedReplayGrantIsUsable: Bool {
        isLiveSystemAllowed && control.writeGrantState(.tracked).isUsableForWrites
    }

    /// Grants whose container refused this process even after the bookmark was resolved again.
    var lapsedGrants: Set<GrantTarget> = []

    /// Says in the log when a Per-app pass stops for want of the grant, once per change (#274).
    var perAppFallbackLog = PerAppFallbackLog(point: .pass)

    func noteAccessLapsed(_ target: GrantTarget) {
        guard lapsedGrants.insert(target).inserted else { return }
        if target == .tracked { dropTemporaryZenAssertion() }
        diagLog.error("Access to \(target.rawValue) lapsed and re-resolving the bookmark did not bring it back")
        onStateChange?()
    }

    /// Runs a container read or write, resolving the bookmark again once if
    /// access lapsed (MenuBarController.withAccess); a second refusal marks
    /// the grant as needing a new pick.
    func withAccess<T>(
        _ target: GrantTarget,
        authorizeBeforeRetry: (@Sendable () throws -> Void)? = nil,
        _ body: () throws -> T
    ) throws -> T {
        do {
            return try control.withAccess(target, authorizeBeforeRetry: authorizeBeforeRetry, body)
        } catch let error as WriteErrorEvidence {
            if case PreferenceError.accessDenied = error.underlying { noteAccessLapsed(target) }
            throw error
        } catch PreferenceError.accessDenied(let path) {
            noteAccessLapsed(target)
            throw PreferenceError.accessDenied(path: path)
        }
    }

    func noteRestoredGrant(_ target: GrantTarget) {
        lapsedGrants.remove(target)
        if target == .tracked { leftoverReplay.retryNotBefore = nil }
    }

    // MARK: Mode

    nonisolated static let modeDefaultsKey = "RebrabHidingBackendMode"

    var mode: HidingBackendMode {
        Self.storedMode(in: modeDefaults)
    }

    /// Switching away from Per-app stops its writers. Standard apply takes over before replay
    /// restores any of the switches that still conceal a hidden app.
    func setMode(_ newMode: HidingBackendMode) async -> Bool {
        guard newMode != mode else { return true }
        // Nothing is written while another manager runs, the Per-app replay included.
        guard standDownReason == nil else {
            lastHidingError = standDownReason
            return false
        }
        if mode == .perApp, isLiveSystemAllowed {
            guard grantState(.tracked).isUsableForWrites else {
                lastHidingError = Self.trackedGrantMissing
                onStateChange?()
                return false
            }
            leavingPerAppSignal.isRaised = true
            leftoverReplay.pending = true
            perAppHidden = []
        }
        if mode == .standard || standard.isTemporaryZen {
            standard.stop()
        }
        if newMode == .perApp { leavingPerAppSignal.isRaised = false }
        updateLeftoverReplayMode(newMode)
        modeDefaults.set(newMode.rawValue, forKey: Self.modeDefaultsKey)
        onStateChange?()
        return true
    }

    // MARK: Hiding

    /// Makes the bar match the plan. Presenting apps are shown whatever the plan says.
    func apply(_ plan: HidingPlan, presenting: Set<String>) async -> HidingApplyOutcome {
        if plan.perAppZen.isEmpty || !permitsPerAppZen { dropTemporaryZenAssertion() }
        let revision = advanceAppleRevision()
        if !plan.isClockRelease { reserveLeftoverReplayForApply(plan) }
        guard await waitForReplayWhilePlanIsCurrent(), isCurrentAppleRevision(revision) else { return .superseded }
        claimReplayYieldForApply()
        defer { resumeReplayAfterApply() }
        guard isHidingAllowed, standDownReason == nil else { return .applied(HidingPlan()) }
        guard isAccessibilityTrusted() else {
            standard.stop()
            return .applied(HidingPlan())
        }
        let plan = TestingWriteScope.scoped(plan)
        if plan.isClockRelease { return applyClockRelease(plan) }
        switch mode {
        case .standard:
            return await applyStandard(plan, presenting: presenting, revision: revision)
        case .perApp:
            return await applyPerAppWithZen(plan, presenting: presenting, revision: revision)
        }
    }

    /// Hides nothing any more (Standard: drops the assertion; Per-app: leaves its journal).
    func stopHiding() {
        hidingStopGeneration &+= 1
        stopStandardAppleItems()
        standard.stop()
    }

    // MARK: Coexistence

    /// Stops writing and drops the assertion, and says why. Per-app hides stay journaled.
    func standDown(because reason: String) {
        standDown(cause: .custom(reason), reason: reason)
    }

    /// Legacy resume: clears only `.custom` causes so keyed owners (coexistence, reset, restore, accessibility) stay intact.
    func resume() {
        resumeCustomStandDowns()
    }

    /// What the journal holds: whether a previous session left writes to undo.
    /// The journal, or nil when it can't be read (see journalProblem). A read
    /// failure is never taken for an empty journal: that would let a write
    /// adopt the current table as the original.
    var journal: Journal? {
        do {
            let loaded = try control.journal.load()
            if journalProblem != nil {
                journalProblem = nil
                onStateChange?()
            }
            return loaded
        } catch {
            let problem = "\(error)"
            if journalProblem != problem {
                journalProblem = problem
                diagLog.error("The journal can't be read: \(problem)")
                onStateChange?()
            }
            return nil
        }
    }

    /// Why the journal can't be read (moved aside as unreadable, or written by
    /// a newer build), for Settings; nil while it reads.
    private(set) var journalProblem: String?

    /// Whether an unreadable journal was moved aside and is waiting to be acknowledged.
    var journalIsQuarantined: Bool {
        !control.journal.pendingQuarantines().isEmpty
    }

    /// Accepts that an unreadable journal was moved aside (rebrabctl-mechanism's
    /// `journal ack-quarantine`), so writes resume. The file stays on disk.
    func acknowledgeJournalQuarantine() {
        do {
            let acknowledged = try control.journal.acknowledgeQuarantine()
            diagLog.info("Acknowledged \(acknowledged.count) quarantined journal(s)")
        } catch {
            diagLog.error("Could not acknowledge the quarantined journal: \(error)")
        }
        noteJournalChanged()
    }

    /// Whether the journal holds writes to undo, read once and kept current
    /// by Rebrab's own writes, so a menu or a Settings view never decodes it.
    /// An unreadable journal counts as holding some.
    private(set) lazy var hasJournaledChanges: Bool = journal.map { !$0.isEmpty } ?? true

    /// Whether Per-app hides are journaled, with the same caching.
    private(set) lazy var hasJournaledPerAppHides: Bool = journal.map { !$0.tracked.isEmpty || !$0.appleHides.isEmpty } ?? true
    private(set) lazy var confirmedAppleHides = Self.confirmedAppleHides(in: control.journal.peek())
    private(set) lazy var hasJournaledAppleHides: Bool = control.journal.peek().map { !$0.appleHides.isEmpty } ?? true

    private var cachedJournaledHides: Set<String>?
    private var journaledHidesSignature: JournalStore.FileSignature?
}

extension MenuBarMechanism {
    /// The apps the journal says Rebrab switched off (MenuBarAllowState.rebrabHides), so the switch reads every
    /// two seconds never take the journal lock. Nil while it can't be read. Rebrab's own writes refresh it
    /// (noteJournalChanged); a write by another build or rebrabctl-mechanism shows as a new file signature (one
    /// lstat per read), and the file is then read again without the lock (JournalStore.peek).
    var journaledHides: Set<String>? {
        let signature = control.journal.fileSignature()
        if signature != journaledHidesSignature {
            journaledHidesSignature = signature
            cachedJournaledHides = control.journal.peek().map(Self.hides)
        }
        return cachedJournaledHides
    }

    private nonisolated static func hides(in journal: Journal) -> Set<String> {
        Set(MenuBarAllowState.rebrabHides(in: journal).keys)
    }

    /// Re-reads the journal after Rebrab wrote it, and returns what it read (nil when it can't be).
    @discardableResult
    func noteJournalChanged() -> Journal? {
        // Taken before the read: a save that lands in between changes the signature, and the next read peeks.
        journaledHidesSignature = control.journal.fileSignature()
        let current = journal
        let changes = current.map { !$0.isEmpty } ?? true
        if let current { confirmedAppleHides = Self.confirmedAppleHides(in: current) }
        hasJournaledAppleHides = current.map { !$0.appleHides.isEmpty } ?? true
        let perApp = hasJournaledAppleHides || (current.map { !$0.tracked.isEmpty } ?? true)
        if changes != hasJournaledChanges { hasJournaledChanges = changes }
        if perApp != hasJournaledPerAppHides { hasJournaledPerAppHides = perApp }
        cachedJournaledHides = current.map(Self.hides)
        return current
    }
}
