//
//  MenuBarManager+Zen.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Observation

/// Turning Zen Mode on and off, by hand or for the sources that ask for it. While it is on, nothing reveals unless the
/// person asks at the Mac through Rebrab's own UI or a hotkey (MB-REV-016): gestures, links, Control Center, Shortcuts
/// and the icon-change trigger only hide.
extension MenuBarManager {
    /// Locks reveal gestures and conceals sections until toggled back, then restores prior reveals without layout writes.
    /// - Returns: Whether the toggle applied.
    @discardableResult
    func toggleZenMode() -> Bool {
        automaticZenRequests.takeManualOwnership()
        if isZenModeActive {
            deactivateZenMode()
        } else {
            activateZenMode()
        }
        return true
    }

    typealias AutomaticZenReason = AutomaticZenRequests.Reason

    /// Idempotent because sources reevaluate signals rather than track edges.
    func setAutomaticZenMode(_ isActive: Bool, reason: AutomaticZenReason) {
        switch automaticZenRequests.set(isActive, reason: reason, isZenModeActive: isZenModeActive) {
        case .engage: activateZenMode()
        case .withdraw: deactivateZenMode()
        case .none: break
        }
    }

    /// Until a drag finishes we keep the same escape route. Outside Zen, use the normal preference.
    var zenControlIconOverride: Bool? {
        guard automaticRevealsHeldForZen else { return nil }
        return appState?.settings.visibility.zenHidesControlIcon != true || !hasZenExitShortcut
    }

    /// Hiding the last visible way out requires a working shortcut in the host process.
    var hasZenExitShortcut: Bool {
        Self.canExitZen(using: appState?.settings.hotkeys.hotkey(withAction: .toggleZenMode))
    }

    static func canExitZen(using hotkey: Hotkey?) -> Bool {
        guard let hotkey, hotkey.action == .toggleZenMode else { return false }
        return hotkey.keyCombination != nil && hotkey.isEnabled && !hotkey.registrationFailed && !hotkey.isRecording
    }

    func activateZenMode() {
        var revealedNames = Set<MenuBarSection.Name>()
        for name in [MenuBarSection.Name.hidden, .alwaysHidden] {
            guard let section = section(withName: name), section.isEnabled else {
                continue
            }
            if !section.isHidden {
                revealedNames.insert(name)
            }
        }
        // What Zen's end may restore: reveals with independent proof, never a hold's alone (#416). Zen ended and began
        // again during one drag: the first Zen's still-valid records are still owed at the end.
        zenRestore.begin(self, keepingOwed: zenRestoreWaitsForDrag)
        zenRestoreWaitsForDrag = false
        isZenModeActive = true
        ProfileSwitchAnnouncer.zenChanged(in: self)
        // A Touch ID answer to a reveal asked for before now reveals nothing.
        revealGate.noteZenStarted()
        // A hover armed, a first click remembered and the click guard all stand down before they can reveal.
        appState?.hidEventManager.abandonRevealGestures()
        // Snapshot both sections before the first hide conceals them together. A ⌘-drag under way doesn't stop this:
        // concealment comes first, and the drag can't open sections again during Zen.
        for name in revealedNames {
            section(withName: name)?.hide()
        }
        // A group's folder isn't a section's reveal, so the hides above leave it open.
        if let panel = thawBarPanelIfCreated, Self.closesForZen(presentation: panel.presentation, isVisible: panel.isVisible) {
            panel.close()
        }
        showOnHoverAllowed = false
        // Items a module holds shown go too, with their holders kept for Zen's end (#245).
        HeldItemReveals.current?.suspendReveals()
        applyZenVisibility()
    }

    /// The same transition owns the app's spacers and folders. Reconcile them without changing
    /// their descriptors or using a layout edit to signal a temporary change.
    func applyZenVisibility() {
        guard let controller = sectionController as? RebrabSectionController else { return }
        controller.setZenConcealment(
            automaticRevealsHeldForZen,
            keepingControls: appState?.settings.visibility.zenKeepsControls ?? false,
            clearingPerApp: appState?.settings.visibility.zenClearsPerApp ?? false
        )
        appState?.spacerManager.reconcileStatusItems()
        appState?.groupFolders.reconcile()
    }

