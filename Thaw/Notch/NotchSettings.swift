//
//  NotchSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import NotchIsland
import Observation

/// The notch suite's settings, stored in Rebrab's defaults. The suite is off by default,
/// and so is every module: nothing about the notch runs until the user turns it on.
@MainActor
@Observable
final class NotchSettings {
    /// Stored keys. Never rename one: they are the saved format.
    enum Key: String, CaseIterable {
        case isEnabled = "NotchSuiteEnabled"
        case opensOnHover = "NotchOpensOnHover"
        case hoverDelay = "NotchHoverDelay"
        case opensOnClick = "NotchOpensOnClick"
        case autoHideDelay = "NotchAutoHideDelay"
        case defaultPage = "NotchDefaultPage"
        case enabledModules = "NotchEnabledModules"
        case moduleOrder = "NotchModuleOrder"
        case earWidth = "NotchEarWidth"
        case displayChoice = "NotchDisplayChoice"
        case showsWithoutNotch = "NotchShowsWithoutNotch"
        case hotkeyHold = "NotchHotkeyHold"
        case filesHold = "NotchFilesHold"
        case clipboardHold = "NotchClipboardHold"
        case appearance = "NotchAppearance"
        case hapticsOnHover = "NotchHapticsOnHover"
        case previewsOnHover = "NotchPreviewsOnHover"
        case trayLeading = "NotchTrayLeadingWidget"
        case trayTrailing = "NotchTrayTrailingWidget"
        case showsUnderTheNotch = "NotchShowsUnderTheNotch"
    }

    /// The ear widths Settings offers, in points.
    static let earWidths: ClosedRange<Double> = 24 ... 80
    static let defaultEarWidth = Double(IslandMetrics.defaultEarWidth)

    /// The master switch (NS-SURF-001).
    var isEnabled = false {
        didSet { save(isEnabled, .isEnabled, changed: oldValue != isEnabled) }
    }

    /// Open the tray when the pointer rests on the notch (NS-SURF-002).
    var opensOnHover = true {
        didSet { save(opensOnHover, .opensOnHover, changed: oldValue != opensOnHover) }
    }

    /// Seconds the pointer must rest before the tray opens (NS-SURF-003). A real rest by
    /// default, so passing over the notch on the way to a menu opens nothing.
    var hoverDelay: Double = 0.3 {
        didSet { save(hoverDelay, .hoverDelay, changed: oldValue != hoverDelay) }
    }

    /// Open the tray with a click on the notch (NS-SURF-004).
    var opensOnClick = true {
        didSet { save(opensOnClick, .opensOnClick, changed: oldValue != opensOnClick) }
    }

    /// Seconds the open tray waits after the pointer leaves before it closes (NS-SURF-025).
    var autoHideDelay: Double = 0.4 {
        didSet { save(autoHideDelay, .autoHideDelay, changed: oldValue != autoHideDelay) }
    }

    /// The page the tray opens on (NS-SURF-007), or nil for the first.
    var defaultPage: ModuleID? {
        didSet { save(defaultPage?.rawValue, .defaultPage, changed: oldValue != defaultPage) }
    }

    /// The modules switched on.
    var enabledModules: Set<ModuleID> = [] {
        didSet { save(enabledModules.map(\.rawValue).sorted(), .enabledModules, changed: oldValue != enabledModules) }
    }

    /// The user's module order: tray pages and activity priority follow it.
    var moduleOrder: [ModuleID] = [] {
        didSet { save(moduleOrder.map(\.rawValue), .moduleOrder, changed: oldValue != moduleOrder) }
    }

    /// Each ear's width in points. The right ear's room is reserved from the menu bar's items
    /// while the suite is on (MB-OVF-010), so this is how much of the bar it keeps.
    var earWidth = NotchSettings.defaultEarWidth {
        didSet { save(earWidth, .earWidth, changed: oldValue != earWidth) }
    }

    /// Which displays the Island draws on (NS-SURF-011).
    var displayChoice = NotchDisplayChoice.default {
        didSet { save(displayChoice.rawValue, .displayChoice, changed: oldValue != displayChoice) }
    }

    /// Whether a display without a notch gets the Floating Capsule (NS-CAP-002).
    var showsWithoutNotch = true {
        didSet { save(showsWithoutNotch, .showsWithoutNotch, changed: oldValue != showsWithoutNotch) }
    }

    /// How long a tray opened from a shortcut or Rebrab's menu stays open while the pointer
    /// stays away, in seconds; 0 keeps it open until closed (NS-SURF-027).
    var hotkeyHold = NotchSettings.defaultHotkeyHold {
        didSet { save(hotkeyHold, .hotkeyHold, changed: oldValue != hotkeyHold) }
    }

    /// A missing override follows the tray's setting, including for existing installations.
    var filesHold: Double? {
        didSet { save(filesHold, .filesHold, changed: oldValue != filesHold) }
    }

    var clipboardHold: Double? {
        didSet { save(clipboardHold, .clipboardHold, changed: oldValue != clipboardHold) }
    }

    /// A zero duration means that the page stays open until closed.
    func shortcutHold(for page: ModuleID? = nil) -> Double? {
        let seconds: Double
        switch page?.rawValue {
        case "shelf": seconds = filesHold ?? hotkeyHold
        case "clipboard": seconds = clipboardHold ?? hotkeyHold
        default: seconds = hotkeyHold
        }
        return seconds > 0 ? seconds : nil
    }

    /// How the Island's body is painted.
    var appearance = IslandAppearance.black {
        didSet { save(appearance.rawValue, .appearance, changed: oldValue != appearance) }
    }

    /// Whether the pointer reaching the notch gives a haptic tap on a Force Touch trackpad
    /// (NS-SURF-024). Off by default.
    var hapticsOnHover = false {
        didSet { save(hapticsOnHover, .hapticsOnHover, changed: oldValue != hapticsOnHover) }
    }

