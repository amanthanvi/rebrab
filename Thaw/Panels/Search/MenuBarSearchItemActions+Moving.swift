//
//  MenuBarSearchItemActions+Moving.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// The moves themselves. A move out of a locked section asks first and runs under that move's capability, which covers
/// its seat and its commit and unlocks nothing else (MB-SEC-056, wringer 01#10). Each reports what landed, so an undo
/// fills its inverse only for that, and a move the lock refused says so rather than reporting success.
extension MenuBarSearchItemActions {
    /// Assigns item, together with the group it belongs to when it has one,
    /// to section.
    ///
    /// The gate is the layout editor's gate, and so is the explanation when it
    /// closes: see postAssignmentRefusal(for:to:experimentalSystemItemHiding:appState:)
    /// for why the same refusal is worth two different sentences.
    ///
    /// recordsUndo is for a caller that has no undo of its own, like the menus. Undo, redo and the
    /// layout bar's keyboard move come through here too and register their own step, so they leave it off.
    static func move(_ item: MenuBarItem, to section: MenuBarSection.Name, appState: AppState, recordsUndo: Bool = false) {
        // Checked now, in the event that asked, so a refusal says so at once and the note is the user's (MB-SEC-042).
        guard let request = moveRequest(item, to: section, appState: appState) else { return }
        // The user chose this from a menu, so it moves in Manual too.
        ExplicitLayoutEdit.task {
            await perform(request, recordsUndo: recordsUndo, appState: appState)
        }
    }

    /// `move(_:to:appState:recordsUndo:)`, awaited. Returns whether it landed: false for a refusal, a cancelled
    /// authorization, or a commit the reveal lock refused.
    @discardableResult
    static func performMove(_ item: MenuBarItem, to section: MenuBarSection.Name, appState: AppState, recordsUndo: Bool = false) async -> Bool {
        guard let request = moveRequest(item, to: section, appState: appState) else { return false }
        return await perform(request, recordsUndo: recordsUndo, appState: appState)
    }

    /// Stands in for the cache refresh a move makes after its commit, in a test that must not read the bar (#520).
    @TaskLocal static var cacheRefreshOverride: (@MainActor () async -> Void)?

    private static func refreshCache(_ appState: AppState) async {
        if let override = cacheRefreshOverride {
            await override()
        } else {
            await appState.itemManager.cacheItemsRegardless(skipRecentMoveCheck: true)
        }
    }

    /// Whether moving item to section would ask first (MB-SEC-056): what `perform` asks about, its group included, read now.
    static func asksBeforeMoving(_ item: MenuBarItem, to section: MenuBarSection.Name, appState: AppState) -> Bool {
        let source = appState.menuBarManager.sectionController.section(for: item)
        let members = crossSectionGroupMembers(for: item, in: source, appState: appState) ?? [item]
        let targets = Dictionary(members.map { ($0.uniqueIdentifier, section) }) { first, _ in first }
        return appState.menuBarManager.revealGate.needsMoveAuthorization(moving: targets)
    }

    private struct MoveRequest {
        let item: MenuBarItem
        let section: MenuBarSection.Name
        let source: MenuBarSection.Name
        let groupMembers: [MenuBarItem]?
        let listing: MoveListing
    }

    /// The checks a single move makes before anything is asked: nil, having explained itself where there's something to
    /// say, when it won't run. A move that will run is noted as the user's (MB-SEC-042), so an icon waiting for an answer
    /// stays where they put it.
    private static func moveRequest(_ item: MenuBarItem, to section: MenuBarSection.Name, appState: AppState) -> MoveRequest? {
        guard !refusesWhileLayoutHeld(appState: appState) else { return nil }
        let experimentalSystemItemHiding = appState.settings.layout.enableExperimentalSystemItemHiding
        guard MenuBarBackendProvider.current.canAssign(item, to: section, experimentalSystemItemHiding: experimentalSystemItemHiding) else {
            postAssignmentRefusal(for: item, to: section, experimentalSystemItemHiding: experimentalSystemItemHiding, appState: appState)
            return nil
        }
        let source = appState.menuBarManager.sectionController.section(for: item)
        guard source != section else { return nil }
        let groupMembers = crossSectionGroupMembers(for: item, in: source, appState: appState)
        let members = groupMembers ?? [item]
        guard !postSpacerRefusal(for: members, to: section, appState: appState) else { return nil }
        UserMoveLog.note(members.map(\.canonicalIdentifier))
        let listing = MoveListing(moving: members, among: appState.itemManager.managedItems)
        return MoveRequest(item: item, section: section, source: source, groupMembers: groupMembers, listing: listing)
    }

