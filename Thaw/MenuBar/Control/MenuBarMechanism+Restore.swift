//
//  MenuBarMechanism+Restore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarControlCore

/// Restoring the original layout, off the main actor under one hold of the
/// cross-process lock (ADR 0014, Decision 5), and the mechanism as the section
/// controller's hiding backend.
extension MenuBarMechanism {
    /// Called from under the mechanism lock, after waiting, and again for each write and retry.
    /// In-memory test controllers use their injected signal and never inspect the host's managers.
    private func restoreAuthorization() -> @Sendable () throws -> Void {
        let signal = coexistenceSignal
        let live = MenuBarControlSession.liveCoexistenceCheck(
            coexistenceSignal: signal, ownBundleID: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab"
        )
        let checkWorkspace = isHidingAllowed
        return {
            if checkWorkspace ? live() : signal.isRaised {
                throw WriteError.unauthorized(MenuBarControlSession.restoreConflict)
            }
        }
    }

    /// Removes Rebrab's hides, then puts the table back as the journal recorded it. On a bar that can't be read, as
    /// while macOS auto-hides it, the order isn't put back and the journal is kept; the failure says how to fix it.
    func restoreOriginalLayout() async -> MenuBarController.RestoreReport {
        guard isLiveSystemAllowed else { return MenuBarController.RestoreReport() }
        standard.stop()
        let authorizeRestore = restoreAuthorization()
        let authorizeOrder = LiveAccessibilityTrust.makeUnderLockGuard(isTrusted: isAccessibilityTrusted)
        let ownerScope = journaledOwnerScope
        let restored = await Self.lockedOffMain(control) {
            Self.scopedRestore($0, scope: .all, only: nil, ownerScope: ownerScope, authorizeTrackedStep: authorizeRestore) {
                try authorizeRestore()
                try authorizeOrder()
            }
        }
        let report = Self.explainingUnreadableBar(restored, barHidden: NSScreen.screens.first?.isSystemMenuBarDrawn() == false)
        // What the journal still holds hidden, not none: a restore that failed, or left an entry, hasn't switched it back on.
        let current = noteJournalChanged()
        perAppHidden = Self.stillHidden(perAppHidden, after: report.tracked, selected: nil, journalHidden: current.map { Set($0.perAppHidden) })
        diagLog.info(
            "Restore: table restored=\(report.table?.restored.count ?? 0) placed=\(report.table?.placed.count ?? 0) " +
                "left=\(report.table?.leftInPlace.count ?? 0) tracked=\(report.tracked?.replayed.count ?? 0) " +
                "journalCleared=\(report.journalCleared) failures=\(restored.failures)"
        )
        return report
    }

    /// The report with an unreadable bar's failure in words the user can act on, as Layout's backups refuse
    /// (LayoutBackups.RestoreError.barUnreadable). restoreOriginalLayout logs the restore's own words.
    nonisolated static func explainingUnreadableBar(
        _ report: MenuBarController.RestoreReport,
        barHidden: Bool
    ) -> MenuBarController.RestoreReport {
        guard report.barUnreadable else { return report }
        var explained = report
        let reason = barHidden
            ? String(localized: "\(Constants.displayName) can’t read the menu bar while it’s hidden, so it didn’t put the order back. Show the menu bar, or turn off automatic hiding in Settings › Displays › Spaces or in System Settings › Menu Bar, then try again.")
            : String(localized: "\(Constants.displayName) can’t read the menu bar right now, so it didn’t put the order back. Try again in a moment.")
        explained.failures = report.failures.map { $0 == MenuBarController.RestoreReport.unreadableBarFailure ? reason : $0 }
        return explained
    }

    /// Undoes only Per-app hides (the restore flag, which brew also runs on upgrade).
    ///
    /// - Parameter selected: when given, only those apps, and only to switch them back on (the recovery screen).
    func restorePerAppHides(only selected: Set<String>? = nil) async -> MenuBarController.RestoreReport {
        guard isLiveSystemAllowed else { return MenuBarController.RestoreReport() }
        let ownerScope = journaledOwnerScope
        let authorize = restoreAuthorization()
        let report = await Self.lockedOffMain(control) {
            Self.scopedRestore($0, scope: .trackedOnly, only: selected, ownerScope: ownerScope, authorizeTrackedStep: authorize)
        }
        let current = noteJournalChanged()
        perAppHidden = Self.stillHidden(
            perAppHidden, after: report.tracked, selected: selected, journalHidden: selected == nil ? current.map { Set($0.perAppHidden) } : nil
        )
        return report
    }

