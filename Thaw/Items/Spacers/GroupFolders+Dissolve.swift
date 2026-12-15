//
//  GroupFolders+Dissolve.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// A group edit, run on the real manager or, to predict what it does, on a scratch one (#300).
typealias GroupEdit = @MainActor (MenuBarItemGroupManager) -> Void

/// A dissolve waiting for its authorization. A later dissolve of the same folders joins it instead of asking again, and
/// runs or is dropped with it.
@MainActor
final class FolderDissolveWait {
    let ids: Set<UUID>
    /// The wait's own request first, then each that joined: its group edit (nil for Folder off), whether it's an Add to
    /// (`joining`, its own, #364) and its completion.
    var requests: [(edit: GroupEdit?, joining: Bool, completion: @MainActor (GroupFolders.EditOutcome) -> Void)] = []

    init(ids: Set<UUID>) {
        self.ids = ids
    }
}

/// An edit that would drop a folder's group puts the folder's members back first (#300), by #291's rule and under one
/// authorization, and only then makes the edit. The members the edit takes out of the folder (into another group, or
/// out of every group) stay where they are; the members left behind go back. A cancelled or refused authorization, or a
/// world that changed while it was asked, changes nothing. Every group edit that can drop a group comes here through
/// `MenuBarItemGroupManager.routing`; the manager refuses any other that would drop a folder's group (its `commit`).
/// See `FolderPriorSections.swift` for the original and last placed sections.
@MainActor
extension GroupFolders {
    /// What became of a routed group edit.
    enum EditOutcome: Equatable {
        /// It landed, after dissolving these folders (none for an edit that dropped no folder).
        case done([DissolvedFolder])
        /// The authorization was cancelled: nothing changed.
        case cancelled
        /// Refused during a swap, or because the groups changed while it was asked: nothing changed.
        case refused
    }

    /// A folder an edit dissolved, with what its undo needs to make it one again.
    struct DissolvedFolder: Equatable {
        let id: UUID
        let notes: FolderPriorSections.Entry?
        let style: Style
        /// Each member the restore moved and that's there now, by key: where the folder had it, and where it went.
        let moved: [String: Move]
    }

    struct Move: Equatable {
        let from: MenuBarSectionName
        let to: MenuBarSectionName
    }

    // MARK: Routing

    /// Runs edit on the groups. If it would drop a folder's group, the folder's members go back first (`dissolving`).
    /// - Parameter taking: identifiers the edit takes out of their group without putting them in another, such as a
    ///   removed member: they stay where they are.
    /// - Parameter joining: the edit is an Add to, whose members start a new membership (`settleNotes`, #364).
    func route(
        _ edit: @escaping GroupEdit,
        on manager: MenuBarItemGroupManager,
        taking: Set<String> = [],
        joining: Bool = false,
        completion: @escaping @MainActor (EditOutcome) -> Void
    ) {
        guard canWrite else { return completion(.refused) }
        let predicted = prediction(of: edit, on: manager, taking: taking)
        guard !predicted.ids.isEmpty else {
            if changesFolderMembers(edit, on: manager), refusesWhileLayoutHeld() { return completion(.refused) }
            let before = manager.groupSet, source = carrySource(of: before)
            edit(manager)
            settleNotes(from: before, source: source, on: manager, joining: joining)
            completion(.done([]))
            return
        }
        dissolving(predicted.ids, keeping: predicted.keeping, removed: predicted.removed, stolen: predicted.stolen, change: edit, joining: joining, completion: completion)
    }

    /// The folders edit would drop, found by running it on a scratch manager, and their members it takes out: into
    /// another group, or out of every group (removed).
    func prediction(
        of edit: GroupEdit,
        on manager: MenuBarItemGroupManager,
        taking: Set<String> = []
    ) -> (ids: Set<UUID>, keeping: Set<String>, removed: Set<String>, stolen: Set<UUID>) {
        let scratch = MenuBarItemGroupManager(scratch: manager.groupSet)
        edit(scratch)
        let ids = MenuBarItemGroupSet.droppedGroupIDs(from: manager.groupSet, to: scratch.groupSet).filter { isFolder(.user($0)) }
        let taken = Set(taking.map(SectionLayoutRecord.key))
        var keeping = Set<String>()
        var removed = Set<String>()
        var stolen = Set<UUID>()
        for id in ids {
            guard let group = manager.groupSet.group(id: id) else { continue }
            for identifier in group.memberIdentifiers {
                let key = SectionLayoutRecord.key(identifier)
                if scratch.groupSet.group(containing: identifier) != nil {
                    keeping.insert(key)
                    stolen.insert(id)
                } else if taken.contains(key) {
                    keeping.insert(key)
                    removed.insert(key)
                }
            }
        }
        return (ids, keeping, removed, stolen)
    }

