//
//  ExplicitLayoutEdit.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Marks the task tree carrying out an edit the user made in Layout: a drop, a keyboard move, or a sort.
/// Task-local, so an automatic pass running at the same time never sees it and Manual still stops that pass.
nonisolated enum ExplicitLayoutEdit {
    /// Task { } inherits this; Task.detached does not.
    @TaskLocal static var isActive = false

    /// Runs a synchronous UI handler as an explicit edit; the tasks it starts inherit the mark.
    static func perform<Result>(_ edit: () throws -> Result) rethrows -> Result {
        try SpacerOrderProtection.$current.withValue(SpacerOrderProtection.current ?? SpacerOrderProtection()) {
            try $isActive.withValue(true, operation: edit)
        }
    }

    static func perform<Result>(_ edit: () async throws -> Result) async rethrows -> Result {
        try await SpacerOrderProtection.$current.withValue(SpacerOrderProtection.current ?? SpacerOrderProtection()) {
            try await $isActive.withValue(true, operation: edit)
        }
    }

    /// Runs body without the mark, for code that schedules automatic work: a Task it starts inherits the
    /// mark, so an apply, repair or settle pass scheduled during an edit would otherwise run as that edit
    /// and write the user's items (OrderWriteOrigin lets an explicit edit write any key).
    static func outside<Result>(_ body: () throws -> Result) rethrows -> Result {
        try SpacerOrderProtection.$current.withValue(nil) { try $isActive.withValue(false, operation: body) }
    }

    static func outside<Result>(_ body: () async throws -> Result) async rethrows -> Result {
        try await SpacerOrderProtection.$current.withValue(nil) { try await $isActive.withValue(false, operation: body) }
    }

    /// Starts automatic work (an apply, repair, settle, reveal or rehide pass) without the mark, wherever it
    /// was scheduled from.
    @MainActor
    @discardableResult
    static func automaticTask(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        // Nor drift correction's write scope (DriftCorrectionScope), a swap's landing's (SwapWriteScope), Organize's
        // (OrganizeWriteScope), an apply's ledger (LayoutApplyReport), an authorized move's capability
        // (MoveCapabilityScope, MB-SEC-056) or a Layout host's (RevealLockPresentationScope, 06#8), which a spawned Task
        // would otherwise carry, nor a move's collector of the keys it writes (MoveWrites), which the apply's writes aren't.
        outside {
            DriftCorrectionScope.$current.withValue(nil) {
                SwapWriteScope.outside {
                    OrganizeWriteScope.outside {
                        LayoutApplyReport.$current.withValue(nil) {
                            SwapLandingReport.$current.withValue(nil) {
                                MoveCapabilityScope.$activeID.withValue(nil) {
                                    RevealLockPresentationScope.$activeID.withValue(nil) {
                                        MoveWrites.$current.withValue(nil) { Task { @MainActor in await work() } }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Starts the work of an edit the user asked for from a menu or a button, where there is no drop to wrap.
    /// Without the mark, Manual refuses the move as if Thaw had decided on it.
    @MainActor
    @discardableResult
    static func task(_ edit: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        perform { Task { @MainActor in await edit() } }
    }

    /// Whether Manual arrangement refuses a single move: everything but an explicit edit.
    static func manualArrangementForbidsMoves(
        arrangementIsManual: Bool,
        isExplicitLayoutEdit: Bool
    ) -> Bool {
        arrangementIsManual && !isExplicitLayoutEdit
    }

    /// The section-order form. The reason must agree, so a restore that runs inside an edit's task is still refused.
    static func manualArrangementForbids(
        arrangementIsManual: Bool,
        isExplicitLayoutEdit: Bool,
        reason: LayoutChangeReason
    ) -> Bool {
        arrangementIsManual && !(isExplicitLayoutEdit && reason.permitsMoveInManualArrangement)
    }
}
