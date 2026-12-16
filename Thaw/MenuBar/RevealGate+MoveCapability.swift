//
//  RevealGate+MoveCapability.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The authorized move the current task runs (MB-SEC-056, wringer 01#10). Task-local, so the seat and commit a move
/// awaits inherit it, and nothing else does: `ExplicitLayoutEdit.automaticTask` strips it and `Task.detached` drops it.
nonisolated enum MoveCapabilityScope {
    @TaskLocal static var activeID: UUID?

    #if DEBUG
    /// Tests can hold one of two moves sharing a prompt before the gate rechecks its answer.
    @TaskLocal static var afterPromptForTesting: (@MainActor @Sendable () async -> Void)?
    #endif

    /// The capabilities of the moves running now, by id, each bound to the gate that gave it (its `gateID`). One is here
    /// only while its move runs, so a task that outlives the move holds an id that no longer resolves.
    @MainActor static var live: [UUID: RevealGate.MoveCapability] = [:]
}

/// A move out of a locked section asks once and runs under a capability for exactly that move (MB-SEC-056, wringer
/// 01#10). Unlike a section grant it unlocks nothing: lists, reveals, presses and swaps never read it, and the
/// controller's commit (`allowsMove`) accepts it only for its own keys, the locked sections they leave and the sections
/// they go to.
extension RevealGate {
    /// One authenticated move. It ends when the operation it wraps returns, at a hard relock (a new security generation),
    /// when a lock is turned on (a new epoch), when its task is cancelled, and at its deadline, which is read each time,
    /// so no timer is needed.
    struct MoveCapability: Equatable {
        let id: UUID
        let gateID: ObjectIdentifier
        /// The locked sections each key left from when it was asked, by record key: the requested items, their stranded
        /// assignments and, when carried, their apps' absent items. A key found behind another lock is refused.
        let expectedSourceSections: [String: Set<MenuBarSectionName>]
        /// Where each of those keys may go. A key with none here isn't the move's.
        let permittedDestinations: [String: Set<MenuBarSectionName>]
        let epoch: Int
        let securityGeneration: Int
        let deadline: ContinuousClock.Instant

        func authorizes(_ key: String, leaving sources: Set<MenuBarSectionName>, to section: MenuBarSectionName) -> Bool {
            permittedDestinations[key]?.contains(section) == true && sources.isSubset(of: expectedSourceSections[key] ?? [])
        }
    }

    /// The locked sections moving key to section takes it out of now: the sections that put it behind the lock (its own,
    /// or its app's when it has none, as for lists) that a lock is on for, other than section. locked is the global set
    /// unless given.
    func lockedSources(of key: String, movingTo section: MenuBarSectionName, locked given: Set<MenuBarSectionName>? = nil) -> Set<MenuBarSectionName> {
        let locked = given ?? lockedSections
        guard !locked.isEmpty, let assignment = layoutAssignment else { return [] }
        return RevealLockOwners.lockSections(of: SectionLayoutRecord.key(key), in: assignment).filter { $0 != section && locked.contains($0) }
    }

    /// Inside the commit: whether assigning keys to section takes none of them out of a section behind a lock now, unless
    /// the move this task runs holds a live capability for exactly that key, source and destination. The commit refuses
    /// otherwise, whatever asked. Locked is as the Layout host the edit came from sees it (`RevealLockPresentationScope`,
    /// 06#8): its own current Unlock counts, read here, so one that closed or ran out meanwhile counts for nothing.
    func allowsMove(_ keys: [String], to section: MenuBarSectionName) -> Bool {
        let locked = lockedSections(for: RevealLockPresentationScope.activeID)
        guard !locked.isEmpty else { return true }
        let capability = activeMoveCapability()
        return keys.allSatisfy { identifier in
            let sources = lockedSources(of: identifier, movingTo: section, locked: locked)
            guard !sources.isEmpty else { return true }
            return capability?.authorizes(SectionLayoutRecord.key(identifier), leaving: sources, to: section) == true
        }
    }

    /// The capability the running task holds, while it's still good on this gate. Nil outside an authorized move, and in
    /// a cancelled task.
    func activeMoveCapability() -> MoveCapability? {
        guard !Task.isCancelled,
              let id = MoveCapabilityScope.activeID,
              let capability = MoveCapabilityScope.live[id],
              capability.gateID == ObjectIdentifier(self),
              capability.epoch == settings.epoch,
              capability.securityGeneration == securityGeneration,
              clocks.uptime() < capability.deadline
        else { return nil }
        return capability
    }