    @discardableResult
    private static func perform(_ request: MoveRequest, recordsUndo: Bool, appState: AppState) async -> Bool {
        let (item, section, sourceSection, groupMembers) = (request.item, request.section, request.source, request.groupMembers)
        let targets = Dictionary((groupMembers ?? [item]).map { ($0.uniqueIdentifier, section) }) { first, _ in first }
        // The keys the commit writes, collected as it writes them: the members, what they strand and what a Native move carries (#520).
        let writes = MoveWrites()
        let outcome = await MoveWrites.$current.withValue(writes) {
            await ExplicitLayoutEdit.perform {
                await appState.menuBarManager.revealGate.withMoveAuthorization(moving: targets) {
                    await commitMove(item, groupMembers: groupMembers, to: section, from: sourceSection, appState: appState)
                }
            }
        }
        // Not authorized: its dialog has said so, and nothing moved.
        guard let committed = outcome else { return false }
        // What the move wrote and asked for, taken before this awaits anything: the automatic work that follows isn't the move's (#520).
        let snapshot = committed.map { _ in snapshotMove(of: item, listing: request.listing, keys: writes.keys, appState: appState) }
        await refreshCache(appState)
        recordMoveUndo(of: item, groupMembers: groupMembers, from: sourceSection, to: section, committed: committed, recordsUndo: recordsUndo, appState: appState)
        // The result is said once the apply has run, and this returns now: an undo or a keyboard move completes on the commit.
        if let committed, let snapshot {
            Task { @MainActor in
                await reportMove(of: item, to: section, committed: committed, snapshot: snapshot, appState: appState)
            }
        }
        return committed == true
    }

    /// The seat and the commit. Nil once a group refusal has explained itself; false when the reveal lock refused the item.
    static func commitMove(
        _ item: MenuBarItem,
        groupMembers: [MenuBarItem]?,
        to section: MenuBarSection.Name,
        from sourceSection: MenuBarSection.Name,
        appState: AppState
    ) async -> Bool? {
        var committed: Bool? = false
        // Seat the weights in the destination band before the assertion
        // flips, or MenuBarAgent republishes the item on its old side of
        // the divider and the boundary repair drags it back seconds later.
        // See MenuBarItemManager.seatItemsForSectionTransition(_:to:commit:).
        await appState.itemManager.seatItemsForSectionTransition(groupMembers ?? [item], to: section) {
            guard let groupMembers else {
                // No setSectionOrder to go with it: a drop carries a position
                // and this does not, so the item takes whatever place the
                // destination's stored order gives it.
                committed = appState.menuBarManager.sectionController.setSection(section, item: item)
                return committed == true
            }
            // A group is indivisible, so one blocked member blocks all of
            // them and the batch has to say so rather than half-apply.
            if let refusal = appState.menuBarManager.setSection(section, items: groupMembers, atomically: true) {
                let sourceItems = appState.itemManager.managedItems(for: sourceSection)
                appState.layoutFeedback.post(
                    LayoutBarFeedbackCenter.blockedGroupMove(
                        groupName: groupDisplayName(for: groupMembers, in: sourceItems, appState: appState),
                        section: section,
                        refusal: refusal
                    ).naming(group: groupMembers)
                )
                committed = nil
                return false
            }
            committed = true
            return true
        }
        return committed
    }

