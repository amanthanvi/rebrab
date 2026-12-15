//
//  KeyboardLayoutTable.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// What each physical key types on the layout in use, one map for each modifier layer a shortcut is matched in, read
/// from the layout itself (`UCKeyTranslate`) and so true for layouts this code has never heard of.
///
/// A shortcut's character key is the key that types that character with the shortcut's ⌘ state held: apps read a
/// ⌘ shortcut from the layer with ⌘ down, which on Dvorak – QWERTY ⌘, Russian, Greek and Hebrew is a QWERTY layer
/// and on the others is the plain one. Within that state the unshifted layer is searched first and then the ⇧
/// layer, so `cmd+shift+4` and `ctrl+shift+4` find the key that types 4 on a US keyboard, and ⌘1 on AZERTY (whose ⌘
/// layer types `&` on that key and the digit only with ⇧) is the key that types 1 with ⇧, posted without ⇧ as an
/// AZERTY user presses it. Without ⌘, a ⌃ shortcut on a layout that types no Latin letter (Russian, Greek, Hebrew)
/// is found in the ⌃ layer, where the key types a control character that names its letter. ⌥ is left out of every
/// lookup: an option layer types symbols, and apps match ⌥ shortcuts by the key's character without it.
///
/// A ⌃ or ⌥ shortcut without ⌘ or ⇧ whose key types its character only with ⇧ (a digit on AZERTY) is found, but
/// `needsShift` says posting it as written would type another character; the action refuses it and offers the ⇧ form.
///
/// Known ambiguity: on Dvorak – QWERTY ⌘, ⌃O is matched on the plain Dvorak layer (the key that types O there),
/// the way Terminal reads the typed character; a menu that matches key equivalents by the ⌘ layer's character may
/// read it differently. Pure over the tables, so the lookup is tested with tables read from real layouts.
struct KeyboardLayoutTable: Equatable, Sendable {
    /// The modifier state a layer is read in.
    struct Layer: Hashable, Sendable {
        var command = false
        var shift = false
        var control = false

        init(command: Bool, shift: Bool, control: Bool = false) {
            self.command = command
            self.shift = shift
            self.control = control
        }

        /// The Carbon modifier state to translate a key with, shifted down a byte as `UCKeyTranslate` takes it.
        var carbonState: UInt32 {
            UInt32(((command ? cmdKey : 0) | (shift ? shiftKey : 0) | (control ? controlKey : 0)) >> 8)
        }

        /// The four ⌘ and ⇧ layers, then the ⌃ layer, which only a ⌃ shortcut without ⌘ falls back to.
        static let all: [Layer] = [false, true].flatMap { command in [false, true].map { Layer(command: command, shift: $0) } }
            + [Layer(command: false, shift: false, control: true)]
    }

    /// The character each key code types in each layer, in lower case.
    var layers: [Layer: [CGKeyCode: String]]

    /// One map for every layer, as a table for a plain keyboard in a test.
    init(uniform characters: [CGKeyCode: String]) {
        layers = Dictionary(uniqueKeysWithValues: Layer.all.map { ($0, characters) })
    }

    init(layers: [Layer: [CGKeyCode: String]]) {
        self.layers = layers
    }

    /// The key that types the character for a shortcut with these modifiers, or nil when none does: never another
    /// ⌘ state's key and never another layout's. The key codes above 50 (the numeric keypad's) aren't read at all.
    ///
    /// With ⌘ held the ⌘ layer decides (unshifted, then ⇧), the lower code winning a tie. Without ⌘ the plain layer is
    /// asked first, then the ⌘ layer: the key that types it with ⌘ is the key wherever the other layers put it. Failing
    /// that, the keys that type it with ⇧ (and, for ⌃, in the ⌃ layer) are candidates, and the ⌘ layer arbitrates among
    /// them: a candidate whose ⌘ layer types another Latin letter or digit is dropped (checking the plain character only
    /// where the ⌘ layer has none, so a layout with scrambled ⇧ digits doesn't reject the right key), then the lower code
    /// wins; the ISO §/± key (10) is never taken from the ⌃ layer unless its plain or ⌘ layer types the character. With
    /// no candidate left, the key that types it with ⌘ and ⇧ is the key.
    func keyCode(forCharacter character: String, modifiers: Set<KeyboardShortcut.Modifier>) -> CGKeyCode? {
        let wanted = character.lowercased()
        if modifiers.contains(.command) {
            return keys(typing: wanted, in: Layer(command: true, shift: false)).min()
                ?? keys(typing: wanted, in: Layer(command: true, shift: true)).min()
        }
        if let plain = keys(typing: wanted, in: Layer(command: false, shift: false)).min() { return plain }
        // The key the ⌘ layer types it on is the key, wherever the other layers put it.
        if let command = keys(typing: wanted, in: Layer(command: true, shift: false)).min() { return command }
        var candidates = keys(typing: wanted, in: Layer(command: false, shift: true))
        if modifiers.contains(.control) {
            let control = keys(typing: wanted, in: Layer(command: false, shift: false, control: true))
            candidates.formUnion(control.filter { $0 != Self.isoSectionKey || typesPlainlyOrWithCommand($0, wanted) })
        }
        if let best = candidates.filter({ !commandLayerDisagrees($0, wanted) }).min() { return best }
        return keys(typing: wanted, in: Layer(command: true, shift: true)).min()
    }

