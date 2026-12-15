//
//  RevealGate+Presentations.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// What a relock closes (MB-SEC-056).
extension RevealGate {
    /// Closes a reveal or Rebrab Bar showing a locked section, through the controller, so Always Show can't put it back,
    /// and makes the plan again for an item of a locked section shown on its own. why is the relock's cause, for the log.
    /// - Parameter showingHeldHiddenAgain: an automatic close, such as a grant that ran out, that closes an inline Always
    ///   Hidden shows a held Hidden that showed under it again (#485). Not a section's own hide, which a close by hand runs.
    func hideLockedPresentations(because why: String, ownSwapHide: OwnSwapHideToken? = nil, showingHeldHiddenAgain: Bool = false) {
        // A tooltip up now may name an item the relock hides; its owner may not hear of it (06#5).
        CustomTooltipController.dismissShared()
        guard let manager = menuBarManager else { return }
        let controller = manager.sectionController
        // A relock (a lock turned on, a grant that ended, sleep, the screen locked) ends a reveal's room, even one it
        // doesn't close (#132 round 2, item 11).
        (controller as? RebrabSectionController)?.endRoom(because: why)
        var closed = false
        var showsHiddenAgain = false
        if let revealed = controller.revealedSection, !lockedSections(revealing: revealed).isEmpty {
            showsHiddenAgain = showingHeldHiddenAgain && revealed == .alwaysHidden && HeldSectionReveals.current?.showsAgainAfterAlwaysHidden == true
            controller.hideRevealedSections()
            closed = true
        }
        if let panel = manager.thawBarPanelIfCreated, panel.presentation == .section, let shown = panel.currentSection,
           !lockedSections(revealing: shown).isEmpty
        {
            panel.close(ownSwapHide: ownSwapHide)
            closed = true
        }
        // A folder isn't a section's presentation, so the sections keep their state (06#10).
        if let panel = manager.thawBarPanelIfCreated,
           Self.closesFolder(panel.presentation, isVisible: panel.isVisible, members: panel.folderMemberIdentifiers, isScreened: { isScreened($0) })
        {
            panel.close(ownSwapHide: ownSwapHide)
        }
        if closed {
            for section in manager.sections {
                section.desiredState = .hideSection
                section.updateControlItemState(for: nil)
            }
        }
        // Closing the inline Always Hidden closed the held Hidden with it: the hold shows it again, as an automatic reveal
        // the reveal lock may refuse (#485).
        if showsHiddenAgain { HeldSectionReveals.showAgainAfterAlwaysHidden() }
        controller.refresh()
    }

    /// Whether a relock closes the Rebrab Bar's panel as a folder: it shows a folder with a member behind a lock now, as
    /// each is while Hidden, where they live, is locked. A folder opening over a section, whose relock runs before its
    /// members are set (`adoptPresentation`), stays; its listing is screened (06#10).
    static func closesFolder(
        _ presentation: ThawBarPanel.Presentation, isVisible: Bool, members: [String]?, isScreened: (String) -> Bool
    ) -> Bool {
        presentation == .folder && isVisible && (members ?? []).contains(where: isScreened)
    }

    // MARK: Layout and previews (06#8)

    /// A Layout or Rebrab Bar preview opened; its own Unlock lasts while it stays open.
    func presentationOpened(_ id: UUID) {
        presentations.open(id)
    }

    /// The presentation closed: what its own Unlock granted ends, and no other presentation's, the bar's or Search's.
    func presentationClosed(_ id: UUID) {
        guard presentations.close(id) else { return }
        scheduleWakeUp()
    }

    /// The app coordinator revoked grants (relock, lock-on, or Zen start): bump the child
    /// revocation counter so any in-flight preview reply refuses at install, and drop every
    /// installed presentation grant immediately.
    func noteAppRevocation() {
        appRevocationCount += 1
        dropPresentationGrants()
    }

    /// In the settings process: the app relocked benignly (a section hid, a Rebrab Bar closed), so each presentation's
    /// grant for a section it didn't keep ends, as `relock(keeping:)` ends them in the app. Like there, the security
    /// generation and an answer on its way are untouched (06#8).
    func noteAppRelock(keeping kept: [MenuBarSectionName]) {
        guard presentations.end(keeping: kept) else { return }
        scheduleWakeUp()
    }

    /// Drops every installed grant in the settings process immediately, presentations' included.
    func dropPresentationGrants() {
        guard !sectionGrants.isEmpty || !itemGrants.isEmpty || !presentations.grants.isEmpty else { return }
        clearAllGrants()
        syncCommitState()
    }

    /// Whether the section is behind the lock for presentation id's own reads and edits: a global grant or a current one
    /// of id's opens it. Without an id, the global answer, which never reads a presentation grant.
    func isLocked(_ section: MenuBarSectionName, for id: UUID?) -> Bool {
        isLocked(section) && !isCurrent(presentations.grant(section, in: id))
    }

    /// The sections behind the lock for presentation id, for its placeholders, lists and edits.
    func lockedSections(for id: UUID?) -> Set<MenuBarSectionName> {
        // Read so SwiftUI redraws when a grant, a switch or the screening revision (a layout commit) changes.
        _ = (sectionGrants, settingsRevision, screeningRevision)
        return Set(MenuBarSectionName.allCases.filter { isLocked($0, for: id) })
    }

