//
//  HUDBrightnessProbe.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import NotchCoreUI

/// The no-op brightness probe (S10 plan §10). Nothing writes at start: the first brightness press
/// of each launch goes to macOS. Its matched up arms the probe with a token; after 2 s with no
/// brightness key the probe reads the level and writes the same value back. The token is carried
/// through the delay, the queue, the read and the write, and anything that could make the write
/// wrong invalidates it: a new key, a stop, a permission loss, a target change, Brightness switched
/// off, the tap removed. Taking starts only after a probe succeeds. The call marker spans the target
/// check, the read, the token's claim and the Set, and nothing else.
final class HUDBrightnessProbe: @unchecked Sendable {
    enum State: Equatable, Sendable {
        case waiting
        case succeeded
        /// The probe's write failed: brightness is unavailable until restart.
        case failed
    }

    static let quiet: Duration = .seconds(2)

    private let brightness: DisplayBrightness
    private let marker: NotchCallMarker
    private let secureInput: @Sendable () -> Bool
    private let builtInDisplay: @Sendable () -> CGDirectDisplayID?
    /// The level the probe read, for "couldn't change" before any taken press.
    private let levelRead: @Sendable (HUDLevel) -> Void
    private let lock = NSLock()
    private var token = 0
    /// The brightness key whose down went to macOS, and the strict built-in target it was pressed
    /// on; only that key's up on that target arms the probe.
    private var down: (keyType: Int, target: CGDirectDisplayID?)?
    /// The target the current token was armed for.
    private var armedTarget: CGDirectDisplayID?
    private var state = State.waiting

    init(
        brightness: DisplayBrightness,
        marker: NotchCallMarker,
        secureInput: @escaping @Sendable () -> Bool = { false },
        builtInDisplay: @escaping @Sendable () -> CGDirectDisplayID?,
        levelRead: @escaping @Sendable (HUDLevel) -> Void = { _ in /* Not kept. */ }
    ) {
        self.brightness = brightness
        self.marker = marker
        self.secureInput = secureInput
        self.builtInDisplay = builtInDisplay
        self.levelRead = levelRead
    }

    var current: State {
        lock.withLock { state }
    }

    /// A brightness key went to macOS, called on the tap's thread so it counts at once. A down or a
    /// repeat invalidates any token, and the down records its key and the strict built-in target; the
    /// up of that key on that target returns a new token, which arms the probe for that target. An
    /// orphan up, the other key's, or one on another target never arms it. The target is read before
    /// the lock is taken.
    func noteKey(_ keyType: Int, _ phase: HUDKeyEvent.Phase) -> Int? {
        let target = builtInDisplay()
        return lock.withLock {
            token += 1
            armedTarget = nil
            switch phase {
            case .down:
                down = (keyType, target)
                return nil
            case .repeat:
                return nil
            case .up:
                guard let down, down.keyType == keyType, down.target == target, target != nil else {
                    self.down = nil
                    return nil
                }
                self.down = nil
                armedTarget = target
                return token
            }
        }
    }

    /// A stop, a permission loss, a screen or target change, Brightness switched off, the tap removed.
    func invalidate() {
        lock.withLock {
            token += 1
            down = nil
            armedTarget = nil
        }
    }

    func isCurrent(_ token: Int) -> Bool {
        lock.withLock { self.token == token }
    }

    /// The probe, on the writer's queue once 2 s have passed with no brightness key. Returns the state
    /// after it. Inside the call marker: the target is checked to be the one the token was armed for,
    /// its level read, and the token claimed immediately before the Set. Neither DisplayServices nor
    /// the marker's store runs under the token's lock.
    @discardableResult
    func run(token: Int) -> State {
        guard !secureInput() else { invalidate(); return current }
        guard let target = lock.withLock({ state == .waiting && self.token == token ? armedTarget : nil }) else { return current }
        let wrote: Bool? = marker.around {
            // In clamshell mode, or on another target, nothing is written.
            guard builtInDisplay() == target, let value = brightness.get(target) else { return nil }
            levelRead(HUDLevel(value: value))
            // Read immediately before writing the same value back; any key since cancels it.
            guard !secureInput() else { invalidate(); return nil }
            guard claim(token) else { return nil }
            return brightness.set(target, value)
        }
        guard let wrote else { return current }
        return lock.withLock {
            state = wrote ? .succeeded : .failed
            return state
        }
    }

    /// The token is still current and the probe still waiting: the Set may run.
    private func claim(_ token: Int) -> Bool {
        lock.withLock { state == .waiting && self.token == token }
    }

    /// The built-in display, if one is active; in clamshell mode there's none.
    static func activeBuiltInDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }
}
