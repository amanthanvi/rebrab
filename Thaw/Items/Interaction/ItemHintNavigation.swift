//
//  ItemHintNavigation.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// How the item hints are walked with the arrow keys instead of a letter: Left and Right move a
/// focus across the items in menu bar order, Home and End jump to the ends, and Return or Space opens
/// the focused item. This is the keyboard-only way along the real menu bar (QS-017).
nonisolated enum ItemHintNavigation {
    /// A step along the row of hints.
    enum Move: Equatable {
        case previous
        case next
        case first
        case last
    }

    /// What a key does to the hints.
    enum Key: Equatable {
        case move(Move)
        /// Opens the focused item, if there is one.
        case open
    }

    /// The key codes the hints read besides letters, from the keyboard layout-independent virtual codes.
    private enum KeyCode {
        static let returnKey: UInt16 = 36
        static let keypadEnter: UInt16 = 76
        static let space: UInt16 = 49
        static let leftArrow: UInt16 = 123
        static let rightArrow: UInt16 = 124
        static let home: UInt16 = 115
        static let end: UInt16 = 119
    }

    /// The meaning of a key press, or nil when it is none of the navigation keys.
    static func key(forKeyCode code: UInt16) -> Key? {
        switch code {
        case KeyCode.leftArrow: .move(.previous)
        case KeyCode.rightArrow: .move(.next)
        case KeyCode.home: .move(.first)
        case KeyCode.end: .move(.last)
        case KeyCode.returnKey, KeyCode.keypadEnter, KeyCode.space: .open
        default: nil
        }
    }

    /// The hint focused after move, from the one focused now (nil before any key). Previous and next
    /// wrap around, so the row is a ring. From nothing, next starts at the leftmost item and previous
    /// at the rightmost. Nil only when there are no hints.
    static func focus(after move: Move, from current: Int?, count: Int) -> Int? {
        guard count > 0 else {
            return nil
        }
        switch move {
        case .first:
            return 0
        case .last:
            return count - 1
        case .next:
            return current.map { ($0 + 1) % count } ?? 0
        case .previous:
            return current.map { ($0 - 1 + count) % count } ?? count - 1
        }
    }

    /// What VoiceOver hears as the focus lands on a hint, such as "Wi-Fi, A, 3 of 12".
    static func announcement(name: String, letter: Character, position: Int, count: Int) -> String {
        String(
            localized: "\(name), \(String(letter).uppercased()), \(position) of \(count)",
            comment: "VoiceOver: a menu bar item hint, its letter and its place along the bar."
        )
    }

    /// The help text read after the hint overlay's name.
    static var help: String {
        String(localized: "Type a letter to open that item. Left and Right Arrow move along the menu bar, Return opens the focused item, Escape closes.")
    }
}
