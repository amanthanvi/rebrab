//
//  DrawnItemNumbering.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControlCore

extension [DrawnItem] {
    /// The items with their places as child indexes, as a bar read lists them.
    func numbered() -> [DrawnItem] {
        enumerated().map { index, item in
            var item = item
            item.childIndex = index
            return item
        }
    }
}
