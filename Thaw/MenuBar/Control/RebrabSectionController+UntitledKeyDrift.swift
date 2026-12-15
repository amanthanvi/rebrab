//
//  RebrabSectionController+UntitledKeyDrift.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// #309: the record's untitled keys no item wears (UntitledKeyDrift), found on the stand-in merge's own pass and read. The
/// controller keeps the apps held drifted in memory only, tells Layout the ones whose keys span two or more sections, keeps
/// their unworn keys out of what publication lists, and forgets them when the user asks. Nothing here changes the record or
/// the plan on its own.
extension RebrabSectionController {
    /// One pass's facts, the stand-in merge's (`noteStandInCandidates`): the apps whose unworn keys stayed the same for
    /// `UntitledKeyDrift.passes` are held drifted. Writes nothing.
    func noteUntitledKeyDrift(walked: [MenuBarItem], facts: StandInMergeProof.Facts) {
        untitledDrift.note(UntitledKeyDrift.find(walked: walked, record: record, facts: facts, own: ownBundleIDs))
        publishUntitledDrift()
    }

    /// Tells Layout which drifted apps to name: those whose `Item-K` keys sit in two or more sections now.
    func publishUntitledDrift() {
        let named = Set(untitledDrift.drifted.keys.filter { UntitledKeyDrift.needsNotice($0, record: record) })
        guard named != untitledDrift.published else { return }
        untitledDrift.published = named
        untitledDrift.publish?(named)
    }

    /// The keys publication lists no retained snapshot for (`MenuBarItemCache.rebucketedLive`): every drifted app's unworn
    /// keys, a snapshot of whatever icon last wore the name. Layout's capture and profiles still read them (`layoutListing`).
    var withheldFromPublication: Set<String> {
        Set(untitledDrift.drifted.values.joined())
    }

    /// Forget Missing Items: the app's keys the detector holds unworn now, forgotten as an explicit edit; nothing once it no
    /// longer holds the app drifted. Returns what was forgotten, for the undo (LayoutEditUndo.forgetMissingUntitledItems).
    @discardableResult
    func forgetMissingUntitledItems(of bundleID: String) -> [SectionLayoutRecord.Forgotten] {
        // Refused up front while the saved layout is held, so the notice stays (#474).
        guard !isLayoutHeld, let unworn = untitledDrift.drifted[bundleID], !unworn.isEmpty else { return [] }
        let forgotten = forgetUntitledKeys(unworn)
        untitledDrift.clear(bundleID)
        publishUntitledDrift()
        diagLog.info("forgot \(forgotten.count) untitled key(s) no item wears")
        return forgotten
    }

    /// Forgets these keys as an explicit edit (Forget Missing Items, and its redo).
    func forgetUntitledKeys(_ keys: Set<String>) -> [SectionLayoutRecord.Forgotten] {
        var forgotten: [SectionLayoutRecord.Forgotten] = []
        _ = ExplicitLayoutEdit.perform {
            commit(reapply: true, explicit: true) { record in
                forgotten = record.forget(keys)
                return !forgotten.isEmpty
            }
        }
        return forgotten
    }

    /// Puts forgotten keys back as they were, as an explicit edit (Forget Missing Items' undo).
    func restoreUntitledKeys(_ forgotten: [SectionLayoutRecord.Forgotten]) {
        _ = ExplicitLayoutEdit.perform {
            commit(reapply: true, explicit: true) { record in
                record.restore(forgotten)
                return true
            }
        }
        publishUntitledDrift()
    }
}
