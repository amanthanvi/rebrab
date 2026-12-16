//
//  HUDKeys.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The system media keys the HUDs recognize. Keyboard illumination is always listen-only.
enum HUDKey: Int, Sendable, CaseIterable {
    case soundUp = 0
    case soundDown = 1
    case brightnessUp = 2
    case brightnessDown = 3
    case mute = 7
    case keyboardUp = 21
    case keyboardDown = 22
    case keyboardToggle = 23

    /// Which part applies the key.
    var part: HUDPart {
        switch self {
        case .soundUp, .soundDown, .mute: .volume
        case .brightnessUp, .brightnessDown: .brightness
        case .keyboardUp, .keyboardDown, .keyboardToggle: .keyboard
        }
    }

    /// +1 for up, -1 for down, nil for mute.
    var direction: Int? {
        switch self {
        case .soundUp, .brightnessUp: 1
        case .soundDown, .brightnessDown: -1
        case .mute, .keyboardUp, .keyboardDown, .keyboardToggle: nil
        }
    }
}

/// The levels shown in a HUD.
enum HUDPart: String, Sendable, CaseIterable {
    case volume
    case brightness
    case keyboard
}

/// One media-key event, as the tap reads it from an `NSSystemDefined` event of subtype 8.
struct HUDKeyEvent: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case down
        case `repeat`
        case up
    }

    /// The system's key type, whatever it is; `key` is set only for one the HUDs may take.
    var keyType: Int
    var phase: Phase
    /// The event's modifier flags, raw.
    var flags: UInt64
    /// When the event happened, on the clock liveness and deadlines use.
    var time: ContinuousClock.Instant

    var key: HUDKey? {
        HUDKey(rawValue: keyType)
    }

    /// Reads `data1` of a subtype-8 system-defined event: the key type in the high 16 bits,
    /// then the key state (0xA down, 0xB up) and the repeat bit in the low 16. Anything else
    /// is nil, and the event passes.
    init?(data1: Int, flags: UInt64, time: ContinuousClock.Instant) {
        let keyType = (data1 & 0xFFFF_0000) >> 16
        let keyFlags = data1 & 0xFFFF
        let state = (keyFlags & 0xFF00) >> 8
        let isRepeat = keyFlags & 0x1 != 0
        switch state {
        case 0xA: phase = isRepeat ? .repeat : .down
        case 0xB: phase = .up
        default: return nil
        }
        self.keyType = keyType
        self.flags = flags
        self.time = time
    }

    init(keyType: Int, phase: Phase, flags: UInt64 = 0, time: ContinuousClock.Instant) {
        self.keyType = keyType
        self.phase = phase
        self.flags = flags
        self.time = time
    }
}

/// How far one press moves a level (S10 plan §6).
enum HUDStep: Sendable, Equatable {
    /// No modifier: 1/16.
    case plain
    /// ⇧⌥: 1/64.
    case quarter

    var size: Float {
        switch self {
        case .plain: 1 / 16
        case .quarter: 1 / 64
        }
    }

    // The device-independent modifier bits (CGEventFlags).
    static let shift: UInt64 = 0x0002_0000
    static let control: UInt64 = 0x0004_0000
    static let option: UInt64 = 0x0008_0000
    static let command: UInt64 = 0x0010_0000

    /// The step for these modifier flags, or nil when the key must pass. Only ⇧⌃⌥⌘ are looked
    /// at: Fn, Caps Lock, the left and right device bits and `maskNonCoalesced` are masked out
    /// first. No modifier is a plain step, ⇧⌥ a quarter step, and every other combination passes,
    /// ⇧ alone included.
    static func forFlags(_ flags: UInt64) -> HUDStep? {
        switch flags & (shift | control | option | command) {
        case 0: .plain
        case shift | option: .quarter
        default: nil
        }
    }
}