    // MARK: Dissolving

    /// Puts the members of folders ids back, keeping the ones in keeping where they are, then runs change, all under one
    /// authorization for every move. Refused during a swap. A request for folders whose dissolve is already waiting joins
    /// it. At the grant, a swap begun or groups changed since the request write nothing; otherwise the moves are worked
    /// out again and only those authorized are written.
    /// - Parameters:
    ///   - removed: kept members the edit takes out of every group; the others it puts in another group, and one that
    ///     isn't there after the edit goes back with the rest.
    ///   - stolen: folders that lose a member to another group, which the user is told went (`noLongerFolder`).
    ///   - folderOff: Folder off itself, which changes no group: it ends only when its folder has gone, and its swap
    ///     refusal is Folder off's own.
    func dissolving(
        _ ids: Set<UUID>,
        keeping: Set<String>,
        removed: Set<String> = [],
        stolen: Set<UUID> = [],
        change: GroupEdit?,
        joining: Bool = false,
        folderOff: Bool = false,
        completion: @escaping @MainActor (EditOutcome) -> Void
    ) {
        guard canWrite, !refusesWhileLayoutHeld() else { return completion(.refused) }
        guard let appState else { return }
        if isSwapActive(appState) {
            refuseForSwap(ids, folderOff: folderOff)
            completion(.refused)
            return
        }
        if let wait = dissolveWaits.first(where: { ids.isSubset(of: $0.ids) }) {
            wait.requests.append((change, joining, completion))
            return
        }
        let requested = appState.itemGroupManager.snapshot()
        let restore = plan(ids, keeping: keeping)
        let keys = restore.asked
        let wait = FolderDissolveWait(ids: ids)
        wait.requests = [(change, joining, completion)]
        dissolveWaits.append(wait)
        let grant: @MainActor () -> Void = { [weak self] in
            self?.grant(wait, requested: requested, keeping: keeping, joining: keeping.subtracting(removed), stolen: stolen, authorized: Set(keys), folderOff: folderOff)
        }
        guard !keys.isEmpty else { return grant() }
        // One authorization for both of the restore's rules (the members left behind, and every member), so a kept member
        // whose join doesn't happen is covered too. Inside a folder transaction, whose one answer covers each restore it
        // planned, one it doesn't cover is refused rather than asked about again (wringer 02#10).
        let destinations = Self.destinations(restore.left, restore.all), gate = appState.menuBarManager.revealGate
        if Self.inTransaction, gate.needsMoveAuthorization(gate.expandedMoveTargets(destinations, carriesAbsentSiblings: isPerAppActive(appState))) {
            return end(wait, .refused)
        }
        UserMoveLog.note(keys)
        gate.authorizingMove(
            movingAny: destinations,
            carriesAbsentSiblings: isPerAppActive(appState),
            refused: { [weak self] in self?.end(wait, .cancelled) },
            grant
        )
    }

    /// Ends a wait, calling every request's completion with outcome.
    private func end(_ wait: FolderDissolveWait, _ outcome: EditOutcome) {
        dissolveWaits.removeAll { $0 === wait }
        for request in wait.requests {
            request.completion(outcome)
        }
    }

    /// The restore of folders ids: what each member left behind moves to (left), what every member would move to were
    /// none kept (all, for a kept member whose join didn't happen), and the keys to ask for, which cover both.
    func plan(
        _ ids: Set<UUID>,
        keeping: Set<String>
    ) -> (left: [UUID: [String: MenuBarSectionName]], all: [UUID: [String: MenuBarSectionName]], asked: [String]) {
        var left: [UUID: [String: MenuBarSectionName]] = [:]
        var all: [UUID: [String: MenuBarSectionName]] = [:]
        for id in ids {
            left[id] = restoreMoves(id, keeping: keeping)
            all[id] = keeping.isEmpty ? left[id] : restoreMoves(id, keeping: [])
        }
        let asked = Set(left.values.flatMap(\.keys)).union(all.values.flatMap(\.keys))
        return (left, all, asked.sorted())
    }

