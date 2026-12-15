//
//  MenuBarItemPresserProvider.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// The press ladder that opens an item's menu without synthetic HID input.
nonisolated enum MenuBarItemPresserProvider {
    private static let defaultPresser: any MenuBarItemPressing = AXItemPresser()
    #if DEBUG
        @TaskLocal static var testOverride: (any MenuBarItemPressing)?
    #endif

    static var current: any MenuBarItemPressing {
        #if DEBUG
            testOverride ?? defaultPresser
        #else
            defaultPresser
        #endif
    }
}