    static let defaultHotkeyHold: Double = 5
    /// What Settings offers: until closed, then seconds.
    static let hotkeyHolds: [Double] = [0, 3, 5, 10, 30]

    /// The left and right of the tray's Widgets page (NS-SURF-008), none by default: the page
    /// shows only once a side has a widget.
    var trayLeading = NotchTraySlot() {
        didSet { save(trayLeading.stored, .trayLeading, changed: oldValue != trayLeading) }
    }

    var trayTrailing = NotchTraySlot() {
        didSet { save(trayTrailing.stored, .trayTrailing, changed: oldValue != trayTrailing) }
    }

    /// Whether resting on a live activity shows its preview (NS-SURF-018). On by default.
    var previewsOnHover = true {
        didSet { save(previewsOnHover, .previewsOnHover, changed: oldValue != previewsOnHover) }
    }

    /// Whether the tray offers the "Under the notch" page (NS-SURF-019): the items macOS has folded behind its ». Off
    /// by default.
    var showsUnderTheNotch = false {
        didSet { save(showsUnderTheNotch, .showsUnderTheNotch, changed: oldValue != showsUnderTheNotch) }
    }

    /// Runs after any setting changes, here or by reload().
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored let store: UserDefaults
    @ObservationIgnored var resetObservation: NSKeyValueObservation?
    @ObservationIgnored private var isLoading = false

    init(store: UserDefaults = Defaults.store) {
        self.store = store
        reload()
    }

    var traySettings: TrayMachine.Settings {
        TrayMachine.Settings(
            opensOnHover: opensOnHover,
            hoverDelay: hoverDelay,
            opensOnClick: opensOnClick,
            autoHideDelay: autoHideDelay,
            previewsOnHover: previewsOnHover
        )
    }

    func isModuleEnabled(_ id: ModuleID) -> Bool {
        enabledModules.contains(id)
    }

    func setModule(_ id: ModuleID, enabled: Bool) {
        if enabled {
            enabledModules.insert(id)
        } else {
            enabledModules.remove(id)
        }
    }

    /// Reads every setting again, as after another process or a rebrab:// link wrote them.
    /// Malformed values fall back to the defaults, so nothing turns on by accident.
    func reload() {
        isLoading = true
        defer {
            isLoading = false
            onChange?()
        }
        isEnabled = storedSwitch(.isEnabled, fallback: false)
        opensOnHover = storedSwitch(.opensOnHover, fallback: true)
        hoverDelay = Self.clampedDelay(store.object(forKey: Key.hoverDelay.rawValue) as? Double, fallback: 0.3)
        opensOnClick = storedSwitch(.opensOnClick, fallback: true)
        autoHideDelay = Self.clampedDelay(store.object(forKey: Key.autoHideDelay.rawValue) as? Double, fallback: 0.4)
        defaultPage = (store.string(forKey: Key.defaultPage.rawValue)).map(ModuleID.init(rawValue:))
        enabledModules = Set((store.array(forKey: Key.enabledModules.rawValue) as? [String] ?? []).map(ModuleID.init(rawValue:)))
        moduleOrder = (store.array(forKey: Key.moduleOrder.rawValue) as? [String] ?? []).map(ModuleID.init(rawValue:))
        earWidth = Self.clampedEarWidth(store.object(forKey: Key.earWidth.rawValue) as? Double)
        displayChoice = (store.string(forKey: Key.displayChoice.rawValue)).flatMap(NotchDisplayChoice.init(rawValue:)) ?? .default
        showsWithoutNotch = storedSwitch(.showsWithoutNotch, fallback: true)
        hotkeyHold = Self.clampedHotkeyHold(store.object(forKey: Key.hotkeyHold.rawValue) as? Double)
        filesHold = storedHold(.filesHold)
        clipboardHold = storedHold(.clipboardHold)
        appearance = (store.string(forKey: Key.appearance.rawValue)).flatMap(IslandAppearance.init(rawValue:)) ?? .black
        hapticsOnHover = storedSwitch(.hapticsOnHover, fallback: false)
        previewsOnHover = storedSwitch(.previewsOnHover, fallback: true)
        trayLeading = NotchTraySlot(stored: store.dictionary(forKey: Key.trayLeading.rawValue))
        trayTrailing = NotchTraySlot(stored: store.dictionary(forKey: Key.trayTrailing.rawValue))
        showsUnderTheNotch = storedSwitch(.showsUnderTheNotch, fallback: false)
    }

    private func storedSwitch(_ key: Key, fallback: Bool) -> Bool {
        guard let value = store.object(forKey: key.rawValue) as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return fallback }
        return value.boolValue
    }

    private func storedHold(_ key: Key) -> Double? {
        guard let number = store.object(forKey: key.rawValue) as? Double, Self.hotkeyHolds.contains(number) else { return nil }
        return number
    }

    /// A hold kept between 0 (until closed) and 60 seconds.
    static func clampedHotkeyHold(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return defaultHotkeyHold }
        return min(max(value, 0), 60)
    }

    /// An ear width kept within what Settings offers.
    static func clampedEarWidth(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return defaultEarWidth }
        return min(max(value, earWidths.lowerBound), earWidths.upperBound)
    }

    /// Delays are kept between 0 and 5 seconds.
    static func clampedDelay(_ value: Double?, fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(max(value, 0), 5)
    }

    private func save(_ value: Any?, _ key: Key, changed: Bool) {
        guard !isLoading, changed else { return }
        if let value {
            store.set(value, forKey: key.rawValue)
        } else {
            store.removeObject(forKey: key.rawValue)
        }
        onChange?()
    }
}