    func observeZenVisibility(into bag: inout Set<AnyCancellable>) {
        guard let settings = appState?.settings.visibility else { return }
        let task = Task { @MainActor [weak self] in
            for await _ in Observations({ (settings.zenKeepsControls, settings.zenClearsPerApp) }) {
                guard let self else { return }
                if automaticRevealsHeldForZen { applyZenVisibility() }
            }
        }
        AnyCancellable { task.cancel() }.store(in: &bag)
    }

    @objc func leaveZenFromMenu() {
        if isZenModeActive { toggleZenMode() }
    }

    /// Whether Zen Mode, on now, refuses an open any program asked for: the item isn't on show (MB-REV-016). Logs it.
    func zenRefusesOpen(_ identifier: String) -> Bool {
        guard isZenModeActive, let appState,
              !ZenTriggerRefusal.itemIsShown(identifier, items: appState.itemManager.managedItems, controller: sectionController)
        else { return false }
        Self.zenLog.info("Not opening a menu bar item: Zen Mode is on and it isn't on show")
        return true
    }

    private static let zenLog = DiagLog(category: "Zen")

    /// Whether Zen's start closes the Rebrab Bar's presentation: a folder, which no section owns.
    static func closesForZen(presentation: ThawBarPanel.Presentation, isVisible: Bool) -> Bool {
        isVisible && presentation == .folder
    }

    /// Ends Zen. During a ⌘-drag what Zen's end reveals waits for the drag to stop, so the bar isn't rebuilt under the
    /// pointer; the gestures are allowed again at once.
    /// - Parameter dragging: whether a ⌘-drag is under way; the live flag unless a test gives it.
    func deactivateZenMode(dragging: Bool? = nil) {
        isZenModeActive = false
        ProfileSwitchAnnouncer.zenChanged(in: self)
        showOnHoverAllowed = true
        if dragging ?? (appState?.hidEventManager.isDraggingMenuBarItem == true) {
            zenRestoreWaitsForDrag = true
            return
        }
        restoreAfterZen()
    }

    /// Whether automatic reveals stand down: Zen is on, or Zen's end waits for a drag to stop (MB-REV-016b). Always Show
    /// and both holds read it, so nothing reaches the bar before the drop's restore.
    var automaticRevealsHeldForZen: Bool { isZenModeActive || zenRestoreWaitsForDrag }

    /// The drag stopped (HIDEventManager.handleMenuBarItemDragStop): runs Zen's end restore it held, once, and only
    /// while Zen is still off.
    func finishZenRestoreIfPending() {
        guard zenRestoreWaitsForDrag else { return }
        zenRestoreWaitsForDrag = false
        guard !isZenModeActive else { return }
        restoreAfterZen()
    }

    /// What Zen's end reveals again: the reveals open before it with independent proof, section panels first, then the
    /// holds from the holders registered now, and Always Show (#416). A Zen begun by anything this runs stops the rest.
    private func restoreAfterZen() {
        applyZenVisibility()
        if alwaysShowHiddenItemsController?.shouldRestorePreZenReveals == false {
            zenRestore.drop()
        }
        let (records, generation) = zenRestore.takeForRestore(self)
        for record in records {
            guard zenRestore.generation == generation, !automaticRevealsHeldForZen else { return }
            switch record.kind {
            case .panel: restorePanel(record, generation: generation)
            case .inline: revealAttribution.policy { section(withName: record.section)?.show() }
            }
        }
        guard zenRestore.generation == generation, !automaticRevealsHeldForZen else { return }
        // A hold made during Zen, or one whose Hidden only it showed, comes back here through its own gates, unless an
        // independent reveal already shows Hidden or a section panel takes precedence (#245, #416).
        _ = HeldSectionReveals.revealAgainIfHeld(.hidden)
        HeldItemReveals.current?.resumeReveals()
        synchronizeAlwaysShowHiddenItems()
    }

    /// Restores a section panel open before Zen. Holds stay parked while it is made; it is accepted only if the gated show
    /// leaves that panel up, and a stale attempt installs nothing (r3 §4.2).
    private func restorePanel(_ record: ZenRestoreRecords.Record, generation: UInt64) {
        let attempt = ZenRestoreRecords.PanelAttempt(record: record, generation: generation)
        zenRestore.pendingPanel = attempt
        defer { if zenRestore.pendingPanel == attempt { zenRestore.pendingPanel = nil } }
        revealAttribution.policy {
            section(withName: record.section)?.restoreInRebrabBar { [weak self] in
                guard let self else { return false }
                return zenRestore.isCurrent(attempt, for: self)
            }
        }
    }
}