    /// The locked sections a reveal of section would show in presentation id.
    func lockedSections(revealing section: MenuBarSectionName, for id: UUID?) -> [MenuBarSectionName] {
        _ = (sectionGrants, settingsRevision, screeningRevision)
        return Self.sectionsShown(revealing: section).filter { isLocked($0, for: id) }
    }

    /// Whether presentation id's lists leave the item out.
    func isScreened(_ identifier: String, for id: UUID?) -> Bool {
        let locked = lockedSections(for: id)
        return !locked.isEmpty && !lockSections(of: identifier).isDisjoint(with: locked)
    }

    /// The cache as presentation id lists it: each item behind a lock for it taken out.
    func screened(_ cache: MenuBarItemCache, for id: UUID?) -> MenuBarItemCache {
        guard !lockedSections(for: id).isEmpty else { return cache }
        var screened = cache
        for section in MenuBarSectionName.allCases {
            screened[section] = cache[section].filter { !isScreened($0.uniqueIdentifier, for: id) }
        }
        return screened
    }

    #if DEBUG
    func registerPromptWaiterForTesting() {
        activePromptWaitersForTesting += 1
        let ready = promptWaiterSignals.filter { activePromptWaitersForTesting >= $0.target }
        promptWaiterSignals.removeAll { activePromptWaitersForTesting >= $0.target }
        for signal in ready {
            signal.continuation.resume(returning: true)
        }
    }

    func cancelPromptWaiterSignalsForTesting() {
        let pending = promptWaiterSignals
        promptWaiterSignals.removeAll()
        for signal in pending {
            signal.continuation.resume(returning: false)
        }
    }

    private func expirePromptWaiterSignalForTesting(id: UUID) {
        guard let index = promptWaiterSignals.firstIndex(where: { $0.id == id }) else { return }
        let signal = promptWaiterSignals.remove(at: index)
        signal.continuation.resume(returning: false)
    }

    func waitForPromptWaitersForTesting(_ count: Int, timeout: Duration = .seconds(5)) async -> Bool {
        guard activePromptWaitersForTesting < count else { return true }
        let signalID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.expirePromptWaiterSignalForTesting(id: signalID)
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if activePromptWaitersForTesting >= count {
                    continuation.resume(returning: true)
                    return
                }
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                promptWaiterSignals.append((id: signalID, target: count, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.expirePromptWaiterSignalForTesting(id: signalID)
            }
        }
    }
    #endif

    /// Asks macOS for Touch ID or the password, and unlocks sections globally if answered before any real relock or Zen
    /// start, from the authentication's completion (an absolute 5 minutes).
    func unlock(_ sections: [MenuBarSectionName]) async -> Bool {
        let asked = securityGeneration, zen = zenStarts
        let result = await authorizeResult(.reveal)
        guard result.outcome == .granted, securityGeneration == asked, zenStarts == zen else { return false }
        installSectionGrants(grant(authenticatedAt: result.authenticatedAt, isAuthenticated: true), for: sections)
        return true
    }

    /// Unlock from presentation id's placeholder, for that presentation alone (06#8). In the settings process confirm asks
    /// the app's coordinator, so there's one dialog for both processes; here it asks directly. Without an open id it asks
    /// nothing. An answer grants nothing when the opening that asked has closed (or closed and opened again), after an
    /// app-side revocation, a changed lock epoch, a local relock or Zen's start, or past its deadline; a confirmed deadline
    /// is cut to a full unlock from now.
    func unlockForPresentation(
        _ sections: [MenuBarSectionName],
        presentationID id: UUID?,
        confirm: (@MainActor () async -> UnlockConfirmation)? = nil
    ) async {
        guard let id, let opening = presentations.opening(of: id) else { return }
        let wanted = needed(sections)
        guard wanted.contains(where: { isLocked($0, for: id) }) else { return }
        let askedGeneration = securityGeneration, askedZen = zenStarts, askedEpoch = settings.epoch
        let askedAppRevocations = appRevocationCount
        // The opening is checked at the install itself (`RevealLockPresentations.install`), the one place a grant lands.
        func stillAsked() -> Bool {
            securityGeneration == askedGeneration && zenStarts == askedZen && settings.epoch == askedEpoch
        }
        let given: Grant
        if let confirm {
            let confirmation = await confirm()
            guard confirmation.granted,
                  let deadline = confirmation.deadline,
                  stillAsked(),
                  appRevocationCount == askedAppRevocations,
                  confirmation.lockEpoch == settings.epoch,
                  currentUptime() < deadline
            else { return }
            let clamped = min(deadline, currentUptime() + Self.longestUnlock)
            given = grant(exactDeadline: clamped, epoch: confirmation.lockEpoch, isAuthenticated: true)
        } else {
            let result = await authorizeResult(.reveal)
            guard result.outcome == .granted, stillAsked() else { return }
            given = grant(authenticatedAt: result.authenticatedAt, isAuthenticated: true)
        }
        presentations.install(given, for: wanted, in: id, opening: opening)
        scheduleWakeUp()
    }
}
