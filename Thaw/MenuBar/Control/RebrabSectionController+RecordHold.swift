//
//  RebrabSectionController+RecordHold.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// #474: a saved section layout this build can't read (a newer version's, or bytes it can't decode) is never saved over.
/// The controller runs on a record made from the saved order, refuses every commit, and keeps the retained store from
/// saving or pruning (its second reason), until the user sets the saved one aside in Layout (UnreadableSectionLayoutNotice):
/// a copy is written and read back (SetAsideCopy), and only then is the record in use saved in its place. Never automatic.
extension RebrabSectionController {
    /// What the controller knows about a saved record it couldn't read.
    struct RecordHold: Equatable {
        /// `.newerVersion` or `.unreadable`.
        let state: SectionLayoutRecord.LoadState
        /// The saved order as read at launch, which the record in use was made from (N3). Set Aside copies this one.
        let savedOrderAtLaunch: [String: [String]]
        /// The ⌘-drag HUD shows once per launch (§4.2).
        var hudShown = false
        /// A refused commit is logged once per launch.
        var commitRefusalLogged = false

        var newerVersion: Bool {
            if case .newerVersion = state { return true }
            return false
        }
    }

    enum RecordSetAsideRefusal: Error, Equatable {
        /// The Settings process has no controller running; the app's would keep refusing.
        case settingsProcess
        /// The saved record reads: there's nothing to set aside.
        case notHeld
        /// The record in use couldn't be saved after the copy.
        case saveFailed
    }

    /// The copy's key for the saved order as read at launch. It isn't a defaults key: the order is stored elsewhere.
    static let savedOrderAtLaunchCopyKey = "savedSectionOrderAtLaunch"

    /// Whether the saved layout is held, so nothing may change it.
    var isLayoutHeld: Bool {
        recordHold != nil
    }

    /// At init: the retained store saves and prunes nothing while the layout is held, since the record in use assigns fewer
    /// keys than the saved one may (§6).
    func holdRetainedStore() {
        prune.store.refusedLayoutHeld = true
        diagLog.notice("The saved layout can't be read; it's kept as saved, and nothing is saved over it until it's set aside")
    }

    /// commit's answer while held: the record unchanged, nothing saved. Logged once per launch.
    func refuseHeldCommit() -> SpacerAssignmentResolver.Result {
        if recordHold?.commitRefusalLogged == false {
            recordHold?.commitRefusalLogged = true
            diagLog.notice("A layout change wasn't saved: the saved layout can't be read and is kept as saved")
        }
        return .init(record: record)
    }

    /// Whether a refused move outside Layout may still show the held HUD this launch, which this uses up (§4.2).
    func takeHeldHUDTurn() -> Bool {
        guard recordHold?.hudShown == false else { return false }
        recordHold?.hudShown = true
        return true
    }

    /// Copies the held record, the saved order (its own value, and as read at launch) and both retained keys aside, reads
    /// the copy back, and only then saves the record in use in the held one's place. One main-actor turn, so no other
    /// write lands between.
    /// - Returns: the copy. Throws, having changed nothing, when it refuses or the copy isn't written and read back.
    @discardableResult
    func setAsideHeldRecord(in folder: URL? = SetAsideCopy.directory(), now: Date = Date()) throws -> URL {
        guard !GroupFolders.isSettingsProcess else { throw RecordSetAsideRefusal.settingsProcess }
        guard let hold = recordHold else { throw RecordSetAsideRefusal.notHeld }
        var values: [String: Any] = [Self.savedOrderAtLaunchCopyKey: hold.savedOrderAtLaunch]
        // The saved order's own value too, beside the shape this build read at launch: one a newer version wrote in a shape
        // this build can't read is kept whole.
        for key in [SectionLayoutRecord.defaultsKey, SavedSectionOrderDefaults.key, RetainedSnapshots.defaultsKey, RetainedSnapshotPrune.lastSeenDefaultsKey] {
            if let value = defaults.object(forKey: key) { values[key] = value }
        }
        let url = try SetAsideCopy.write(.init(parts: ["sectionLayout"], defaults: values), kind: .user, in: folder, now: now)

        // The copy holds everything from here.
        guard record.save(to: defaults, replacingHeld: true) else { throw RecordSetAsideRefusal.saveFailed }
        recordHold = nil
        prune.store.refusedLayoutHeld = false
        layoutSubject.send()
        scheduleApply()
        diagLog.notice("Set aside the saved layout this build couldn't read: the copy was written and read back")
        return url
    }
}

extension MenuBarManager {
    /// The held saved layout (#474), when the app's section controller has one. It reads the gate's layout revision, which
    /// Set Aside moves, so a view showing the hold (Layout's notice, in the pane and the window) redraws once it ends.
    var layoutHold: RebrabSectionController.RecordHold? {
        _ = revealGate.layoutRevision
        return (sectionController as? RebrabSectionController)?.recordHold
    }

    /// Layout's Set Aside for the saved layout: the controller's (`setAsideHeldRecord`). Then the profile active at launch
    /// no longer claims the bar, so its layout comes back only by applying it and nothing keeps the bar's layout in it; the
    /// new icons that waited are placed as on arrival; and the questions kept from before count down again. Only the
    /// person's click, through the confirmation, calls it.
    /// - Returns: the copy; nil, having done nothing, when nothing is held (Set Aside from another notice came first).
    @discardableResult
    func setAsideHeldLayout(in folder: URL? = SetAsideCopy.directory()) throws -> URL? {
        guard let controller = sectionController as? RebrabSectionController, controller.isLayoutHeld else { return nil }
        let url = try controller.setAsideHeldRecord(in: folder)
        appState?.profileManager.selectWithoutApplying(nil, origin: .external)
        if let appState { NewIconSectionFollower.placeHeldArrivals(appState: appState) }
        newIconFollower.triage.layoutReleased()
        return url
    }
}