    /// Whether a shortcut with these modifiers, posted on `code` as written, would type another character: ⌃ or ⌥ without ⌘ or ⇧,
    /// where the key types the character only in the ⇧ layer. On AZERTY the digit row types `&é"'(§è!çà` and the digits with
    /// ⇧, so `ctrl+9` is found on the key that types 9 shifted, but ⌃ with that key unshifted is another character (the
    /// same as a physical ⌃ press on it). A key that types the character in the plain layer, in the ⌘ layer (which is the
    /// layer a ⌘ shortcut is read in) or, for ⌃, in the ⌃ layer (Russian, Greek and Hebrew letters) needs no ⇧. ⌘ shortcuts are
    /// left alone: ⌘ is read in its own layer and posted as written, as an AZERTY user presses ⌘1.
    func needsShift(_ code: CGKeyCode, forCharacter character: String, modifiers: Set<KeyboardShortcut.Modifier>) -> Bool {
        guard !modifiers.contains(.command), !modifiers.contains(.shift),
              modifiers.contains(.control) || modifiers.contains(.option)
        else { return false }
        let wanted = character.lowercased()
        func types(_ layer: Layer) -> Bool { layers[layer]?[code] == wanted }
        if types(Layer(command: false, shift: false)) || types(Layer(command: true, shift: false)) { return false }
        if modifiers.contains(.control), types(Layer(command: false, shift: false, control: true)) { return false }
        return types(Layer(command: false, shift: true))
    }

    /// The ISO keyboards' extra key left of 1 (§ and ±).
    private static let isoSectionKey: CGKeyCode = 10

    private func keys(typing character: String, in layer: Layer) -> Set<CGKeyCode> {
        Set(layers[layer]?.filter { $0.value == character }.keys.map(\.self) ?? [])
    }

    private func typesWithCommand(_ code: CGKeyCode, _ character: String) -> Bool {
        layers[Layer(command: true, shift: false)]?[code] == character
    }

    private func typesPlainlyOrWithCommand(_ code: CGKeyCode, _ character: String) -> Bool {
        layers[Layer(command: false, shift: false)]?[code] == character || typesWithCommand(code, character)
    }

    /// Whether the key's ⌘ layer types a Latin letter or digit other than `character`; where the ⌘ layer types none, whether its
    /// plain layer does.
    private func commandLayerDisagrees(_ code: CGKeyCode, _ character: String) -> Bool {
        for layer in [Layer(command: true, shift: false), Layer(command: false, shift: false)] {
            if let typed = layers[layer]?[code], Self.isLatinLetterOrDigit(typed) { return typed != character }
        }
        return false
    }

    private static func isLatinLetterOrDigit(_ text: String) -> Bool {
        guard text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first, scalar.isASCII else { return false }
        return scalar.properties.isAlphabetic || (scalar.value >= 0x30 && scalar.value <= 0x39)
    }

    /// Builds the layers from a translation. `translate` gives what a key types in a layer, or nil for a key that
    /// types nothing, more than one character, or a dead key: a dead key never counts as the key for its character.
    /// In the ⌃ layer a control character (U+0001 to U+001A) stands for the letter it was made from.
    static func build(translate: (CGKeyCode, Layer) -> String?) -> KeyboardLayoutTable? {
        var layers: [Layer: [CGKeyCode: String]] = [:]
        // Keys with a fixed code on every layout (Return, Tab, Space) are never the key for a character: Return types
        // U+000D with or without ⌃ and would be read as ⌃M.
        let fixed = Set(KeyboardShortcut.fixedKeyCodes.values)
        for layer in Layer.all {
            var characters: [CGKeyCode: String] = [:]
            for code in 0 ..< 51 where !fixed.contains(CGKeyCode(code)) {
                guard let typed = translate(CGKeyCode(code), layer), typed.unicodeScalars.count == 1,
                      let scalar = typed.unicodeScalars.first
                else { continue }
                if layer.control, (1 ... 26).contains(scalar.value), let letter = Unicode.Scalar(scalar.value + 96) {
                    characters[CGKeyCode(code)] = String(letter)
                } else {
                    characters[CGKeyCode(code)] = typed.lowercased()
                }
            }
            layers[layer] = characters
        }
        return layers.values.allSatisfy(\.isEmpty) ? nil : KeyboardLayoutTable(layers: layers)
    }

    /// The layout in use now, and only it. A layout with no character data (an input method) gives nil, and a
    /// shortcut isn't posted: the keys of some other layout would be the wrong keys.
    @MainActor
    static func current() -> KeyboardLayoutTable? {
        guard let layout = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return table(for: layout)
    }

    /// The table of one layout, read with `UCKeyTranslate`. Nothing is enabled, selected or posted.
    static func table(for layout: TISInputSource) -> KeyboardLayoutTable? {
        guard let pointer = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> KeyboardLayoutTable? in
            guard let keyLayout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            return build { code, layer in
                // A fresh dead-key state for each key, and no option set: with `kUCKeyTranslateNoDeadKeysMask` a dead
                // key would type its standalone character and look like an ordinary key, so it is asked as it is and
                // skipped when it leaves a dead state.
                var dead: UInt32 = 0
                var length = 0
                var buffer = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    keyLayout,
                    UInt16(code),
                    UInt16(kUCKeyActionDown),
                    layer.carbonState,
                    UInt32(LMGetKbdType()),
                    0,
                    &dead,
                    buffer.count,
                    &length,
                    &buffer
                )
                guard status == noErr, dead == 0, length == 1 else { return nil }
                return String(utf16CodeUnits: buffer, count: length)
            }
        }
    }
}
