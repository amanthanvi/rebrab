//
//  HUDSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import Observation

/// The HUDs' settings, in the module's defaults (S10 plan §5): each HUD's switch and its length,
/// 1, 3 or 5 s (`NotchBannerDuration.hudChoices`).
@MainActor
@Observable
final class HUDSettings {
    enum Key {
        static let showsSystemLevels = "showsSystemLevels"
        static let showsVolume = "showsVolume"
        static let showsKeyboard = "showsKeyboard"
        static let keyboardSeconds = "keyboardSeconds"
        static let showsBrightness = "showsBrightness"
        static let volumeSeconds = "volumeSeconds"
        static let brightnessSeconds = "brightnessSeconds"
    }

    /// Bartender's HUDs show for 1 s.
    static let defaultSeconds: TimeInterval = 1

    @ObservationIgnored private let defaults: NotchDefaults

    /// Opt in to a second indicator while macOS handles the keys itself.
    var showsSystemLevels: Bool {
        didSet { defaults.set(showsSystemLevels, forKey: Key.showsSystemLevels) }
    }

    var showsVolume: Bool {
        didSet { defaults.set(showsVolume, forKey: Key.showsVolume) }
    }

    var showsKeyboard: Bool { didSet { defaults.set(showsKeyboard, forKey: Key.showsKeyboard) } }
    var keyboardSeconds: TimeInterval { didSet { defaults.set(keyboardSeconds, forKey: Key.keyboardSeconds) } }

    var showsBrightness: Bool {
        didSet { defaults.set(showsBrightness, forKey: Key.showsBrightness) }
    }

    var volumeSeconds: TimeInterval {
        didSet { defaults.set(volumeSeconds, forKey: Key.volumeSeconds) }
    }

    var brightnessSeconds: TimeInterval {
        didSet { defaults.set(brightnessSeconds, forKey: Key.brightnessSeconds) }
    }

    init(defaults: NotchDefaults) {
        self.defaults = defaults
        showsSystemLevels = defaults.bool(forKey: Key.showsSystemLevels, default: false)
        showsVolume = defaults.bool(forKey: Key.showsVolume, default: true)
        showsKeyboard = defaults.bool(forKey: Key.showsKeyboard, default: false)
        keyboardSeconds = NotchBannerDuration.valid(defaults.object(forKey: Key.keyboardSeconds), fallback: Self.defaultSeconds, among: NotchBannerDuration.hudChoices)
        showsBrightness = defaults.bool(forKey: Key.showsBrightness, default: true)
        volumeSeconds = NotchBannerDuration.valid(defaults.object(forKey: Key.volumeSeconds), fallback: Self.defaultSeconds, among: NotchBannerDuration.hudChoices)
        brightnessSeconds = NotchBannerDuration.valid(defaults.object(forKey: Key.brightnessSeconds), fallback: Self.defaultSeconds, among: NotchBannerDuration.hudChoices)
    }

    func seconds(for part: HUDPart) -> TimeInterval {
        switch part {
        case .volume: volumeSeconds
        case .brightness: brightnessSeconds
        case .keyboard: keyboardSeconds
        }
    }
}
