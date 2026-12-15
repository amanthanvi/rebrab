//
//  DesktopIconsPlan.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// How the "hide or show desktop icons" action changes Finder's `CreateDesktop` setting, and how it
/// puts the setting back. Pure, so the backup and the restore are tested without touching Finder.
///
/// Hiding the icons writes `CreateDesktop = false`. The value the key had before the first change (a
/// value of whatever type it was, or no key at all) is kept as it was, and showing the icons restores
/// exactly that.
enum DesktopIconsPlan {
    /// A preference value as it was stored: Finder reads a boolean, a number or a string spelled like one,
    /// and a restore puts back the same type.
    enum Raw: Equatable, Codable, Sendable {
        case bool(Bool)
        /// A whole number, written back as a whole number.
        case integer(Int)
        case number(Double)
        case string(String)

        /// Whether Finder reads it as false: false, 0, or a string that says so.
        var readsAsFalse: Bool {
            switch self {
            case let .bool(value): !value
            case let .integer(value): value == 0
            case let .number(value): value == 0
            case let .string(value): ["false", "no", "0"].contains(value.trimmingCharacters(in: .whitespaces).lowercased())
            }
        }
    }

    /// What the key held before the first change this action made.
    enum Backup: Equatable, Codable, Sendable {
        case absent
        case raw(Raw)
    }

    enum Write: Equatable, Sendable {
        case set(Raw)
        case remove
    }

    struct Step: Equatable, Sendable {
        /// What to write to Finder's setting, or nil when it already is what is asked for.
        var write: Write?
        /// The backup to keep afterwards: nil once the setting is back as it was.
        var backup: Backup?
        /// Whether Finder has to restart for the change to show.
        var restartsFinder: Bool { write != nil }
    }

    /// The icons are hidden when the key reads as false; a missing key or true shows them.
    static func isHidden(current: Raw?) -> Bool {
        current?.readsAsFalse == true
    }

    static func plan(current: Raw?, backup: Backup?, change: UtilityChange) -> Step {
        let hidden = isHidden(current: current)
        let wantsHidden = switch change {
        case .on: true
        case .off: false
        case .toggle: !hidden
        }
        if wantsHidden {
            // Already hidden: nothing to write, and what was there before is still what to restore.
            guard !hidden else { return Step(write: nil, backup: backup) }
            return Step(write: .set(.bool(false)), backup: backup ?? (current.map(Backup.raw) ?? .absent))
        }
        guard hidden else { return Step(write: nil, backup: backup) }
        switch backup {
        case let .raw(value)?: return Step(write: .set(value), backup: nil)
        case .absent?, nil: return Step(write: .remove, backup: nil)
        }
    }
}
