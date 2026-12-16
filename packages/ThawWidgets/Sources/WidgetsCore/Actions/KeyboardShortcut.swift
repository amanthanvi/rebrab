//
//  KeyboardShortcut.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// A key combination a widget's "perform a keyboard shortcut" action posts, saved as text such as
/// `cmd+shift+4`: the modifiers, then one key, joined by plus signs.
struct KeyboardShortcut: Equatable, Sendable {
    enum Modifier: String, CaseIterable, Sendable {
        case command = "cmd"
        case option = "opt"
        case control = "ctrl"
        case shift

        var flag: CGEventFlags {
            switch self {
            case .command: .maskCommand
            case .option: .maskAlternate
            case .control: .maskControl
            case .shift: .maskShift
            }
        }

        var symbol: String {
            switch self {
            case .command: "⌘"
            case .option: "⌥"
            case .control: "⌃"
            case .shift: "⇧"
            }
        }
    }

    var modifiers: Set<Modifier>
    /// A key name from `KeyboardShortcut.keyCodes`.
    var key: String

    /// The key's code: a character key is found in the layer of the layout in use that the shortcut is matched in,
    /// so ⌘A is the key that types A on an AZERTY keyboard too, and nil when no key gives that character there. Keys that aren't characters
    /// (arrows, function keys, space, return and the like) have the same code on every layout.
    func keyCode(on layout: KeyboardLayoutTable) -> CGKeyCode? {
        if let fixed = Self.fixedKeyCodes[key] { return fixed }
        return layout.keyCode(forCharacter: key, modifiers: modifiers)
    }

    /// What posting this shortcut on a layout comes to: the key to post, no key at all, or a key that types the character only
    /// with ⇧, which the shortcut doesn't hold. Pure over the table, so it is tested with tables read from real layouts.
    enum Resolution: Equatable, Sendable {
        case key(CGKeyCode)
        case noSuchKey
        /// ⌃ or ⌥ without ⌘ or ⇧, on a layout whose key types the character only with ⇧ (a digit on AZERTY): posted as written the
        /// key would type another character, such as ⌃ with the key that types 9 once shifted, which Terminal reads as ^\
        /// (SIGQUIT). Nothing is posted, and the person is told to write the ⇧ (`ctrl+shift+9`), which finds the same key.
        case needsShift(CGKeyCode)
    }

    func resolution(on layout: KeyboardLayoutTable) -> Resolution {
        guard let code = keyCode(on: layout) else { return .noSuchKey }
        if Self.fixedKeyCodes[key] == nil, layout.needsShift(code, forCharacter: key, modifiers: modifiers) { return .needsShift(code) }
        return .key(code)
    }

    /// The same shortcut with ⇧ held, as the message offers it.
    var withShift: KeyboardShortcut {
        KeyboardShortcut(modifiers: modifiers.union([.shift]), key: key)
    }

    var flags: CGEventFlags {
        modifiers.reduce(into: CGEventFlags()) { $0.formUnion($1.flag) }
    }

    /// The text it is saved as: modifiers in a fixed order, then the key.
    var text: String {
        (Modifier.allCases.filter(modifiers.contains).map(\.rawValue) + [key]).joined(separator: "+")
    }

    /// How it reads in the editor, such as ⌘⇧4.
    var displayText: String {
        Modifier.allCases.filter(modifiers.contains).map(\.symbol).joined() + key.uppercased()
    }

    /// Reads the saved text. Nil for anything that isn't a known key with known modifiers, or that
    /// would post a bare typing key: a shortcut needs ⌘, ⌃ or ⌥, unless it is a function key or an arrow.
    static func parse(_ text: String) -> KeyboardShortcut? {
        let shortcut = editing(text)
        return isKnownKey(shortcut.key) && shortcut.postsSafely ? shortcut : nil
    }

    /// The editor can hold modifiers while waiting for a key, or the other way around.
    /// Only parse accepts a shortcut for saving and posting.
    static func editing(_ text: String) -> KeyboardShortcut {
        let empty = KeyboardShortcut(modifiers: [], key: "")
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let key = parts.last, key.isEmpty || isKnownKey(key) else { return empty }
        var modifiers = Set<Modifier>()
        for name in parts.dropLast() {
            guard let modifier = Modifier(rawValue: name), modifiers.insert(modifier).inserted else { return empty }
        }
        return KeyboardShortcut(modifiers: modifiers, key: key)
    }

    /// Whether the combination is one a widget may post.
    var postsSafely: Bool {
        modifiers.contains { $0 != .shift } || Self.keysWithoutModifier.contains(key)
    }

    static let keysWithoutModifier: Set<String> = Set((1 ... 20).map { "f\($0)" } + ["left", "right", "up", "down"])

    /// Keys that are not characters, with the code they have on every layout.
    static let fixedKeyCodes: [String: CGKeyCode] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90,
        "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    ]

    /// The character keys a shortcut may use: letters and digits.
    static let characterKeys: Set<String> = Set("abcdefghijklmnopqrstuvwxyz0123456789".map(String.init))

    static func isKnownKey(_ key: String) -> Bool {
        characterKeys.contains(key) || fixedKeyCodes[key] != nil
    }

    /// The key names in the order the editor lists them.
    static let keyNames: [String] = {
        let letters = "abcdefghijklmnopqrstuvwxyz".map(String.init)
        let digits = "0123456789".map(String.init)
        let functions = (1 ... 20).map { "f\($0)" }
        return letters + digits + functions + ["left", "right", "up", "down", "home", "end", "pageup", "pagedown", "space", "tab", "return", "escape", "delete"]
    }()
}