    /// The apps still hidden after a restore of Per-app hides. A restore of everything leaves none. A restore of
    /// some leaves every app it didn't switch back on or find on: a skipped app (one that restoring would switch
    /// off, or one that changed since) stays as it is, and a restore that failed switched nothing.
    /// With `journalHidden` (what the journal holds hidden once the restore ended; nil when it can't be read) a restore of
    /// everything leaves exactly that, so an app a failed or partial restore left switched off still counts as hidden.
    /// That is `Journal.perAppHidden`, which also counts an unconfirmed switch-off and a present reveal; a Per-app pass
    /// reports only the confirmed switch-offs it verified (`perAppPass`'s `hidden`). The pass's answer replaces this one at
    /// the next apply, so the two differ only in between.
    nonisolated static func stillHidden(
        _ hidden: Set<String>,
        after outcome: AppAllowanceStore.RestoreOutcome?,
        selected: Set<String>?,
        journalHidden: Set<String>? = nil
    ) -> Set<String> {
        guard selected != nil else {
            guard let journalHidden else { return outcome == nil ? hidden : [] }
            return journalHidden
        }
        let switchedOn = (outcome?.replayed.map(\.key) ?? []) + (outcome?.alreadyRestored ?? [])
        return hidden.subtracting(switchedOn)
    }

    /// The same, blocking: for the restore-flag process, which shows no UI and exits after.
    func restorePerAppHidesNow() -> MenuBarController.RestoreReport {
        guard isLiveSystemAllowed else { return MenuBarController.RestoreReport() }
        let ownerScope = journaledOwnerScope
        let authorize = restoreAuthorization()
        return Self.locked(control) {
            Self.scopedRestore($0, scope: .trackedOnly, only: nil, ownerScope: ownerScope, authorizeTrackedStep: authorize)
        }
    }

    /// Which journaled apps a Debug write scope lets this copy touch: all of them without a scope.
    /// Unscoped (every Release build) it returns at once: the journal is read, under the lock, only to resolve a scope.
    var journaledOwnerScope: TestingOwnerScope {
        guard TestingWriteScope.isRestricted else { return .unrestricted }
        return ownerScope(for: journal.map { Set($0.tracked.keys) } ?? [])
    }

    func ownerScope(for bundleIDs: some Collection<String>) -> TestingOwnerScope {
        guard TestingWriteScope.isRestricted else { return .unrestricted }
        return TestingWriteScope.resolveAllowedOwners(for: Set(bundleIDs))
    }

    /// The controller's restore. Under a Debug write scope (`ownerScope`) it switches back on only the scoped apps' hides,
    /// leaves every other journaled app's switch and entry as they are, and refuses the order table, whose writer can't be
    /// limited to the scope's keys: the report says so, so a Restore and Quit stays running.
    nonisolated static func scopedRestore(
        _ control: MenuBarController,
        scope: MenuBarController.RestoreScope,
        only selected: Set<String>?,
        ownerScope: TestingOwnerScope,
        authorizeTrackedStep: (@Sendable () throws -> Void)? = nil,
        authorizeOrderStep: (@Sendable () throws -> Void)? = nil
    ) -> MenuBarController.RestoreReport {
        guard let allowed = ownerScope.allowedBundleIDs else {
            let apple = selected.map { Set($0.compactMap(AppleMenuItems.recoverySwitch)) }
            return control.restore(
                scope: scope,
                only: selected?.filter { AppleMenuItems.recoverySwitch($0) == nil },
                onlyAppleItems: apple,
                authorizeTrackedStep: authorizeTrackedStep,
                authorizeOrderStep: authorizeOrderStep
            )
        }
        let apps = selected.map { $0.intersection(allowed) } ?? allowed
        // With no app in scope there is nothing to restore, and the controller's call would still ask for the tracked grant.
        var report = apps.isEmpty ? MenuBarController.RestoreReport() : control.restore(scope: .trackedOnly, only: apps, authorizeTrackedStep: authorizeTrackedStep)
        guard let journal = try? control.journal.load() else { return report }
        TestingWriteScope.noteLeftAlone(TestingWriteScope.leftAloneCount(journaled: journal.tracked.keys, allowed: allowed))
        if let selected, !selected.isSubset(of: allowed) {
            report.failures.append("\(selected.subtracting(allowed).count) selected app(s) \(TestingWriteScope.refusal)")
        }
        if selected == nil, !journal.appleHides.isEmpty {
            report.failures.append("Apple items \(TestingWriteScope.refusal)")
        }
        if scope == .all, !journal.table.isEmpty { report.failures.append(TestingWriteScope.scopedTableRefusal) }
        return report
    }

