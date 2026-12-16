//
//  RebrabSectionController+Assigning.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Section changes: one item, a group, an order. Each asks the reveal lock (`allowsMove`) about every key it would
/// move, stranded keys included, before anything else it does, so a move the lock refuses leaves no assignment, no
/// Per-app request, no retained snapshot and no commit (MB-SEC-056, wringer 01#7). A commit bumps its sections' edit
/// revisions, and a moved revision drops the concealed write Organize queued for that section.
extension RebrabSectionController {
    /// Assigns an item, with the assignments it strands. Returns whether the record holds it in section after the call:
    /// false when the reveal lock or the held layout refused it.
    @discardableResult
    func setSection(_ section: MenuBarSectionName, identifier: String) -> Bool {
        // While held, before the hide request and the commit, which would refuse (#474).
        guard !isLayoutHeld else { _ = refuseHeldCommit(); return false }
        let moving = [identifier] + stranded(movingWith: [identifier], to: section)
        guard context?.allowsMove(moving, to: section) ?? true else { return false }
        noteHiddenAssignment(moving, to: section)
        let drawn = ExplicitLayoutEdit.isActive ? drawnOrder() : []
        commit(reapply: true, explicit: true, spacerOrigin: .layout) { $0.setSection(section, identifiers: moving, drawn: drawn) }
        guard authoredSection(for: identifier) == section else { return false }
        MoveWrites.current?.note(moving)
        return true
    }

    /// As `setSection(_:identifier:)`, keeping the item's snapshot once the move is allowed.
    @discardableResult
    func setSection(_ section: MenuBarSectionName, item: MenuBarItem) -> Bool {
        let identifier = item.uniqueIdentifier
        // While held, before the snapshot is kept (#474).
        guard !isLayoutHeld else { _ = refuseHeldCommit(); return false }
        guard context?.allowsMove([identifier] + stranded(movingWith: [identifier], to: section), to: section) ?? true else { return false }
        retain([item])
        return setSection(section, identifier: identifier)
    }

    /// Records section's order. An order moves no item assigned elsewhere (SectionLayoutRecord.setOrder), but assigns
    /// one never assigned to section, so the lock checks only those: one it refuses stays unassigned and out of this
    /// order, and the rest of the order still lands. Refusing the whole order for it would drop the placement of an item
    /// an authorized move just put here, and every Sort of the section, while that app has an item behind a lock.
    func setSectionOrder(_ identifiers: [String], for section: MenuBarSectionName) {
        let held = Set(identifiers.filter { identifier in
            record.assignedSection(of: identifier) == nil && !(context?.allowsMove([identifier], to: section) ?? true)
        }.map(SectionLayoutRecord.key))
        let listed = held.isEmpty ? identifiers : identifiers.filter { !held.contains(SectionLayoutRecord.key($0)) }
        commit(reapply: true, explicit: true, spacerOrigin: .layout) { $0.setOrder(listed, for: section) }
    }

    /// Assigns a group's items. Atomically, one item that can't go refuses them all, and so does the reveal lock
    /// (`.lockedSection`), checked over every key the move takes. Otherwise each item goes with its own stranded keys, one
    /// the lock keeps is skipped as one hiding can't take is, and the lock refuses only when it keeps every item. While
    /// the saved layout is held nothing is assigned (`.layoutUnreadable`, #474).
    @discardableResult
    func assignGroup(_ items: [MenuBarItem], to section: MenuBarSectionName, atomically: Bool) -> MenuBarGroupMoveRefusal? {
        guard !items.isEmpty else { return .unresolvedMembers(missingCount: 0) }
        guard !isLayoutHeld else { return .layoutUnreadable }
        if section != .visible, !isHidingAvailable { return .hidingUnavailable }
        let backend = MenuBarBackendProvider.current
        let refused = items.filter { !backend.canAssign($0, to: section, experimentalSystemItemHiding: false) }
        if let first = refused.first {
            if backend.isProtectedAssignmentItem(first, experimentalSystemItemHiding: false) {
                if atomically { return .protectedMember(item: first) }
            } else if atomically {
                return first.sectionManagementPolicy.isForcedVisible ? .notHideable(item: first) : .hidingUnsupported(item: first)
            }
        }
        var movable = items.filter { item in !refused.contains { $0.tag == item.tag } }
        if !allowsMoving(movable, to: section) {
            guard !atomically else { return .lockedSection }
            movable = movable.filter { allowsMoving([$0], to: section) }
            // Together they can strand keys none strands alone (SectionLayoutRecord.strandedKeys): asked again.
            guard !movable.isEmpty, allowsMoving(movable, to: section) else { return .lockedSection }
        }
        let moving = movable.map(\.uniqueIdentifier) + stranded(movingWith: movable.map(\.uniqueIdentifier), to: section)
        noteHiddenAssignment(moving, to: section)
        retain(movable)
        let drawn = ExplicitLayoutEdit.isActive ? drawnOrder() : []
        commit(reapply: true, explicit: true, spacerOrigin: .layout) { $0.setSection(section, identifiers: moving, drawn: drawn) }
        MoveWrites.current?.note(moving)
        return nil
    }

    /// What moving targets takes along, as record keys each going where its target goes: the assignments the move strands
    /// and, when carrying, the same apps' items that aren't on the bar (AbsentAppSiblings), so one authorization covers
    /// every key the commits will ask about.
    func expandedMoveTargets(
        _ targets: [String: Set<MenuBarSectionName>],
        carryingAbsentSiblings: Bool
    ) -> [String: Set<MenuBarSectionName>] {
        let live = context?.liveItems ?? []
        var bySection: [MenuBarSectionName: [String]] = [:]
        for (identifier, sections) in targets {
            for section in sections { bySection[section, default: []].append(identifier) }
        }
        var expanded: [String: Set<MenuBarSectionName>] = [:]
        for (section, identifiers) in bySection {
            var keys = identifiers + stranded(movingWith: identifiers, to: section)
            if carryingAbsentSiblings {
                let wanted = Set(identifiers.map(SectionLayoutRecord.key))
                keys += AbsentAppSiblings.identifiers(
                    following: live.filter { wanted.contains(SectionLayoutRecord.key($0.uniqueIdentifier)) },
                    to: section,
                    candidates: Array(sectionAssignment.keys) + sectionItemOrder.values.joined(),
                    sectionOf: { self.section(for: $0) },
                    liveIdentifiers: Set(live.map(\.uniqueIdentifier))
                )
            }
            for key in keys {
                expanded[SectionLayoutRecord.key(key), default: []].insert(section)
            }
        }
        return expanded
    }

    private func allowsMoving(_ items: [MenuBarItem], to section: MenuBarSectionName) -> Bool {
        let identifiers = items.map(\.uniqueIdentifier)
        return context?.allowsMove(identifiers + stranded(movingWith: identifiers, to: section), to: section) ?? true
    }

    /// An item put in a concealed section is a request to hide its app, which
    /// overrides Per-app leaving it alone after a System Settings change.
    private func noteHiddenAssignment(_ identifiers: [String], to section: MenuBarSectionName) {
        guard section != .visible else { return }
        let owners = Set(identifiers.compactMap { MenuBarItemTag.persistentIdentifierParts($0)?.namespace }).subtracting(ownBundleIDs)
        if !owners.isEmpty { hider.userWantsHidden(owners) }
        (hider as? MenuBarMechanism)?.appleItemsLeftAlone.subtract(identifiers.compactMap(AppleMenuItems.identify))
    }
}
