//
//  RebrabSectionController+StandInMerge.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// #296: the record's stand-in key merged into its app's own key, once StandInMergeProof proves they are one icon.
///
/// A publication (`cacheDidPublish`) only records the candidates the pass proves, against the pass's walked items
/// (`noteWalked`, before rebucket) and the pass's own read of the bar (`BarObservation`, the generation current when the
/// walk was noted, at most a second old). It writes nothing. A candidate that holds in two accepted passes in a row asks for
/// the work item (`commitStandInMerge`), so the new-icon follower sees T's first listing while S is still recorded and
/// joins T to its app's section instead of placing it as a new app's first icon. The work item is an automatic origin of
/// the record, beside `commitArrival`: it takes the repair lane (`RepairOrchestrator.Work.standInMerge`, cause
/// `standInProven`), proves the pair again against a current read and the record as it is then, and commits with
/// `explicit: false`. It writes no order-table key, so it needs no `StoreWritePermit`.
///
/// It is skipped, and tried again at the next pass that still proves the pair, while an explicit edit or its apply is
/// pending, a profile, a restore, a reset or a session restore applies, a swap memory exists in any phase, a reveal or a
/// present is in force, a ⌘-drag runs, the lane is busy, or T's app has a menu open: the apply path doesn't hold an
/// app's hiding back for an open menu (only a Present's conceal waits for one), so the work item waits instead. It never
/// runs inside `applyProfileLayout`, a swap's commits or `movedByProfile`: a profile applied with a split record shows the
/// app until the lane merges, about two scans later.
///
/// The merge is monotone: removing S from its app's keys can only turn the app from shown to hidden (it is hidden when
/// every one of its keys is concealed, HidingPlan.make), and an unrecorded T that takes S's section leaves the same set of
/// sections. So it never shows an app the plan hid, and putting it off is always safe. Every pairing:
///
/// | S | T | Before | After | The bar |
/// | --- | --- | --- | --- | --- |
/// | Visible | Hidden | split, shown | hidden | the app hides, as T's tile says |
/// | Visible | Always Hidden | split, shown | hidden | the app hides |
/// | Hidden | Visible | shown | shown | nothing |
/// | Hidden | Always Hidden | hidden; shown on a Hidden reveal | hidden, also on a Hidden reveal | a Hidden reveal no longer shows it |
/// | Always Hidden | Visible | shown | shown | nothing |
/// | Always Hidden | Hidden | hidden; shown on a Hidden reveal | the same | nothing |
/// | any X | unrecorded | as with S alone | T in X | nothing |
///
/// A user who drags S's tile in the one or two passes before the merge (a Hidden reveal lists both) has the app hidden
/// again to match T's: the merge only re-hides to match Layout.
extension RebrabSectionController {
    /// The passes in a row a candidate must hold in before it is merged.
    nonisolated static let standInMergePasses = 2

    /// Takes the pass's walked items, before rebucket adds the retained snapshots (`MenuBarItemCache.rebucketedLive`), and
    /// the bar observation's generation then, for this pass's publication. Nothing without an environment.
    func noteWalked(_ items: [MenuBarItem]) {
        guard let environment = standInMerge.environment else { return }
        standInMerge.walked = StandInMergeState.Walked(items: items, generation: environment.reading()?.generation)
    }