    /// Runs a restore holding the mechanism lock throughout; a lock that stays busy is a failure in the report.
    nonisolated static func locked(
        _ control: MenuBarController,
        _ body: (MenuBarController) -> MenuBarController.RestoreReport
    ) -> MenuBarController.RestoreReport {
        do {
            return try control.journal.lock.withLock { body(control) }
        } catch {
            var report = MenuBarController.RestoreReport()
            report.failures.append("\(error)")
            return report
        }
    }

    /// The same off the main actor: waiting for the lock (up to 10 s) and the
    /// restore's confirmation never stall the menu bar or Settings.
    nonisolated static func lockedOffMain(
        _ control: MenuBarController,
        _ body: @escaping @Sendable (MenuBarController) -> MenuBarController.RestoreReport
    ) async -> MenuBarController.RestoreReport {
        await Task.detached(priority: .userInitiated) { locked(control, body) }.value
    }
}

// MARK: - The section controller's hiding backend

extension MenuBarMechanism: SectionHiding {
    static let accessibilityMissingReason = String(
        localized: "Accessibility access is turned off."
    )

    /// Why nothing can be hidden: a stand-down, an unsupported macOS, missing Accessibility
    /// (live-checked so revocation closes every control path immediately), or Per-app without its grant.
    var unavailableReason: String? {
        if let reason = standDownReason ?? hidingUnsupportedReason { return reason }
        if isHidingAllowed, !isAccessibilityTrusted() { return Self.accessibilityMissingReason }
        if mode == .perApp, !grantState(.tracked).isUsableForWrites { return Self.trackedGrantMissing }
        return nil
    }

    func dropHiding() {
        stopHiding()
    }

    /// The hiding method as stored: what the Settings process reads too (RevealRoomSetting.isUnavailable).
    static func storedMode(in defaults: UserDefaults = .standard) -> HidingBackendMode {
        HidingBackendMode(rawValue: defaults.string(forKey: modeDefaultsKey) ?? "") ?? .standard
    }

    func userWantsHidden(_ bundleIDs: Set<String>) {
        explicitHideSequence &+= 1
        for bundleID in bundleIDs { explicitHideRequests[bundleID] = explicitHideSequence }
        perAppLeftAlone.subtract(bundleIDs)
        perAppChangedExternally.subtract(bundleIDs)
    }

    /// The last hiding failure while hiding is available, for Settings.
    var hidingProblem: String? {
        unavailableReason == nil ? (lastHidingError ?? leftoverReplay.failure) : nil
    }

    var isPerApp: Bool {
        mode == .perApp
    }
}

/// A flag the mechanism raises on the main actor and passes off it read (the
/// stand-down, leaving Per-app), readable from any thread.
nonisolated final class MechanismSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var isRaised: Bool {
        get { lock.withLock { raised } }
        set { lock.withLock { raised = newValue } }
    }
}

/// The Apple items Standard hiding can keep concealed.
extension MenuBarMechanism {
    /// The assessment-mode items to keep, given the Apple items assigned to a concealed section.
    static func systemItems(for hiddenTitles: Set<String>) -> Set<AssessmentSystemItem> {
        var hidden: Set<AssessmentSystemItem> = []
        for title in hiddenTitles {
            if let item = systemItem(forTitle: title) { hidden.insert(item) }
        }
        return hidden
    }

    static func systemItem(forTitle title: String) -> AssessmentSystemItem? {
        // Exact MenuBarAgent identifiers: a substring would take Keyboard Brightness for the input menu.
        let items: [String: AssessmentSystemItem] = [
            "com.apple.menuextra.battery": .battery,
            "com.apple.menuextra.bluetooth": .bluetooth,
            "com.apple.menuextra.wifi": .wifi,
            "com.apple.menuextra.sound": .volume,
            "com.apple.menuextra.volume": .volume,
            "com.apple.menuextra.display": .displays,
            "com.apple.menuextra.screenmirroring": .screenMirroring,
            "com.apple.menuextra.textinput": .keyboard,
            // Reach a hidden section only with experimental system item hiding.
            "com.apple.menuextra.clock": .clock,
            "com.apple.menuextra.controlcenter": .controlCenter,
        ]
        return items[title.lowercased()]
    }
}
