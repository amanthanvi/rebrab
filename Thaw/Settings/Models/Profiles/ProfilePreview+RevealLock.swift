//
//  ProfilePreview+RevealLock.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The profile preview names no item in a section behind the reveal lock (MB-SEC-056): such an item keeps its place,
/// counted, without its name or icon. Applying the profile is untouched.
extension ProfileLayoutDiff {
    @MainActor func screened(_ isScreened: @MainActor (String) -> Bool) -> ProfileLayoutDiff {
        var diff = self
        diff.moves = moves.enumerated().map { index, move in
            guard isScreened(move.item.id) else { return move }
            return Move(item: .locked(index), from: move.from, to: move.to)
        }
        return diff
    }
}

extension ProfileLayoutDiff.Item {
    /// A stand-in with no name, bundle or icon to show.
    static func locked(_ index: Int) -> Self {
        Self(id: "rebrab.locked:\(index)", bundleID: "", title: String(localized: "An item in a locked section"))
    }
}

extension ProfilePreviewModel.Section {
    @MainActor func screened(_ isScreened: @MainActor (String) -> Bool) -> Self {
        Self(key: key, items: items.enumerated().map { index, item in
            isScreened(item.id) ? ProfilePreviewModel.Item(id: "rebrab.locked:\(key):\(index)", bundleID: "", title: String(localized: "An item in a locked section")) : item
        })
    }
}
