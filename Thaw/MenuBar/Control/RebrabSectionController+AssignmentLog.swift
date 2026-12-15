//
//  RebrabSectionController+AssignmentLog.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

nonisolated extension StaticString {
    /// The source file a call came from, for a log line: a name in this app's own source, never user data.
    var logToken: String {
        "\(self)"
    }
}

/// What a commit that changes an assignment says in the log (#520), so a section change that was undone seconds later shows who
/// undid it. Counts and the calling file only: no item names or identifiers (#420).
extension RebrabSectionController {
    /// One commit's effect on assignments, by count.
    struct AssignmentChange: Equatable {
        var toVisible = 0
        var toHidden = 0
        var toAlwaysHidden = 0
        var removed = 0
        var explicit = false
        var editActive = false
        var file = ""
    }

    /// Whether a commit from `before` to `after` changed any item's assignment: moved it, assigned it or removed it.
    nonisolated static func changesAssignment(from before: SectionLayoutRecord, to after: SectionLayoutRecord) -> Bool {
        before.assignment != after.assignment
    }

    /// The line for a change.
    nonisolated static func assignmentLogSummary(_ change: AssignmentChange) -> String {
        "assignments changed: \(change.toVisible) to Visible, \(change.toHidden) to Hidden, \(change.toAlwaysHidden) to Always Hidden, "
            + "\(change.removed) removed; explicit \(change.explicit ? "yes" : "no"), edit active \(change.editActive ? "yes" : "no"), from \(change.file)"
    }

    /// The counts of what a commit from `before` to the record now did, or nil when it changed no assignment.
    func assignmentChange(from before: SectionLayoutRecord, explicit: Bool, file: StaticString) -> AssignmentChange? {
        guard Self.changesAssignment(from: before, to: record) else { return nil }
        var change = AssignmentChange(explicit: explicit, editActive: ExplicitLayoutEdit.isActive, file: file.logToken)
        for (key, section) in record.assignment where before.assignment[key] != section {
            switch section {
            case .visible: change.toVisible += 1
            case .hidden: change.toHidden += 1
            case .alwaysHidden: change.toAlwaysHidden += 1
            }
        }
        change.removed = before.assignment.keys.filter { record.assignment[$0] == nil }.count
        return change
    }

    /// The one place a change is said: the log, or the test's sink in its place.
    func noteAssignmentChanges(from before: SectionLayoutRecord, explicit: Bool, file: StaticString) {
        guard let change = assignmentChange(from: before, explicit: explicit, file: file) else { return }
        if let assignmentChangeSink {
            assignmentChangeSink(change)
        } else {
            diagLog.info(Self.assignmentLogSummary(change))
        }
    }
}