    /// #291's restore for one folder over its current members, less the kept ones.
    private func restoreMoves(_ id: UUID, keeping: Set<String>) -> [String: MenuBarSectionName] {
        guard let group = appState?.itemGroupManager.groupSet.group(id: id) else { return [:] }
        let live = liveByKey()
        return FolderPriorSections.restore(
            members: memberKeys(of: group).filter { !keeping.contains($0) },
            entry: priorSections.entry(for: id),
            current: { self.sectionNow($0, live: live) },
            live: live.mapValues { MenuBarItemGrouping.isGroupable($0.tag) ? FolderPriorSections.app(of: $0.canonicalIdentifier) : nil }
        )
    }

    private func grant(
        _ wait: FolderDissolveWait,
        requested: MenuBarItemGroupSet,
        keeping: Set<String>,
        joining: Set<String>,
        stolen: Set<UUID>,
        authorized: Set<String>,
        folderOff: Bool
    ) {
        guard let appState else { return }
        let manager = appState.itemGroupManager
        if isSwapActive(appState) {
            refuseForSwap(wait.ids, folderOff: folderOff)
            return end(wait, .refused)
        }
        let unchanged = folderOff
            ? wait.ids.allSatisfy { isFolder(.user($0)) && manager.groupSet.group(id: $0) != nil }
            : manager.snapshot() == requested
        guard unchanged else {
            // Folder off of a folder that's gone has nothing left to do, as before.
            if !folderOff { appState.layoutFeedback.post(Self.groupsChangedRefusal) }
            return end(wait, .refused)
        }
        let groups = Dictionary(uniqueKeysWithValues: wait.ids.compactMap { id in manager.groupSet.group(id: id).map { (id, $0) } })
        let restore = plan(wait.ids, keeping: keeping)
        let from = sections(of: restore.all)
        // Read before the restore drops the dissolved folders' notes and turns them off (#337).
        let source = carrySource(of: manager.groupSet)
        let dissolved = putBack(restore.left, from: from, authorized: authorized, appState: appState)
        dissolveWaits.removeAll { $0 === wait }
        var outcomes: [EditOutcome] = []
        for (index, request) in wait.requests.enumerated() {
            guard let edit = request.edit else {
                outcomes.append(.done([]))
                continue
            }
            // A joined edit is checked again on the groups as they are now: one that would drop a folder still on waits
            // for its own authorization, which it didn't ask.
            if index > 0, !prediction(of: edit, on: manager).ids.isEmpty {
                outcomes.append(.refused)
                continue
            }
            let before = manager.groupSet
            edit(manager)
            settleNotes(from: before, source: source, on: manager, joining: request.joining)
            outcomes.append(.done(dissolved))
        }
        putBackUnjoined(joining, wait.ids, restore.all, from: from, authorized: authorized, appState: appState)
        for id in stolen.sorted(by: { $0.uuidString < $1.uuidString }) where manager.groupSet.group(id: id) == nil {
            let ended = groups[id]
            appState.layoutFeedback.post(Self.noLongerFolder(ended.map(folderName) ?? String(localized: "Folder")).naming(groupOf: ended?.memberIdentifiers ?? []))
        }
        for (request, outcome) in zip(wait.requests, outcomes) {
            request.completion(outcome)
        }
    }

    /// Each planned key's section before the restore.
    private func sections(of moves: [UUID: [String: MenuBarSectionName]]) -> [String: MenuBarSectionName] {
        let live = liveByKey()
        return Dictionary(moves.values.flatMap(\.keys).map { ($0, sectionNow($0, live: live)) }) { first, _ in first }
    }

