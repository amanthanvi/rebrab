//
//  HUDControllerParts.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Carbon
import CoreGraphics
import KeyboardLight
import NotchCoreUI
import Observation

/// Parts confirmed by S10's live checks, independent of the current session's route approvals.
public struct HUDVerification: Sendable, Equatable {
    public var volume: Bool
    public var brightness: Bool

    public init(volume: Bool, brightness: Bool) {
        self.volume = volume
        self.brightness = brightness
    }

    public static let shipped = HUDVerification(volume: HUDVerified.volumeFeedbackSetting, brightness: HUDVerified.brightness)
}

/// What the controller makes, so tests can stand in for the system.
@MainActor
struct HUDControllerParts {
    var mainBridge = HUDMainBridge()
    var readKeyboard: @Sendable () -> Float? = {
        let value = RebrabKeyboardLight()
        return (0 ... 1).contains(value) ? value : nil
    }

    var loadBrightness: () -> DisplayBrightness? = DisplayBrightness.load
    var secureInput: @Sendable () -> Bool = { IsSecureEventInputEnabled() }
    var makeTap: (HUDTapCore, @escaping @Sendable () -> ContinuousClock.Instant, @escaping @Sendable (MediaKeyTap.Disable) -> Void) -> any HUDTapping = {
        MediaKeyTap(core: $0, now: $1, onDisable: $2)
    }

    var builtInDisplay: @Sendable () -> CGDirectDisplayID? = { HUDBrightnessProbe.activeBuiltInDisplay() }
    /// Whether a display is the built-in one, for admission and the brightness control.
    var isBuiltIn: @Sendable (CGDirectDisplayID) -> Bool = { CGDisplayIsBuiltin($0) != 0 }
    var session = HUDSessionState()
    /// The feedback setting, read at each refresh; nil reads the system's. The screen saver is the
    /// session's.
    var feedbackOn: (@Sendable () -> Bool)?
    var auditDelays: [Duration] = [.seconds(2), .seconds(8)]
    /// App activation and the app's own trust-loss signal stay in process.
    var appNotifications: NotificationCenter = .default
    /// Where macOS's Accessibility list change is heard (AccessibilityTrustSignal.systemListChanged). Tests pass a
    /// private center, so none posts a real distributed notification.
    var systemNotifications: NotificationCenter = DistributedNotificationCenter.default()
}

/// The probe, for the tap's thread.
final class HUDProbeRef: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: HUDBrightnessProbe?

    var probe: HUDBrightnessProbe? {
        lock.withLock { stored }
    }

    func set(_ probe: HUDBrightnessProbe?) {
        lock.withLock { stored = probe }
    }
}

/// The tap core, for the writer, which is made before it. It holds the core weakly, so the core,
/// the writer and its host don't keep each other alive.
final class HUDCoreRef: @unchecked Sendable {
    private let lock = NSLock()
    private weak var stored: HUDTapCore?

    var core: HUDTapCore? {
        lock.withLock { stored }
    }

    func set(_ core: HUDTapCore) {
        lock.withLock { stored = core }
    }
}