    /// Assigns several ungrouped items to section in one pass, for the
    /// Layout pane's suggestions. Items the section cannot take are skipped
    /// rather than refused one by one: a suggestion never offers them.
    /// recordsUndo is as for a single move: the item menu's Move All asks for it.
    static func move(_ items: [MenuBarItem], to section: MenuBarSection.Name, appState: AppState, recordsUndo: Bool = false) {
        guard let assignable = batchRequest(items, to: section, appState: appState) else { return }
        ExplicitLayoutEdit.task {
            await perform(assignable, to: section, recordsUndo: recordsUndo, appState: appState)
        }
    }

    /// `move(_:to:appState:recordsUndo:)` for several items, awaited, under one authorization for all of them. Returns
    /// the tags that landed in section; none when it was refused or not authorized.
    @discardableResult
    static func performMove(_ items: [MenuBarItem], to section: MenuBarSection.Name, appState: AppState, recordsUndo: Bool = false) async -> [MenuBarItemTag] {
        guard let assignable = batchRequest(items, to: section, appState: appState) else { return [] }
        return await perform(assignable, to: section, recordsUndo: recordsUndo, appState: appState)
    }

    /// The items of a batch section can take, checked before anything is asked and noted as the user's move; nil, with a
    /// spacer-only batch explained, when there are none.
    private static func batchRequest(_ items: [MenuBarItem], to section: MenuBarSection.Name, appState: AppState) -> [MenuBarItem]? {
        guard !refusesWhileLayoutHeld(appState: appState) else { return nil }
        let experimentalSystemItemHiding = appState.settings.layout.enableExperimentalSystemItemHiding
        let assignable = items.filter {
            MenuBarBackendProvider.current.canAssign($0, to: section, experimentalSystemItemHiding: experimentalSystemItemHiding)
        }
        guard !assignable.isEmpty else {
            if !items.isEmpty, items.allSatisfy({ MenuBarSpacerIdentity.matches($0.tag) }) {
                _ = postSpacerRefusal(for: items, to: section, appState: appState)
            }
            return nil
        }
        UserMoveLog.note(assignable.map(\.canonicalIdentifier))
        return assignable
    }

    @discardableResult
    private static func perform(
        _ assignable: [MenuBarItem],
        to section: MenuBarSection.Name,
        recordsUndo: Bool,
        appState: AppState
    ) async -> [MenuBarItemTag] {
        let controller = appState.menuBarManager.sectionController
        let sources = Dictionary(grouping: assignable) { controller.section(for: $0) }.mapValues { $0.map(\.tag) }
        let targets = Dictionary(assignable.map { ($0.uniqueIdentifier, section) }) { first, _ in first }
        let landed: [MenuBarItemTag] = await ExplicitLayoutEdit.perform {
            await appState.menuBarManager.revealGate.withMoveAuthorization(moving: targets) {
                await commitMoves(assignable, to: section, appState: appState)
            }
        } ?? []
        await refreshCache(appState)
        // After awaits, outside the event that asked (#320).
        if recordsUndo, !landed.isEmpty {
            let moved = Set(landed)
            LayoutDeferredUndo.moves(back: sources.mapValues { $0.filter(moved.contains) }, forward: [section: landed], appState: appState)
        }
        return landed
    }

    /// A batch's seat and commit, inside its caller's authorization: the tags that landed in section, none when the
    /// commit was refused.
    static func commitMoves(_ assignable: [MenuBarItem], to section: MenuBarSection.Name, appState: AppState) async -> [MenuBarItemTag] {
        let controller = appState.menuBarManager.sectionController
        var committed = false
        // Seated before the assertion flips, as for a single move.
        await appState.itemManager.seatItemsForSectionTransition(assignable, to: section) {
            committed = appState.menuBarManager.setSection(section, items: assignable) == nil
            return committed
        }
        return committed ? assignable.filter { controller.section(for: $0) == section }.map(\.tag) : []
    }
}