    /// At each accepted publication: the candidates this pass proves, kept with how many passes in a row each has held.
    /// A candidate that held in `standInMergePasses` asks for the work item. Writes nothing.
    func noteStandInCandidates(_ cache: MenuBarItemCache) {
        guard let environment = standInMerge.environment else { return }
        let walked = standInMerge.walked
        standInMerge.walked = nil
        var found: [StandInMergeProof.Candidate] = []
        // The pass's own read: the generation current when its walk was noted, so a read another caller took since isn't it.
        if let walked, let reading = environment.reading(), reading.generation == walked.generation {
            let facts = standInMergeFacts(reading, displayID: cache.displayID)
            found = StandInMergeProof.candidates(walked: walked.items, record: record, facts: facts, own: ownBundleIDs)
            // #309, on the same pass and read; a pass without one leaves what it held as it was.
            noteUntitledKeyDrift(walked: walked.items, facts: facts)
        }
        var next: [String: StandInMergeState.Tracked] = [:]
        for candidate in found {
            let held = standInMerge.tracked[candidate.bundleID].flatMap { $0.candidate == candidate ? $0.passes : nil } ?? 0
            next[candidate.bundleID] = StandInMergeState.Tracked(candidate: candidate, passes: held + 1, walked: walked?.items ?? [], displayID: cache.displayID)
        }
        standInMerge.tracked = next
        guard standInMerge.task == nil, next.values.contains(where: { $0.passes >= Self.standInMergePasses }) else { return }
        standInMerge.task = ExplicitLayoutEdit.automaticTask { [weak self] in
            guard let self else { return }
            for tracked in standInMerge.tracked.values.sorted(by: { $0.candidate.bundleID < $1.candidate.bundleID })
                where tracked.passes >= Self.standInMergePasses
            {
                await commitStandInMerge(tracked)
            }
            standInMerge.task = nil
        }
    }

    /// The merge's work item: skipped while a guard holds, then the lane, the proof again against a current read and the
    /// record as it is now, and the commit. Returns whether it merged.
    @discardableResult
    func commitStandInMerge(_ tracked: StandInMergeState.Tracked) async -> Bool {
        guard let environment = standInMerge.environment, standInMergeHold(environment) == nil,
              await context?.isMenuOpen(forItem: tracked.candidate.titled) != true,
              let leave = await environment.enterLane()
        else { return false }
        defer { leave() }
        guard let reading = await environment.freshReading(), standInMergeHold(environment) == nil else { return false }
        return mergeIfProven(tracked, reading: reading)
    }

    /// Commits the merge when the read and the record still prove the pair.
    func mergeIfProven(_ tracked: StandInMergeState.Tracked, reading: BarObservation.Reading) -> Bool {
        let candidate = tracked.candidate
        let proven = StandInMergeProof.candidates(walked: tracked.walked, record: record, facts: standInMergeFacts(reading, displayID: tracked.displayID), own: ownBundleIDs)
        guard proven.contains(candidate) else { return false }
        let before = (record.assignedSection(of: candidate.standIn), record.assignedSection(of: candidate.titled))
        let drawn = drawnOrder()
        commit(reapply: true) { $0.mergeStandIn(candidate.standIn, into: candidate.titled, drawn: drawn) }
        dropRetainedSnapshot(candidate.standIn)
        standInMerge.tracked[candidate.bundleID] = nil
        let mergedSection = record.assignedSection(of: candidate.titled)
        diagLog.info(
            "stand-in key (\(before.0?.rawValue ?? "unassigned")) merged into titled key (\(before.1?.rawValue ?? "unassigned"))\(candidate.folded ? ", folded" : ""); result is in \(mergedSection?.rawValue ?? "unassigned")"
        )
        return true
    }

    /// Why the merge waits now, or nil (StandInMerge.holdReason).
    func standInMergeHold(_ environment: StandInMergeEnvironment) -> String? {
        StandInMerge.holdReason(StandInMerge.Gates(
            layoutHeld: isLayoutHeld,
            editPending: ExplicitLayoutEdit.isActive || isAuthoredOrderPending,
            orderApplyPending: context?.isOrderApplyPending ?? false,
            revealed: revealedSection != nil,
            presenting: !presenting.isEmpty,
            app: environment.gates()
        ))
    }

    /// S's retained snapshot and its last-seen date, saved.
    func dropRetainedSnapshot(_ key: String) {
        let dropped = retained.removeValue(forKey: key) != nil
        let droppedCarried = prune.store.carried.removeValue(forKey: key) != nil
        if dropped || droppedCarried { saveRetained() }
        if retainedLastSeen[key] != nil {
            retainedLastSeen[key] = nil
            saveRetainedDates()
        }
    }

