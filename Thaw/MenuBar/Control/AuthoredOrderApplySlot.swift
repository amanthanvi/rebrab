//
//  AuthoredOrderApplySlot.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// The one pending whole-section apply of the authored Visible order (ADR 0014, M1 notes).
///
/// An apply an explicit edit asked for runs as that edit (ExplicitLayoutEdit) carrying the items its edits
/// moved (EditScope): a later explicit request replaces it and keeps those items too, since its apply writes
/// the same section, and an automatic request (an arrival restore, the New Items slot) never replaces it.
@MainActor
final class AuthoredOrderApplySlot {
    /// An explicit apply paused by a swap's ``prepare()`` until either a replacement layout commits
    /// (`noteLayoutCommitted()`) or the swap exits and the lane clears with the layout unchanged (Sol B3, Opus N1).
    struct Suspended: Equatable {
        let moved: Set<String>
        let savedVisibleOrder: [String]
        let committedLayoutRevision: Int
    }

    private var task: Task<Void, Never>?
    private(set) var isExplicit = false
    private(set) var moved: Set<String> = []
    private(set) var suspended: Suspended?
    private(set) var committedLayoutRevision = 0

    var isPending: Bool {
        task != nil
    }

    /// Whether a request may replace the pending apply: an explicit one always, an automatic one only when
    /// no explicit apply is pending or paused for a swap.
    func mayReplace(explicit: Bool) -> Bool {
        explicit || (!(isPending && isExplicit) && suspended == nil)
    }

    /// Cancels the pending apply and starts work in its place, marked explicit or not, carrying what the
    /// explicit edits it stands for moved.
    @discardableResult
    func start(explicit: Bool, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let priorMoved = (isExplicit ? moved : []).union(suspended?.moved ?? [])
        let carried = explicit ? priorMoved.union(EditScope.moved) : []
        if explicit { suspended = nil }
        task?.cancel()
        isExplicit = explicit
        moved = carried
        // An apply never runs under a drift correction's write scope, nor a swap's landing's, it was started from.
        let next = SwapWriteScope.outside {
            SwapLandingReport.$current.withValue(nil) {
                Task { @MainActor in
                    await DriftCorrectionScope.$current.withValue(nil) {
                        await ExplicitLayoutEdit.$isActive.withValue(explicit) {
                            await EditScope.$moved.withValue(carried) {
                                await work()
                            }
                        }
                    }
                }
            }
        }
        task = next
        return next
    }

    /// Pauses an active explicit apply for a swap's `prepare()` while retaining its moved IDs, authored Visible order,
    /// and the current committed layout revision so a stopped or refused swap never drops the user's edit.
    func suspendForSwap(moved: Set<String>, savedVisibleOrder: [String]) {
        suspended = Suspended(
            moved: moved,
            savedVisibleOrder: savedVisibleOrder,
            committedLayoutRevision: committedLayoutRevision
        )
    }

    /// A replacement layout committed (swap, profile apply, backup restore, Rebuild, reset): advances the revision
    /// and suppresses any paused explicit apply from before the commit.
    func noteLayoutCommitted() {
        committedLayoutRevision += 1
        suspended = nil
    }

    /// Consumes the paused explicit apply only if no replacement layout has committed since it was paused.
    func takeSuspendedIfUnchanged() -> Suspended? {
        guard let current = suspended else { return nil }
        suspended = nil
        guard current.committedLayoutRevision == committedLayoutRevision else { return nil }
        return current
    }

    /// The apply ended on its own (not cancelled): the slot is free.
    func finish() {
        task = nil
        isExplicit = false
        moved = []
    }

    func cancel() {
        task?.cancel()
        finish()
    }

    /// Cancels any pending apply and suppresses any swap-paused edit (e.g. a user ⌘-drag outranking pane edits).
    func cancelAndSupersede() {
        cancel()
        noteLayoutCommitted()
    }
}
