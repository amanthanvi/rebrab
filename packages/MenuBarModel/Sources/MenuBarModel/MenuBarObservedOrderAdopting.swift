//
//  MenuBarObservedOrderAdopting.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// A section controller that takes the order the bar was seen in as its own
/// per-section order, normalizing it as it sees fit.
///
/// Optional: a controller without it leaves the app to keep the observed
/// order itself.
@MainActor
public protocol MenuBarObservedOrderAdopting: MenuBarSectionControlling {
    /// Takes the observed per-section order, reporting whether its own order changed.
    @discardableResult
    func adoptObservedOrder(_ observed: [MenuBarSectionName: [String]]) -> Bool
}