    /// Writes the members left behind back, drops each folder's settled notes and turns it off. Returns what each
    /// folder's undo needs.
    private func putBack(
        _ left: [UUID: [String: MenuBarSectionName]],
        from: [String: MenuBarSectionName],
        authorized: Set<String>,
        appState: AppState
    ) -> [DissolvedFolder] {
        var writable: [String: MenuBarSectionName] = [:]
        for moves in left.values {
            for (key, target) in moves {
                if authorized.contains(key) {
                    writable[key] = target
                } else {
                    diagLog.notice("A folder member that wasn't authorized stays where it is")
                }
            }
        }
        write(writable, appState: appState)
        if !writable.isEmpty { refreshCache(appState) }
        let live = liveByKey()
        var dissolved: [DissolvedFolder] = []
        for (id, moves) in left.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let notes = priorSections.entry(for: id)
            var moved: [String: Move] = [:]
            for (key, target) in moves where writable[key] != nil && sectionNow(key, live: live) == target {
                moved[key] = from[key].map { Move(from: $0, to: target) }
            }
            dissolved.append(DissolvedFolder(id: id, notes: notes, style: style(for: id), moved: moved))
            if let notes {
                priorSections.drop(FolderPriorSections.settled(entry: notes, moves: moves, now: { self.sectionNow($0, live: live) }), in: id)
                savePriorSections()
            }
            markFolder(id, false)
        }
        return dissolved
    }

    /// A kept member whose join didn't happen, still in one of the dissolved groups or in none, goes back by the same
    /// rule as the members left behind.
    private func putBackUnjoined(
        _ joining: Set<String>,
        _ ids: Set<UUID>,
        _ all: [UUID: [String: MenuBarSectionName]],
        from: [String: MenuBarSectionName],
        authorized: Set<String>,
        appState: AppState
    ) {
        guard !joining.isEmpty else { return }
        let groups = appState.itemGroupManager.groupSet
        var moves: [String: MenuBarSectionName] = [:]
        for key in joining where authorized.contains(key) {
            if let holder = groups.group(containing: key)?.id, !ids.contains(holder) { continue }
            if let target = all.values.lazy.compactMap({ $0[key] }).first, from[key] != target {
                moves[key] = target
            }
        }
        guard !moves.isEmpty else { return }
        diagLog.notice("Put back \(moves.count) folder member(s) whose join didn't happen")
        write(moves, appState: appState)
        refreshCache(appState)
    }

    // MARK: What the user sees

    func refuseForSwap(_ ids: Set<UUID>, folderOff: Bool) {
        guard let appState else { return }
        if folderOff {
            _ = refusesDuringSwap(appState)
            return
        }
        let groups = appState.itemGroupManager.groupSet
        appState.layoutFeedback.post(swapRefusal(for: ids.compactMap { groups.group(id: $0) }))
    }

    /// An edit that would dissolve a folder, refused during a swap: a member's section then says nothing about where the
    /// folder put it.
    static func swapRefusal(names: [String]) -> LayoutBarFeedbackCenter.Refusal {
        let title = if names.count == 1, let name = names.first {
            String(
                localized: "“\(name)” is a folder, so its group can’t change while items are swapped",
                comment: "Title shown when an edit that would end a folder's group is refused during a swap"
            )
        } else {
            String(
                localized: "Some folders can’t change while items are swapped",
                comment: "Title shown when an edit that would end several folders' groups is refused during a swap"
            )
        }
        return LayoutBarFeedbackCenter.Refusal(
            title: title,
            message: String(
                localized: "Swap back first; nothing was changed.",
                comment: "Explanation shown when an edit that would end a folder's group is refused during a swap"
            )
        )
    }

    /// The groups changed while the authorization was asked, so the restore worked out for them no longer fits.
    static var groupsChangedRefusal: LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(
                localized: "The groups changed while \(Constants.displayName) was asking",
                comment: "Title shown when a group edit that ends a folder is dropped because the groups changed during Touch ID"
            ),
            message: String(
                localized: "Nothing was changed; try again.",
                comment: "Explanation shown when a group edit that ends a folder is dropped because the groups changed during Touch ID"
            )
        )
    }

    /// An edit took a member out of a folder the user didn't act on, which then had too few members to stay a group.
    static func noLongerFolder(_ name: String) -> LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(
                localized: "“\(name)” is no longer a folder",
                comment: "Title shown when an edit took a member out of a folder and the folder ended"
            ),
            message: String(
                localized: "Its items went back where they were.",
                comment: "Explanation shown when an edit took a member out of a folder and the folder ended"
            ),
            announcesUrgently: false
        )
    }
}
