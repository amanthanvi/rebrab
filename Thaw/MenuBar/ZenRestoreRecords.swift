//
//  ZenRestoreRecords.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// What Zen's end may show again (#416, r3 §4.2): only reveals open before Zen with independent proof, never one a
/// module's hold alone made. The holds come back from the holders registered when Zen ends.
struct ZenRestoreRecords {
    /// How a reveal Zen hid was shown.
    enum Kind: Equatable {
        /// Revealed on the bar.
        case inline
        /// Shown in the Rebrab Bar's section panel.
        case panel
    }

    /// One reveal Zen hid, as it was when Zen started.
    struct Record: Equatable {
        let section: MenuBarSection.Name
        let kind: Kind
        /// The section controller that showed it (`MenuBarManager.sectionControllerGeneration`); a replaced controller's
        /// reveals aren't this one's to restore (#480).
        let controllerGeneration: UInt64
        /// The reveal gate's security generation then; a hard lock since ends the reveal for good.
        let securityGeneration: Int
    }

    /// A restore of a section panel in progress: holds stay parked until it is accepted or refused.
    struct PanelAttempt: Equatable {
        let record: Record
        /// Zen's end it belongs to; a newer Zen makes it stale.
        let generation: UInt64
    }

    private(set) var records: [Record] = []
    /// Counts Zen's ends; a restore attempt from an older one is stale.
    private(set) var generation: UInt64 = 0
    /// The panel restore being made now, if any.
    var pendingPanel: PanelAttempt?

    var sections: Set<MenuBarSection.Name> {
        Set(records.map(\.section))
    }

    /// The reveals open now with independent proof. A hold-only Hidden adds none, and Hidden seen only through an open
    /// Always Hidden is Always Hidden's, not a Hidden reveal of its own.
    @MainActor
    static func capture(_ manager: MenuBarManager) -> [Record] {
        let controller = manager.sectionControllerGeneration
        let security = manager.revealGate.securityGeneration
        let revealed = manager.sectionController.revealedSection
        let panel = manager.thawBarPanelIfCreated.flatMap { panel -> MenuBarSection.Name? in
            guard panel.isVisible, panel.presentation == .section else { return nil }
            return panel.currentSection
        }
        var records: [Record] = []
        for name in [MenuBarSection.Name.hidden, .alwaysHidden] {
            guard let section = manager.section(withName: name), section.isEnabled, !section.isHidden else { continue }
            if panel == name {
                records.append(Record(section: name, kind: .panel, controllerGeneration: controller, securityGeneration: security))
                continue
            }
            // Inline only from the bar itself: a panel still being installed counts as shown, but isn't an inline reveal.
            guard !manager.sectionController.isSectionHidden(name) else { continue }
            if name == .hidden {
                if revealed == .alwaysHidden { continue }
                if revealed == .hidden, manager.revealAttribution.holdOwnsReveal { continue }
            }
            records.append(Record(section: name, kind: .inline, controllerGeneration: controller, securityGeneration: security))
        }
        return records
    }

    /// Zen started. During a drag's wait the first Zen's still-valid records stay owed only while nothing was opened
    /// since: the bar shows one thing at a time, so what is open now, such as a panel opened during the wait, comes back
    /// whole and the owed records don't (#480).
    @MainActor
    mutating func begin(_ manager: MenuBarManager, keepingOwed: Bool) {
        let captured = Self.capture(manager)
        records = keepingOwed && captured.isEmpty ? valid(for: manager) : captured
        pendingPanel = nil
    }

    /// Zen's end: the records still valid, panels first, which the restore takes; a new generation starts.
    @MainActor
    mutating func takeForRestore(_ manager: MenuBarManager) -> (records: [Record], generation: UInt64) {
        generation &+= 1
        let taken = valid(for: manager).sorted { $0.kind == .panel && $1.kind != .panel }
        records = []
        return (taken, generation)
    }

    /// Always Show's veto: nothing from before Zen comes back.
    mutating func drop() {
        records = []
    }

    @MainActor
    func valid(for manager: MenuBarManager) -> [Record] {
        let controller = manager.sectionControllerGeneration
        let security = manager.revealGate.securityGeneration
        return records.filter { $0.controllerGeneration == controller && $0.securityGeneration == security }
    }

    /// Whether attempt is still the restore to make: the same Zen end, Zen still off, and its controller and lock as
    /// they were.
    @MainActor
    func isCurrent(_ attempt: PanelAttempt, for manager: MenuBarManager) -> Bool {
        attempt.generation == generation
            && !manager.automaticRevealsHeldForZen
            && attempt.record.controllerGeneration == manager.sectionControllerGeneration
            && attempt.record.securityGeneration == manager.revealGate.securityGeneration
    }
}