    /// The facts a read gives the proof, on displayID, judged by the latest pass's running apps.
    func standInMergeFacts(_ reading: BarObservation.Reading, displayID: CGDirectDisplayID?) -> StandInMergeProof.Facts {
        StandInMergeProof.Facts(
            snapshot: reading.snapshot,
            table: reading.table,
            age: reading.takenAt.duration(to: standInMerge.environment?.now() ?? .now),
            display: displayID.map(listing.displayBounds),
            running: ownerlessInputs.running
        )
    }
}

/// What the controller keeps for the merge between passes.
struct StandInMergeState {
    /// The pass's walked items and the observation's generation then.
    struct Walked {
        let items: [MenuBarItem]
        let generation: Int?
    }

    /// A candidate, the passes in a row it has held in, and what the last of them walked, on which display.
    struct Tracked {
        let candidate: StandInMergeProof.Candidate
        let passes: Int
        let walked: [MenuBarItem]
        let displayID: CGDirectDisplayID?
    }

    /// What the merge reads of the app; nil records nothing and merges nothing (a controller the session didn't start).
    var environment: StandInMergeEnvironment?
    var walked: Walked?
    var tracked: [String: Tracked] = [:]
    /// The work item running, which a test can wait for.
    var task: Task<Void, Never>?
}

/// What the merge reads of the app beyond the controller: the live app's (`live(appState:)`), or a test's.
struct StandInMergeEnvironment {
    /// The bar observation's current read (BarObservation.current).
    var reading: @MainActor () -> BarObservation.Reading? = { BarObservation.shared.current }
    /// A read at most a second old, taken afresh when the current one is older.
    var freshReading: @MainActor () async -> BarObservation.Reading? = { await BarObservation.shared.reading(maxAge: StandInMergeProof.maximumAge) }
    /// The guards the app answers.
    var gates: @MainActor () -> StandInMerge.AppGates = { StandInMerge.AppGates() }
    /// Takes the repair lane for the merge, and returns how to leave it; nil when the lane couldn't be taken.
    var enterLane: @MainActor () async -> (@MainActor () -> Void)? = { {} }
    var now: @MainActor () -> ContinuousClock.Instant = { .now }
}

/// When the merge waits.
nonisolated enum StandInMerge {
    /// The guards the app answers.
    struct AppGates: Equatable {
        /// A profile, a restore, a reset or a session restore applies (SwapEnvironment.layoutApplying).
        var layoutApplying = false
        /// A swap memory exists, in any phase, or a swap is landing or swapping back.
        var swapInProgress = false
        /// A ⌘-drag of a menu bar item runs.
        var dragging = false
        /// Repair work other than the merge itself is running (StandInMergeEnvironment.otherWorkRunning).
        var laneBusy = false
    }

    /// Every guard, the controller's and the app's.
    struct Gates: Equatable {
        /// The saved layout is held (#474): nothing may change it.
        var layoutHeld = false
        var editPending = false
        var orderApplyPending = false
        var revealed = false
        var presenting = false
        var app = AppGates()
    }

    /// Why the merge waits, or nil.
    static func holdReason(_ gates: Gates) -> String? {
        if gates.layoutHeld { return "the saved layout can't be read" }
        if gates.editPending { return "an explicit edit is pending" }
        if gates.orderApplyPending { return "an order apply is pending" }
        if gates.app.layoutApplying { return "a layout applies" }
        if gates.app.swapInProgress { return "a swap is on" }
        if gates.revealed { return "a section is revealed" }
        if gates.presenting { return "an item is presented" }
        if gates.app.dragging { return "a menu bar item is dragged" }
        if gates.app.laneBusy { return "the repair lane is busy" }
        return nil
    }
}
