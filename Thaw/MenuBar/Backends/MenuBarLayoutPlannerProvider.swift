//
//  MenuBarLayoutPlannerProvider.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// The move planner the layout and reconcile paths use.
///
/// Callers state the capability they need instead of naming the engine, and
/// the concrete type stays in one file rather than in eight.
nonisolated enum MenuBarLayoutPlannerProvider {
    static let current: any MenuBarLayoutPlanning = RebrabLayoutPlanner()
}