    /// What moving targets takes along, each to where its key goes: the stranded assignments the controller moves with it
    /// and, when carried (Native hiding by default), the same apps' items that aren't on the bar.
    func expandedMoveTargets(
        _ targets: [String: Set<MenuBarSectionName>],
        carriesAbsentSiblings: Bool? = nil
    ) -> [String: Set<MenuBarSectionName>] {
        let carries = carriesAbsentSiblings ?? (menuBarManager?.nativeAppHidingExperiment.isActive == true)
        if let controller = menuBarManager?.sectionController as? RebrabSectionController {
            return controller.expandedMoveTargets(targets, carryingAbsentSiblings: carries)
        }
        var expanded: [String: Set<MenuBarSectionName>] = [:]
        for (identifier, sections) in targets {
            expanded[SectionLayoutRecord.key(identifier), default: []].formUnion(sections)
        }
        return expanded
    }

    /// Whether running expanded needs an answer first: some key would leave a locked section with nothing covering it.
    func needsMoveAuthorization(_ expanded: [String: Set<MenuBarSectionName>]) -> Bool {
        expanded.contains { key, sections in sections.contains { !allowsMove([key], to: $0) } }
    }

    /// Whether `withMoveAuthorization(moving:)` would ask before moving targets, read now.
    func needsMoveAuthorization(moving targets: [String: MenuBarSectionName]) -> Bool {
        needsMoveAuthorization(expandedMoveTargets(targets.mapValues { [$0] }))
    }

    /// Runs body under one authorization for moving targets (their stranded keys and absent siblings included): at once
    /// when nothing they take is locked or the running move already covers it, else after one dialog, under a capability
    /// for exactly those moves that ends when body returns. Writes no section grant. Nil, with body not run, when the
    /// dialog is cancelled or refused, or a relock, a new lock or Zen's start comes while it's up.
    func withMoveAuthorization<T>(
        moving targets: [String: MenuBarSectionName],
        carriesAbsentSiblings: Bool? = nil,
        _ body: @MainActor () async -> T
    ) async -> T? {
        await withMoveAuthorization(movingAny: targets.mapValues { [$0] }, carriesAbsentSiblings: carriesAbsentSiblings, body)
    }

    /// Whether the saved layout is held (#474): no move may commit, so none is asked about.
    var layoutIsHeld: Bool {
        menuBarManager?.layoutHold != nil
    }

    /// As `withMoveAuthorization(moving:carriesAbsentSiblings:_:)`, for keys that may go to more than one section (a
    /// folder's restore, which can put a member back by either of two rules). Nil, before any dialog, while the saved
    /// layout is held (#474): its callers say why themselves.
    func withMoveAuthorization<T>(
        movingAny targets: [String: Set<MenuBarSectionName>],
        carriesAbsentSiblings: Bool? = nil,
        _ body: @MainActor () async -> T
    ) async -> T? {
        guard !layoutIsHeld else { return nil }
        let expanded = expandedMoveTargets(targets, carriesAbsentSiblings: carriesAbsentSiblings)
        guard needsMoveAuthorization(expanded) else { return await body() }
        guard let capability = await askForMoveCapability(expanded) else { return nil }
        MoveCapabilityScope.live[capability.id] = capability
        defer { MoveCapabilityScope.live[capability.id] = nil }
        return await MoveCapabilityScope.$activeID.withValue(capability.id) { await body() }
    }

    /// For a move that commits synchronously (Move All's grant, Folder's restores): runs it at once when it needs no
    /// answer, else asks and runs it under its capability once granted. refused runs instead when it isn't, so a change
    /// waiting on it can be dropped (#300).
    func authorizingMove(
        moving targets: [String: MenuBarSectionName],
        carriesAbsentSiblings: Bool? = nil,
        refused: (@MainActor () -> Void)? = nil,
        _ move: @escaping @MainActor () -> Void
    ) {
        authorizingMove(movingAny: targets.mapValues { [$0] }, carriesAbsentSiblings: carriesAbsentSiblings, refused: refused, move)
    }

    /// As `authorizingMove(moving:carriesAbsentSiblings:refused:_:)`, for keys that may go to more than one section.
    func authorizingMove(
        movingAny targets: [String: Set<MenuBarSectionName>],
        carriesAbsentSiblings: Bool? = nil,
        refused: (@MainActor () -> Void)? = nil,
        _ move: @escaping @MainActor () -> Void
    ) {
        guard !layoutIsHeld else { return refused?() ?? () }
        guard needsMoveAuthorization(expandedMoveTargets(targets, carriesAbsentSiblings: carriesAbsentSiblings)) else { return move() }
        Task {
            if await withMoveAuthorization(movingAny: targets, carriesAbsentSiblings: carriesAbsentSiblings, { move() }) == nil {
                refused?()
            }
        }
    }

    // MARK: ⌘-drag adoption

    /// What a ⌘-drag's grab had unlocked: each section's live global grant (a presentation's lives apart), and its deadline,
    /// in the epoch and security generation of the grab. The drag could only take an item out of a locked section that
    /// the bar showed, so this is the proof that the move behind its later adoption was the user's own (MB-SEC-056).
    struct DragUnlockProof: Equatable {
        let gateID: ObjectIdentifier
        let epoch: Int
        let securityGeneration: Int
        let grantDeadlines: [MenuBarSectionName: ContinuousClock.Instant]
    }

