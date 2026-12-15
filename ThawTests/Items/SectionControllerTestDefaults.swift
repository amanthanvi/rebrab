//
//  SectionControllerTestDefaults.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import MenuBarModel

/// The section-controller requirements the order and capture test doubles never
/// exercise, answered the way the inert controller answers them.
extension MenuBarSectionControlling {
    var revealedSectionChanges: AnyPublisher<MenuBarSectionName?, Never> {
        Empty(completeImmediately: false).eraseToAnyPublisher()
    }

    var layoutChanges: AnyPublisher<Void, Never> {
        Empty(completeImmediately: false).eraseToAnyPublisher()
    }

    func assignGroup(_: [MenuBarItem], to _: MenuBarSectionName, atomically _: Bool) -> MenuBarGroupMoveRefusal? {
        .hidingUnavailable
    }

    var appsHiddenBySystemSwitch: Set<String> {
        []
    }

    var appsWithoutSystemSwitch: Set<String> {
        []
    }

    var appsChangedInSystemSettings: Set<String> {
        []
    }

    func fileAccessDidChange() {}
}
