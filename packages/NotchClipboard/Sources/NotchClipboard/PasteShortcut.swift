//
//  PasteShortcut.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Carbon.HIToolbox

/// Command can select a different layer from ordinary typing. Only post a
/// shortcut when exactly one character key on that layer yields V.
enum PasteShortcut {
    static func resolve(_ translateCommand: (CGKeyCode) -> UniChar?) -> CGKeyCode? {
        var match: CGKeyCode?
        for code: CGKeyCode in 0 ... 50 where code != kVK_Return && code != kVK_Tab && code != kVK_Space {
            guard let character = translateCommand(code), character == 0x76 || character == 0x56 else { continue }
            guard match == nil else { return nil }
            match = code
        }
        return match
    }

    static func canPost() -> Bool {
        AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }

    @MainActor
    static func current() -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        let keyboard = UInt32(LMGetKbdType())
        return data.withUnsafeBytes { bytes -> CGKeyCode? in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            return resolve { code in
                var dead: UInt32 = 0
                var length = 0
                var buffer = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout,
                    code,
                    UInt16(kUCKeyActionDown),
                    UInt32(cmdKey >> 8),
                    keyboard,
                    0,
                    &dead,
                    buffer.count,
                    &length,
                    &buffer
                )
                guard status == noErr, dead == 0, length == 1 else { return nil }
                return buffer[0]
            }
        }
    }
}