    /// The proof for a grab now; nil when no lock is on or nothing is unlocked by a live global grant.
    func dragUnlockProof() -> DragUnlockProof? {
        let unlocked = sectionGrants.filter { settings.locks($0.key) && isCurrent($0.value) }
        guard !unlocked.isEmpty else { return nil }
        return DragUnlockProof(
            gateID: ObjectIdentifier(self),
            epoch: settings.epoch,
            securityGeneration: securityGeneration,
            grantDeadlines: unlocked.mapValues(\.deadline)
        )
    }

    /// Runs a ⌘-drag's adoption under a capability for the grabbed items whose own grab proves their way out: for each
    /// key, and each key its move strands (alone, and with the other grabs going to the same section), only where the
    /// proof is this gate's, in this epoch and security generation, and had a grant for every locked section the key
    /// leaves whose deadline hasn't passed. A benign rehide since then doesn't end it; a hard relock, a new lock or the
    /// deadline does. Anything the proofs don't cover gets nothing, so the commit refuses it.
    func withDragAdoptionCapability<T>(
        _ grabs: [(identifier: String, section: MenuBarSectionName, proof: DragUnlockProof)],
        _ body: () -> T
    ) -> T {
        let now = clocks.uptime()
        let valid = grabs.filter {
            $0.proof.gateID == ObjectIdentifier(self) && $0.proof.epoch == settings.epoch && $0.proof.securityGeneration == securityGeneration
        }
        let controller = menuBarManager?.sectionController as? RebrabSectionController
        var sources: [String: Set<MenuBarSectionName>] = [:], destinations: [String: Set<MenuBarSectionName>] = [:]
        var deadline: ContinuousClock.Instant?
        func cover(_ key: String, to section: MenuBarSectionName, by proofs: [DragUnlockProof]) {
            let leaving = lockedSources(of: key, movingTo: section)
            let ends = proofs.flatMap { proof in leaving.map { proof.grantDeadlines[$0] } }
            guard !leaving.isEmpty, !proofs.isEmpty, ends.allSatisfy({ $0.map { now < $0 } == true }), let end = ends.compactMap({ $0 }).min() else { return }
            sources[SectionLayoutRecord.key(key), default: []].formUnion(leaving)
            destinations[SectionLayoutRecord.key(key), default: []].insert(section)
            deadline = min(deadline ?? end, end)
        }
        for grab in valid {
            for key in [grab.identifier] + (controller?.stranded(movingWith: [grab.identifier], to: grab.section) ?? []) {
                cover(key, to: grab.section, by: [grab.proof])
            }
        }
        for (section, group) in Dictionary(grouping: valid, by: \.section) {
            let identifiers = group.map(\.identifier)
            for key in controller?.stranded(movingWith: identifiers, to: section) ?? [] where sources[SectionLayoutRecord.key(key)] == nil {
                cover(key, to: section, by: group.map(\.proof))
            }
        }
        guard let deadline, !sources.isEmpty else { return body() }
        let capability = MoveCapability(
            id: UUID(),
            gateID: ObjectIdentifier(self),
            expectedSourceSections: sources,
            permittedDestinations: destinations,
            epoch: settings.epoch,
            securityGeneration: securityGeneration,
            deadline: deadline
        )
        MoveCapabilityScope.live[capability.id] = capability
        defer { MoveCapabilityScope.live[capability.id] = nil }
        return MoveCapabilityScope.$activeID.withValue(capability.id) { body() }
    }

    /// The dialog for a move, bound to what it was asked about: the locked sections each key leaves now, read before it
    /// goes up. An answer after a relock, a lock turned on or Zen's start grants nothing.
    private func askForMoveCapability(_ expanded: [String: Set<MenuBarSectionName>]) async -> MoveCapability? {
        let generation = securityGeneration, epoch = settings.epoch, zen = zenStarts
        var sources: [String: Set<MenuBarSectionName>] = [:]
        for (key, sections) in expanded {
            sources[key] = sections.reduce(into: Set<MenuBarSectionName>()) { $0.formUnion(lockedSources(of: key, movingTo: $1)) }
        }
        let result = await authorizeResult(.reveal)
        #if DEBUG
        if let pause = MoveCapabilityScope.afterPromptForTesting { await pause() }
        #endif
        guard result.outcome == .granted, securityGeneration == generation, settings.epoch == epoch, zenStarts == zen else { return nil }
        return MoveCapability(
            id: UUID(),
            gateID: ObjectIdentifier(self),
            expectedSourceSections: sources,
            permittedDestinations: expanded,
            epoch: epoch,
            securityGeneration: generation,
            deadline: (result.authenticatedAt ?? clocks.uptime()) + Self.longestUnlock
        )
    }
}
