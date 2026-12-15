//
//  RebrabSectionController+SpacerAssignments.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension RebrabSectionController {
    /// What applying a profile would move against the current record (OverflowOrderPolicy.recordMoved), read
    /// before the profile commits: a profile switch carries it as its edit's moved items.
    func movedByProfile(itemSectionMap: [String: String], itemOrder: [String: [String]], correctingSpacers: Bool = true, input: SpacerAssignmentResolver.Input = .local) -> Set<String> {
        let resolved = previewProfile(itemSectionMap: itemSectionMap, itemOrder: itemOrder, correctingSpacers: correctingSpacers, input: input)
        return resolved.allowedMoves(OverflowOrderPolicy.recordMoved(from: record, to: resolved.record))
    }

    func previewProfile(
        itemSectionMap: [String: String], itemOrder: [String: [String]], correctingSpacers: Bool = true, input: SpacerAssignmentResolver.Input = .local
    ) -> SpacerAssignmentResolver.Result {
        var next = record
        next.applyProfile(sectionMap: itemSectionMap, itemOrder: itemOrder)
        return resolveSpacers(next, origin: correctingSpacers ? .profile(sectionMap: itemSectionMap, input: input) : nil)
    }

    func applyProfileLayout(itemSectionMap: [String: String], itemOrder: [String: [String]]) {
        commitProfileLayout(itemSectionMap: itemSectionMap, itemOrder: itemOrder)
    }

    @discardableResult
    func commitProfileLayout(
        itemSectionMap: [String: String], itemOrder: [String: [String]], correctingSpacers: Bool = true, input: SpacerAssignmentResolver.Input = .local
    ) -> SpacerAssignmentResolver.Result {
        endRoom(because: "a profile or trigger applies its layout")
        let origin: SpacerAssignmentResolver.Origin? = correctingSpacers ? .profile(sectionMap: itemSectionMap, input: input) : nil
        return commit(reapply: true, explicit: true, spacerOrigin: origin) { record in
            let before = record
            record.applyProfile(sectionMap: itemSectionMap, itemOrder: itemOrder)
            return record != before
        }
    }

    func resolveSpacers(_ proposed: SectionLayoutRecord, origin: SpacerAssignmentResolver.Origin?) -> SpacerAssignmentResolver.Result {
        guard let origin else { return .init(record: proposed) }
        let resolver: SpacerAssignmentResolver
        let sectionMap: [String: String]
        switch origin {
        case .layout:
            resolver = SpacerAssignmentResolver.Input.local.resolver
            sectionMap = [:]
        case let .profile(map, input):
            resolver = input.resolver
            sectionMap = map
        }
        var result = resolver.resolve(proposed, sectionMap: sectionMap)
        let current = resolver.resolve(record)
        result.corrected.formUnion(current.corrected)
        result.removed.formUnion(current.removed.subtracting(result.record.assignment.keys))
        if result.changesArrangement(from: record) {
            result.correctedInLiveRecord = current.corrected
        }
        result.onlyCorrectedSpacers = !result.correctedInLiveRecord.isEmpty
            && !result.changesArrangement(from: current.record) && EditScope.moved.isEmpty
        return result
    }
}
