//
//  MenuBarSearchItemActions+MoveReport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// What a menu move says, and when: after the apply, from the record as it stands then (#520).
extension MenuBarSearchItemActions {
    static let moveLog = DiagLog(category: "SearchMoveResult")

    /// How long a move's report waits for the apply it requested.
    static let settleLimit = Duration.seconds(2)

    /// The moving apps' listed identities when the user asked, before any authorization or refresh.
    /// A fold can exchange a title for Item-N or the reverse. Even an exact hit for the old tag can be a
    /// retained snapshot alongside the new listing. Shared frames and synthetic window IDs can't settle it.
    struct MoveListing {
        private let owners: Set<MenuBarItemTag.Namespace>
        private let known: Set<String>

        init(moving: [MenuBarItem], among listed: [MenuBarItem]) {
            let apps = Set(moving.filter { !$0.tag.isSystemItem && !$0.tag.namespace.isNull }.map(\.tag.namespace))
            owners = apps
            known = Set(listed.lazy.filter { apps.contains($0.tag.namespace) }.map(\.canonicalIdentifier))
        }

        /// A new key could be the moved item. Its own assignment must agree, even if it inherits
        /// a hidden section from the app. A sibling already listed is free to keep its own section.
        func hasConflict(in items: [MenuBarItem], saved: [String: MenuBarSectionName], target: MenuBarSectionName) -> Bool {
            items.contains { item in
                guard owners.contains(item.tag.namespace) else { return false }
                let key = item.canonicalIdentifier
                return !known.contains(key) && saved[key] != target
            }
        }
    }

    /// The original listing and what the commit returned, taken before the refresh can suspend.
    struct MoveSnapshot {
        let listing: MoveListing
        let keys: [String]
        let applyTicket: Int?
        let sequence: Int
        let generation: UInt64
    }

    /// The newest move of each item, so an older report that finishes late says nothing over a newer one's.
    @MainActor
    private enum MoveSequence {
        static var counter = 0
        static var latest: [String: Int] = [:]
    }

    static func snapshotMove(of item: MenuBarItem, listing: MoveListing, keys: [String], appState: AppState) -> MoveSnapshot {
        let controller = appState.menuBarManager.sectionController
        MoveSequence.counter += 1
        MoveSequence.latest[item.uniqueIdentifier] = MoveSequence.counter
        return MoveSnapshot(
            listing: listing,
            keys: keys,
            applyTicket: (controller as? any HidingApplying)?.applyTicket(),
            sequence: MoveSequence.counter,
            generation: appState.menuBarManager.sectionControllerGeneration
        )
    }

    /// Waits for the apply the commit requested, then says where the move left the item. The commit alone says the assignment
    /// was made; a write or a pass that undoes it comes after, and the message follows what is true once it has run. The wait is
    /// bounded and asks for no pass of its own. Expiry leaves the move unconfirmed. A report that a newer move of the item,
    /// another controller or a cancellation has overtaken says nothing.
    static func reportMove(
        of item: MenuBarItem,
        to section: MenuBarSection.Name,
        committed: Bool,
        snapshot: MoveSnapshot,
        appState: AppState,
        limit: Duration = settleLimit
    ) async {
        var settled = true
        if committed, let controller = appState.menuBarManager.sectionController as? any HidingApplying, let ticket = snapshot.applyTicket {
            settled = await controller.waitForApply(through: ticket, within: limit)
        }
        let isNewest = MoveSequence.latest[item.uniqueIdentifier] == snapshot.sequence
        if isNewest { MoveSequence.latest[item.uniqueIdentifier] = nil }
        guard isNewest, !Task.isCancelled, appState.menuBarManager.sectionControllerGeneration == snapshot.generation else { return }
        showMoveResult(for: item, to: section, committed: committed, snapshot: snapshot, settled: settled, appState: appState)
    }
}
